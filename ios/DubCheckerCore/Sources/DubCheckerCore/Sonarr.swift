import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: What Sonarr answers

public struct SonarrSeries: Decodable, Sendable {
    public struct SeasonInfo: Decodable, Sendable {
        var seasonNumber: Int?
        var nextAiring: String?
        var previousAiring: String?

        private enum Keys: String, CodingKey { case seasonNumber, statistics }
        private struct Statistics: Decodable { var nextAiring: String?; var previousAiring: String? }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            seasonNumber = c.lenient(Int.self, .seasonNumber)
            let statistics = c.lenient(Statistics.self, .statistics)
            nextAiring = statistics?.nextAiring
            previousAiring = statistics?.previousAiring
        }
    }

    var id: Int
    var title: String
    var year: Int?
    var path: String
    var type: String
    /// continuing, ended, upcoming or deleted
    var status: String
    var slug: String
    var tags: [Int]
    var rating: Rating?
    var size: Int
    var seasons: [SeasonInfo]

    private enum Keys: String, CodingKey {
        case id, title, year, path, seriesType, status, titleSlug, tags, ratings, statistics, seasons
    }
    private struct Ratings: Decodable { var votes: Int?; var value: Double? }
    private struct Statistics: Decodable { var sizeOnDisk: Int? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        let y = c.lenient(Int.self, .year) ?? 0
        year = y > 0 ? y : nil
        path = c.lenient(String.self, .path) ?? ""
        type = (c.lenient(String.self, .seriesType) ?? "").lowercased()
        status = (c.lenient(String.self, .status) ?? "").lowercased()
        slug = c.lenient(String.self, .titleSlug) ?? ""
        tags = c.lenient([Int].self, .tags) ?? []
        size = c.lenient(Statistics.self, .statistics)?.sizeOnDisk ?? 0
        seasons = c.lenient([SeasonInfo].self, .seasons) ?? []
        // A rating with no votes is no rating.
        if let r = c.lenient(Ratings.self, .ratings), let value = r.value, let votes = r.votes, value > 0, votes > 0 {
            rating = Rating(value: value, source: .sonarr, votes: votes)
        }
    }

    /// The show's folder, which is how shows are told apart (as in the desktop app).
    var folderName: String {
        let folder = lastPathPart(path)
        return folder.isEmpty ? title : folder
    }
}

struct SonarrEpisodeFile: Decodable, Sendable {
    var id: Int
    var path: String
    var size: Int
    var seasonNumber: Int
    /// nil when Sonarr hasn't analysed the file.
    var tracks: [AudioTrack]?

    private enum Keys: String, CodingKey { case id, path, size, seasonNumber, mediaInfo }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(Int.self, forKey: .id)
        path = c.lenient(String.self, .path) ?? ""
        size = c.lenient(Int.self, .size) ?? 0
        seasonNumber = c.lenient(Int.self, .seasonNumber) ?? 1
        tracks = c.lenient(MediaInfo.self, .mediaInfo)?.tracks
    }

    /// `audioLanguages` is a `/`-joined list such as `jpn/eng` (full names in Sonarr v3), padded here with
    /// unknown tracks up to `audioStreamCount`.
    struct MediaInfo: Decodable {
        var tracks: [AudioTrack]?
        private enum Keys: String, CodingKey { case audioLanguages, audioStreamCount, audioCodec, audioChannels }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            guard !c.allKeys.isEmpty else { return }  // an empty mediaInfo is as good as none
            var languages = (c.lenient(String.self, .audioLanguages) ?? "").split(separator: "/")
                .map { String($0).trimmed }.filter { !$0.isEmpty }
            let count = c.lenient(Int.self, .audioStreamCount) ?? 0
            while languages.count < count { languages.append("") }
            let codec = c.lenient(String.self, .audioCodec) ?? ""
            let channels = c.lenient(Double.self, .audioChannels) ?? 0
            tracks = languages.enumerated().map { index, language in
                AudioTrack(language: language, codec: index == 0 ? codec : "",
                           channels: index == 0 && channels > 0 ? String(format: "%.1f", channels) : "")
            }
        }
    }
}

struct SonarrEpisode: Decodable, Sendable {
    var id: Int
    var seriesId: Int?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var episodeFileId: Int?
    var airDateUtc: String?
}

// MARK: Client

/// Sonarr API v3 (works with Sonarr v3, v4 and v5).
public struct SonarrClient: Sendable {
    public let address: String
    let apiKey: String
    let transport: HTTPTransport

    public init(address: String, apiKey: String, transport: HTTPTransport = URLSession.shared) {
        self.address = Self.normalise(address)
        self.apiKey = apiKey.trimmed
        self.transport = transport
    }

    private static let scheme = Regex("^https?://")

    /// Adds `http://` when it's left out, and drops trailing slashes.
    static func normalise(_ address: String) -> String {
        var text = address.trimmed
        while text.hasSuffix("/") { text.removeLast() }
        return text.isEmpty || scheme.matches(text) ? text : "http://" + text
    }

    // MARK: Requests

    private func request(_ method: String, _ path: String, query: [String: String] = [:],
                         body: Any? = nil) async throws -> Data {
        guard !address.isEmpty else {
            throw UserFacingError("Enter Sonarr's address first, for example http://192.168.1.20:8989")
        }
        guard !apiKey.isEmpty else {
            throw UserFacingError("Enter Sonarr's API key first. You'll find it in Sonarr under Settings > General.")
        }
        var components = URLComponents(string: address + path)
        if !query.isEmpty {
            components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url, let host = url.host, !host.isEmpty else {
            throw UserFacingError("“\(address)” isn't an address Dub Checker can open. It should look like "
                                  + "http://192.168.1.20:8989")
        }
        if ["localhost", "127.0.0.1"].contains(host.lowercased()) {
            throw UserFacingError("“\(host)” means this device, not the computer Sonarr runs on. Use that computer's "
                                  + "own address, for example http://192.168.1.20:8989")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await send(request)
        switch response.statusCode {
        case ..<400:
            return data
        case 401:
            throw UserFacingError("Sonarr rejected the API key. Copy it again from Sonarr > Settings > General > API Key.")
        case 404 where path.hasPrefix("/api/v3/series/"):
            throw UserFacingError("Sonarr doesn't have this show any more. Scan again to update the list.")
        case 404:
            throw UserFacingError("Sonarr answered, but that page wasn't found at \(address). If you set a URL base in "
                                  + "Sonarr (Settings > General), add it to the address, e.g. http://192.168.1.20:8989/sonarr")
        default:
            let detail = Self.errorDetail(data)
            throw UserFacingError("Sonarr answered with an error (HTTP \(response.statusCode))"
                                  + (detail.isEmpty ? "." : ": \(detail)"))
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var retried = false
        while true {
            do {
                return try await transport.send(request)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                let code = (error as? URLError)?.code
                // iOS drops connections while the app is in the background, so asking for something is tried again.
                if code == .networkConnectionLost, request.httpMethod == "GET", !retried {
                    retried = true
                    continue
                }
                if code == .timedOut {
                    throw UserFacingError("Sonarr at \(address) took too long to answer. Is it busy or asleep, or is "
                                          + "this device on another network?")
                }
                throw UserFacingError("Couldn't connect to Sonarr at \(address). Check that Sonarr is running, that the "
                                      + "address and port are right, that this device is on the same Wi-Fi (or VPN), "
                                      + "and that Dub Checker is allowed under Settings > Privacy & Security > "
                                      + "Local Network.")
            }
        }
    }

    /// Sonarr's own explanation of an error: `{"message": ...}`, or a list of `{"errorMessage": ...}`.
    static func errorDetail(_ data: Data) -> String {
        let json = try? JSONSerialization.jsonObject(with: data)
        var text = ""
        if let object = json as? [String: Any] {
            text = object["message"] as? String ?? object["error"] as? String ?? ""
        } else if let list = json as? [[String: Any]] {
            text = list.compactMap { $0["errorMessage"] as? String }.joined(separator: "; ")
        }
        text = text.words.joined(separator: " ")
        return text.count <= 300 ? text : text.prefix(297) + "..."
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, query: [String: String] = [:]) async throws -> T {
        let data = try await request("GET", path, query: query)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw UserFacingError("Something answered at \(address), but it doesn't look like Sonarr.")
        }
    }

    // MARK: Reading

    func series() async throws -> [SonarrSeries] { try await get([SonarrSeries].self, "/api/v3/series") }

    func episodeFiles(seriesID: Int) async throws -> [SonarrEpisodeFile] {
        try await get([SonarrEpisodeFile].self, "/api/v3/episodefile", query: ["seriesId": "\(seriesID)"])
    }

    func episodes(seriesID: Int) async throws -> [SonarrEpisode] {
        try await get([SonarrEpisode].self, "/api/v3/episode", query: ["seriesId": "\(seriesID)"])
    }

    /// Episodes airing between two dates, including unmonitored ones.
    func calendar(from start: Date, to end: Date) async throws -> [SonarrEpisode] {
        try await get([SonarrEpisode].self, "/api/v3/calendar",
                      query: ["start": sonarrDateText(start), "end": sonarrDateText(end), "unmonitored": "true"])
    }

    /// Used by Settings > Test connection.
    public func connectionSummary() async throws -> String {
        struct Status: Decodable { var version: String }
        let version = try await get(Status.self, "/api/v3/system/status").version
        let all = try await series()
        let anime = all.filter { $0.type == "anime" }.count
        return "Connected to Sonarr \(version). It has \(all.count) series, \(anime) of them set to the Anime series type."
    }

    /// The show's page in Sonarr's web interface.
    public func pageURL(for season: Season) -> URL? {
        guard !season.slug.isEmpty, !address.isEmpty else { return nil }
        return URL(string: "\(address)/series/\(season.slug)")
    }

    // MARK: Searching for replacements

    /// Ask Sonarr to search again for these episode files. If they've been replaced since the scan, the seasons
    /// are searched instead. Returns a message to show.
    public func searchForReplacements(show: String, seriesID: Int, seasons: [Int], fileIDs: Set<Int>) async throws -> String {
        let episodes = try await episodes(seriesID: seriesID)
            .filter { fileIDs.contains($0.episodeFileId ?? 0) }.map(\.id).sorted()
        if !episodes.isEmpty {
            try await command(["name": "EpisodeSearch", "episodeIds": episodes])
            return "Sonarr is searching for new releases of \(plural(episodes.count, "episode")) of \(show). "
                + "Check its Activity page for what it finds."
        }
        for season in seasons.sorted() {
            try await command(["name": "SeasonSearch", "seriesId": seriesID, "seasonNumber": season])
        }
        return "Sonarr is searching for new releases of \(show) (\(seasons.sorted().map(seasonName).joined(separator: ", "))). "
            + "Check its Activity page for what it finds."
    }

    private func command(_ body: [String: Any]) async throws {
        _ = try await request("POST", "/api/v3/command", body: body)
    }

    // MARK: Deleting

    public enum DeleteAction: String, CaseIterable, Sendable { case show, filesAndUnmonitor, files }

    /// Delete a show with its folder, or its episode files (of these seasons), with or without unmonitoring
    /// them. Returns the bytes freed, as Sonarr counts them.
    @discardableResult
    public func delete(seriesID: Int, seasons: Set<Int>, wholeShow: Bool, action: DeleteAction) async throws -> Int {
        if action == .show {
            let size = try await get(SonarrSeries.self, "/api/v3/series/\(seriesID)").size
            _ = try await request("DELETE", "/api/v3/series/\(seriesID)",
                                  query: ["deleteFiles": "true", "addImportListExclusion": "false"])
            return size
        }
        let files = try await episodeFiles(seriesID: seriesID).filter { wholeShow || seasons.contains($0.seasonNumber) }
        if action == .filesAndUnmonitor {  // first, so Sonarr can't start downloading them again
            let episodes = try await episodes(seriesID: seriesID)
                .filter { wholeShow || seasons.contains($0.seasonNumber ?? -1) }.map(\.id).sorted()
            if !episodes.isEmpty {
                _ = try await request("PUT", "/api/v3/episode/monitor", body: ["episodeIds": episodes, "monitored": false] as [String: Any])
            }
            try await unmonitor(seriesID: seriesID, seasons: wholeShow ? nil : seasons)
        }
        if !files.isEmpty {
            _ = try await request("DELETE", "/api/v3/episodefile/bulk", body: ["episodeFileIds": files.map(\.id).sorted()])
        }
        return files.reduce(0) { $0 + $1.size }
    }

    /// Unmonitor these seasons, or (nil) the whole series. Everything else about the series is sent back as it came.
    private func unmonitor(seriesID: Int, seasons: Set<Int>?) async throws {
        let data = try await request("GET", "/api/v3/series/\(seriesID)")
        guard var series = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UserFacingError("Sonarr didn't send the series back.")
        }
        if seasons == nil { series["monitored"] = false }
        series["seasons"] = (series["seasons"] as? [[String: Any]] ?? []).map { season in
            var season = season
            if seasons?.contains(season["seasonNumber"] as? Int ?? -1) ?? true { season["monitored"] = false }
            return season
        }
        _ = try await request("PUT", "/api/v3/series/\(seriesID)", body: series)
    }

    // MARK: Tags

    /// Give each show (by series ID) its dub tag and take the other dub tags away; nil means none of them. Only
    /// these tags are touched. Returns a message to show.
    public func applyDubTags(_ wanted: [Int: DubTag?]) async throws -> String {
        struct Tag: Decodable { var id: Int; var label: String }
        let shows = try await series().filter { wanted.keys.contains($0.id) }
        var ids: [DubTag: Int] = [:]
        for tag in try await get([Tag].self, "/api/v3/tag") {
            if let known = DubTag(rawValue: tag.label.lowercased()) { ids[known] = tag.id }
        }
        for tag in DubTag.allCases where ids[tag] == nil && shows.contains(where: { wanted[$0.id] == .some(tag) }) {
            let data = try await request("POST", "/api/v3/tag", body: ["label": tag.rawValue])
            ids[tag] = try JSONDecoder().decode(Tag.self, from: data).id
        }
        var changed: Set<Int> = []
        var counts: [DubTag: Int] = [:]
        for tag in DubTag.allCases {
            let tagged = shows.filter { wanted[$0.id] == .some(tag) }
            counts[tag] = tagged.count
            guard let id = ids[tag] else { continue }
            let add = tagged.filter { !$0.tags.contains(id) }.map(\.id)
            let remove = shows.filter { wanted[$0.id] != .some(tag) && $0.tags.contains(id) }.map(\.id)
            for (series, apply) in [(remove, "remove"), (add, "add")] where !series.isEmpty {
                _ = try await request("PUT", "/api/v3/series/editor",
                                      body: ["seriesIds": series.sorted(), "tags": [id], "applyTags": apply] as [String: Any])
                changed.formUnion(series)
            }
        }
        let summary = DubTag.allCases.map { "\(counts[$0] ?? 0) \($0.rawValue)" }.joined(separator: ", ")
        return "Sonarr tags: \(summary) (\(plural(changed.count, "show")) changed)."
    }
}

// MARK: Air status

/// Air status from Sonarr: each series' status plus the calendar's upcoming episodes. One extra request,
/// whatever the size of the library.
struct SonarrAirStatus {
    private struct Key: Hashable { var series: Int, season: Int }
    private var next: [Key: (episode: Int?, date: Date)] = [:]

    init(upcoming: [SonarrEpisode]) {
        for episode in upcoming {
            guard let date = sonarrDate(episode.airDateUtc), let series = episode.seriesId else { continue }
            let key = Key(series: series, season: episode.seasonNumber ?? 0)
            if let known = next[key], known.date <= date { continue }
            next[key] = (episode.episodeNumber, date)
        }
    }

    func air(_ series: SonarrSeries, season: Int) -> AirInfo {
        let info = series.seasons.first { $0.seasonNumber == season }
        var coming = next[Key(series: series.id, season: season)]
        if coming == nil, let date = sonarrDate(info?.nextAiring) {
            coming = (nil, date)  // further ahead than the calendar looks
        }
        let started = info.map { $0.previousAiring != nil } ?? true
        let status: AirStatus
        if series.status == "upcoming" || (coming != nil && !started) {
            status = .notYetReleased
        } else {
            status = coming != nil ? .releasing : .finished
        }
        return AirInfo(status: status, nextEpisode: coming?.episode, nextAiring: coming?.date)
    }
}
