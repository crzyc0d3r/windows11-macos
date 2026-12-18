import Foundation
import Testing
@testable import FileExplorerCore

@Suite("Remote Explorer navigation and file actions")
struct RemoteDirectoryTests {
    private let host = RemoteRoot(id: "host", name: "WSL 2 · /", kind: "host")
    private let work = RemoteEntry(name: "work", kind: "folder")
    private let text = RemoteEntry(name: "notes.txt", kind: "file")
    private var folder: RemoteDirectory {
        RemoteDirectory(root: host, path: ["home", "alex"], entries: [work, text])
    }

    @Test("File operations use the current root and explicit recursive flags")
    func actions() throws {
        let newFolder = try folder.create(name: "spaces & quotes'", folder: true)
        #expect(newFolder.op == "mkdir" && newFolder.root == "host")
        #expect(newFolder.path == ["home", "alex", "spaces & quotes'"])
        let newFile = try folder.create(name: "empty", folder: false)
        #expect(newFile.op == "write" && newFile.size == 0 && !newFile.replace)
        let rename = try folder.transfer(text, move: true).request(in: folder, name: "new.txt")
        #expect(rename.op == "move")
        #expect(rename.path == ["home", "alex", text.name])
        #expect(rename.to == ["home", "alex", "new.txt"])
        #expect(try folder.delete(work).recursive)
        #expect(try folder.delete(text).recursive == false)
        #expect(throws: RemoteFileError.invalid) { try folder.create(name: "../secret", folder: true) }
        #expect(throws: RemoteFileError.invalid) { try folder.delete(.init(name: "unknown", kind: "file")) }
        #expect(throws: RemoteFileError.invalid) { try folder.delete(.init(name: text.name, kind: "folder")) }
    }

    @Test("Copy and cut cannot change file systems, paste into themselves or follow links")
    func paste() throws {
        let destination = RemoteDirectory(root: host, path: ["tmp"], entries: [])
        let child = RemoteDirectory(root: host, path: folder.path + [work.name, "docs"], entries: [])
        let docker = RemoteRoot(id: "docker:" + String(repeating: "a", count: 64), name: "test", kind: "docker")
        let container = RemoteDirectory(root: docker, path: ["data"], entries: [])
        for move in [true, false] {
            let transfer = try folder.transfer(work, move: move)
            let request = try transfer.request(in: destination)
            #expect(request.root == host.id && request.to == ["tmp", "work"])
            #expect(request.op == (move ? "move" : "copy"))
            #expect(request.recursive == !move)
            #expect(throws: RemoteFileError.invalid) { try transfer.request(in: container) }
            #expect(throws: RemoteFileError.conflict) { try transfer.request(in: child) }
            #expect(throws: RemoteFileError.conflict) { try transfer.request(in: folder) }
            #expect(throws: RemoteFileError.invalid) { try transfer.request(in: destination, name: "bad/file") }
        }
        let link = RemoteEntry(name: "sym", kind: "link")
        let other = RemoteDirectory(root: host, path: [], entries: [link])
        #expect(throws: RemoteFileError.invalid) { try other.transfer(link, move: false) }
        #expect(throws: RemoteFileError.invalid) { try other.delete(link) }
    }

    @MainActor
    @Test("The peer ID and address must still match before making a request")
    func membership() throws {
        let browser = TailscaleBrowser(client: nil)
        let windows = try #require(browser.peers.first { $0.online && $0.os == "Windows" })
        let session = try RemoteSession(peer: windows, browser: browser, user: "alex", port: 2222)
        #expect(session.current())
        let offline = try #require(browser.peers.first { !$0.online })
        let changed = TailscalePeer(id: windows.id, name: windows.name, os: "Windows", online: true,
                                    addresses: ["100.94.2.4"], dnsName: nil)
        let reassigned = TailscalePeer(id: "new-device", name: windows.name, os: "Windows", online: true,
                                       addresses: windows.addresses, dnsName: nil)
        for stale in [offline, changed, reassigned] {
            #expect(!browser.isCurrent(stale))
            #expect(throws: RemoteFileError.unavailable) {
                try RemoteSession(peer: stale, browser: browser, user: "alex", port: 2222)
            }
        }
    }

    @Test("A symlink nested in an upload is refused before creating the first remote folder")
    func preflight() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = temp.appendingPathComponent("nested")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try fm.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: temp)
        let client = RemoteFileClient(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [])
        let session = RemoteSession(client: client, current: { false })
        await #expect(throws: RemoteFileError.localFile) {
            try await session.upload(temp, root: "host", into: [])
        }
    }
}
