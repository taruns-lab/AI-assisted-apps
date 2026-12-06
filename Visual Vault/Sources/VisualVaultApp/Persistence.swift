import Foundation
import Security

final class LocalLibrary {
    var favourites: [MediaAsset] = [] { didSet { save(favourites, key: "favourites") } }
    var searchHistory: [SearchRecord] = [] { didSet { save(searchHistory, key: "searchHistory") } }
    var downloadHistory: [DownloadRecord] = [] { didSet { save(downloadHistory, key: "downloadHistory") } }
    var downloadFolder: URL {
        didSet { UserDefaults.standard.set(downloadFolder.path, forKey: "downloadFolder") }
    }
    var filenameTemplate: String {
        didSet { UserDefaults.standard.set(filenameTemplate, forKey: "filenameTemplate") }
    }

    private let defaults = UserDefaults.standard
    init() {
        favourites = Self.load([MediaAsset].self, key: "favourites") ?? []
        searchHistory = Self.load([SearchRecord].self, key: "searchHistory") ?? []
        downloadHistory = Self.load([DownloadRecord].self, key: "downloadHistory") ?? []
        let storedPath = defaults.string(forKey: "downloadFolder")
        downloadFolder = storedPath.map(URL.init(fileURLWithPath:)) ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        filenameTemplate = defaults.string(forKey: "filenameTemplate") ?? "{title}"
    }

    func toggleFavourite(_ asset: MediaAsset) {
        if favourites.contains(where: { $0.id == asset.id }) { favourites.removeAll { $0.id == asset.id } }
        else { favourites.insert(asset, at: 0) }
    }
    func isFavourite(_ asset: MediaAsset) -> Bool { favourites.contains { $0.id == asset.id } }
    func addSearch(_ query: String, count: Int) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        searchHistory.insert(SearchRecord(query: query, resultCount: count), at: 0)
        searchHistory = Array(searchHistory.prefix(100))
    }
    func addDownload(_ record: DownloadRecord) { downloadHistory.insert(record, at: 0) }
    func clearSearchHistory() { searchHistory = [] }
    func clearDownloadHistory() { downloadHistory = [] }

    private func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: "library.\(key)")
    }
    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: "library.\(key)") else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

enum SecureStore {
    private static let service = "com.visualvault.provider-credentials"
    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ value: String?, account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var insert = query
        insert[kSecValueData as String] = Data(value.utf8)
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }
}
