import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DubCheckerCore

/// Sonarr, AniList and the MAL-Dubs list, all in one.
final class FakeServers: HTTPTransport, @unchecked Sendable {
    struct Sent { var method: String; var path: String; var body: [String: Any] }

    private let lock = NSLock()
    private var log: [Sent] = []
    var sent: [Sent] { lock.withLock { log } }
    var aniListRequests: Int { sent.filter { $0.path == "anilist" }.count }

    /// Sonarr's answers, by path.
    var sonarr: [String: Any] = ["/api/v3/calendar": [Any](), "/api/v3/tag": [Any]()]
    var media: [Int: [String: Any]] = [:]
    var malDubs: [String: Any] = ["dubbed": [900], "incomplete": [Int]()]
    /// Answers something else than usual: return nil to answer as usual.
    var intercept: ((URLRequest) throws -> (Int, Any, [String: String])?)?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let isAniList = url.host == "graphql.anilist.co"
        lock.withLock { log.append(Sent(method: request.httpMethod ?? "GET", path: isAniList ? "anilist" : url.path, body: body)) }
        var (status, answer, headers): (Int, Any, [String: String]) = (200, [String: Any](), [:])
        if let special = try intercept?(request) {
            (status, answer, headers) = special
        } else if isAniList {
            (status, answer) = aniList(body)
        } else if url.host == "raw.githubusercontent.com" {
            answer = malDubs
        } else if request.httpMethod == "GET" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "seriesId" }?.value
            if let found = sonarr[url.path + (query.map { "?\($0)" } ?? "")] { answer = found } else { status = 404 }
        } else if url.path == "/api/v3/tag" {
            answer = ["id": 70 + sent.filter { $0.path == "/api/v3/tag" && $0.method == "POST" }.count, "label": body["label"]!]
        }
        return (try JSONSerialization.data(withJSONObject: answer),
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    private func aniList(_ body: [String: Any]) -> (Int, Any) {
        let query = body["query"] as! String, variables = body["variables"] as! [String: Any]
        func search(_ text: String) -> [String: Any] {
            let words = Set(normalise(text).words)
            return ["media": media.values.filter { item in
                !Media.decode(item).titles.allSatisfy { words.isDisjoint(with: normalise($0).words) }
            }.sorted { ($0["id"] as! Int) < ($1["id"] as! Int) }]
        }
        if query.contains("airingSchedules") { return (200, ["data": ["Page": ["airingSchedules": [Any]()]]]) }
        if let text = variables["s"] as? String { return (200, ["data": ["Page": search(text)]]) }
        if let id = variables["id"] as? Int {
            return media[id].map { (200, ["data": ["Media": $0]]) } ?? (404, ["data": ["Media": NSNull()]])
        }
        var data: [String: Any] = [:]
        for (name, value) in variables {
            if let text = value as? String {
                data[name] = search(text)
            } else {
                guard let found = media[value as! Int] else { return (404, ["data": NSNull()]) }
                data["m" + name.dropFirst()] = found
            }
        }
        return (200, ["data": data])
    }

    // MARK: Filling them

    /// A series in Sonarr, with one letter per episode in each season (as in `makeSeason`; "?" isn't analysed).
    func addShow(_ id: Int, _ title: String, year: Int = 2020, type: String = "anime", rating: Double? = nil,
                 status: String = "ended", aired: String = "2020-01-01T00:00:00Z", seasons: [Int: String]) {
        let languages: [Character: String] = ["d": "jpn/eng", "o": "jpn", "e": "eng", "u": "", "k": "kor"]
        var files: [[String: Any]] = [], episodes: [[String: Any]] = []
        for (number, code) in seasons {
            for (i, letter) in code.enumerated() {
                let file = id * 1000 + number * 100 + i
                var item: [String: Any] = ["id": file, "seriesId": id, "seasonNumber": number, "size": 1_000_000,
                                           "path": "/tv/\(title)/Season \(number)/\(title) - S0\(number)E0\(i + 1).mkv"]
                if let language = languages[letter] {
                    item["mediaInfo"] = ["audioLanguages": language, "audioStreamCount": letter == "d" ? 2 : 1,
                                         "audioCodec": "AAC", "audioChannels": 5.1] as [String: Any]
                }
                files.append(item)
                episodes.append(["id": file + 50_000, "seriesId": id, "seasonNumber": number, "episodeNumber": i + 1,
                                 "episodeFileId": file, "airDateUtc": aired])
            }
        }
        let series: [String: Any] = [
            "id": id, "title": title, "year": year, "path": "/tv/\(title)", "seriesType": type, "status": status,
            "titleSlug": "show-\(id)", "tags": [5], "monitored": true, "qualityProfileId": 4,
            "ratings": ["votes": rating == nil ? 0 : 100, "value": rating ?? 0] as [String: Any],
            "statistics": ["sizeOnDisk": files.count * 1_000_000],
            "seasons": seasons.keys.sorted().map { ["seasonNumber": $0, "monitored": true,
                                                    "statistics": ["previousAiring": aired]] as [String: Any] },
        ]
        sonarr["/api/v3/series"] = (sonarr["/api/v3/series"] as? [Any] ?? []) + [series]
        sonarr["/api/v3/series/\(id)"] = series
        sonarr["/api/v3/episodefile?\(id)"] = files
        sonarr["/api/v3/episode?\(id)"] = episodes
    }

    func addMedia(_ id: Int, _ title: String, year: Int = 2020, dubbed: Bool?, malID: Int = 1, status: String = "FINISHED",
                  format: String = "TV", sequel: Int? = nil) {
        var cast: [Any] = []
        if let dubbed {
            let actors: [Any] = dubbed ? [["id": 9]] : []
            cast = [["node": ["id": 1], "voiceActors": actors] as [String: Any]]
        }
        var edges: [Any] = []
        if let sequel {
            edges = [["relationType": "SEQUEL", "node": ["id": sequel, "type": "ANIME", "format": "TV",
                                                         "startDate": ["year": year + 1]] as [String: Any]] as [String: Any]]
        }
        media[id] = ["id": id, "idMal": malID, "type": "ANIME", "title": ["romaji": title, "english": NSNull(), "native": NSNull()],
                     "synonyms": [String](), "format": format, "episodes": 12, "seasonYear": year,
                     "startDate": ["year": year, "month": 4, "day": 1], "popularity": 10, "status": status, "averageScore": 82,
                     "relations": ["edges": edges], "characters": ["edges": cast]]
    }
}

extension Media {
    static func decode(_ item: [String: Any]) -> Media {
        try! JSONDecoder().decode(Media.self, from: JSONSerialization.data(withJSONObject: item))
    }
}
