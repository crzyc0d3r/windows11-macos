import Foundation
import Testing
@testable import FileExplorerCore

@Suite("FileOperationsEngine, Conflict Resolution, Undo/Redo & ZIP Tests")
struct FileOperationsAndUndoTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fe-test-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Create folder and template files with unique naming and rename")
    func createAndRename() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = FileOperationsEngine()

        let folder1 = try await engine.createFolder(in: dir, named: "Projects")
        let folder2 = try await engine.createFolder(in: dir, named: "Projects")
        #expect(folder1.lastPathComponent == "Projects")
        #expect(folder2.lastPathComponent == "Projects (2)")

        let mdFile = try await engine.createFile(in: dir, named: "README", fileExtension: "md")
        let mdContent = try String(contentsOf: mdFile, encoding: .utf8)
        #expect(mdFile.lastPathComponent == "README.md")
        #expect(mdContent.contains("# README"))

        let jsonFile = try await engine.createFile(in: dir, named: "config", fileExtension: "json")
        let jsonContent = try String(contentsOf: jsonFile, encoding: .utf8)
        #expect(jsonContent.contains("{"))

        let shFile = try await engine.createFile(in: dir, named: "build", fileExtension: "sh")
        let shPerms = FileSystemService.readPOSIXPermissions(at: shFile)
        #expect(shPerms?.ownerExecute == true)

        let renamed = try await engine.renameItem(at: folder1, to: "Work")
        #expect(renamed.lastPathComponent == "Work")
        #expect(FileManager.default.fileExists(atPath: renamed.path))
        #expect(!FileManager.default.fileExists(atPath: folder1.path))

        // Case-only rename on APFS
        let caseRenamed = try await engine.renameItem(at: renamed, to: "work")
        #expect(caseRenamed.lastPathComponent == "work")
    }

    @Test("Copy and move honor conflict resolutions: replace, skip, keepBoth, and applyToAll")
    func copyMoveConflictResolution() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("src", isDirectory: true)
        let dst = dir.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)

        let engine = FileOperationsEngine()

        let aSrc = src.appendingPathComponent("a.txt")
        let aDst = dst.appendingPathComponent("a.txt")
        try Data("NEW_A".utf8).write(to: aSrc)
        try Data("OLD_A".utf8).write(to: aDst)

        // 1. .skip leaves destination untouched
        _ = try await engine.copyItems(urls: [aSrc], to: dst, onConflict: { _ in (.skip, false) })
        #expect(try String(contentsOf: aDst, encoding: .utf8) == "OLD_A")

        // 2. .keepBoth creates "a (2).txt"
        let kept = try await engine.copyItems(urls: [aSrc], to: dst, onConflict: { _ in (.keepBoth, false) })
        #expect(kept.count == 1)
        #expect(kept[0].lastPathComponent == "a (2).txt")
        #expect(try String(contentsOf: aDst, encoding: .utf8) == "OLD_A")
        #expect(try String(contentsOf: kept[0], encoding: .utf8) == "NEW_A")

        // 3. .replace overwrites destination
        _ = try await engine.copyItems(urls: [aSrc], to: dst, onConflict: { _ in (.replace, false) })
        #expect(try String(contentsOf: aDst, encoding: .utf8) == "NEW_A")

        // 4. applyToAll prompts only once for multiple conflicts
        let bSrc = src.appendingPathComponent("b.txt")
        let bDst = dst.appendingPathComponent("b.txt")
        try Data("NEW_B".utf8).write(to: bSrc)
        try Data("OLD_B".utf8).write(to: bDst)
        try Data("OLD_A_2".utf8).write(to: aDst)

        let promptCounter = PromptCounter()
        let moved = try await engine.moveItems(urls: [aSrc, bSrc], to: dst, onConflict: { _ in
            await promptCounter.increment()
            return (.replace, true)
        })
        #expect(moved.count == 2)
        #expect(await promptCounter.count == 1)
        #expect(try String(contentsOf: aDst, encoding: .utf8) == "NEW_A")
        #expect(try String(contentsOf: bDst, encoding: .utf8) == "NEW_B")
        #expect(!FileManager.default.fileExists(atPath: aSrc.path))
    }

    @Test("ZIP compress and extract via /usr/bin/ditto preserves contents")
    func zipCompressAndExtract() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folder = dir.appendingPathComponent("Bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("hello zip".utf8).write(to: folder.appendingPathComponent("hello.txt"))

        let engine = FileOperationsEngine()
        let zipURL = try await engine.compressToZIP(urls: [folder])
        #expect(zipURL.pathExtension == "zip")
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let extractTarget = dir.appendingPathComponent("Extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractTarget, withIntermediateDirectories: true)
        let extractedDir = try await engine.extractArchive(at: zipURL, to: extractTarget)

        let extractedFile = extractedDir.appendingPathComponent("Bundle/hello.txt")
        #expect(FileManager.default.fileExists(atPath: extractedFile.path))
        #expect(try String(contentsOf: extractedFile, encoding: .utf8) == "hello zip")
    }

    @Test("Quick compression writes real archives of only the selected entries", arguments: ArchiveFormat.allCases)
    func archiveRoundTrip(format: ArchiveFormat) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = FileOperationsEngine()
        let folder = try await engine.createFolder(in: dir, named: "@Folder")
        let file = dir.appendingPathComponent("-two words.txt")
        try Data("nested".utf8).write(to: folder.appendingPathComponent("inside.txt"))
        try Data("outside".utf8).write(to: file)
        try Data().write(to: dir.appendingPathComponent("unselected"))
        let urls = [folder, file]
        let options = try #require(ArchiveOptions(format: format, urls: urls))
        let output = try await engine.compress(urls: urls, options: options)
        #expect(output.lastPathComponent == "Archive.\(format.rawValue.lowercased())")
        let contents = try Data(contentsOf: output)
        switch format {
        case .zip: #expect(contents.starts(with: [0x50, 0x4B, 0x03, 0x04]))
        case .sevenZip: #expect(contents.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]))
        case .tar: #expect(contents.dropFirst(257).starts(with: "ustar".utf8))
        }
        let extracted = try await engine.extractArchive(at: output)
        #expect(try String(contentsOf: extracted.appendingPathComponent("@Folder/inside.txt"), encoding: .utf8) == "nested")
        #expect(try String(contentsOf: extracted.appendingPathComponent(file.lastPathComponent), encoding: .utf8) == "outside")
        #expect(!FileManager.default.fileExists(atPath: extracted.appendingPathComponent("unselected").path))
    }

    @Test("Additional options preserve both namesakes, custom destination and existing archives", arguments: ArchiveFormat.allCases)
    func archiveOptions(format: ArchiveFormat) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = FileOperationsEngine()
        let source = try await engine.createFolder(in: dir, named: "source")
        let destination = try await engine.createFolder(in: dir, named: "destination")
        let urls = [dir, source].map { $0.appendingPathComponent("same.txt") }
        for (index, url) in urls.enumerated() { try Data([UInt8(index)]).write(to: url) }
        var options = try #require(ArchiveOptions(format: format, urls: urls))
        options.name = "My archive"
        options.level = 2
        options.destinationFolder = destination
        for method in format.methods {
            options.method = method
            let existing = destination.appendingPathComponent("My archive.\(options.fileExtension)")
            try Data("keep".utf8).write(to: existing)
            let archive = try await engine.compress(urls: urls, options: options)
            #expect(archive.deletingLastPathComponent() == destination)
            #expect(archive != existing)
            #expect(archive.lastPathComponent.hasSuffix(".\(options.fileExtension)"))
            #expect(try Data(contentsOf: existing) == Data("keep".utf8))
            let extracted = try await engine.extractArchive(at: archive)
            #expect(try Data(contentsOf: extracted.appendingPathComponent("same.txt")) == Data([0]))
            #expect(try Data(contentsOf: extracted.appendingPathComponent("same (2).txt")) == Data([1]))
        }
    }

    @Test("Invalid archive names, recursive destinations and failing inputs leave no partial archive")
    func archiveFailure() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = FileOperationsEngine()
        let missing = dir.appendingPathComponent("missing")
        var options = try #require(ArchiveOptions(format: .tar, urls: [missing]))
        options.name = "../outside"
        #expect(options.fileName == nil)
        options.name = "test"
        await #expect(throws: FileSystemError.self) { try await engine.compress(urls: [dir], options: options) }
        await #expect(throws: FileSystemError.self) { try await engine.compress(urls: [missing], options: options) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @MainActor
    @Test("Live compression refreshes the selection and undo history without losing custom destinations")
    func archiveLiveStore() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Notes.txt")
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try Data("important".utf8).write(to: source)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let store = ExplorerStore(persistenceDirectory: elsewhere)
        store.navigate(to: .folder(root))
        await store.refreshAsync()
        store.selectItem(url: source)
        store.showCompressionOptions(urls: [source])
        var options = try #require(store.compressionRequest?.options)
        #expect(options.method == .deflate)
        options.format = .sevenZip
        #expect(options.method == .lzma2)
        let first = await store.performCompressItems(urls: [source], options: options)
        let archive = try #require(first)
        #expect(archive.lastPathComponent == "Notes.7z")
        #expect(store.canUndo)
        #expect(store.selectedItems.map(\.url) == [archive])
        options.format = .tar
        #expect(options.method == .store)
        options.destinationFolder = elsewhere
        let other = await store.performCompressItems(urls: [source], options: options)
        #expect(other == elsewhere.appendingPathComponent("Notes.tar"))
        #expect(store.selectedItems.map(\.url) == [archive])
        #expect(store.lastErrorMessage == nil)
    }

    @MainActor
    @Test("ExplorerStore real-filesystem undo and redo work for rename, move, newFolder, and trash-restore")
    func undoAndRedoLifecycle() async throws {
        let workspace = try makeTempDir()
        let persistenceDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: persistenceDir)
        }

        let store = ExplorerStore(persistenceDirectory: persistenceDir)
        store.navigate(to: .folder(workspace))
        await store.refreshAsync()

        // New folder -> Undo -> Redo
        let createdFolder = await store.performNewFolder(named: "Alpha", beginRename: false)
        #expect(createdFolder != nil)
        #expect(store.canUndo == true)
        #expect(FileManager.default.fileExists(atPath: createdFolder!.path))

        await store.performUndo()
        #expect(!FileManager.default.fileExists(atPath: createdFolder!.path))
        #expect(store.canRedo == true)

        await store.performRedo()
        #expect(FileManager.default.fileExists(atPath: createdFolder!.path))

        // Rename -> Undo -> Redo
        let renamedFolder = await store.performRenameItem(at: createdFolder!, to: "Beta")
        #expect(renamedFolder?.lastPathComponent == "Beta")
        #expect(FileManager.default.fileExists(atPath: renamedFolder!.path))

        await store.performUndo()
        #expect(FileManager.default.fileExists(atPath: createdFolder!.path))
        #expect(!FileManager.default.fileExists(atPath: renamedFolder!.path))

        await store.performRedo()
        #expect(FileManager.default.fileExists(atPath: renamedFolder!.path))

        // Move file -> Undo -> Redo
        let docURL = workspace.appendingPathComponent("doc.txt")
        try Data("data".utf8).write(to: docURL)
        let movedPairs = await store.performMoveItems(urls: [docURL], to: renamedFolder!)
        #expect(movedPairs.count == 1)
        let movedURL = renamedFolder!.appendingPathComponent("doc.txt")
        #expect(FileManager.default.fileExists(atPath: movedURL.path))
        #expect(!FileManager.default.fileExists(atPath: docURL.path))

        await store.performUndo()
        #expect(FileManager.default.fileExists(atPath: docURL.path))
        #expect(!FileManager.default.fileExists(atPath: movedURL.path))

        await store.performRedo()
        #expect(FileManager.default.fileExists(atPath: movedURL.path))

        // Delete to trash -> Undo restores -> Permanent delete cleans up
        await store.performDeleteItems(urls: [movedURL])
        #expect(!FileManager.default.fileExists(atPath: movedURL.path))

        await store.performUndo()
        #expect(FileManager.default.fileExists(atPath: movedURL.path))
    }
}

private actor PromptCounter {
    var count = 0
    func increment() { count += 1 }
}
