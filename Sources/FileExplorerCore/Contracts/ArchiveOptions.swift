import Foundation

public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip = "ZIP"
    case sevenZip = "7z"
    case tar = "TAR"

    public var displayTitle: String { "\(rawValue) file" }

    package var methods: [ArchiveMethod] {
        switch self {
        case .zip: [.deflate, .store]
        case .sevenZip: [.lzma2, .lzma1, .deflate, .bzip2, .store]
        case .tar: [.store, .gzip, .bzip2, .xz]
        }
    }
}

package enum ArchiveMethod: String, Sendable {
    case deflate = "Deflate"
    case store = "Store (no compression)"
    case lzma2 = "LZMA2"
    case lzma1 = "LZMA1"
    case gzip = "gzip"
    case bzip2 = "bzip2"
    case xz = "XZ"
}

/// Keep the exact context menu targets, including mixed-folder selections on Home.
package struct CompressionRequest: Identifiable {
    package let id = UUID()
    package let urls: [URL]
    package let options: ArchiveOptions

    init?(urls: [URL]) {
        guard let options = ArchiveOptions(format: .zip, urls: urls) else { return nil }
        self.urls = urls
        self.options = options
    }
}

package struct ArchiveOptions: Sendable {
    package var format: ArchiveFormat {
        didSet { method = format.methods[0] }
    }
    package var method: ArchiveMethod
    package var level = 6
    package var name: String
    package var destinationFolder: URL

    package init?(format: ArchiveFormat, urls: [URL]) {
        guard let first = urls.first else { return nil }
        self.format = format
        method = format.methods[0]
        name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        destinationFolder = first.deletingLastPathComponent()
    }

    package var fileExtension: String {
        switch (format, method) {
        case (.tar, .gzip): "tar.gz"
        case (.tar, .bzip2): "tar.bz2"
        case (.tar, .xz): "tar.xz"
        default: format.rawValue.lowercased()
        }
    }

    package var fileName: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("\0") else { return nil }
        return trimmed.lowercased().hasSuffix(".\(fileExtension)") ? trimmed : "\(trimmed).\(fileExtension)"
    }
}
