import AppKit
import Foundation
import Testing
@testable import FileExplorerCore

/// Exercise the exact shell payloads against a unique temporary directory.
/// Nothing here invokes Docker or requires a running container.
@MainActor
@Suite("Docker file changes")
struct DockerWriteTests {
    private let drive = DockerContainer(id: String(repeating: "c", count: 64), name: "fixture")
    private let fm = FileManager.default

    // Opt in with the full ID of a disposable, unprivileged test container.
    // Never auto-select a running container for write tests.
    @Test("Live Docker round trip on an isolated Explorer test drive",
          .enabled(if: ProcessInfo.processInfo.environment["FILE_EXPLORER_DOCKER_FIXTURE_ID"] != nil))
    func liveWrite() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["FILE_EXPLORER_DOCKER_FIXTURE_ID"])
        let browser = DockerBrowser()
        await browser.discover()
        let drive = try #require(browser.drives.first { $0.id == id && $0.name.hasPrefix("explorer-rw-test-") })
        let temp = DockerLocation.directory(drive, ["tmp"])
        let root = temp.appending("explorer-" + UUID().uuidString)
        let local = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: local) }
        try await browser.createFolder(root)
        let source = root.appending("original file")
        let folder = root.appending("backup")
        try await browser.createFile(source)
        try await browser.saveText("hello\n", at: source, original: "")
        #expect(try await browser.readText(source) == "hello\n")
        try await browser.createFolder(folder)
        try await browser.copy(source, to: folder)
        try await browser.rename(source, to: "renamed")
        try await browser.move(root.appending("renamed"), to: folder)
        let payload = local.appendingPathComponent("binary")
        try Data([0, 1, 2, 255]).write(to: payload)
        try await browser.importItem(payload, to: folder)
        try await browser.exportItem(folder, to: local)
        let downloaded = local.appendingPathComponent("backup")
        #expect(try Data(contentsOf: downloaded.appendingPathComponent("binary")) == Data([0, 1, 2, 255]))
        #expect(try String(contentsOf: downloaded.appendingPathComponent("renamed"), encoding: .utf8) == "hello\n")
        try await browser.rename(folder, to: "old")
        try await browser.importItem(downloaded, to: root)
        #expect(try await browser.readText(folder.appending(source.title)) == "hello\n")
        try await browser.delete(folder.appending("binary"), expectedKind: .file)
        await browser.refresh(folder, showHidden: true)
        #expect(Set(browser.entries.map(\.name)) == [source.title, "renamed"])
        try await browser.delete(root, expectedKind: .folder)
        let remaining = try await browser.entries(in: temp, showHidden: true)
        #expect(!remaining.contains { $0.name == root.title })
    }

    private func fixture() throws -> (DockerBrowser, DockerLocation, URL) {
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = tmp.appendingPathComponent("drive")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let drive = drive
        let client = DockerClient(streaming: { args, input in
            if args.first == "ps" { return Data("\(drive.id)\tfixture\n".utf8) }
            if args.first == "cp" {
                guard args[1].hasPrefix(drive.id + ":" + root.path + "/"),
                      args[2].hasPrefix(tmp.path + "/") else { throw DockerError.invalidPath }
                let source = URL(fileURLWithPath: String(args[1].dropFirst(drive.id.count + 1)))
                try FileManager.default.copyItem(at: source, to: URL(fileURLWithPath: args[2]))
                return Data()
            }
            let shell = input == nil ? 2 : 3
            guard args[0] == "exec", args[shell - 1] == drive.id,
                  args[shell] == "/bin/sh", args[shell + 1] == "-c",
                  args.dropFirst(shell + 4).allSatisfy({ !$0.hasPrefix("/") || $0 == root.path || $0.hasPrefix(root.path + "/") }) else {
                throw DockerError.invalidPath
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            var arguments = Array(args.dropFirst(shell + 1))
            // Supply a synthetic Linux mount table for the macOS shell.
            arguments[1] = arguments[1].replacingOccurrences(of: "/proc/self/mountinfo", with: #""$TEST_MOUNTS""#)
            process.environment = ["TEST_MOUNTS": tmp.appendingPathComponent("mountinfo").path,
                                   "PATH": "/bin:/usr/bin:/sbin:/usr/sbin"]
            process.arguments = arguments
            let inputFile = try input.map { try FileHandle(forReadingFrom: $0) }
            defer { try? inputFile?.close() }
            process.standardInput = inputFile ?? FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw DockerError.status(process.terminationStatus) }
            return output
        })
        return (DockerBrowser(client: client), .directory(drive, Array(root.pathComponents.dropFirst())), tmp)
    }

    private func expect(_ expected: DockerError, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected \(expected) to reject the operation")
        } catch {
            #expect(error as? DockerError == expected)
        }
    }

    @Test("Create, edit, rename, copy, move and delete use literal names and preserve existing data")
    func roundTrip() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let file = folder.appending("-x; $(echo test) 'a b'\n")
        let destination = folder.appending("move here")
        try await browser.createFolder(destination)
        try await browser.createFile(file)
        let contents = "a\nb\t$(literal) 😃\n\n"
        try await browser.saveText(contents, at: file, original: "")
        await expect(.exists) { try await browser.createFile(file) }
        await expect(.exists) { try await browser.rename(file, to: destination.title) }
        #expect(try await browser.readText(file) == contents)
        try await browser.copy(file, to: destination)
        await expect(.exists) { try await browser.move(file, to: destination) }
        try await browser.rename(file, to: "renamed")
        try await browser.move(folder.appending("renamed"), to: destination)
        #expect(try await browser.readText(destination.appending("renamed")) == contents)
        #expect(try await browser.readText(destination.appending(file.title)) == contents)
        await expect(.invalidPath) { try await browser.copy(destination, to: destination) }
        try await browser.delete(destination)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(!browser.isBusy)
    }

    @Test("Cut, copy and paste transfer within a container and ignore replaced clipboard contents")
    func clipboard() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ExplorerStore(persistenceDirectory: tmp, pasteboard: board)
        store.docker = browser
        let source = folder.appending("notes.txt")
        let destination = folder.appending("other")
        let copy = destination.appending(source.title)
        try await browser.createFile(source)
        try await browser.createFolder(destination)
        try await browser.saveText("notes", at: source, original: "")

        func openFolder(_ path: DockerLocation) async throws {
            store.navigate(to: .docker(path))
            for _ in 0..<150 {
                if browser.directory == path && browser.directoryMessage != "Loading…" { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Docker folder did not load")
        }
        try await openFolder(folder)
        let sourceEntry = try #require(browser.entries.first { $0.name == source.title })
        browser.selectedEntry = sourceEntry
        store.copySelectedItems()
        #expect(board.string(forType: .string) == source.address)
        #expect(store.clipboardPayload == nil)
        try await openFolder(destination)
        store.pasteIntoCurrentFolder()
        for _ in 0..<150 where !fm.fileExists(atPath: copy.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try String(contentsOfFile: copy.path, encoding: .utf8) == "notes")
        #expect(fm.fileExists(atPath: source.path))
        for _ in 0..<150 where browser.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let copiedEntry = try #require(browser.entries.first)
        browser.selectedEntry = copiedEntry
        store.cutSelectedItems()
        #expect(store.dockerCutSource == copy)
        board.clearContents()
        board.setString("unrelated clipboard text", forType: .string)
        store.syncClipboardFromSystem()
        #expect(store.dockerCutSource == nil)
        store.cutSelectedItems()
        let finalFolder = folder.appending("final")
        try await browser.createFolder(finalFolder)
        try await openFolder(finalFolder)
        store.pasteIntoCurrentFolder()
        for _ in 0..<150 where store.dockerCutSource != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fm.fileExists(atPath: copy.path))
        #expect(try String(contentsOfFile: finalFolder.appending(source.title).path, encoding: .utf8) == "notes")
        #expect(store.dockerCutSource == nil)
        #expect(store.lastErrorMessage == nil)
    }

    @Test("Text saves preserve mode, reject external changes, binary content and links, and support empty files")
    func safeEdit() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let file = folder.appending("document")
        let url = URL(fileURLWithPath: file.path)
        try Data("original".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: file.path)
        await expect(.changed) { try await browser.saveText("overwrite", at: file, original: "stale") }
        #expect(try await browser.readText(file) == "original")
        try await browser.saveText("", at: file, original: "original")
        #expect(try await browser.readText(file) == "")
        let attributes = try fm.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o750)
        try Data([0, 1]).write(to: url)
        await expect(.notText) { _ = try await browser.readText(file) }
        let link = folder.appending("link")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)
        await expect(.unreadable) { _ = try await browser.readText(link) }
        await expect(.exists) { try await browser.createFile(link) }
        try await browser.delete(link)
        #expect(try Data(contentsOf: url) == Data([0, 1]))
    }

    @Test("Host imports and exports preserve file and folder contents without replacing collisions")
    func transfers() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let source = tmp.appendingPathComponent("a folder", isDirectory: true)
        let destination = tmp.appendingPathComponent("exports", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("a.file")
        let data = Data([0, 1, 2, 255])
        try data.write(to: file)
        try await browser.importItem(file, to: folder)
        try await browser.importItem(source, to: folder)
        await expect(.exists) { try await browser.importItem(source, to: folder) }
        try await browser.exportItem(folder.appending("a folder"), to: destination)
        try await browser.exportItem(folder.appending("a.file"), to: destination)
        #expect(try Data(contentsOf: destination.appendingPathComponent("a folder/a.file")) == data)
        #expect(try Data(contentsOf: destination.appendingPathComponent("a.file")) == data)
    }

    @Test("Unsafe paths, drive roots and cross-container moves never reach a process")
    func validate() async {
        let browser = DockerBrowser(client: DockerClient { _ in
            Issue.record("Unexpected command")
            return Data()
        })
        let root = DockerLocation.directory(drive, [])
        let other = DockerLocation.directory(DockerContainer(id: String(repeating: "f", count: 64), name: "x"), [])
        await expect(.invalidPath) { try await browser.delete(root) }
        await expect(.invalidPath) { try await browser.delete(.root) }
        await expect(.invalidPath) { try await browser.rename(root, to: "name") }
        await expect(.invalidPath) { try await browser.createFile(root.appending("../etc")) }
        await expect(.invalidPath) { try await browser.createFolder(root.appending("")) }
        await expect(.invalidPath) { try await browser.move(root.appending("file"), to: other) }
        await expect(.invalidPath) { try await browser.copy(root, to: other) }
    }

    @Test("Refreshing applies hidden preferences and clears selection when the file disappears")
    func refresh() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let file = folder.appending(".secret")
        try await browser.createFile(file)
        await browser.refresh(folder, showHidden: true)
        #expect(browser.entries.map(\.name) == [".secret"])
        browser.selectedEntry = browser.entries.first
        await browser.refresh(folder, showHidden: false)
        #expect(browser.entries.isEmpty)
        #expect(browser.selectedEntry == nil)
    }

    @Test("Linux mount roots, their ancestors and a file replaced by a directory are protected")
    func mountSafety() async throws {
        let (browser, folder, tmp) = try fixture()
        defer { try? fm.removeItem(at: tmp) }
        let parent = folder.appending("parent")
        let mount = parent.appending("host share")
        try await browser.createFolder(parent)
        try await browser.createFolder(mount)
        // The shell's cd -P resolves /var to /private/var. Foundation can
        // abbreviate that alias, so use the physical path in the mount table.
        let physical = try #require(realpath(mount.path, nil))
        defer { free(physical) }
        let mountPath = String(cString: physical)
            .replacingOccurrences(of: " ", with: "\\040")
        let table = "12 10 1:2 / \(mountPath) rw - virtiofs host rw\n"
        try Data(table.utf8).write(to: tmp.appendingPathComponent("mountinfo"))
        await expect(.protectedPath) { try await browser.delete(parent) }
        await expect(.protectedPath) { try await browser.delete(mount) }
        await expect(.protectedPath) { try await browser.rename(mount, to: "renamed") }
        let file = mount.appending("selected")
        try await browser.createFile(file)
        await browser.refresh(mount, showHidden: true)
        try fm.removeItem(atPath: file.path)
        try fm.createDirectory(atPath: file.path, withIntermediateDirectories: false)
        await expect(.changed) { try await browser.delete(file) }
        #expect(fm.fileExists(atPath: file.path))
    }
}
