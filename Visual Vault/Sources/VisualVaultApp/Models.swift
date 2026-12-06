import Foundation

enum MediaKind: String, CaseIterable, Codable, Identifiable {
    case all = "All media"
    case image = "Images"
    case video = "Videos"
    case illustration = "Illustrations"
    var id: String { rawValue }
    var description: String { rawValue }
}

enum ResolutionFilter: String, CaseIterable, Identifiable {
    case any = "Any resolution", hd = "HD+", fullHD = "Full HD+", twoK = "2K+", fourK = "4K+", eightK = "8K+"
    var id: String { rawValue }
    var description: String { rawValue }
    var minPixels: Int {
        switch self { case .any: return 0; case .hd: return 1280; case .fullHD: return 1920; case .twoK: return 2560; case .fourK: return 3840; case .eightK: return 7680 }
    }
}

enum OrientationFilter: String, CaseIterable, Identifiable {
    case any = "Any orientation", landscape = "Landscape", portrait = "Portrait", square = "Square"
    var id: String { rawValue }
    var description: String { rawValue }
}

struct DownloadOption: Codable, Hashable, Identifiable {
    var id: String { "\(label)-\(url.absoluteString)" }
    var label: String
    var url: URL
    var width: Int
    var height: Int
    var mimeType: String
}

struct MediaAsset: Identifiable, Codable, Hashable {
    var id: String
    var providerID: String
    var providerName: String
    var title: String
    var creator: String
    var thumbnailURL: URL?
    var previewURL: URL?
    var downloadURL: URL?
    var downloadTrackingURL: URL?
    var sourceURL: URL
    var width: Int
    var height: Int
    var mimeType: String
    var kind: MediaKind
    var license: String
    var licenseURL: URL?
    var attribution: String
    var isDirectDownload: Bool
    var qualityLabel: String
    var downloadOptions: [DownloadOption] = []

    var pixelCount: Int { width * height }
    var dimensionsLabel: String { width > 0 && height > 0 ? "\(width) × \(height)" : "Resolution unavailable" }
    var fileExtension: String {
        let ext = URL(fileURLWithPath: downloadURL?.lastPathComponent ?? "").pathExtension
        if !ext.isEmpty { return ext.lowercased() }
        if mimeType.contains("jpeg") { return "jpg" }
        if mimeType.contains("png") { return "png" }
        if mimeType.contains("webp") { return "webp" }
        if mimeType.contains("quicktime") { return "mov" }
        if mimeType.contains("mp4") { return "mp4" }
        return kind == .video ? "mp4" : "jpg"
    }
}

struct SearchRecord: Codable, Identifiable {
    var id = UUID()
    var query: String
    var date: Date = .now
    var resultCount: Int
}

struct DownloadRecord: Codable, Identifiable {
    var id = UUID()
    var assetTitle: String
    var providerName: String
    var destination: String
    var date: Date = .now
    var byteCount: Int64
}

struct ProviderStatus: Identifiable {
    var id: String
    var name: String
    var note: String
    var isConfigured: Bool
    var keyPlaceholder: String?
}

enum AppSection: String, CaseIterable, Identifiable {
    case search = "Discover"
    case downloads = "Downloads"
    case favorites = "Favourites"
    case history = "Search history"
    case settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .search: return "sparkle.magnifyingglass"; case .downloads: return "arrow.down.circle"; case .favorites: return "heart"; case .history: return "clock.arrow.circlepath"; case .settings: return "gearshape" }
    }
}
