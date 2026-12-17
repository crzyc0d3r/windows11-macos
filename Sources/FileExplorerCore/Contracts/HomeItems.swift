import Foundation

package enum HomeFileTypeFilter: String, CaseIterable, Codable, Sendable {
    case all = "All file types"
    case word = "Word"
    case excel = "Excel"
    case powerPoint = "PowerPoint"
    case images = "Images"
    case pdf = "PDF"
    case videos = "Videos"

    package var displayTitle: String { rawValue }

    package var iconSystemName: String {
        switch self {
        case .all: "doc.on.doc"
        case .word: "doc.text"
        case .excel: "tablecells"
        case .powerPoint: "rectangle.on.rectangle"
        case .images: "photo"
        case .pdf: "doc.richtext"
        case .videos: "film"
        }
    }

    func includes(url: URL, kind: FileKind) -> Bool {
        guard kind != .folder else { return self == .all }
        // FileKind.document also covers Pages and RTF. The Office choices
        // refer specifically to their own document and template formats.
        let ext = url.pathExtension.lowercased()
        switch self {
        case .word: return ["doc", "docx", "docm", "dot", "dotx", "dotm"].contains(ext)
        case .excel: return ["xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm"].contains(ext)
        case .powerPoint: return ["ppt", "pptx", "pptm", "pps", "ppsx", "ppsm", "pot", "potx", "potm"].contains(ext)
        case .pdf: return kind == .pdf || ext == "pdf"
        case .images, .videos:
            let resolved = kind == .other
                ? FileSystemService.classifyKind(url: url, isDirectory: false, isPackage: false, isSymlink: false)
                : kind
            return resolved == (self == .images ? .image : .video)
        case .all: return true
        }
    }
}

extension FileItem {
    // Home references have no filesystem dates or byte counts until the
    // inspector loads metadata. Keep a stable thumbnail key across drag events.
    package var isHomeReference: Bool { dateModified == .distantPast && dateCreated == .distantPast }
}

extension PinnedFolder {
    package var homeItem: FileItem {
        FileItem(url: url, displayName: title, kind: .folder, isDirectory: true,
                 dateModified: .distantPast, dateCreated: .distantPast)
    }
}

extension RecentFileEntry {
    package var homeItem: FileItem {
        FileItem(url: url, name: name, kind: kind, isDirectory: kind == .folder,
                 dateModified: .distantPast, dateCreated: .distantPast)
    }
}

extension ExplorerStore {
    package var homeFilter: HomeFileTypeFilter { activeTab.homeFilter ?? .all }

    package func setHomeFilter(_ filter: HomeFileTypeFilter) {
        guard activeTab.location == .home, filter != homeFilter else { return }
        activeTab.homeFilter = filter == .all ? nil : filter
        setSelection(activeTab.selectedURLs.intersection(selectableURLs))
    }

    package var homeFavorites: [FileItem] {
        let filter = homeFilter
        return favoriteFiles.filter { filter.includes(url: $0.url, kind: $0.kind) }
    }

    package var homeRecents: [RecentFileEntry] {
        let filter = homeFilter
        return recentFiles.filter { filter.includes(url: $0.url, kind: $0.kind) }
    }

    /// Home has no directory listing. Keep the section order for range
    /// selection and operate only once on files in both Favorites and Recent.
    package var homeItems: [FileItem] {
        var seen = Set<URL>()
        let items = pinnedFolders.map(\.homeItem) + homeFavorites + homeRecents.map(\.homeItem)
        return items.filter { seen.insert($0.url).inserted }
    }

    /// A Quick access pin represents a shortcut. A mixed marquee selection
    /// must never cut or trash a pinned directory (such as Desktop).
    package func canModifyItems(urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        guard activeTab.location == .home else { return true }
        return !urls.contains { isPinned(url: $0) }
    }

    package var canModifySelection: Bool {
        canModifyItems(urls: selectedItems.map(\.url))
    }
}
