import Foundation

extension ExplorerStore {
    package func showDockerPreview() {
        guard snapshotMode else { return }
        docker = DockerBrowser.previewDirectory()
        if let directory = docker.directory { navigate(to: .docker(directory)) }
    }

    /// Container selections are never passed to local FileManager or Trash actions.
    package var selectedDockerEntry: DockerEntry? {
        guard let location = activeTab.location.dockerLocation, location == docker.directory,
              location.container != nil, let entry = docker.selectedEntry,
              docker.entries.contains(entry) else { return nil }
        return entry
    }

    package func canRequestDocker(_ action: DockerAction) -> Bool {
        guard let directory = activeTab.location.dockerLocation, directory == docker.directory,
              let drive = directory.container, docker.drives.contains(where: { $0.id == drive.id }),
              !docker.isBusy, docker.requestedAction == nil else { return false }
        switch action {
        case .createFile, .createFolder, .importItems: return true
        case .edit: return selectedDockerEntry?.kind == .file
        case .export: return selectedDockerEntry.map { $0.kind == .file || $0.kind == .folder } ?? false
        case .rename, .move, .copy, .delete: return selectedDockerEntry.map { $0.kind != .special } ?? false
        }
    }

    package func requestDocker(_ action: DockerAction) {
        if canRequestDocker(action) { docker.requestedAction = action }
    }

    package var visiblePeers: [TailscalePeer] {
        tailscale.filteredPeers(matching: activeSearchText)
    }

    package var selectedPeer: TailscalePeer? {
        guard activeTab.location == .tailscale, let selectedPeerID else { return nil }
        return visiblePeers.first { $0.id == selectedPeerID }
    }

    package func revealPeer(_ peer: TailscalePeer) {
        if activeTab.location != .tailscale { navigate(to: .tailscale) }
        activeSearchText = ""
        selectedPeerID = peer.id
    }

    package func canBrowseFiles(of peer: TailscalePeer) -> Bool {
        !snapshotMode && tailscale.isCurrent(peer)
    }

    package func browseFiles(of peer: TailscalePeer) {
        guard canBrowseFiles(of: peer) else { return }
        revealPeer(peer)
        remotePeer = peer
    }

    package func browseShares(of peer: TailscalePeer) {
        guard !snapshotMode else { return }
        Task { await connectToPeer(peer, mount: NetworkShare.mount) }
    }

    /// A machine is not a local path. Only the mount points returned by macOS
    /// after the user chooses a share become ordinary Explorer folders.
    func connectToPeer(_ peer: TailscalePeer, mount: @Sendable (URL) async throws -> [URL]) async {
        guard connectingPeerID == nil, let target = peer.smbURL, tailscale.peers.contains(peer) else { return }
        let tabID = activeTabID
        let origin = activeTab.location
        connectingPeerID = peer.id
        defer { connectingPeerID = nil }
        do {
            let shares = try await mount(target)
            if !snapshotMode { await refreshVolumesAndSidebar() }
            guard activeTabID == tabID, activeTab.location == origin, let first = shares.first else { return }
            navigate(to: .folder(first))
            for share in shares.dropFirst() { newTab(at: .folder(share), activate: false) }
        } catch is CancellationError {
            return
        } catch {
            lastErrorMessage = "Couldn’t browse shares on \(peer.name). \(error.localizedDescription)"
        }
    }
}
