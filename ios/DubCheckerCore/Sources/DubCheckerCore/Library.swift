import Foundation

/// The lists: every show, the four groups, Dub Coming (seasons from Needs English Audio whose missing dubs are
/// all still on their way), and English Only and Airing, which cut across the groups.
public enum ShowList: String, Codable, CaseIterable, Sendable, Identifiable {
    case all, needsDub, dubComing, noDub, fullyDubbed, check, englishOnly, airing

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All Shows"
        case .needsDub: return "Needs English Audio"
        case .dubComing: return "Dub Coming"
        case .noDub: return "No Dub Exists"
        case .fullyDubbed: return "Fully Dubbed"
        case .check: return "Check Manually"
        case .englishOnly: return "English Only"
        case .airing: return "Airing"
        }
    }

    public var explanation: String {
        switch self {
        case .all: return "Every show from your last scan."
        case .needsDub: return "An English dub exists, but some of your episodes only have the original audio."
        case .dubComing: return "These episodes aired recently, and dubs usually follow a few weeks behind."
        case .noDub: return "No English dub was found for these, so there's nothing to replace yet."
        case .fullyDubbed: return "Every episode already has English audio."
        case .check: return "Dub Checker couldn't be sure about these. The notes say why."
        case .englishOnly: return "Some episodes only have English audio. Dual-audio releases would add the original back."
        case .airing: return "Still airing or not out yet, so an English dub may still be on its way."
        }
    }

    public var emptyText: String {
        switch self {
        case .all: return "Scan your library to see your shows here."
        case .needsDub: return "No show is waiting for English audio."
        case .dubComing: return "No dub is on its way right now."
        case .noDub: return "Every show you have that lacks English audio has a dub available."
        case .fullyDubbed: return "Nothing here yet."
        case .check: return "Dub Checker was sure about everything."
        case .englishOnly: return "No episode is missing its original-language audio."
        case .airing: return "Nothing is airing, or air status is turned off in Settings."
        }
    }
}

public enum ShowSort: String, Codable, CaseIterable, Sendable, Identifiable {
    case name = "Name", missing = "Missing Dubs", rating = "Rating", size = "Size", year = "Year"
    public var id: String { rawValue }
}

/// A show in a list: its seasons that belong there, and all of them.
public struct ShowRow: Identifiable, Hashable, Sendable {
    /// The show's folder name.
    public var id: String
    public var title: String
    public var seasons: [Season]
    public var allSeasons: [Season]

    public var size: Int { seasons.reduce(0) { $0 + $1.size } }
    public var missing: Int { seasons.reduce(0) { $0 + $1.count(.originalOnly) } }

    /// When the show first came out.
    public var year: Int? { allSeasons.flatMap { [$0.year, $0.showYear] }.compactMap { $0 }.min() }

    /// Sonarr's rating (one per series), else the average of its seasons' AniList scores.
    public var rating: Double? {
        let ratings = seasons.compactMap(\.rating)
        if let sonarr = ratings.first(where: { $0.source == .sonarr }) { return sonarr.value }
        return ratings.isEmpty ? nil : ratings.reduce(0) { $0 + $1.value } / Double(ratings.count)
    }
}

/// The scan's results, arranged into shows and lists.
public struct Library: Sendable {
    public private(set) var seasons: [String: Season] = [:]
    /// Folder names of the shows you've hidden.
    public var dismissed: Set<String> = []
    private var shows: [String: [Season]] = [:]
    private var timings: [String: DubTiming] = [:]
    public private(set) var graceDays: Int

    public init(seasons: [Season] = [], dismissed: Set<String> = [], graceDays: Int = 21) {
        self.dismissed = dismissed
        self.graceDays = graceDays
        update(seasons)
    }

    public var isEmpty: Bool { seasons.isEmpty }

    /// Add seasons, or replace them with newer results.
    public mutating func update(_ results: [Season]) {
        for season in results { seasons[season.id] = season }
        arrange(Set(results.map(\.folderName)))
    }

    public mutating func remove(_ ids: [String]) {
        arrange(Set(ids.compactMap { seasons.removeValue(forKey: $0)?.folderName }))
    }

    /// Take in a finished scan. A complete one replaces the shows it covered (`only`, or all of them); a stopped
    /// one only adds what it got done, and never puts "not checked" in place of an earlier result.
    public mutating func finish(_ outcome: ScanOutcome, only: Set<String>?) {
        if outcome.stopped {
            update(outcome.seasons.filter { !$0.stopped || seasons[$0.id] == nil })
        } else {
            let found = Set(outcome.seasons.map(\.id))
            remove(seasons.values.filter { !found.contains($0.id) && only?.contains($0.folderName) ?? true }.map(\.id))
            update(outcome.seasons)
        }
    }

    /// Work out again which dubs are still on their way: time passes, or the setting changed.
    public mutating func refreshTimings(graceDays: Int? = nil) {
        if let graceDays { self.graceDays = graceDays }
        timings = seasons.mapValues { DubTiming($0, graceDays: self.graceDays) }
    }

    private mutating func arrange(_ folders: Set<String>) {
        var grouped: [String: [Season]] = [:]
        for season in seasons.values where folders.contains(season.folderName) {
            grouped[season.folderName, default: []].append(season)
            timings[season.id] = DubTiming(season, graceDays: graceDays)
        }
        for folder in folders { shows[folder] = grouped[folder]?.sorted { $0.sortKey < $1.sortKey } }
    }

    public func timing(_ season: Season) -> DubTiming { timings[season.id] ?? DubTiming(season, graceDays: graceDays) }

    /// The list a season's group is shown as: its category, or Dub Coming.
    public func group(_ season: Season) -> ShowList {
        switch season.category {
        case .needsDub: return timing(season).coming ? .dubComing : .needsDub
        case .noDub: return .noDub
        case .fullyDubbed: return .fullyDubbed
        case .check: return .check
        }
    }

    public func belongs(_ season: Season, in tab: ShowList) -> Bool {
        switch tab {
        case .all: return true
        case .englishOnly: return season.files.contains { $0.status == .englishOnly }
        case .airing: return season.air?.status.stillAiring == true
        default: return group(season) == tab
        }
    }

    public func show(_ folder: String) -> [Season] { shows[folder] ?? [] }

    /// The shows (folder names) in a list, leaving out dismissed ones.
    public func folders(in tab: ShowList) -> Set<String> {
        Set(shows.filter { !dismissed.contains($0.key) && $0.value.contains { belongs($0, in: tab) } }.keys)
    }

    /// The number of shows in each list. A show can be in several.
    public func counts() -> [ShowList: Int] {
        Dictionary(uniqueKeysWithValues: ShowList.allCases.map { ($0, folders(in: $0).count) })
    }

    public func rows(in tab: ShowList, search: String = "", sort: ShowSort = .name) -> [ShowRow] {
        let needle = search.trimmed.foldedCase
        return shows.compactMap { folder, all -> ShowRow? in
            guard !dismissed.contains(folder), let first = all.first else { return nil }
            let matching = all.filter { belongs($0, in: tab) }
            guard !matching.isEmpty else { return nil }
            let row = ShowRow(id: folder, title: first.showTitle, seasons: matching, allSeasons: all)
            return needle.isEmpty || Self.matches(row, needle) ? row : nil
        }.sorted { a, b in
            func ordered(_ x: Double?, _ y: Double?, ascending: Bool = false) -> Bool? {
                if x == y { return nil }
                guard let x else { return false }  // unknown goes last
                guard let y else { return true }
                return ascending ? x < y : x > y
            }
            let first: Bool?
            switch sort {
            case .name: first = nil
            case .missing: first = ordered(Double(a.missing), Double(b.missing))
            case .rating: first = ordered(a.rating, b.rating)
            case .size: first = ordered(Double(a.size), Double(b.size))
            case .year: first = ordered(a.year.map(Double.init), b.year.map(Double.init))
            }
            if let first { return first }
            let order = a.title.compare(b.title, options: [.caseInsensitive, .numeric])
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    private static func matches(_ row: ShowRow, _ needle: String) -> Bool {
        let names = [row.title, row.id] + row.seasons.flatMap { [$0.match?.title, $0.match?.romaji] }.compactMap { $0 }
        if names.contains(where: { $0.foldedCase.contains(needle) }) { return true }
        return needle.count == 4 && row.allSeasons.contains { $0.year.map(String.init) == needle }
    }

    /// Each show's Sonarr tag, by series ID. Dismissed shows are left alone.
    public func dubTags() -> [Int: DubTag?] {
        var tags: [Int: DubTag?] = [:]
        for (folder, seasons) in shows where !dismissed.contains(folder) {
            tags[seasons[0].seriesID] = .some(DubTag.tag(for: seasons, graceDays: graceDays))
        }
        return tags
    }
}

// MARK: Nyaa

/// A Nyaa search for "<title> dual audio", most seeders first. The title is cleaned so that Nyaa doesn't read
/// parts of it as search operators.
public func nyaaSearchURL(_ title: String) -> URL {
    var words = String(title.map { "|\"()".contains($0) ? " " : $0 }).words
        .map { String($0.drop { $0 == "-" }) }.filter { !$0.isEmpty }
    words += ["dual", "audio"]
    var components = URLComponents(string: "https://nyaa.si/")!
    components.queryItems = [("f", "0"), ("c", "1_0"), ("q", words.joined(separator: " ")), ("s", "seeders"), ("o", "desc")]
        .map { URLQueryItem(name: $0.0, value: $0.1) }
    return components.url!
}
