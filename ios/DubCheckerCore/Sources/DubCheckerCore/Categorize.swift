import Foundation

// MARK: Languages

private let languageTags: [(Lang, Set<String>)] = [
    (.japanese, ["jpn", "ja", "jp", "japanese"]),
    (.korean, ["kor", "ko", "korean"]),
    // zh/zho/chi cover Chinese generally; cmn is Mandarin and yue Cantonese.
    (.chinese, ["chi", "zho", "zh", "chinese", "cmn", "yue", "mandarin", "cantonese"]),
    (.english, ["eng", "en", "english"]),
]

/// `ja`, `jpn`, `ja-JP`, `Japanese`...; unknown tags and `und` give `.unknown`.
public func classifyLanguage(_ tag: String) -> Lang {
    let base = tag.trimmed.lowercased().split(maxSplits: 1, omittingEmptySubsequences: false,
                                              whereSeparator: { "-_ ".contains($0) }).first.map(String.init) ?? ""
    return languageTags.first { $0.1.contains(base) }?.0 ?? .unknown
}

/// Dual audio as soon as an original-language track and an English one are both there.
func classifyFile(_ tracks: [AudioTrack]) -> FileStatus {
    let langs = Set(tracks.map(\.lang))
    let hasOriginal = langs.contains { $0.isOriginal }
    if hasOriginal && langs.contains(.english) { return .dual }
    if langs.isEmpty || langs.contains(.unknown) { return .unlabeled }
    return hasOriginal ? .originalOnly : .englishOnly
}

// MARK: Groups

/// What the online sources say about a season.
struct Lookup: Sendable {
    var match: AniListMatch?
    /// Whether AniList lists an English voice cast; nil when it has no cast list.
    var englishCast: Bool?
    var malDubs: MalDubs.Status?
    var notes: [String] = []
}

/// A season with at least one dual-audio file has already proven a dub exists.
func needsLookup(_ files: [EpisodeFile]) -> Bool { !files.contains { $0.status == .dual } }

/// "Japanese" when all these files share that original language, else "original-language".
private func languageWord(_ files: [EpisodeFile]) -> String {
    let languages = Set(files.map(\.original))
    if languages.count == 1, let only = languages.first, let language = only { return language.rawValue }
    return "original-language"
}

private func fileNotes(_ season: Season) -> [String] {
    let total = season.files.count
    var notes: [String] = []
    let original = season.files.filter { $0.status == .originalOnly }
    if !original.isEmpty {
        let language = languageWord(original)
        notes.append(total > 1 ? "\(original.count) of \(total) episodes only have \(language) audio"
                               : "The episode only has \(language) audio")
    }
    let english = season.count(.englishOnly)
    if english > 0 {
        if total == 1 {
            notes.append("The episode only has English audio")
        } else {
            notes.append(english == total ? "Every episode only has English audio"
                                          : "\(english) of \(total) episodes only have English audio")
        }
    }
    let unlabeled = season.count(.unlabeled)
    if unlabeled > 0 {
        notes.append("\(plural(unlabeled, "file")) \(unlabeled == 1 ? "has" : "have") audio without a language "
                     + "label - check them in the episode list")
    }
    return notes
}

/// Your files already show an English dub exists, so online sources aren't needed.
func categorizeLocally(_ season: Season, match: AniListMatch? = nil, extraNotes: [String] = []) -> Season {
    var result = season
    if season.count(.unlabeled) > 0 {
        result.category = .check
    } else {
        result.category = season.count(.originalOnly) > 0 ? .needsDub : .fullyDubbed
    }
    result.match = match
    result.dub = DubInfo(exists: true, sources: [.files])
    result.notes = fileNotes(season) + extraNotes
    return result
}

/// A dub exists if any source says so. If nothing could be checked, the answer is unknown.
func combineDubSignals(englishCast: Bool?, malDubs: MalDubs.Status?, localEnglish: Bool) -> DubInfo {
    var sources: [DubSource] = []
    if englishCast == true { sources.append(.aniList) }
    if malDubs == .dubbed || malDubs == .incomplete { sources.append(.malDubs) }
    if localEnglish { sources.append(.files) }
    let checked = englishCast != nil || malDubs != nil
    return DubInfo(exists: sources.isEmpty ? (checked ? false : nil) : true, sources: sources,
                   incomplete: malDubs == .incomplete)
}

/// Categorise a season that had no dual-audio files, using what was found online.
func categorize(_ season: Season, lookup: Lookup, threshold: Double) -> Season {
    var result = season
    let dub = combineDubSignals(englishCast: lookup.englishCast, malDubs: lookup.malDubs,
                                localEnglish: season.count(.englishOnly) > 0)
    var notes = lookup.notes
    if !season.files.isEmpty && season.files.allSatisfy({ $0.status == .englishOnly }) {
        result.category = .fullyDubbed
    } else if let match = lookup.match {
        if match.confidence < threshold {
            result.category = .check
            notes.append("Not sure AniList picked the right show (\(String(format: "%.0f", match.confidence))% match) "
                         + "- use Fix match if it's wrong")
        } else if season.count(.unlabeled) > 0 {
            result.category = .check
        } else if dub.exists == nil {
            result.category = .check
            notes.append("Couldn't check whether an English dub exists")
        } else if dub.exists == true {
            result.category = .needsDub
            if dub.incomplete { notes.append("The MAL-Dubs list says the English dub isn't complete yet") }
        } else {
            result.category = .noDub
            notes.append("No English dub found on AniList or the MAL-Dubs list")
        }
    } else {
        result.category = .check
        notes.append("Use Fix match to pick the right AniList entry")
    }
    result.match = lookup.match
    result.dub = dub
    result.notes = fileNotes(season) + notes
    result.lookedUp = true
    return result
}

func stoppedResult(_ season: Season) -> Season {
    var result = season
    result.category = .check
    result.notes = ["Scan was stopped before this show was checked"]
    result.stopped = true
    return result
}

// MARK: Dub timing

/// Whether a season's missing dubs are probably just not out yet: dubs of airing shows usually follow a few
/// weeks behind the original.
public struct DubTiming: Equatable, Sendable {
    /// Every missing dub is still on its way.
    public var coming = false
    /// When the last of them should be out.
    public var expected: Date?
    /// Positions of the episodes still waiting for their dub.
    public var pending: Set<Int> = []

    /// - With air dates, an original-only episode that aired less than `graceDays` ago is waiting for its dub.
    ///   The dub is coming when that's true of all of them.
    /// - Without any, it's coming while the season is still airing, its dub has started, and only the newest
    ///   episodes lack English.
    public init(_ season: Season, graceDays: Int, now: Date = Date()) {
        guard graceDays > 0, season.category == .needsDub, !season.stopped else { return }
        let files = season.files
        let waiting = files.indices.filter { files[$0].status == .originalOnly }
        guard let first = waiting.first else { return }
        let grace = Double(graceDays) * 86400
        let dated = waiting.filter { files[$0].airedAt != nil }
        if !dated.isEmpty {
            pending = Set(dated.filter { files[$0].airedAt! + grace > now })
            if pending.count == waiting.count {  // an episode with no date counts as missing
                coming = true
                expected = dated.compactMap { files[$0].airedAt }.max()! + grace
            }
        } else if season.air?.status.stillAiring == true,
                  files[..<first].contains(where: { $0.status == .dual || $0.status == .englishOnly }),
                  files[first...].allSatisfy({ $0.status == .originalOnly }) {
            coming = true
            pending = Set(waiting)
        }
    }

    public var note: String {
        guard let expected else { return "Dub on its way - still airing, and the dub is catching up" }
        return "Dub on its way - expected by \(shortDate(expected))"
    }
}

public func shortDate(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated)) }

// MARK: Sonarr tags

public enum DubTag: String, CaseIterable, Sendable {
    case dualAudio = "dual-audio"
    case missingDub = "missing-dub"
    case noDub = "no-dub"
    case englishOnly = "english-only"
    case dubPending = "dub-pending"

    /// The tag for a whole show, or nil when there's something to check manually.
    public static func tag(for seasons: [Season], graceDays: Int, now: Date = Date()) -> DubTag? {
        if seasons.isEmpty || seasons.contains(where: { $0.category == .check || $0.stopped }) { return nil }
        let coming = seasons.map { DubTiming($0, graceDays: graceDays, now: now).coming }
        if zip(seasons, coming).contains(where: { $0.category == .needsDub && !$1 }) { return .missingDub }
        if seasons.contains(where: { $0.category == .noDub }) { return .noDub }
        if coming.contains(true) { return .dubPending }
        let statuses = Set(seasons.flatMap { $0.files.map(\.status) })
        if statuses == [.dual] { return .dualAudio }
        return statuses.contains(.englishOnly) ? .englishOnly : nil
    }
}
