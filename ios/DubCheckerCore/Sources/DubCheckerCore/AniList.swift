import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An AniList entry. Search results leave out the cast, the related entries and the next episode.
public struct Media: Codable, Sendable, Identifiable {
    struct Title: Codable, Sendable { var romaji, english, native: String? }
    struct FuzzyDate: Codable, Sendable { var year, month, day: Int? }
    struct NextEpisode: Codable, Sendable { var airingAt: Int; var episode: Int? }
    struct Relations: Codable, Sendable { var edges: [Relation]? }
    struct Relation: Codable, Sendable { var relationType: String?; var node: Media? }
    struct Characters: Codable, Sendable { var edges: [Character]? }
    struct Character: Codable, Sendable { var voiceActors: [VoiceActor]? }
    struct VoiceActor: Codable, Sendable { var id: Int }

    public var id: Int
    var idMal: Int?
    var type: String?
    var title: Title?
    var synonyms: [String]?
    var format: String?
    public var episodes: Int?
    var seasonYear: Int?
    var startDate: FuzzyDate?
    var popularity: Int?
    var status: String?
    var averageScore: Int?
    var nextAiringEpisode: NextEpisode?
    var relations: Relations?
    var characters: Characters?

    var titles: [String] {
        ([title?.romaji, title?.english, title?.native] + (synonyms ?? [])).compactMap { $0 }.filter { !$0.isEmpty }
    }
    public var year: Int? { seasonYear ?? startDate?.year }
    public var name: String { title?.english ?? title?.romaji ?? title?.native ?? "AniList #\(id)" }
    public var subtitle: String {
        [title?.romaji == name ? nil : title?.romaji, year.map(String.init),
         format?.replacingOccurrences(of: "_", with: " "), episodes.map { plural($0, "episode") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private static let sequelFormats: Set = ["TV", "TV_SHORT", "ONA"]

    /// The earliest TV/ONA sequel in AniList's relations, if any.
    var firstSequel: Int? {
        func key(_ media: Media) -> [Int] {
            [media.startDate?.year, media.startDate?.month, media.startDate?.day].map { $0 ?? 9999 }
        }
        return (relations?.edges ?? []).filter { $0.relationType == "SEQUEL" }.compactMap(\.node)
            .filter { ($0.type ?? "ANIME") == "ANIME" && Self.sequelFormats.contains($0.format ?? "") }
            .min { key($0).lexicographicallyPrecedes(key($1)) }?.id
    }

    /// Whether any character has an English voice actor; nil when the cast list is empty.
    var englishCastListed: Bool? {
        guard let edges = characters?.edges, !edges.isEmpty else { return nil }
        return edges.contains { !($0.voiceActors ?? []).isEmpty }
    }
}

/// Saved AniList answers, one file each, so a rescan rarely has to ask again.
struct AniListCache: Sendable {
    struct Entry<Value: Codable>: Codable {
        var key: String
        var savedAt: Date
        /// nil: AniList doesn't have it.
        var value: Value?
        var ageInDays: Double { Date().timeIntervalSince(savedAt) / 86400 }
    }

    let folder: URL
    var expiryDays: Double = 30

    private func file(_ key: String) -> URL {
        // FNV-1a: keys hold show titles, which don't always make good file names. The key is checked on reading.
        let hash = key.utf8.reduce(0xcbf29ce484222325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return folder.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    func read<Value: Codable>(_ type: Value.Type, _ key: String) -> Entry<Value>? {
        guard let data = try? Data(contentsOf: file(key)),
              let entry = try? JSONDecoder().decode(Entry<Value>.self, from: data),
              entry.key == key, entry.ageInDays < expiryDays else { return nil }
        return entry
    }

    func save<Value: Codable>(_ key: String, _ value: Value?) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Entry(key: key, savedAt: Date(), value: value)).write(to: file(key), options: .atomic)
    }

    func clear() { try? FileManager.default.removeItem(at: folder) }

    func removeExpired() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let saved, Date().timeIntervalSince(saved) > expiryDays * 86400 { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// AniList's GraphQL API, paced by the limit it reports (about 30 requests a minute).
public actor AniListClient {
    private static let address = URL(string: "https://graphql.anilist.co")!
    private static let mediaFields = "id idMal type title { romaji english native } synonyms format episodes "
        + "seasonYear startDate { year month day } popularity status averageScore"
    // voiceActors comes back null unless the character edge also selects node { id }.
    private static let detailsFields = "\(mediaFields) nextAiringEpisode { airingAt episode } "
        + "relations { edges { relationType node { \(mediaFields) } } } "
        + "characters(perPage: 25, sort: [ROLE, RELEVANCE]) { edges { node { id } voiceActors(language: ENGLISH) { id } } }"
    // AniList counts requests, not questions, so several go in one. Details are capped by its query complexity
    // limit: 8 fit, 12 don't.
    private static let searchBatch = 10, detailsBatch = 8
    private static let airingRefreshDays = 0.5
    private static let unreachable = UserFacingError("Couldn't reach AniList - check your internet connection.")

    public typealias Say = @Sendable (String) -> Void

    private let transport: HTTPTransport
    private let cache: AniListCache
    private let sleep: @Sendable (Double) async throws -> Void
    private var nextRequest = Date.distantPast
    private var interval = 2.1
    /// Set once AniList can't be reached, so a scan doesn't wait for it again and again.
    private var offline = false

    public init(cacheFolder: URL, transport: HTTPTransport = URLSession.shared) {
        self.init(cacheFolder: cacheFolder, transport: transport) { try await Task.sleep(for: .seconds($0)) }
    }

    init(cacheFolder: URL, transport: HTTPTransport, sleep: @escaping @Sendable (Double) async throws -> Void) {
        cache = AniListCache(folder: cacheFolder)
        self.transport = transport
        self.sleep = sleep
    }

    public func clearCache() { cache.clear() }
    public func removeExpiredAnswers() { cache.removeExpired() }
    func startScan() { offline = false }

    // MARK: Questions

    private struct Page: Codable { var media: [Media]? }

    public func search(_ text: String) async throws -> [Media] {
        if let saved = savedSearch(text) { return saved }
        let query = "query ($s: String) { Page(perPage: 15) { media(search: $s, type: ANIME) { \(Self.mediaFields) } } }"
        let found = try await post([String: Page?].self, query, ["s": text])?["Page"]??.media ?? []
        cache.save("search:\(normalise(text))", found)
        return found
    }

    /// Full details; nil when AniList doesn't have this ID.
    func details(_ id: Int) async throws -> Media? {
        if let saved = savedDetails(id) { return saved.value }
        let query = "query ($id: Int) { Media(id: $id, type: ANIME) { \(Self.detailsFields) } }"
        let found = try await post([String: Media?].self, query, ["id": id])?["Media"] ?? nil
        cache.save("media:\(id)", found)
        return found
    }

    /// Episode number -> when it first aired, for the latest 50 aired episodes.
    func airedEpisodes(_ id: Int) async throws -> [Int: Date] {
        struct Slot: Codable { var episode: Int?; var airingAt: Int? }
        struct Schedule: Codable { var airingSchedules: [Slot]? }
        if let saved = cache.read([Int: Date].self, "aired:\(id)"), saved.ageInDays <= Self.airingRefreshDays {
            return saved.value ?? [:]
        }
        let query = "query ($id: Int) { Page(perPage: 50) { airingSchedules(mediaId: $id, notYetAired: false, "
            + "sort: TIME_DESC) { episode airingAt } } }"
        let slots = try await post([String: Schedule?].self, query, ["id": id])?["Page"]??.airingSchedules ?? []
        let dates = Dictionary(slots.compactMap { slot in
            slot.episode.flatMap { e in slot.airingAt.map { (e, Date(timeIntervalSince1970: Double($0))) } }
        }, uniquingKeysWith: max)
        cache.save("aired:\(id)", dates)
        return dates
    }

    /// A saved search, or nil if it would have to be asked for.
    func savedSearch(_ text: String) -> [Media]? {
        cache.read([Media].self, "search:\(normalise(text))").map { $0.value ?? [] }
    }

    /// Saved details, or nil if they would have to be asked for. A show that's still airing is asked about again
    /// after 12 hours.
    func savedDetails(_ id: Int) -> AniListCache.Entry<Media>? {
        guard let saved = cache.read(Media.self, "media:\(id)") else { return nil }
        guard let media = saved.value, saved.ageInDays > Self.airingRefreshDays else { return saved }
        return media.status.flatMap(AirStatus.init)?.stillAiring == false ? saved : nil
    }

    /// Ask for several searches at once and save them. If a batch fails, its searches are asked for one by one later.
    func prefetchSearches(_ texts: [String], say: Say) async throws {
        var seen: Set<String> = []
        let todo = texts.filter { !$0.isEmpty && seen.insert($0).inserted && savedSearch($0) == nil }
        for start in stride(from: 0, to: todo.count, by: Self.searchBatch) {
            let chunk = Array(todo[start..<min(start + Self.searchBatch, todo.count)])
            say("Searching AniList for \(plural(todo.count, "title")): \(start + chunk.count) of \(todo.count)")
            let names = chunk.indices.map { "$s\($0): String" }.joined(separator: ", ")
            let pages = chunk.indices.map {
                "s\($0): Page(perPage: 15) { media(search: $s\($0), type: ANIME) { \(Self.mediaFields) } }"
            }.joined(separator: " ")
            let variables = Dictionary(uniqueKeysWithValues: chunk.enumerated().map { ("s\($0)", $1 as Any) })
            let data = try await batch([String: Page?].self, "query (\(names)) { \(pages) }", variables)
            for (index, text) in chunk.enumerated() {
                if let page = data?["s\(index)"] ?? nil { cache.save("search:\(normalise(text))", page.media ?? []) }
            }
        }
    }

    /// Like `prefetchSearches`, for details. A batch with an ID AniList doesn't have comes back empty, so those are
    /// asked for one by one later.
    func prefetchDetails(_ ids: [Int], say: Say) async throws {
        var seen: Set<Int> = []
        let todo = ids.filter { seen.insert($0).inserted && savedDetails($0) == nil }
        for start in stride(from: 0, to: todo.count, by: Self.detailsBatch) {
            let chunk = Array(todo[start..<min(start + Self.detailsBatch, todo.count)])
            say("Getting details from AniList: \(start + chunk.count) of \(todo.count)")
            let names = chunk.indices.map { "$i\($0): Int" }.joined(separator: ", ")
            let media = chunk.indices.map { "m\($0): Media(id: $i\($0), type: ANIME) { \(Self.detailsFields) }" }
                .joined(separator: " ")
            let variables = Dictionary(uniqueKeysWithValues: chunk.enumerated().map { ("i\($0)", $1 as Any) })
            let data = try await batch([String: Media?].self, "query (\(names)) { \(media) }", variables)
            for (index, id) in chunk.enumerated() {
                if let found = data?["m\(index)"] ?? nil { cache.save("media:\(id)", found) }
            }
        }
    }

    private func batch<T: Decodable>(_ type: T.Type, _ query: String, _ variables: [String: Any]) async throws -> T? {
        do {
            return try await post(type, query, variables)
        } catch is UserFacingError {
            return nil
        }
    }

    // MARK: Requests

    private struct Answer<T: Decodable>: Decodable { var data: T? }

    private func waitForTurn() async throws {
        let start = max(Date(), nextRequest)
        nextRequest = start + interval
        let wait = start.timeIntervalSinceNow
        if wait > 0 { try await sleep(wait) }
    }

    private func post<T: Decodable>(_ type: T.Type, _ query: String, _ variables: [String: Any]) async throws -> T? {
        if offline { throw Self.unreachable }
        var request = URLRequest(url: Self.address, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables] as [String: Any])

        var failures = 0
        for attempt in 0..<6 {
            try Task.checkCancellation()
            try await waitForTurn()
            let data: Data, response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(request)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                failures += 1
                if failures >= 3 {
                    offline = true
                    throw Self.unreachable
                }
                try await sleep(pow(2, Double(attempt)))
                continue
            }
            respectLimits(response)
            switch response.statusCode {
            case 200:
                guard let answer = try? JSONDecoder().decode(Answer<T>.self, from: data) else {
                    throw UserFacingError("AniList sent an answer Dub Checker couldn't understand.")
                }
                return answer.data
            case 404:
                return nil
            case 429:
                let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) } ?? 60
                try await sleep(min(max(wait, 1), 120))
            case 500...:
                try await sleep(min(60, pow(2, Double(attempt + 1))))
            default:
                throw UserFacingError("AniList answered with an error (HTTP \(response.statusCode)).")
            }
        }
        throw UserFacingError("AniList isn't answering right now - try again later.")
    }

    private func respectLimits(_ response: HTTPURLResponse) {
        func header(_ name: String) -> Double? { response.value(forHTTPHeaderField: name).flatMap { Double($0) } }
        if let limit = header("X-RateLimit-Limit"), limit >= 1 { interval = 60 / limit * 1.05 }
        if let remaining = header("X-RateLimit-Remaining"), remaining <= 1, let reset = header("X-RateLimit-Reset") {
            let wait = min(65, max(0, reset - Date().timeIntervalSince1970))
            nextRequest = max(nextRequest, Date() + wait)
        }
    }
}
