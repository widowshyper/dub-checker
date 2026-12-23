import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AirSource: String, Codable, Sendable, CaseIterable { case sonarr, aniList, off }

public struct ScanSettings: Codable, Equatable, Sendable {
    /// Only scan series set to the Anime type in Sonarr.
    public var animeOnly = true
    /// AniList matches below this go to Check Manually.
    public var confidenceThreshold = 80
    public var airSource = AirSource.sonarr
    /// Look up seasons Sonarr doesn't rate on AniList, for its score.
    public var aniListRatings = true
    /// A dub may follow the original by this many days (0 = off).
    public var dubGraceDays = 21

    public init() {}
}

public struct ScanProgress: Equatable, Sendable {
    public var step: String
    public var detail: String
    /// nil when there's no telling how long it takes.
    public var fraction: Double?

    public init(step: String, detail: String, fraction: Double? = nil) {
        self.step = step
        self.detail = detail
        self.fraction = fraction
    }
}

public enum ScanEvent: Sendable {
    case progress(ScanProgress)
    /// Seasons that are decided, or known better than before.
    case seasons([Season])
}

public struct ScanOutcome: Sendable {
    public var seasons: [Season] = []
    public var stopped = false
    public var warnings: [String] = []
    public var lookups = 0
}

/// The scan. Sonarr says which audio languages each file has; then online sources are asked only about seasons
/// that have no dual-audio file, as the others have already proven that a dub exists.
///
/// Cancel the task to stop. Once the groups are being decided, what's done so far is kept.
public struct LibraryScanner: Sendable {
    public typealias Emit = @Sendable (ScanEvent) -> Void

    let sonarr: SonarrClient
    let aniList: AniListClient
    let malDubsFile: URL
    let transport: HTTPTransport
    let settings: ScanSettings
    /// Season ID -> the AniList ID you chose for it.
    let manualMatches: [String: Int]

    public init(sonarr: SonarrClient, aniList: AniListClient, malDubsFile: URL, settings: ScanSettings,
                manualMatches: [String: Int], transport: HTTPTransport = URLSession.shared) {
        self.sonarr = sonarr
        self.aniList = aniList
        self.malDubsFile = malDubsFile
        self.settings = settings
        self.manualMatches = manualMatches
        self.transport = transport
    }

    /// `only` limits the scan to these shows, by folder name.
    public func run(only: Set<String>? = nil, emit: @escaping Emit) async throws -> ScanOutcome {
        await aniList.startScan()
        var outcome = ScanOutcome()
        var (series, seasons) = try await collect(only: only, emit: emit)

        if settings.airSource == .sonarr {
            emit(.progress(.init(step: "Reading your library from Sonarr", detail: "Checking which shows are still airing")))
            do {
                let now = Date()
                let air = SonarrAirStatus(upcoming: try await sonarr.calendar(from: now, to: now + 120 * 86400))
                for i in seasons.indices {
                    if let show = series[seasons[i].seriesID] { seasons[i].air = air.air(show, season: seasons[i].number) }
                }
            } catch let error as UserFacingError {
                outcome.warnings.append("Couldn't get air status from Sonarr: \(error.message)")
            }
        }
        series = [:]

        // Everything your files decide appears at once.
        var pending: [Int] = []
        for i in seasons.indices {
            if needsLookup(seasons[i].files) || manualMatches[seasons[i].id] != nil {
                pending.append(i)
            } else {
                seasons[i] = categorizeLocally(seasons[i])
            }
        }
        let waiting = Set(pending)
        emit(.seasons(seasons.indices.filter { !waiting.contains($0) }.map { seasons[$0] }))

        var undecided = pending[...]
        do {
            let matcher = Matcher(client: aniList, malDubs: pending.isEmpty ? MalDubs() : try await loadMalDubs(emit),
                                  threshold: Double(settings.confidenceThreshold))
            let step = "Checking online whether dubs exist"
            try await prefetch(matcher, pending.map { wanted(seasons[$0]) }, step: step, emit)
            for (done, i) in pending.enumerated() {
                emit(.progress(.init(step: step, detail: seasons[i].displayTitle,
                                     fraction: Double(done) / Double(pending.count))))
                seasons[i] = try await evaluate(seasons[i], matcher)
                undecided = pending[(done + 1)...]
                outcome.lookups += 1
                emit(.seasons([seasons[i]]))
            }
            outcome.lookups += try await addMatches(&seasons, matcher, emit)
            try await addAirDates(&seasons, emit)
        } catch is CancellationError {
            outcome.stopped = true
            for i in undecided { seasons[i] = stoppedResult(seasons[i]) }
        }
        outcome.seasons = seasons
        return outcome
    }

    /// Look one season up again, e.g. after choosing its AniList entry.
    public func recheck(_ season: Season) async throws -> Season {
        await aniList.startScan()
        let matcher = Matcher(client: aniList, malDubs: try await loadMalDubs { _ in },
                              threshold: Double(settings.confidenceThreshold))
        var fresh = season
        fresh.stopped = false
        return try await evaluate(fresh, matcher)
    }

    // MARK: Steps

    private func collect(only: Set<String>?, emit: Emit) async throws -> ([Int: SonarrSeries], [Season]) {
        let step = "Reading your library from Sonarr"
        emit(.progress(.init(step: step, detail: "Getting your series list")))
        let shows = try await sonarr.series()
            .filter { !settings.animeOnly || $0.type == "anime" }
            .filter { only?.contains($0.folderName) ?? true }
            .sorted { naturallyPrecedes($0.title, $1.title) }

        var files: [Int: [SonarrEpisodeFile]] = [:]
        try await withThrowingTaskGroup(of: (Int, [SonarrEpisodeFile]).self) { group in
            var queue = shows.makeIterator()
            func addNext() {
                guard let show = queue.next() else { return }
                group.addTask { (show.id, try await sonarr.episodeFiles(seriesID: show.id)) }
            }
            for _ in 0..<4 { addNext() }  // a few at a time, so a small server isn't swamped
            while let (id, found) = try await group.next() {
                files[id] = found
                emit(.progress(.init(step: step, detail: "\(files.count) of \(plural(shows.count, "show"))",
                                     fraction: Double(files.count) / Double(shows.count))))
                addNext()
            }
        }

        var seasons: [Season] = []
        for show in shows {
            for (number, found) in Dictionary(grouping: files[show.id] ?? [], by: \.seasonNumber) {
                var season = Season(seriesID: show.id, folderName: show.folderName, showTitle: stripIDTags(show.title),
                                    slug: show.slug, showYear: show.year, number: number)
                season.files = found.sorted { naturallyPrecedes($0.path, $1.path) }
                    .map { EpisodeFile(id: $0.id, path: $0.path, size: $0.size, tracks: $0.tracks) }
                season.sonarrRating = show.rating
                seasons.append(season)
            }
        }
        return (Dictionary(shows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), seasons)
    }

    private func loadMalDubs(_ emit: Emit) async throws -> MalDubs {
        emit(.progress(.init(step: "Checking online whether dubs exist", detail: "Getting the MAL-Dubs list")))
        return try await MalDubs.load(file: malDubsFile, transport: transport)
    }

    private func wanted(_ season: Season) -> Wanted {
        Wanted(title: season.showTitle, year: season.showYear, season: season.number, manualID: manualMatches[season.id])
    }

    private func prefetch(_ matcher: Matcher, _ wanted: [Wanted], step: String, _ emit: @escaping Emit) async throws {
        guard wanted.count > 1 else { return }
        do {
            try await matcher.prefetch(wanted) { emit(.progress(.init(step: step, detail: $0))) }
        } catch is UserFacingError {
            // The lookups one by one do the work instead.
        }
    }

    private func evaluate(_ season: Season, _ matcher: Matcher) async throws -> Season {
        let lookup: Lookup
        do {
            lookup = try await matcher.lookup(wanted(season))
        } catch let error as UserFacingError {
            lookup = Lookup(notes: [error.message])
        }
        var result = needsLookup(season.files)
            ? categorize(season, lookup: lookup, threshold: matcher.threshold)
            // Dual audio with a manual match: your files still decide, and the chosen entry is shown.
            : categorizeLocally(season, match: lookup.match, extraNotes: lookup.match == nil ? lookup.notes : [])
        if settings.airSource == .aniList { result.air = AirInfo(match: result.match) }
        return result
    }

    /// Seasons decided from your files alone skipped AniList. Look them up for their air status (when that comes
    /// from AniList) or their score (when Sonarr doesn't rate them). Their group doesn't change.
    private func addMatches(_ seasons: inout [Season], _ matcher: Matcher, _ emit: @escaping Emit) async throws -> Int {
        let withAir = settings.airSource == .aniList
        let todo = seasons.indices.filter { i in
            let season = seasons[i]
            return season.match == nil && !season.lookedUp
                && (withAir || (settings.aniListRatings && season.sonarrRating == nil))
        }.sorted { seasons[$0].category == .needsDub && seasons[$1].category != .needsDub }
        let step = withAir ? "Checking which shows are still airing" : "Getting ratings from AniList"
        try await prefetch(matcher, todo.map { wanted(seasons[$0]) }, step: step, emit)
        for (done, i) in todo.enumerated() {
            emit(.progress(.init(step: step, detail: seasons[i].displayTitle, fraction: Double(done) / Double(todo.count))))
            do {
                guard let match = try await matcher.lookup(wanted(seasons[i])).match else { continue }
                seasons[i].match = match
                if withAir { seasons[i].air = AirInfo(match: match) }
                emit(.seasons([seasons[i]]))
            } catch is UserFacingError {
                continue  // the season keeps its result, just without this
            }
        }
        return todo.count
    }

    /// When did the episodes still missing English first air? Recent ones may only be waiting for their dub (see
    /// `DubTiming`). Dates come from Sonarr, else from AniList's airing schedule.
    private func addAirDates(_ seasons: inout [Season], _ emit: Emit) async throws {
        guard settings.dubGraceDays > 0 else { return }
        let todo = seasons.indices.filter { seasons[$0].category == .needsDub && seasons[$0].count(.originalOnly) > 0 }
        var bySeries: [Int: [Int: Date]] = [:]
        for (done, i) in todo.enumerated() {
            let season = seasons[i]
            emit(.progress(.init(step: "Checking when the newest episodes aired", detail: season.displayTitle,
                                 fraction: Double(done) / Double(todo.count))))
            let waiting = season.files.indices.filter { season.files[$0].status == .originalOnly }
            if bySeries[season.seriesID] == nil {
                bySeries[season.seriesID] = [:]
                do {
                    for episode in try await sonarr.episodes(seriesID: season.seriesID) {
                        // A file holding several episodes gets the latest of them.
                        guard let file = episode.episodeFileId, file > 0, let date = sonarrDate(episode.airDateUtc) else { continue }
                        bySeries[season.seriesID]![file] = max(date, bySeries[season.seriesID]![file] ?? date)
                    }
                } catch is UserFacingError {}
            }
            var dates: [Int: Date] = [:]
            for index in waiting { dates[index] = bySeries[season.seriesID]?[season.files[index].id] }
            if dates.isEmpty, let match = season.match {
                do {
                    let schedule = try await aniList.airedEpisodes(match.id)
                    for index in waiting { dates[index] = episodeNumber(season.files[index].name).flatMap { schedule[$0] } }
                } catch is UserFacingError {}  // the season falls back to its airing pattern
            }
            guard !dates.isEmpty else { continue }
            for (index, date) in dates { seasons[i].files[index].airedAt = date }
            emit(.seasons([seasons[i]]))
        }
    }
}
