import Foundation

struct ProviderPage {
    let assets: [MediaAsset]
    let hasMore: Bool
}

enum ProviderError: LocalizedError {
    case missingKey(String)
    case badResponse(String)
    case http(Int, String)
    var errorDescription: String? {
        switch self { case .missingKey(let name): return "Add your \(name) API key in Settings to search this source."; case .badResponse(let name): return "\(name) returned data the app could not read."; case .http(let code, let source): return "\(source) returned HTTP \(code). Try again later or use its website." }
    }
}

protocol MediaProvider {
    var id: String { get }
    var name: String { get }
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage
}

enum ProviderRegistry {
    static func providers() -> [any MediaProvider] {
        [CommonsProvider(), OpenverseProvider(), NASAProvider(), UnsplashProvider(), PexelsProvider(), PixabayProvider()]
    }
}

private func getJSON<T: Decodable>(_ type: T.Type, url: URL, headers: [String: String] = [:], source: String) async throws -> T {
    var request = URLRequest(url: url)
    request.timeoutInterval = 25
    request.setValue("VisualVault/1.0 (macOS media discovery app)", forHTTPHeaderField: "User-Agent")
    headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse(source) }
    guard (200..<300).contains(http.statusCode) else { throw ProviderError.http(http.statusCode, source) }
    do { return try JSONDecoder().decode(type, from: data) }
    catch { throw ProviderError.badResponse(source) }
}

private func makeURL(_ base: String, _ query: [String: String]) -> URL? {
    var components = URLComponents(string: base)
    components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    return components?.url
}

private func cleanTitle(_ value: String) -> String {
    let decoded = value.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "File:", with: "")
    return decoded.removingPercentEncoding ?? decoded
}

struct CommonsProvider: MediaProvider {
    let id = "commons"; let name = "Wikimedia Commons"
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        let url = makeURL("https://commons.wikimedia.org/w/api.php", ["action":"query", "generator":"search", "gsrsearch":query, "gsrnamespace":"6", "gsrlimit":"30", "gsroffset":"\((page - 1) * 30)", "prop":"imageinfo", "iiprop":"url|size|mime|extmetadata", "iiurlwidth":"900", "format":"json"] )!
        let response = try await getJSON(CommonsResponse.self, url: url, source: name)
        let assets = (response.query?.pages ?? [:]).values.compactMap { item -> MediaAsset? in
            guard let info = item.imageinfo?.first, let source = URL(string: info.descriptionURL ?? info.url ?? ""), let fileURL = URL(string: info.url ?? "") else { return nil }
            let mime = info.mime ?? "image/jpeg"
            guard mime.hasPrefix("image/") || mime.hasPrefix("video/") else { return nil }
            let mediaKind: MediaKind = mime.hasPrefix("video/") ? .video : .image
            guard kind == .all || kind == mediaKind || (kind == .illustration && mediaKind == .image) else { return nil }
            let meta = info.extmetadata ?? [:]
            let license = meta["LicenseShortName"]?.value?.htmlStripped ?? "See source page"
            let creator = meta["Artist"]?.value?.htmlStripped ?? "Wikimedia contributor"
            let title = cleanTitle(item.title)
            let option = DownloadOption(label: "Original · \(info.width ?? 0) × \(info.height ?? 0)", url: fileURL, width: info.width ?? 0, height: info.height ?? 0, mimeType: mime)
            return MediaAsset(id: "commons:\(item.pageid)", providerID: id, providerName: name, title: title, creator: creator, thumbnailURL: URL(string: info.thumburl ?? info.url ?? ""), previewURL: fileURL, downloadURL: fileURL, downloadTrackingURL: nil, sourceURL: source, width: info.width ?? 0, height: info.height ?? 0, mimeType: mime, kind: mediaKind, license: license, licenseURL: URL(string: meta["LicenseUrl"]?.value ?? ""), attribution: "\(creator) · \(license) · Wikimedia Commons", isDirectDownload: true, qualityLabel: "Original", downloadOptions: [option])
        }
        return ProviderPage(assets: assets, hasMore: (response.continueInfo?.gsroffset ?? 0) > 0)
    }
}

struct NASAProvider: MediaProvider {
    let id = "nasa"; let name = "NASA Image and Video Library"

    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        let mediaTypes: [String] = kind == .video ? ["video"] : (kind == .all ? ["image", "video"] : ["image"])
        var assets: [MediaAsset] = []
        var hasMore = false
        for mediaType in mediaTypes {
            let url = makeURL("https://images-api.nasa.gov/search", ["q":query, "media_type":mediaType, "page_size":"20", "page":"\(page)"])!
            let response = try await getJSON(NASASearchResponse.self, url: url, source: name)
            hasMore = hasMore || (response.collection.metadata?.total_hits ?? 0) > page * 20
            let items = response.collection.items
            if mediaType == "image" {
                assets += items.compactMap { item in imageAsset(item) }
            } else {
                let videos = await withTaskGroup(of: MediaAsset?.self, returning: [MediaAsset].self) { group in
                    for item in items.prefix(12) { group.addTask { await videoAsset(item) } }
                    var values: [MediaAsset] = []
                    for await asset in group { if let asset { values.append(asset) } }
                    return values
                }
                assets += videos
            }
        }
        return ProviderPage(assets: assets, hasMore: hasMore)
    }

    private func imageAsset(_ item: NASAItem) -> MediaAsset? {
        guard let metadata = item.data.first, let id = metadata.nasa_id,
              let pageURL = URL(string: "https://images.nasa.gov/details/\(id)") else { return nil }
        let links = item.links ?? []
        let files = links.filter { $0.render == "image" && URL(string: $0.href) != nil }
        guard let originalLink = files.first(where: { $0.href.contains("~orig.") }) ?? files.max(by: { ($0.width ?? 0) < ($1.width ?? 0) }),
              let fileURL = httpsURL(originalLink.href) else { return nil }
        let thumbnail = files.first(where: { $0.rel == "preview" })?.href ?? files.min(by: { ($0.width ?? Int.max) < ($1.width ?? Int.max) })?.href
        let preview = files.max(by: { ($0.width ?? 0) < ($1.width ?? 0) })?.href ?? thumbnail ?? originalLink.href
        let options = files.sorted {
            let leftIsOriginal = $0.href.contains("~orig.")
            let rightIsOriginal = $1.href.contains("~orig.")
            if leftIsOriginal != rightIsOriginal { return leftIsOriginal }
            return ($0.width ?? 0) > ($1.width ?? 0)
        }.compactMap { link -> DownloadOption? in
            guard let url = httpsURL(link.href) else { return nil }
            let label = link.href.contains("~orig.") ? "Original" : (link.width.map { "\($0) px" } ?? "Image")
            return DownloadOption(label: label, url: url, width: link.width ?? 0, height: link.height ?? 0, mimeType: "image/jpeg")
        }
        let creator = metadata.photographer ?? metadata.center ?? "NASA"
        return MediaAsset(id: "nasa:\(id)", providerID: self.id, providerName: name, title: metadata.title ?? "NASA image", creator: creator, thumbnailURL: thumbnail.flatMap(httpsURL), previewURL: httpsURL(preview), downloadURL: fileURL, downloadTrackingURL: nil, sourceURL: pageURL, width: originalLink.width ?? 0, height: originalLink.height ?? 0, mimeType: "image/jpeg", kind: .image, license: "NASA media · check item restrictions", licenseURL: URL(string: "https://www.nasa.gov/nasa-brand-center/images-and-media/"), attribution: "\(creator) · NASA Image and Video Library", isDirectDownload: true, qualityLabel: "Original available", downloadOptions: options)
    }

    private func videoAsset(_ item: NASAItem) async -> MediaAsset? {
        guard let metadata = item.data.first, let id = metadata.nasa_id, let manifest = URL(string: item.href) else { return nil }
        let thumb = item.links?.first(where: { $0.rel == "preview" })?.href ?? item.links?.first(where: { $0.render == "image" })?.href
        do {
            let urls = try await getJSON([String].self, url: manifest, source: name).compactMap(httpsURL)
            let files = urls.filter { $0.pathExtension.lowercased() == "mp4" }
            guard !files.isEmpty else { return nil }
            let ordered = files.sorted { renditionOrder($0) > renditionOrder($1) }
            let page = URL(string: "https://images.nasa.gov/details/\(id)")!
            let options = ordered.map { url in DownloadOption(label: renditionLabel(url), url: url, width: 0, height: 0, mimeType: "video/mp4") }
            let creator = metadata.photographer ?? metadata.center ?? "NASA"
            return MediaAsset(id: "nasa:\(id)", providerID: self.id, providerName: name, title: metadata.title ?? "NASA video", creator: creator, thumbnailURL: thumb.flatMap(httpsURL), previewURL: ordered[0], downloadURL: ordered[0], downloadTrackingURL: nil, sourceURL: page, width: 0, height: 0, mimeType: "video/mp4", kind: .video, license: "NASA media · check item restrictions", licenseURL: URL(string: "https://www.nasa.gov/nasa-brand-center/images-and-media/"), attribution: "\(creator) · NASA Image and Video Library", isDirectDownload: true, qualityLabel: "Highest available", downloadOptions: options)
        } catch { return nil }
    }

    private func httpsURL(_ raw: String?) -> URL? {
        guard var components = raw.flatMap(URLComponents.init(string:)) else { return nil }
        if components.scheme == "http" { components.scheme = "https" }
        return components.url
    }
    private func renditionOrder(_ url: URL) -> Int {
        let name = url.lastPathComponent
        if name.contains("~orig") { return 5 }; if name.contains("~large") { return 4 }; if name.contains("~medium") { return 3 }; if name.contains("~small") { return 2 }; return 1
    }
    private func renditionLabel(_ url: URL) -> String {
        let name = url.lastPathComponent
        if name.contains("~orig") { return "Original" }; if name.contains("~large") { return "Large" }; if name.contains("~medium") { return "Medium" }; if name.contains("~small") { return "Small" }; return "Preview"
    }
}
private struct NASASearchResponse: Decodable { var collection: NASACollection }
private struct NASACollection: Decodable { var items: [NASAItem]; var metadata: NASAMetadata? }
private struct NASAMetadata: Decodable { var total_hits: Int? }
private struct NASAItem: Decodable { var href: String; var data: [NASAData]; var links: [NASALink]? }
private struct NASAData: Decodable { var nasa_id: String?; var title: String?; var photographer: String?; var center: String? }
private struct NASALink: Decodable { var href: String; var rel: String?; var render: String?; var width: Int?; var height: Int? }

private struct CommonsResponse: Decodable {
    struct Query: Decodable { var pages: [String: CommonsPage]? }
    struct Continue: Decodable { var gsroffset: Int? }
    var query: Query?
    var `continue`: Continue?
    var continueInfo: Continue? { `continue` }
}
private struct CommonsPage: Decodable { var pageid: Int; var title: String; var imageinfo: [CommonsImageInfo]? }
private struct CommonsImageInfo: Decodable {
    var url: String?; var descriptionURL: String?; var thumburl: String?; var width: Int?; var height: Int?; var mime: String?; var extmetadata: [String: CommonsMeta]?
    enum CodingKeys: String, CodingKey { case url, thumburl, width, height, mime, extmetadata; case descriptionURL = "descriptionshorturl" }
}
private struct CommonsMeta: Decodable {
    var value: String?
    private enum CodingKeys: String, CodingKey { case value }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(String.self, forKey: .value) { self.value = value }
        else if let value = try? container.decode(Int64.self, forKey: .value) { self.value = String(value) }
        else if let value = try? container.decode(Double.self, forKey: .value) { self.value = String(value) }
        else if let value = try? container.decode(Bool.self, forKey: .value) { self.value = String(value) }
        else { self.value = nil }
    }
}
private extension String {
    var htmlStripped: String {
        replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct OpenverseProvider: MediaProvider {
    let id = "openverse"; let name = "Openverse"
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        guard kind != .video else { return ProviderPage(assets: [], hasMore: false) }
        let url = makeURL("https://api.openverse.org/v1/images/", ["q":query, "page":"\(page)", "page_size":"20", "mature":"false", "filter_dead":"true"] )!
        let response = try await getJSON(OpenverseResponse.self, url: url, source: name)
        let assets = response.results.compactMap { item -> MediaAsset? in
            guard let source = URL(string: item.foreign_landing_url), let file = URL(string: item.url), let thumbnail = URL(string: item.thumbnail) else { return nil }
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled image"
            let kind: MediaKind = (item.category?.lowercased().contains("illustr") ?? false) ? .illustration : .image
            return MediaAsset(id: "openverse:\(item.id)", providerID: id, providerName: name, title: title, creator: item.creator ?? "Unknown creator", thumbnailURL: thumbnail, previewURL: file, downloadURL: file, downloadTrackingURL: nil, sourceURL: source, width: item.width ?? 0, height: item.height ?? 0, mimeType: item.mimetype ?? "image/\(item.filetype ?? "jpeg")", kind: kind, license: "\(item.license ?? "Unknown") \(item.license_version ?? "")", licenseURL: URL(string: item.license_url ?? ""), attribution: item.attribution ?? "\(item.creator ?? "Unknown creator") · Openverse", isDirectDownload: true, qualityLabel: "Source file")
        }
        return ProviderPage(assets: assets, hasMore: response.page_count.map { page < $0 } ?? false)
    }
}
private struct OpenverseResponse: Decodable { var results: [OpenverseItem]; var page_count: Int? }
private struct OpenverseItem: Decodable {
    var id: String; var title: String?; var foreign_landing_url: String; var url: String; var thumbnail: String; var creator: String?; var license: String?; var license_version: String?; var license_url: String?; var attribution: String?; var width: Int?; var height: Int?; var filetype: String?; var mimetype: String?; var category: String?
}
private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

struct UnsplashProvider: MediaProvider {
    let id = "unsplash"; let name = "Unsplash"
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        guard kind != .video else { return ProviderPage(assets: [], hasMore: false) }
        guard let key = SecureStore.read(id), !key.isEmpty else { return ProviderPage(assets: [], hasMore: false) }
        let url = makeURL("https://api.unsplash.com/search/photos", ["query":query, "page":"\(page)", "per_page":"24", "content_filter":"high"] )!
        let response = try await getJSON(UnsplashResponse.self, url: url, headers: ["Authorization":"Client-ID \(key)", "Accept-Version":"v1"], source: name)
        let assets = response.results.compactMap { item -> MediaAsset? in
            guard let source = URL(string: item.links.html), let image = URL(string: item.urls.full), let thumb = URL(string: item.urls.small) else { return nil }
            var downloadURL = image
            if var c = URLComponents(url: image, resolvingAgainstBaseURL: false) { c.queryItems = (c.queryItems ?? []).filter { $0.name != "w" && $0.name != "h" && $0.name != "fit" }; downloadURL = c.url ?? image }
            return MediaAsset(id: "unsplash:\(item.id)", providerID: id, providerName: name, title: item.alt_description?.nilIfEmpty ?? item.description?.nilIfEmpty ?? "Unsplash photo", creator: item.user.name, thumbnailURL: thumb, previewURL: image, downloadURL: downloadURL, downloadTrackingURL: URL(string: item.links.download_location), sourceURL: source, width: item.width, height: item.height, mimeType: "image/jpeg", kind: .image, license: "Unsplash License", licenseURL: URL(string: "https://unsplash.com/license"), attribution: "Photo by \(item.user.name) on Unsplash", isDirectDownload: true, qualityLabel: "Full size", downloadOptions: [DownloadOption(label: "Full size · \(item.width) × \(item.height)", url: downloadURL, width: item.width, height: item.height, mimeType: "image/jpeg")])
        }
        return ProviderPage(assets: assets, hasMore: response.total_pages.map { page < $0 } ?? false)
    }
}
private struct UnsplashResponse: Decodable { var results: [UnsplashPhoto]; var total_pages: Int? }
private struct UnsplashPhoto: Decodable { var id: String; var width: Int; var height: Int; var description: String?; var alt_description: String?; var urls: URLs; var links: Links; var user: User
    struct URLs: Decodable { var small: String; var full: String }
    struct Links: Decodable { var html: String; var download_location: String }
    struct User: Decodable { var name: String }
}

struct PexelsProvider: MediaProvider {
    let id = "pexels"; let name = "Pexels"
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        guard let key = SecureStore.read(id), !key.isEmpty else { return ProviderPage(assets: [], hasMore: false) }
        if kind == .all {
            let photos = try await search(query: query, page: page, kind: .image)
            let videos = try await search(query: query, page: page, kind: .video)
            return ProviderPage(assets: photos.assets + videos.assets, hasMore: photos.hasMore || videos.hasMore)
        }
        if kind == .video {
            let url = makeURL("https://api.pexels.com/videos/search", ["query":query, "page":"\(page)", "per_page":"20"] )!
            let response = try await getJSON(PexelsVideoResponse.self, url: url, headers: ["Authorization":key], source: name)
            let assets = response.videos.compactMap { video -> MediaAsset? in
                let best = video.video_files.sorted { $0.width * $0.height > $1.width * $1.height }.first(where: { $0.width > 0 && $0.link.hasPrefix("https://") })
                guard let best, let file = URL(string: best.link), let source = URL(string: video.url) else { return nil }
                let options = video.video_files.compactMap { entry -> DownloadOption? in guard let url = URL(string: entry.link) else { return nil }; return DownloadOption(label: "\(entry.quality ?? "Video") · \(entry.width) × \(entry.height)", url: url, width: entry.width, height: entry.height, mimeType: "video/mp4") }.sorted { $0.width * $0.height > $1.width * $1.height }
                return MediaAsset(id: "pexels:\(video.id)", providerID: id, providerName: name, title: video.user.name + " video", creator: video.user.name, thumbnailURL: URL(string: video.image), previewURL: file, downloadURL: file, downloadTrackingURL: nil, sourceURL: source, width: best.width, height: best.height, mimeType: "video/mp4", kind: .video, license: "Pexels License", licenseURL: URL(string: "https://www.pexels.com/license/"), attribution: "Video by \(video.user.name) on Pexels", isDirectDownload: true, qualityLabel: best.quality ?? "Original", downloadOptions: options)
            }
            return ProviderPage(assets: assets, hasMore: response.next_page != nil)
        }
        let url = makeURL("https://api.pexels.com/v1/search", ["query":query, "page":"\(page)", "per_page":"24"] )!
        let response = try await getJSON(PexelsPhotoResponse.self, url: url, headers: ["Authorization":key], source: name)
        let assets = response.photos.compactMap { photo -> MediaAsset? in
            guard let source = URL(string: photo.url), let file = URL(string: photo.src.original), let thumb = URL(string: photo.src.medium) else { return nil }
            let options = [("Original", photo.src.original), ("Large 2×", photo.src.large2x), ("Medium", photo.src.medium)].compactMap { label, string -> DownloadOption? in guard let url = URL(string: string) else { return nil }; return DownloadOption(label: label, url: url, width: photo.width, height: photo.height, mimeType: "image/jpeg") }
            return MediaAsset(id: "pexels:\(photo.id)", providerID: id, providerName: name, title: photo.alt?.nilIfEmpty ?? "Pexels photo", creator: photo.photographer, thumbnailURL: thumb, previewURL: URL(string: photo.src.large2x) ?? file, downloadURL: file, downloadTrackingURL: nil, sourceURL: source, width: photo.width, height: photo.height, mimeType: "image/jpeg", kind: .image, license: "Pexels License", licenseURL: URL(string: "https://www.pexels.com/license/"), attribution: "Photo by \(photo.photographer) on Pexels", isDirectDownload: true, qualityLabel: "Original", downloadOptions: options)
        }
        return ProviderPage(assets: assets, hasMore: response.next_page != nil)
    }
}
private struct PexelsPhotoResponse: Decodable { var photos: [PexelsPhoto]; var next_page: String? }
private struct PexelsPhoto: Decodable { var id: Int; var width: Int; var height: Int; var url: String; var photographer: String; var alt: String?; var src: Src; struct Src: Decodable { var medium: String; var large2x: String; var original: String } }
private struct PexelsVideoResponse: Decodable { var videos: [PexelsVideo]; var next_page: String? }
private struct PexelsVideo: Decodable { var id: Int; var url: String; var image: String; var user: User; var video_files: [File]; struct User: Decodable { var name: String }; struct File: Decodable { var width: Int; var height: Int; var link: String; var quality: String? } }

struct PixabayProvider: MediaProvider {
    let id = "pixabay"; let name = "Pixabay"
    func search(query: String, page: Int, kind: MediaKind) async throws -> ProviderPage {
        guard let key = SecureStore.read(id), !key.isEmpty else { return ProviderPage(assets: [], hasMore: false) }
        if kind == .all {
            let images = try await search(query: query, page: page, kind: .image)
            let videos = try await search(query: query, page: page, kind: .video)
            return ProviderPage(assets: images.assets + videos.assets, hasMore: images.hasMore || videos.hasMore)
        }
        if kind == .video {
            let url = makeURL("https://pixabay.com/api/videos/", ["key":key, "q":query, "page":"\(page)", "per_page":"20"] )!
            let response = try await getJSON(PixabayVideoResponse.self, url: url, source: name)
            let assets = response.hits.compactMap { hit -> MediaAsset? in
                let best = [hit.videos?.large, hit.videos?.medium, hit.videos?.small].compactMap { $0 }.first(where: { !$0.url.isEmpty })
                guard let best, let file = URL(string: best.url), let source = URL(string: hit.pageURL) else { return nil }
                let options = [hit.videos?.large, hit.videos?.medium, hit.videos?.small].compactMap { value -> DownloadOption? in guard let value, let url = URL(string: value.url) else { return nil }; return DownloadOption(label: "\(value.quality ?? "Video") · \(value.width) × \(value.height)", url: url, width: value.width, height: value.height, mimeType: "video/mp4") }
                return MediaAsset(id: "pixabay-video:\(hit.id)", providerID: id, providerName: name, title: hit.tags, creator: hit.user, thumbnailURL: URL(string: best.thumbnail ?? ""), previewURL: file, downloadURL: file, downloadTrackingURL: nil, sourceURL: source, width: best.width, height: best.height, mimeType: "video/mp4", kind: .video, license: "Pixabay Content License", licenseURL: URL(string: "https://pixabay.com/service/license-summary/"), attribution: "Video by \(hit.user) on Pixabay", isDirectDownload: true, qualityLabel: best.quality ?? "Large", downloadOptions: options)
            }
            return ProviderPage(assets: assets, hasMore: response.totalHits > page * 20)
        }
        let url = makeURL("https://pixabay.com/api/", ["key":key, "q":query, "page":"\(page)", "per_page":"24", "image_type": kind == .illustration ? "illustration" : "all"] )!
        let response = try await getJSON(PixabayImageResponse.self, url: url, source: name)
        let assets = response.hits.compactMap { hit -> MediaAsset? in
            guard let source = URL(string: hit.pageURL) else { return nil }
            let best = hit.imageURL.flatMap(URL.init(string:)) ?? hit.fullHDURL.flatMap(URL.init(string:)) ?? hit.largeImageURL.flatMap(URL.init(string:))
            guard let file = best else { return nil }
            let thumb = URL(string: hit.previewURL ?? hit.webformatURL ?? "")
            let quality = hit.imageURL != nil ? "Original" : (hit.fullHDURL != nil ? "Full HD" : "1280 px")
            let options = [("Original", hit.imageURL), ("Full HD", hit.fullHDURL), ("1280 px", hit.largeImageURL)].compactMap { label, string -> DownloadOption? in guard let string, let url = URL(string: string) else { return nil }; return DownloadOption(label: label, url: url, width: hit.imageWidth ?? hit.fullHDWidth ?? hit.largeWidth ?? 0, height: hit.imageHeight ?? hit.fullHDHeight ?? hit.largeHeight ?? 0, mimeType: "image/jpeg") }
            return MediaAsset(id: "pixabay:\(hit.id)", providerID: id, providerName: name, title: hit.tags, creator: hit.user, thumbnailURL: thumb, previewURL: URL(string: hit.largeImageURL ?? "") ?? file, downloadURL: file, downloadTrackingURL: nil, sourceURL: source, width: hit.imageWidth ?? hit.fullHDWidth ?? hit.largeWidth ?? 0, height: hit.imageHeight ?? hit.fullHDHeight ?? hit.largeHeight ?? 0, mimeType: "image/jpeg", kind: kind == .illustration ? .illustration : .image, license: "Pixabay Content License", licenseURL: URL(string: "https://pixabay.com/service/license-summary/"), attribution: "Image by \(hit.user) on Pixabay", isDirectDownload: true, qualityLabel: quality, downloadOptions: options)
        }
        return ProviderPage(assets: assets, hasMore: response.totalHits > page * 24)
    }
}
private struct PixabayImageResponse: Decodable { var hits: [PixabayImage]; var totalHits: Int }
private struct PixabayImage: Decodable { var id: Int; var pageURL: String; var tags: String; var previewURL: String?; var webformatURL: String?; var largeImageURL: String?; var fullHDURL: String?; var imageURL: String?; var previewWidth: Int?; var previewHeight: Int?; var largeWidth: Int?; var largeHeight: Int?; var fullHDWidth: Int?; var fullHDHeight: Int?; var imageWidth: Int?; var imageHeight: Int?; var user: String }
private struct PixabayVideoResponse: Decodable { var hits: [PixabayVideo]; var totalHits: Int }
private struct PixabayVideo: Decodable { var id: Int; var pageURL: String; var tags: String; var user: String; var videos: Renditions?; struct Renditions: Decodable { var large: Rendition?; var medium: Rendition?; var small: Rendition? }; struct Rendition: Decodable { var url: String; var width: Int; var height: Int; var size: Int?; var thumbnail: String?; var quality: String? } }
