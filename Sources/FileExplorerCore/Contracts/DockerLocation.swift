import Foundation
import Observation

/// Keep container paths separate from file URLs. A container's /etc must never
/// become a target for a file operation on the Mac.
public struct DockerContainer: Hashable, Codable, Identifiable, Sendable {
    public let id: String
    package let name: String

    package var root: ExplorerLocation { .docker(.directory(self, [])) }

    var isValid: Bool {
        id.utf8.count == 64 && id.allSatisfy(\.isHexDigit)
            && !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }
}

public enum DockerLocation: Sendable, Hashable, Codable {
    case root
    case directory(DockerContainer, [String])

    package var container: DockerContainer? {
        if case .directory(let drive, _) = self { return drive }
        return nil
    }

    package var title: String {
        switch self {
        case .root: "Docker"
        case .directory(let drive, let components): components.last ?? drive.name
        }
    }

    package var path: String {
        guard case .directory(_, let components) = self else { return "/" }
        return "/" + components.joined(separator: "/")
    }

    package var address: String {
        guard let container else { return "Docker" }
        return "docker://\(container.name)\(path)"
    }

    package var parent: ExplorerLocation {
        switch self {
        case .root: .thisPC
        case .directory(_, let parts) where parts.isEmpty: .docker(.root)
        case .directory(let drive, let parts): .docker(.directory(drive, Array(parts.dropLast())))
        }
    }

    package func appending(_ name: String) -> DockerLocation {
        guard case .directory(let drive, let parts) = self else { return self }
        return .directory(drive, parts + [name])
    }

    package static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    var isValid: Bool {
        guard case .directory(let drive, let parts) = self else { return false }
        return drive.isValid && parts.allSatisfy(Self.validName)
    }
}

extension ExplorerLocation {
    package var dockerLocation: DockerLocation? {
        if case .docker(let location) = self { return location }
        return nil
    }
}

package enum DockerAction: String, Identifiable, Sendable {
    case createFile, createFolder, rename, move, copy, importItems, export, edit, delete
    package var id: String { rawValue }
}

package struct DockerEntry: Identifiable, Sendable, Hashable {
    package enum Kind: Character, Sendable { case folder = "d", folderLink = "D", file = "f", link = "l", special = "s" }
    package let kind: Kind
    package let name: String
    package var id: String { name }
}

@MainActor
@Observable
package final class DockerBrowser {
    package private(set) var drives: [DockerContainer] = []
    package private(set) var driveMessage: String?
    package private(set) var directory: DockerLocation?
    package private(set) var entries: [DockerEntry] = []
    package private(set) var directoryMessage: String?
    package var selectedEntry: DockerEntry?
    package var requestedAction: DockerAction?
    package private(set) var isBusy = false
    package var itemCount: Int { directory?.container == nil ? drives.count : entries.count }

    private let client: DockerClient?
    @ObservationIgnored private var discovery: Task<Void, Never>?

    init(client: DockerClient? = DockerClient()) {
        self.client = client
        driveMessage = client == nil ? "No running containers" : "Checking Docker Desktop…"
    }

    package static func previewDirectory() -> DockerBrowser {
        let browser = DockerBrowser(client: nil)
        let drive = DockerContainer(id: String(repeating: "9ac7b5d3", count: 8), name: "workspace-dev")
        browser.drives = [drive]
        browser.driveMessage = nil
        browser.directory = .directory(drive, ["workspace"])
        browser.entries = [
            DockerEntry(kind: .folder, name: "public"),
            DockerEntry(kind: .folder, name: "src"),
            DockerEntry(kind: .file, name: "Dockerfile"),
            DockerEntry(kind: .file, name: "package.json"),
            DockerEntry(kind: .file, name: "README.md")
        ]
        browser.selectedEntry = browser.entries.last
        return browser
    }

    // Multiple panes of the UI can be showing the same drive list. Share an
    // in-flight ps, and poll only while Docker or its disclosure is visible.
    package func discover() async {
        guard let client else { return }
        if let discovery { return await discovery.value }
        let task = Task { await updateDrives(client) }
        discovery = task
        await task.value
        discovery = nil
    }

    private func updateDrives(_ client: DockerClient) async {
        do {
            drives = try await client.runningContainers()
            driveMessage = drives.isEmpty ? "No running containers" : nil
        } catch {
            drives = []
            driveMessage = error.localizedDescription
        }
        if let drive = directory?.container, !drives.contains(where: { $0.id == drive.id }) {
            selectedEntry = nil
            requestedAction = nil
            entries = []
            directoryMessage = driveMessage ?? "This container is no longer running."
        }
    }

    package func monitor() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            await discover()
        }
    }

    func refresh(_ location: DockerLocation, showHidden: Bool) async {
        if directory != location {
            selectedEntry = nil
            requestedAction = nil
        }
        directory = location
        directoryMessage = "Loading…"
        entries = []
        await discover()
        guard !Task.isCancelled, location == directory, let drive = location.container else { return }
        guard let client, drives.contains(where: { $0.id == drive.id }) else {
            directoryMessage = driveMessage ?? "This container is no longer running."
            return
        }
        do {
            let listing = try await client.list(location, showHidden: showHidden)
            guard !Task.isCancelled, location == directory, drives.contains(where: { $0.id == drive.id }) else { return }
            entries = listing
            if let selectedEntry, !listing.contains(selectedEntry) { self.selectedEntry = nil }
            directoryMessage = entries.isEmpty ? "This folder is empty." : nil
        } catch {
            guard !Task.isCancelled, location == directory else { return }
            selectedEntry = nil
            directoryMessage = error.localizedDescription
        }
    }

    package func entries(in folder: DockerLocation, showHidden: Bool) async throws -> [DockerEntry] {
        guard let client else { throw DockerError.offline }
        return try await client.list(folder, showHidden: showHidden)
    }

    private func perform<T: Sendable>(_ operation: (DockerClient) async throws -> T) async throws -> T {
        guard let client else { throw DockerError.offline }
        guard !isBusy else { throw DockerError.busy }
        isBusy = true
        defer { isBusy = false }
        return try await operation(client)
    }

    package func createFile(_ location: DockerLocation) async throws {
        try await perform { try await $0.create(location, folder: false) }
    }

    package func createFolder(_ location: DockerLocation) async throws {
        try await perform { try await $0.create(location, folder: true) }
    }

    package func rename(_ source: DockerLocation, to name: String) async throws {
        guard let parent = source.parent.dockerLocation else { throw DockerError.invalidPath }
        try await perform { try await $0.transfer(source, to: parent.appending(name), move: true) }
    }

    package func move(_ source: DockerLocation, to folder: DockerLocation) async throws {
        try await perform { try await $0.transfer(source, to: folder.appending(source.title), move: true) }
    }

    package func copy(_ source: DockerLocation, to folder: DockerLocation) async throws {
        try await perform { try await $0.transfer(source, to: folder.appending(source.title), move: false) }
    }

    package func importItem(_ source: URL, to folder: DockerLocation) async throws {
        try await perform { try await $0.importItem(source, to: folder) }
    }

    package func exportItem(_ source: DockerLocation, to folder: URL) async throws {
        try await perform { try await $0.exportItem(source, to: folder) }
    }

    package func readText(_ location: DockerLocation) async throws -> String {
        try await perform { try await $0.readText(location) }
    }

    package func saveText(_ text: String, at location: DockerLocation, original: String) async throws {
        try await perform { try await $0.saveText(text, at: location, original: original) }
    }

    package func delete(_ location: DockerLocation, expectedKind: DockerEntry.Kind? = nil) async throws {
        let current = location.parent.dockerLocation == directory ? entries.first { $0.name == location.title }?.kind : nil
        try await perform { try await $0.delete(location, expectedKind: expectedKind ?? current) }
    }

    func parseAddress(_ address: String) -> DockerLocation? {
        let parts = address.dropFirst("docker://".count).split(separator: "/").map(String.init)
        guard let drive = drives.first(where: { $0.name == parts.first }) else { return nil }
        let location = DockerLocation.directory(drive, Array(parts.dropFirst()))
        return location.isValid ? location : nil
    }
}
