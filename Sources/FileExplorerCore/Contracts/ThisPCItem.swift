import Foundation

/// This PC lists navigation destinations. Selecting a drive or cloud root must
/// never make it a target for the file list's Cut, Rename, or Delete commands.
package struct ThisPCItem: Identifiable, Sendable {
    package enum Section { case folders, drives, docker, network }

    package let location: ExplorerLocation
    package let title: String
    package let icon: LocationIconKind
    package let volume: VolumeInfo?

    // Virtual destinations participate in selection without becoming file URLs.
    package var id: URL {
        if let drive = location.dockerLocation?.container { return URL(string: "docker://\(drive.id)/")! }
        return location.urlIfFolder ?? URL(string: "network:///")!
    }
    package var section: Section {
        if location.dockerLocation != nil { return .docker }
        if location == .network { return .network }
        guard let volume else { return .folders }
        return volume.volumeKind == .internalDrive || volume.volumeKind == .externalDrive ? .drives : .network
    }

    static let folders: [ThisPCItem] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names: [(String, LocationIconKind)] = [
            ("Desktop", .desktop), ("Documents", .documents), ("Downloads", .downloads),
            ("Pictures", .pictures), ("Music", .music), ("Videos", .videos)
        ]
        return names.map { title, icon in
            let url = home.appendingPathComponent(title == "Videos" ? "Movies" : title, isDirectory: true)
            return ThisPCItem(location: .folder(url), title: title, icon: icon, volume: nil)
        }
    }()
}

extension ExplorerStore {
    /// Keep range selection in the same order as the visible sections.
    package var thisPCItems: [ThisPCItem] {
        var seen = Set<URL>()
        let drives = (volumes + cloudLocations).compactMap { volume -> ThisPCItem? in
            guard seen.insert(volume.url.standardizedFileURL).inserted else { return nil }
            return ThisPCItem(location: .folder(volume.url), title: volume.name,
                              icon: volume.volumeKind.iconKind, volume: volume)
        }
        let containers = docker.drives.map {
            ThisPCItem(location: $0.root, title: $0.name, icon: .externalDrive, volume: nil)
        }
        return ThisPCItem.folders + drives.filter { $0.section == .drives } + containers
            + drives.filter { $0.section == .network }
            + [ThisPCItem(location: .network, title: "Network", icon: .network, volume: nil)]
    }

    package var selectedThisPCItems: [ThisPCItem] {
        guard activeTab.location == .thisPC else { return [] }
        let selected = activeTab.selectedURLs
        return thisPCItems.filter { selected.contains($0.id) }
    }

    /// The file Properties dialog computes folder sizes recursively. A mounted
    /// volume instead shows its reported capacity in the Details pane.
    package var propertiesURL: URL? {
        guard activeTab.location == .thisPC else {
            return primarySelectedItem?.url ?? activeTab.location.urlIfFolder
        }
        let items = selectedThisPCItems
        guard items.count == 1, items[0].section == .folders else { return nil }
        return items[0].id
    }

    package func clickThisPCItem(_ item: ThisPCItem, clickCount: Int, extending: Bool, toggling: Bool) {
        guard activeTab.location == .thisPC else { return }
        if !extending && !toggling && (clickCount >= 2 || settings.singleClickToOpen) {
            navigate(to: item.location)
        } else {
            selectItem(url: item.id, extending: extending, toggling: toggling)
        }
    }

    @discardableResult
    package func openSelectedThisPCItem() -> Bool {
        let selected = selectedThisPCItems
        guard let item = selected.first(where: { $0.id == activeTab.anchorURL }) ?? selected.first else { return false }
        navigate(to: item.location)
        return true
    }
}
