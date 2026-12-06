import AppKit
import WebKit
import Foundation

@main
enum VisualVaultMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = VaultAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class VaultAppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private let library = LocalLibrary()
    private var referenceData: Data?
    private var downloads: [String: Task<Void, Never>] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = WKUserContentController()
        content.add(self, name: "vault")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1380, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Visual Vault"
        window.minSize = NSSize(width: 980, height: 650)
        window.center()
        window.contentView = webView
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let html = Bundle.main.resourceURL?.appendingPathComponent("index.html"), FileManager.default.fileExists(atPath: html.path) {
            webView.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<html><body style='background:#101318;color:white;font:16px system-ui;padding:40px'>Visual Vault resources are missing. Rebuild the application bundle.</body></html>", baseURL: nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["action"] as? String, let requestID = body["requestId"] as? String else { return }
        switch action {
        case "search": search(body, requestID: requestID)
        case "setReference":
            guard let encoded = body["data"] as? String, let data = Data(base64Encoded: encoded), data.count < 25_000_000 else { reply(requestID, payload: ["message":"Image is too large or invalid."], ok: false); return }
            referenceData = data
            reply(requestID, payload: ["ready":true])
        case "referenceURL": loadReferenceURL(body, requestID: requestID)
        case "clearReference": referenceData = nil; reply(requestID, payload: ["ready":false])
        case "download": startDownload(body, requestID: requestID)
        case "cancelDownload": cancelDownload(body, requestID: requestID)
        case "settings": reply(requestID, payload: settingsPayload())
        case "saveKey": saveKey(body, requestID: requestID)
        case "chooseFolder": chooseFolder(requestID: requestID)
        case "setFilenameTemplate":
            if let value = body["value"] as? String { library.filenameTemplate = value }
            reply(requestID, payload: settingsPayload())
        case "openURL":
            if let raw = body["url"] as? String, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url); reply(requestID, payload: ["opened":true]) }
            else { reply(requestID, payload: ["message":"Invalid URL"], ok: false) }
        case "openFile":
            if let raw = body["path"] as? String { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: raw)]) }
            reply(requestID, payload: ["opened":true])
        default: reply(requestID, payload: ["message":"Unknown command"], ok: false)
        }
    }

    private func search(_ body: [String: Any], requestID: String) {
        guard let query = body["query"] as? String, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { reply(requestID, payload: ["assets":[],"errors":[],"hasMore":false]); return }
        let page = max(1, body["page"] as? Int ?? 1)
        let kind = MediaKind(rawValue: body["kind"] as? String ?? "All media") ?? .all
        let selected = Set(body["sources"] as? [String] ?? [])
        let providers = ProviderRegistry.providers().filter { provider in
            if !selected.isEmpty && !selected.contains(provider.id) { return false }
            if ["pexels", "pixabay", "unsplash"].contains(provider.id) { return !(SecureStore.read(provider.id) ?? "").isEmpty }
            return true
        }
        let reference = referenceData
        Task { [weak self] in
            let outcomes = await withTaskGroup(of: (assets: [MediaAsset], hasMore: Bool, error: String?).self, returning: [(assets: [MediaAsset], hasMore: Bool, error: String?)].self) { group in
                for provider in providers {
                    group.addTask {
                        do { let page = try await provider.search(query: query, page: page, kind: kind); return (page.assets, page.hasMore, nil) }
                        catch { return ([], false, "\(provider.name): \(error.localizedDescription)") }
                    }
                }
                var values: [(assets: [MediaAsset], hasMore: Bool, error: String?)] = []
                for await value in group { values.append(value) }
                return values
            }
            guard let self else { return }
            var assets = outcomes.flatMap(\.assets)
            var seen = Set<String>()
            assets = assets.filter { asset in
                let key = "\(asset.sourceURL.host ?? "")\(asset.sourceURL.path)".lowercased()
                return seen.insert(key.isEmpty ? asset.id : key).inserted
            }
            if let reference { assets = await ReferenceMatcher.rank(assets, against: reference) }
            else { assets.sort { self.qualityScore($0, query: query) > self.qualityScore($1, query: query) } }
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(assets), let jsonAssets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { self.reply(requestID, payload: ["message":"Could not encode search results."], ok: false); return }
            self.reply(requestID, payload: ["assets":jsonAssets,"errors":outcomes.compactMap(\.error),"hasMore":outcomes.contains(where: \.hasMore)])
        }
    }

    private func qualityScore(_ asset: MediaAsset, query: String) -> Double {
        let pixels = Double(asset.pixelCount)
        let size = min(3.0, log10(max(1, pixels)) / 2.4)
        let ignored: Set<String> = ["a","an","and","at","by","for","from","in","of","on","the","to","with"]
        let terms = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !ignored.contains($0) }
        let title = asset.title.lowercased()
        let matches = terms.filter { title.contains($0) }.count
        let relevance = terms.isEmpty ? 0 : Double(matches) / Double(terms.count)
        return relevance * 8.0 + size * 0.35 + (asset.isDirectDownload ? 0.3 : 0) + (asset.license == "Unknown" ? 0 : 0.15)
    }

    private func loadReferenceURL(_ body: [String: Any], requestID: String) {
        guard let raw = body["url"] as? String, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { reply(requestID, payload: ["message":"Enter a valid HTTP or HTTPS image URL."], ok: false); return }
        Task {
            do {
                var request = URLRequest(url: url); request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("image/"), data.count < 25_000_000 else { throw ProviderError.badResponse("reference image") }
                referenceData = data
                reply(requestID, payload: ["ready":true,"name":url.lastPathComponent.isEmpty ? "Image URL" : url.lastPathComponent])
            } catch { reply(requestID, payload: ["message":error.localizedDescription], ok: false) }
        }
    }

    private func settingsPayload() -> [String: Any] {
        ["downloadFolder":library.downloadFolder.path,"filenameTemplate":library.filenameTemplate,"providers":[
            ["id":"commons","name":"Wikimedia Commons","configured":true,"required":false],
            ["id":"openverse","name":"Openverse","configured":true,"required":false],
            ["id":"nasa","name":"NASA Image and Video Library","configured":true,"required":false],
            ["id":"unsplash","name":"Unsplash","configured":!(SecureStore.read("unsplash") ?? "").isEmpty,"required":true],
            ["id":"pexels","name":"Pexels","configured":!(SecureStore.read("pexels") ?? "").isEmpty,"required":true],
            ["id":"pixabay","name":"Pixabay","configured":!(SecureStore.read("pixabay") ?? "").isEmpty,"required":true]
        ]]
    }
    private func saveKey(_ body: [String: Any], requestID: String) {
        guard let provider = body["provider"] as? String, ["unsplash", "pexels", "pixabay"].contains(provider), let value = body["value"] as? String else { reply(requestID, payload: ["message":"Unsupported provider key."], ok: false); return }
        SecureStore.write(value.trimmingCharacters(in: .whitespacesAndNewlines), account: provider)
        reply(requestID, payload: settingsPayload())
    }
    private func chooseFolder(requestID: String) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url { library.downloadFolder = url }
        reply(requestID, payload: settingsPayload())
    }

    private func startDownload(_ body: [String: Any], requestID: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: body["asset"] ?? [:]), let asset = try? JSONDecoder().decode(MediaAsset.self, from: data) else { reply(requestID, payload: ["message":"Invalid media record."], ok: false); return }
        let option: DownloadOption? = {
            guard let id = body["optionID"] as? String else { return asset.downloadOptions.first }
            return asset.downloadOptions.first(where: { $0.id == id }) ?? asset.downloadOptions.first
        }()
        guard asset.isDirectDownload, option != nil || asset.downloadURL != nil else { reply(requestID, payload: ["message":"This result must be downloaded from its source website."], ok: false); return }
        let downloadID = body["downloadId"] as? String ?? requestID
        downloads[downloadID]?.cancel()
        downloads[downloadID] = Task { [weak self] in await self?.performDownload(id: downloadID, asset: asset, option: option) }
        reply(requestID, payload: ["downloadId":downloadID])
    }
    private func cancelDownload(_ body: [String: Any], requestID: String) {
        let id = body["downloadId"] as? String ?? ""
        downloads[id]?.cancel(); downloads[id] = nil
        emit(["type":"download","downloadId":id,"state":"cancelled"])
        reply(requestID, payload: ["cancelled":true])
    }

    private func performDownload(id: String, asset: MediaAsset, option: DownloadOption?) async {
        guard let target = option?.url ?? asset.downloadURL, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { emitDownloadFailure(id, "No direct file URL is available."); return }
        var partial: URL?
        do {
            var actualURL = target
            if let tracking = asset.downloadTrackingURL {
                var trackRequest = URLRequest(url: tracking)
                trackRequest.setValue("Client-ID \(SecureStore.read("unsplash") ?? "")", forHTTPHeaderField: "Authorization")
                trackRequest.setValue("v1", forHTTPHeaderField: "Accept-Version")
                let (data, response) = try await URLSession.shared.data(for: trackRequest)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let value = try JSONSerialization.jsonObject(with: data) as? [String: Any], let url = value["url"] as? String, let resolved = URL(string: url) else { throw ProviderError.badResponse(asset.providerName + " download tracking") }
                actualURL = resolved
            }
            try FileManager.default.createDirectory(at: library.downloadFolder, withIntermediateDirectories: true)
            let ext = fileExtension(url: actualURL, mime: option?.mimeType ?? asset.mimeType, kind: asset.kind)
            let name = filename(title: asset.title, source: asset.providerName, ext: ext)
            let destination = uniqueURL(library.downloadFolder.appendingPathComponent(name))
            partial = library.downloadFolder.appendingPathComponent(".\(UUID().uuidString).partial")
            var request = URLRequest(url: actualURL); request.timeoutInterval = 90; request.setValue("VisualVault/1.0 (macOS media discovery app)", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw ProviderError.badResponse(asset.providerName + " download") }
            if (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("text/html") { throw ProviderError.badResponse(asset.providerName + " returned a web page instead of a file") }
            let expected = http.expectedContentLength
            guard let partial else { throw ProviderError.badResponse("Could not create a temporary download file") }
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            let handle = try FileHandle(forWritingTo: partial); defer { try? handle.close() }
            var buffer = Data(); buffer.reserveCapacity(256 * 1024); var received: Int64 = 0
            emit(["type":"download","downloadId":id,"state":"downloading","progress":0,"expected":expected])
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte); received += 1
                if buffer.count >= 256 * 1024 {
                    try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true)
                    emit(["type":"download","downloadId":id,"state":"downloading","progress":expected > 0 ? Double(received) / Double(expected) : 0,"received":received,"expected":expected])
                }
            }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            try handle.synchronize()
            guard received > 0 else { throw ProviderError.badResponse("The downloaded file was empty") }
            try verifyFile(partial, mime: option?.mimeType ?? asset.mimeType)
            try FileManager.default.moveItem(at: partial, to: destination)
            library.downloadHistory.insert(DownloadRecord(assetTitle: asset.title, providerName: asset.providerName, destination: destination.path, byteCount: received), at: 0)
            library.downloadHistory = Array(library.downloadHistory.prefix(300))
            emit(["type":"download","downloadId":id,"state":"completed","progress":1,"received":received,"path":destination.path])
            downloads[id] = nil
            try? FileManager.default.removeItem(at: partial)
        } catch is CancellationError {
            if let partial { try? FileManager.default.removeItem(at: partial) }
            emit(["type":"download","downloadId":id,"state":"cancelled"]); downloads[id] = nil
        } catch {
            if let partial { try? FileManager.default.removeItem(at: partial) }
            emitDownloadFailure(id, error.localizedDescription)
        }
    }
    private func emitDownloadFailure(_ id: String, _ message: String) { emit(["type":"download","downloadId":id,"state":"failed","error":message]); downloads[id] = nil }

    private func filename(title: String, source: String, ext: String) -> String {
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        let raw = library.filenameTemplate.replacingOccurrences(of: "{title}", with: title).replacingOccurrences(of: "{source}", with: source).replacingOccurrences(of: "{date}", with: formatter.string(from: .now))
        let safe = raw.replacingOccurrences(of: "[/\\?%*:|\"<>]", with: "-", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        var stem = safe.isEmpty ? "visual-asset" : String(safe.prefix(150))
        if stem.lowercased().hasSuffix("." + ext.lowercased()) { stem = String(stem.dropLast(ext.count + 1)) }
        return "\(stem).\(ext)"
    }
    private func uniqueURL(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent; let ext = url.pathExtension
        for i in 2...9999 { let candidate = url.deletingLastPathComponent().appendingPathComponent("\(base)-\(i).\(ext)"); if !FileManager.default.fileExists(atPath: candidate.path) { return candidate } }
        return url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + ext)
    }
    private func fileExtension(url: URL, mime: String, kind: MediaKind) -> String {
        if !url.pathExtension.isEmpty && url.pathExtension.count <= 6 { return url.pathExtension.lowercased() }
        if mime.contains("png") { return "png" }; if mime.contains("webp") { return "webp" }; if mime.contains("gif") { return "gif" }; if mime.contains("quicktime") { return "mov" }; if kind == .video || mime.contains("mp4") { return "mp4" }; return "jpg"
    }
    private func verifyFile(_ url: URL, mime: String) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw ProviderError.badResponse("Downloaded file is empty") }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let data = try handle.read(upToCount: 16) ?? Data(); let type = mime.lowercased()
        let headerText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let valid = (type.contains("png") && data.starts(with: [0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a])) || ((type.contains("jpeg") || type.contains("jpg")) && data.starts(with: [0xff,0xd8,0xff])) || (type.contains("gif") && data.starts(with: Data("GIF8".utf8))) || (type.contains("webp") && data.count >= 12 && data[0..<4] == Data("RIFF".utf8) && data[8..<12] == Data("WEBP".utf8)) || (type.contains("video") && data.count >= 8 && data[4..<8] == Data("ftyp".utf8)) || (type.contains("svg") && (headerText.hasPrefix("<svg") || headerText.hasPrefix("<?xml"))) || (type.contains("webm") && data.starts(with: [0x1a,0x45,0xdf,0xa3])) || (type.contains("ogg") && data.starts(with: Data("OggS".utf8))) || (!type.contains("image") && !type.contains("video"))
        guard valid else { throw ProviderError.badResponse("Downloaded bytes did not match the expected media type") }
    }

    private func emit(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [payload], options: [.fragmentsAllowed]), let literal = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.Vault && window.Vault.receive(\(literal)[0])", completionHandler: nil)
    }
    private func reply(_ requestID: String, payload: Any, ok: Bool = true) {
        let envelope: [String: Any] = ["requestId":requestID,"ok":ok,"payload":payload]
        guard let data = try? JSONSerialization.data(withJSONObject: [envelope], options: [.fragmentsAllowed]), let literal = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.Vault && window.Vault.receive(\(literal)[0])", completionHandler: nil)
    }
}
