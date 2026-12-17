import Foundation
import Testing
@testable import FileExplorerCore

@Suite("Docker drives")
struct DockerDriveTests {
    private let container = DockerContainer(id: String(repeating: "a", count: 64), name: "dev-1")

    @MainActor
    @Test("Snapshots display the empty Docker section without changing selectable This PC destinations")
    func snapshot() async {
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.navigate(to: .thisPC)
        #expect(store.docker.driveMessage == "No running containers")
        await store.docker.discover()
        #expect(store.docker.drives.isEmpty)
        #expect(store.thisPCItems.count == 10)
        #expect(!store.thisPCItems.contains { $0.section == .docker })
        store.selectAll()
        #expect(store.selectedThisPCItems.count == 10)
        store.commitPathEdit("Docker")
        #expect(store.activeTab.location == .docker(.root))
        #expect(store.selectableURLs.isEmpty)
        #expect(store.docker.itemCount == 0)
        #expect(store.docker.driveMessage == "No running containers")
    }

    @MainActor
    @Test("Docker drives are selectable in This PC and navigate through Explorer without exposing host file actions")
    func navigation() async throws {
        let drive = container
        let client = DockerClient { args in
            #expect(args == ["ps", "--filter", "status=running", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}"])
            return Data("bad\tbogus\n\(drive.id)\t\(drive.name)\n".utf8)
        }
        let store = ExplorerStore.makeSnapshotPreviewStore()
        store.docker = DockerBrowser(client: client)
        await store.docker.discover()
        #expect(store.docker.drives == [drive])
        store.navigate(to: .thisPC)
        let tile = try #require(store.thisPCItems.first { $0.section == .docker })
        #expect(!tile.id.isFileURL)
        store.clickThisPCItem(tile, clickCount: 1, extending: false, toggling: false)
        #expect(store.selectedThisPCItems.map(\.id) == [tile.id])
        #expect(store.propertiesURL == nil)
        #expect(store.openSelectedThisPCItem())
        #expect(store.activeTab.location == drive.root)
        #expect(store.activeTab.location.urlIfFolder == nil)
        #expect(!store.activeTab.location.supportsFolderLayout)
        store.commitPathEdit("docker://dev-1/var/log")
        let folder = ExplorerLocation.docker(.directory(drive, ["var", "log"]))
        #expect(store.activeTab.location == folder)
        #expect(folder.pathString == "docker://dev-1/var/log")
        #expect(folder.displayTitle == "log")
        let serialized = try JSONEncoder().encode(folder)
        #expect(try JSONDecoder().decode(ExplorerLocation.self, from: serialized) == folder)
        store.performSearch(query: "secrets")
        #expect(store.activeTab.location == folder)
        store.selectAll()
        #expect(store.selectedItems.isEmpty)
        #expect(store.activeTab.selectedURLs.isEmpty)
        store.goUp()
        #expect(store.activeTab.location == .docker(.directory(drive, ["var"])))
        store.goUp()
        #expect(store.activeTab.location == drive.root)
        store.goUp()
        #expect(store.activeTab.location == .docker(.root))
        store.goUp()
        #expect(store.activeTab.location == .thisPC)
        store.goBack()
        #expect(store.activeTab.location == .docker(.root))
        store.goForward()
        #expect(store.activeTab.location == .thisPC)
    }

    @MainActor
    @Test("Empty, stopped and unavailable engines do not offer stale drives or run container commands")
    func unavailable() async {
        let empty = DockerBrowser(client: DockerClient { args in
            #expect(args.first == "ps")
            return Data()
        })
        await empty.refresh(.directory(container, []), showHidden: false)
        #expect(empty.driveMessage == "No running containers")
        #expect(empty.entries.isEmpty)
        #expect(empty.drives.isEmpty)
        let offline = DockerBrowser(client: DockerClient { _ in throw DockerError.offline })
        await offline.refresh(.root, showHidden: false)
        #expect(offline.driveMessage == DockerError.offline.localizedDescription)
        #expect(offline.drives.isEmpty)
    }

    @Test("The actual listing script treats special characters literally, includes hidden files on request and sorts folders first")
    func listing() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = temp.appendingPathComponent("space; $(printf test) '")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("z"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data().write(to: folder.appendingPathComponent("a\nb"))
        try Data().write(to: folder.appendingPathComponent(".hidden"))
        try Data().write(to: folder.appendingPathComponent("..also-hidden"))
        let drive = container
        let client = DockerClient { args in
            #expect(Array(args.prefix(4)) == ["exec", drive.id, "/bin/sh", "-c"])
            #expect(args.last == folder.path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = Array(args.dropFirst(3))
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return data
        }
        let location = DockerLocation.directory(drive, Array(folder.pathComponents.dropFirst()))
        let shown = try await client.list(location, showHidden: false)
        #expect(shown.map(\.name) == ["z", "a\nb"])
        #expect(shown.map(\.kind) == [.folder, .file])
        let all = try await client.list(location, showHidden: true)
        #expect(Set(all.map(\.name)) == ["z", "a\nb", ".hidden", "..also-hidden"])
    }

    @Test("Invalid stored paths and forged container identifiers never reach the CLI")
    func validation() async {
        let client = DockerClient { _ in
            Issue.record("Attempted Docker operation with an invalid path or ID")
            return Data()
        }
        let forged = DockerContainer(id: "--privileged", name: "fake")
        await #expect(throws: DockerError.self) { try await client.list(.directory(forged, []), showHidden: true) }
        for name in ["..", ".", "a/b", "a\0b"] {
            await #expect(throws: DockerError.self) { try await client.list(.directory(container, [name]), showHidden: true) }
        }
    }

    @Test("Copy out uses the exact source path and never overwrites an existing local file")
    func copyOut() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let drive = container
        let file = DockerLocation.directory(drive, ["dir", "a; b"])
        let target = temp.appendingPathComponent("a; b")
        let client = DockerClient { args in
            #expect(args.count == 3)
            #expect(args[0] == "cp")
            #expect(args[1] == "\(drive.id):/dir/a; b")
            try Data("container".utf8).write(to: URL(fileURLWithPath: args[2]))
            return Data()
        }
        try await client.exportItem(file, to: temp)
        #expect(try String(contentsOf: target, encoding: .utf8) == "container")
        try Data("local".utf8).write(to: target)
        await #expect(throws: (any Error).self) { try await client.exportItem(file, to: temp) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "local")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path) == ["a; b"])
    }

    @Test("Optional live local Docker Desktop discovery", .enabled(if: ProcessInfo.processInfo.environment["FILE_EXPLORER_TEST_DOCKER"] == "1"))
    func liveDiscovery() async throws {
        let drives = try await DockerClient().runningContainers()
        #expect(drives.allSatisfy { $0.isValid })
    }
}
