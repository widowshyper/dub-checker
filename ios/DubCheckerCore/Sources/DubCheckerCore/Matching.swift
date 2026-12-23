import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Scoring

func titleScore(_ query: String, _ media: Media) -> Double {
    let q = normalise(query)
    return media.titles.map(normalise).filter { !$0.isEmpty }
        .reduce(0) { max($0, ratio(q, $1), tokenSortRatio(q, $1)) }
}

func yearAdjust(_ score: Double, wanted: Int?, _ media: Media) -> Double {
    guard let wanted, let have = media.year else { return score }
    switch abs(have - wanted) {
    case 0: return min(100, score + 8)
    case 1: return min(100, score + 3)
    default: return score - 15
    }
}

func rank(_ query: String, year: Int?, _ results: [Media],
          scorer: (String, Media) -> Double = titleScore) -> [(score: Double, media: Media)] {
    results.enumerated().map { (index: $0, score: yearAdjust(scorer(query, $1), wanted: year, $1), media: $1) }
        .sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let (x, y) = (a.media.popularity ?? 0, b.media.popularity ?? 0)
            return x != y ? x > y : a.index < b.index
        }
        .map { ($0.score, $0.media) }
}

// MARK: Season names

private let roman = [1: "i", 2: "ii", 3: "iii", 4: "iv", 5: "v", 6: "vi", 7: "vii", 8: "viii", 9: "ix", 10: "x"]

func ordinal(_ n: Int) -> String {
    let suffix = (10...20).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
    return "\(n)\(suffix)"
}

/// "Season 2", "2nd Season", "Title 2" and "Title II", for 2.
private func seasonMarkers(_ n: Int) -> [Regex] {
    var patterns = [#"\bseason \#(n)\b"#, #"\b\#(ordinal(n)) season\b"#, #"(?<= )\#(n)\b"#]
    if let numeral = roman[n] { patterns.append(#"\b\#(numeral)\b"#) }
    return patterns.map(Regex.init)
}

func hasSeasonMarker(_ title: String, _ n: Int) -> Bool {
    let text = normalise(title)
    return seasonMarkers(n).contains { $0.matches(text) }
}

func stripSeasonMarker(_ title: String, _ n: Int) -> String {
    seasonMarkers(n).reduce(normalise(title)) { $1.replace($0, with: " ") }.words.joined(separator: " ")
}

private let subtitleMark = Regex(#"\s*:\s*|\s+-\s+|\s*-\s*"#)

/// The part before a subtitle, tried when the whole title doesn't match well enough; "" if there's none.
func shortTitle(_ title: String) -> String {
    let short = subtitleMark.before(title).trimmed
    return short == title ? "" : short
}

private let aniListLink = Regex(#"anilist\.co/anime/(\d{1,9})"#)
private let plainID = Regex(#"^(\d{1,9})$"#)

/// Accepts `16498` or `https://anilist.co/anime/16498/Shingeki-no-Kyojin/`.
public func parseAniListID(_ text: String) -> Int? {
    let text = text.trimmed
    return (plainID.capture(text) ?? aniListLink.capture(text)).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
}

/// The best "Title Season N" search result that names that season and isn't season 1 itself.
func seasonCandidate(_ title: String, season: Int, _ results: [Media], baseID: Int,
                     threshold: Double) -> (score: Double, media: Media)? {
    let ranked = rank("\(title) Season \(season)", year: nil, results) { query, media in
        guard media.titles.contains(where: { hasSeasonMarker($0, season) }) else { return 0 }
        let plain = media.titles.map { ratio(normalise(title), stripSeasonMarker($0, season)) }.max() ?? 0
        return max(plain, titleScore(query, media))
    }
    return ranked.first { $0.media.id != baseID }.flatMap { $0.score >= threshold ? $0 : nil }
}

extension AniListMatch {
    init(_ media: Media, confidence: Double, manual: Bool = false, note: String = "") {
        self.init(id: media.id, title: media.name)
        romaji = media.title?.romaji ?? ""
        english = media.title?.english ?? ""
        malID = media.idMal
        year = media.year
        self.confidence = (confidence * 10).rounded() / 10
        self.manual = manual
        self.note = note
        airStatus = media.status.flatMap(AirStatus.init)
        nextEpisode = media.nextAiringEpisode?.episode
        nextAiring = media.nextAiringEpisode.map { Date(timeIntervalSince1970: Double($0.airingAt)) }
        score = media.averageScore.flatMap { $0 > 0 ? $0 : nil }
    }
}

// MARK: Matcher

/// What to look for on AniList: one season of a show, or the entry you chose for it.
struct Wanted: Sendable {
    var title: String
    var year: Int?
    var season: Int
    var manualID: Int?
}

/// Finds seasons on AniList, and gathers what online sources say about their dubs.
struct Matcher: Sendable {
    let client: AniListClient
    let malDubs: MalDubs
    let threshold: Double

    func lookup(_ wanted: Wanted) async throws -> Lookup {
        let (match, details, notes) = try await find(wanted)
        guard let match else { return Lookup(notes: notes) }
        return Lookup(match: match, englishCast: details?.englishCastListed, malDubs: malDubs.status(match.malID),
                      notes: (match.note.isEmpty ? [] : [match.note]) + notes)
    }

    private typealias Outcome = (match: AniListMatch?, details: Media?, notes: [String])

    private func find(_ wanted: Wanted) async throws -> Outcome {
        if let id = wanted.manualID {
            guard let details = try await client.details(id) else {
                return (nil, nil, ["Your manual match (AniList ID \(id)) wasn't found on AniList"])
            }
            return (AniListMatch(details, confidence: 100, manual: true, note: "You chose this match"), details, [])
        }
        guard let base = try await best(wanted, search: { try await client.search($0) }) else {
            return (nil, nil, ["Couldn't find this show on AniList"])
        }
        if wanted.season > 1 { return try await findLaterSeason(wanted, base) }
        let details = try await client.details(base.media.id)
        if wanted.season == 0 {
            let note = "Specials and OVAs are hard to match automatically - please check this one"
            return (AniListMatch(details ?? base.media, confidence: min(base.score, threshold - 1), note: note), details, [])
        }
        return (AniListMatch(details ?? base.media, confidence: base.score), details, [])
    }

    /// The best search result for a title (or the part before its subtitle). `search` gives nil for one that
    /// hasn't been asked for yet.
    private func best(_ wanted: Wanted, search: (String) async throws -> [Media]?) async throws -> (score: Double, media: Media)? {
        guard let results = try await search(wanted.title) else { return nil }
        let best = rank(wanted.title, year: wanted.year, results).first
        let short = shortTitle(wanted.title)
        guard (best?.score ?? -.infinity) < threshold, !short.isEmpty, let retry = try await search(short),
              let better = rank(short, year: wanted.year, retry).first,
              better.score > (best?.score ?? -.infinity) else { return best }
        return better
    }

    private func findLaterSeason(_ wanted: Wanted, _ base: (score: Double, media: Media)) async throws -> Outcome {
        let label = seasonName(wanted.season)
        let chain = try await followSequels(from: base.media.id, steps: wanted.season - 1)
        let results = try await client.search("\(wanted.title) \(label)")
        let found = seasonCandidate(wanted.title, season: wanted.season, results, baseID: base.media.id, threshold: threshold)
        if let found {
            if let chain, chain.id == found.media.id {
                return (AniListMatch(chain, confidence: max(base.score, found.score)), chain, [])
            }
            let details = try await client.details(found.media.id)
            let notes = chain == nil ? [] : ["AniList's sequel list pointed to a different entry for \(label) - worth a quick check"]
            return (AniListMatch(details ?? found.media, confidence: found.score), details, notes)
        }
        if let chain {
            let note = "Found \(label) by following AniList's sequel list from season 1"
            return (AniListMatch(chain, confidence: base.score * 0.95, note: note), chain, [])
        }
        return (nil, nil, ["Couldn't find \(label) on AniList"])
    }

    private func followSequels(from id: Int, steps: Int) async throws -> Media? {
        var current = id
        for _ in 0..<steps {
            guard let sequel = try await client.details(current)?.firstSequel else { return nil }
            current = sequel
        }
        return try await client.details(current)
    }

    /// Ask AniList about many seasons in a few requests, following the same steps as `lookup`, which then mostly
    /// finds saved answers. Anything missed here is just asked for then.
    func prefetch(_ seasons: [Wanted], say: AniListClient.Say) async throws {
        try await client.prefetchDetails(seasons.compactMap(\.manualID), say: say)
        let auto = seasons.filter { $0.manualID == nil }
        try await client.prefetchSearches(auto.map(\.title) + auto.filter { $0.season > 1 }
            .map { "\($0.title) \(seasonName($0.season))" }, say: say)
        // The part before a subtitle, where the whole title didn't match well enough.
        var retries: [String] = []
        for wanted in auto {
            guard let results = await client.savedSearch(wanted.title) else { continue }
            if (rank(wanted.title, year: wanted.year, results).first?.score ?? 0) < threshold {
                retries.append(shortTitle(wanted.title))
            }
        }
        try await client.prefetchSearches(retries, say: say)

        var ids: [Int] = []
        var chains: [(id: Int, left: Int)] = []
        for wanted in auto {
            guard let base = try await best(wanted, search: { await client.savedSearch($0) }) else { continue }
            ids.append(base.media.id)
            guard wanted.season > 1 else { continue }
            chains.append((base.media.id, wanted.season - 1))
            let results = await client.savedSearch("\(wanted.title) \(seasonName(wanted.season))") ?? []
            if let found = seasonCandidate(wanted.title, season: wanted.season, results, baseID: base.media.id,
                                           threshold: threshold) {
                ids.append(found.media.id)
            }
        }
        try await client.prefetchDetails(ids, say: say)
        while !chains.isEmpty {  // later seasons follow the sequel list from season 1, a step at a time, together
            var steps: [(id: Int, left: Int)] = []
            for chain in chains where chain.left > 0 {
                if let sequel = await client.savedDetails(chain.id)?.value?.firstSequel {
                    steps.append((sequel, chain.left - 1))
                }
            }
            chains = steps
            try await client.prefetchDetails(chains.map(\.id), say: say)
        }
    }
}

// MARK: MAL-Dubs

/// The community MAL-Dubs list of dubbed anime, saved and refreshed weekly.
struct MalDubs: Sendable {
    enum Status: Sendable { case dubbed, incomplete, notListed }

    private struct List: Decodable { var dubbed: [Int]; var incomplete: [Int]? }
    private var dubbed: Set<Int> = []
    private var incomplete: Set<Int> = []

    init() {}
    private init(_ list: List) {
        dubbed = Set(list.dubbed)
        incomplete = Set(list.incomplete ?? [])
    }

    /// nil when it can't be checked.
    func status(_ malID: Int?) -> Status? {
        guard let malID, !dubbed.isEmpty else { return nil }
        return dubbed.contains(malID) ? .dubbed : incomplete.contains(malID) ? .incomplete : .notListed
    }

    /// The list, downloaded if the saved copy is over a week old. If that fails, the saved copy is used.
    static func load(file: URL, transport: HTTPTransport) async throws -> MalDubs {
        func parse(_ data: Data?) -> MalDubs? {
            data.flatMap { try? JSONDecoder().decode(List.self, from: $0) }.map(MalDubs.init)
        }
        let saved = parse(try? Data(contentsOf: file))
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if let saved, let date, Date().timeIntervalSince(date) < 7 * 86400 { return saved }
        let address = URL(string: "https://raw.githubusercontent.com/MAL-Dubs/MAL-Dubs/main/data/dubInfo.json")!
        do {
            let (data, response) = try await transport.send(URLRequest(url: address, timeoutInterval: 30))
            if response.statusCode == 200, let list = parse(data) {
                try? data.write(to: file, options: .atomic)
                return list
            }
        } catch where isCancellation(error) {
            throw CancellationError()
        } catch {}
        return saved ?? MalDubs()
    }
}
