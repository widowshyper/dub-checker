import Foundation

/// What an audio track is understood to be.
public enum Lang: String, Codable, Sendable, CaseIterable {
    case japanese = "Japanese"
    case korean = "Korean"
    case chinese = "Chinese"
    case english = "English"
    case unknown = "Unknown"

    /// A show's own language: Japanese for anime, Korean for aeni, Chinese for donghua.
    public var isOriginal: Bool { self == .japanese || self == .korean || self == .chinese }
}

public enum FileStatus: String, Codable, Sendable, CaseIterable {
    case dual, originalOnly, englishOnly, unlabeled
}

public enum SeasonGroup: String, Codable, Sendable, CaseIterable {
    case needsDub, noDub, fullyDubbed, check
}

public struct AudioTrack: Codable, Hashable, Sendable {
    /// The language as Sonarr names it, e.g. "jpn"; empty when it has none.
    public var language: String
    public var codec: String
    public var channels: String
    public var lang: Lang

    public init(language: String, codec: String = "", channels: String = "") {
        self.language = language
        self.codec = codec
        self.channels = channels
        lang = classifyLanguage(language)
    }
}

public struct EpisodeFile: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var path: String
    public var size: Int
    public var tracks: [AudioTrack]
    public var status: FileStatus
    public var note: String
    /// When the episode first aired. Only looked up while a dub may be due.
    public var airedAt: Date?

    /// `tracks` is nil when Sonarr hasn't analysed the file.
    public init(id: Int, path: String, size: Int = 0, tracks: [AudioTrack]?) {
        self.id = id
        self.path = path
        self.size = size
        self.tracks = tracks ?? []
        status = classifyFile(tracks ?? [])
        note = tracks == nil ? "Sonarr hasn't analysed this file yet" : ""
    }

    public var name: String { lastPathPart(path) }

    /// The file name without its extension, e.g. "Attack on Titan - S02E05".
    public var label: String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    public var original: Lang? { tracks.first { $0.lang.isOriginal }?.lang }

    /// e.g. "Japanese + English", "Korean only", "English only".
    public var statusText: String {
        let language = original?.rawValue ?? "Original language"
        switch status {
        case .dual: return "\(language) + English"
        case .originalOnly: return "\(language) only"
        case .englishOnly: return "English only"
        case .unlabeled:
            if !note.isEmpty { return note }
            return tracks.isEmpty ? "No audio tracks" : "Audio without a language label"
        }
    }
}

public struct AniListMatch: Codable, Hashable, Sendable {
    public var id: Int
    public var title: String
    public var romaji = ""
    public var english = ""
    public var malID: Int?
    public var year: Int?
    public var confidence: Double = 0
    public var manual = false
    public var note = ""
    public var airStatus: AirStatus?
    public var nextEpisode: Int?
    public var nextAiring: Date?
    /// AniList's average score, out of 100.
    public var score: Int?

    public init(id: Int, title: String) {
        self.id = id
        self.title = title
    }

    public var url: URL { URL(string: "https://anilist.co/anime/\(id)")! }
}

public enum AirStatus: String, Codable, Sendable, CaseIterable {
    case releasing = "RELEASING"
    case notYetReleased = "NOT_YET_RELEASED"
    case hiatus = "HIATUS"
    case finished = "FINISHED"
    case cancelled = "CANCELLED"

    public var label: String {
        switch self {
        case .releasing: return "Airing"
        case .notYetReleased: return "Not yet aired"
        case .hiatus: return "On hiatus"
        case .finished: return "Finished"
        case .cancelled: return "Cancelled"
        }
    }

    /// Airing, on hiatus, or not out yet: more episodes (and dub episodes) may still come.
    public var stillAiring: Bool { self == .releasing || self == .notYetReleased || self == .hiatus }
}

public struct AirInfo: Codable, Hashable, Sendable {
    public var status: AirStatus
    public var nextEpisode: Int?
    public var nextAiring: Date?

    public init(status: AirStatus, nextEpisode: Int? = nil, nextAiring: Date? = nil) {
        self.status = status
        self.nextEpisode = nextEpisode
        self.nextAiring = nextAiring
    }

    public init?(match: AniListMatch?) {
        guard let match, let status = match.airStatus else { return nil }
        self.init(status: status, nextEpisode: match.nextEpisode, nextAiring: match.nextAiring)
    }
}

/// How well liked a show is, out of 10.
public struct Rating: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable { case sonarr = "Sonarr", aniList = "AniList" }
    public var value: Double
    public var source: Source
    public var votes: Int?

    public init(value: Double, source: Source, votes: Int? = nil) {
        self.value = value
        self.source = source
        self.votes = votes
    }
}

public enum DubSource: String, Codable, Sendable {
    case aniList = "AniList cast list"
    case malDubs = "MAL-Dubs list"
    case files = "Your files"
}

public struct DubInfo: Codable, Hashable, Sendable {
    /// nil when it couldn't be checked.
    public var exists: Bool?
    public var sources: [DubSource] = []
    /// The MAL-Dubs list says the dub isn't complete yet.
    public var incomplete = false

    public init(exists: Bool?, sources: [DubSource] = [], incomplete: Bool = false) {
        self.exists = exists
        self.sources = sources
        self.incomplete = incomplete
    }
}

/// One season of one show: the unit that gets categorised.
public struct Season: Codable, Hashable, Sendable, Identifiable {
    public var seriesID: Int
    public var folderName: String
    public var showTitle: String
    public var slug: String
    public var showYear: Int?
    public var number: Int
    public var files: [EpisodeFile]
    public var category: SeasonGroup = .check
    public var match: AniListMatch?
    public var dub: DubInfo?
    public var notes: [String] = []
    public var lookedUp = false
    public var stopped = false
    public var air: AirInfo?
    public var sonarrRating: Rating?

    public init(seriesID: Int, folderName: String, showTitle: String, slug: String = "", showYear: Int? = nil,
                number: Int, files: [EpisodeFile] = []) {
        self.seriesID = seriesID
        self.folderName = folderName
        self.showTitle = showTitle
        self.slug = slug
        self.showYear = showYear
        self.number = number
        self.files = files
    }

    /// Also the key of manual matches; the same as the desktop app's.
    public var id: String { "\(folderName)|S\(number)" }
    public var name: String { seasonName(number) }
    public var displayTitle: String { "\(showTitle) - \(name)" }
    public var size: Int { files.reduce(0) { $0 + $1.size } }
    public func count(_ status: FileStatus) -> Int { files.lazy.filter { $0.status == status }.count }

    /// Sonarr's rating for the series, else AniList's average score for the season.
    public var rating: Rating? {
        sonarrRating ?? match?.score.map { Rating(value: Double($0) / 10, source: .aniList) }
    }

    /// The year the season started airing: AniList's for its match, else the show's from Sonarr.
    public var year: Int? { match?.year ?? showYear }

    /// Seasons in natural order, with Specials last.
    var sortKey: Int { number == 0 ? .max : number }
}

public func seasonName(_ number: Int) -> String { number == 0 ? "Specials" : "Season \(number)" }

public func plural(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }

/// "12.3 GB", "850 MB"; "-" when unknown.
public func sizeText(_ bytes: Int) -> String {
    guard bytes > 0 else { return "-" }
    let mb = Double(bytes) / 1_048_576
    return mb < 1024 ? String(format: "%.0f MB", mb) : String(format: "%.1f GB", mb / 1024)
}
