import DubCheckerCore
import Foundation
import Security

struct AppSettings: Codable, Equatable {
    var address = ""
    var scan = ScanSettings()
    var tagAfterScan = false
}

/// What the last scan found. Kept apart from your choices, as it can always be scanned again.
struct SavedResults: Codable {
    var seasons: [Season] = []
    var date: Date?
}

/// Choices that a scan can't bring back.
struct SavedChoices: Codable {
    /// Season ID -> the AniList ID you chose for it.
    var manualMatches: [String: Int] = [:]
    /// Show folder -> its title.
    var dismissed: [String: String] = [:]
}

enum Storage {
    static let folder: URL = {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
    static let aniListCache = URL.cachesDirectory.appending(path: "AniList")
    static let malDubs = folder.appending(path: "dubInfo.json")

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        try? JSONEncoder().encode(value).write(to: folder.appending(path: name), options: .atomic)
    }
}

/// The Sonarr API key, kept in the iOS Keychain on this device only.
enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "DubChecker",
        kSecAttrAccount as String: "sonarr-api-key",
    ]

    static func read() -> String {
        var item: CFTypeRef?
        let wanted = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(wanted as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Returns whether it worked.
    static func save(_ key: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        if key.isEmpty { return true }
        let item = query.merging([
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
