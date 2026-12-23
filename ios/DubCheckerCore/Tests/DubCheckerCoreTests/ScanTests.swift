import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DubCheckerCore

final class ScanTests: XCTestCase {
    private var servers: FakeServers!
    private var folder: URL!
    private var settings = ScanSettings()
    private var manual: [String: Int] = [:]
    private let slept = Slept()

    actor Slept {
        var total = 0.0
        func add(_ seconds: Double) { total += seconds }
    }

    override func setUp() {
        servers = FakeServers()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func client() -> SonarrClient { SonarrClient(address: "nas:8989/", apiKey: " key ", transport: servers) }

    private func scanner() -> LibraryScanner {
        let slept = slept
        let aniList = AniListClient(cacheFolder: folder.appendingPathComponent("anilist"), transport: servers) { await slept.add($0) }
        return LibraryScanner(sonarr: client(), aniList: aniList, malDubsFile: folder.appendingPathComponent("dubs.json"),
                       settings: settings, manualMatches: manual, transport: servers)
    }

    private func scan(only: Set<String>? = nil) async throws -> [String: Season] {
        let outcome = try await scanner().run(only: only) { _ in }
        XCTAssertFalse(outcome.stopped)
        return Dictionary(uniqueKeysWithValues: outcome.seasons.map { ($0.id, $0) })
    }

    func testEveryGroup() async throws {
        servers.addShow(1, "Dualish", rating: 8.5, seasons: [1: "ddo"])
        servers.addShow(2, "Finished", rating: 8, seasons: [1: "dd"])
        servers.addShow(3, "Castaway", rating: 8, seasons: [1: "oo"])
        servers.addShow(4, "Listed", rating: 8, seasons: [1: "oo"])
        servers.addShow(5, "Undubbed", rating: 8, seasons: [1: "oo"])
        servers.addShow(6, "Mystery", rating: 8, seasons: [1: "oo"])
        servers.addShow(7, "Unanalysed", rating: 8, seasons: [1: "d?"])
        servers.addShow(8, "Cartoon", type: "standard", seasons: [1: "e"])
        servers.addMedia(30, "Castaway", dubbed: true)
        servers.addMedia(40, "Listed", dubbed: false, malID: 900)
        servers.addMedia(50, "Undubbed", dubbed: false)
        let results = try await scan()
        XCTAssertEqual(results.mapValues(\.category), [
            "Dualish|S1": .needsDub, "Finished|S1": .fullyDubbed, "Castaway|S1": .needsDub, "Listed|S1": .needsDub,
            "Undubbed|S1": .noDub, "Mystery|S1": .check, "Unanalysed|S1": .check])
        XCTAssertEqual(results["Listed|S1"]?.dub?.sources, [.malDubs])
        XCTAssertEqual(results["Castaway|S1"]?.match?.id, 30)
        XCTAssertEqual(results["Dualish|S1"]?.rating, Rating(value: 8.5, source: .sonarr, votes: 100))
        XCTAssertEqual(results["Dualish|S1"]?.files.map(\.name).first, "Dualish - S01E01.mkv")
        XCTAssertEqual(results["Dualish|S1"]?.files.first?.tracks.first?.channels, "5.1")
        XCTAssertNil(results["Dualish|S1"]?.match, "decided from the files, and Sonarr rates it")
        XCTAssertEqual(results["Unanalysed|S1"]?.files.last?.statusText, "Sonarr hasn't analysed this file yet")
    }

    func testLaterSeasonsFollowTheSequelList() async throws {
        servers.addShow(1, "Titan", rating: 8, seasons: [0: "o", 1: "oo", 2: "oo", 3: "oo"])
        servers.addMedia(10, "Titan", dubbed: true, sequel: 11)
        servers.addMedia(11, "Titan Season 2", year: 2021, dubbed: true, sequel: 12)
        servers.addMedia(12, "Kyojin Final", year: 2022, dubbed: false)
        let results = try await scan()
        XCTAssertEqual(results["Titan|S2"]?.match?.id, 11)
        XCTAssertEqual(results["Titan|S3"]?.match?.id, 12)
        XCTAssertEqual(results["Titan|S3"]?.category, .noDub)
        XCTAssertTrue(results["Titan|S3"]!.notes.contains { $0.contains("sequel list") })
        XCTAssertEqual(results["Titan|S0"]?.category, .check)
    }

    func testRescanUsesSavedAnswers() async throws {
        for i in 1...12 {
            servers.addShow(i, "Alpha\(i)", rating: 8, seasons: [1: "o"])
            servers.addMedia(i + 100, "Alpha\(i)", dubbed: true)
        }
        _ = try await scan()
        let asked = servers.aniListRequests
        XCTAssertEqual(asked, 4, "2 batches of searches and 2 of details")
        _ = try await scan()
        XCTAssertEqual(servers.aniListRequests, asked)
    }

    func testAiringShowsAreAskedAboutAgain() async throws {
        servers.addMedia(1, "Now", dubbed: true, status: "RELEASING")
        servers.addMedia(2, "Then", dubbed: true)
        let cache = AniListCache(folder: folder.appendingPathComponent("anilist"))
        let aniList = scanner().aniList
        for id in [1, 2] {
            _ = try await aniList.details(id)
            var entry = cache.read(Media.self, "media:\(id)")!
            entry.savedAt = Date() - 86400
            let file = try FileManager.default.contentsOfDirectory(at: cache.folder, includingPropertiesForKeys: nil)
                .first { try String(contentsOf: $0, encoding: .utf8).contains("\"media:\(id)\"") }!
            try JSONEncoder().encode(entry).write(to: file)
        }
        let now = await aniList.savedDetails(1), then = await aniList.savedDetails(2)
        XCTAssertNil(now)
        XCTAssertNotNil(then)
    }

    func testManualMatch() async throws {
        servers.addShow(1, "Odd Name", rating: 8, seasons: [1: "oo"])
        servers.addMedia(77, "Something Else", dubbed: false)
        manual = ["Odd Name|S1": 77]
        let season = try await scan()["Odd Name|S1"]!
        XCTAssertEqual(season.category, .noDub)
        XCTAssertEqual(season.match?.manual, true)

        manual = [:]
        let automatic = try await scanner().recheck(season)
        XCTAssertEqual(automatic.category, .check)
        XCTAssertNil(automatic.match)
    }

    func testRecentEpisodesAreWaitingForTheirDub() async throws {
        let recent = sonarrDateText(Date() - 5 * 86400)
        servers.addShow(1, "Simuldub", rating: 8, status: "continuing", aired: recent, seasons: [1: "ddo"])
        servers.sonarr["/api/v3/calendar"] = [["id": 1, "seriesId": 1, "seasonNumber": 1, "episodeNumber": 4,
                                               "airDateUtc": sonarrDateText(Date() + 86400)] as [String: Any]]
        let season = try await scan()["Simuldub|S1"]!
        let library = Library(seasons: [season])
        XCTAssertEqual(library.group(season), .dubComing)
        XCTAssertEqual(season.air?.status, .releasing)
        XCTAssertEqual(season.air?.nextEpisode, 4)
        XCTAssertEqual(library.counts()[.needsDub], 0)
        XCTAssertEqual(library.counts()[.airing], 1)
        XCTAssertEqual(library.dubTags(), [1: .dubPending])
    }

    func testAniListForAirStatusAndRatings() async throws {
        settings.airSource = .aniList
        servers.addShow(1, "Rated", seasons: [1: "dd"])
        servers.addMedia(5, "Rated", dubbed: true, status: "RELEASING")
        let season = try await scan()["Rated|S1"]!
        XCTAssertEqual(season.category, .fullyDubbed)
        XCTAssertEqual(season.air?.status, .releasing)
        XCTAssertEqual(season.rating, Rating(value: 8.2, source: .aniList))
    }

    func testOnlySomeShows() async throws {
        servers.addShow(1, "One", rating: 8, seasons: [1: "d"])
        servers.addShow(2, "Two", rating: 8, seasons: [1: "d"])
        let results = try await scan(only: ["Two"])
        XCTAssertEqual(Array(results.keys), ["Two|S1"])
        XCTAssertFalse(servers.sent.contains { $0.path.hasPrefix("/api/v3/episodefile") && $0.path.hasSuffix("?1") })
    }

    func testAniListOffline() async throws {
        servers.addShow(1, "One", rating: 8, seasons: [1: "o"])
        servers.addShow(2, "Two", rating: 8, seasons: [1: "o"])
        servers.intercept = { request in
            if request.url?.host != "nas" { throw URLError(.notConnectedToInternet) }
            return nil
        }
        let results = try await scan()
        XCTAssertEqual(results["Two|S1"]?.category, .check)
        XCTAssertTrue(results["Two|S1"]!.notes.contains { $0.contains("Couldn't reach AniList") })
        XCTAssertEqual(servers.aniListRequests, 3, "it gives up on AniList for the rest of the scan")
    }

    func testAniListRateLimit() async throws {
        servers.addMedia(1, "One", dubbed: true)
        let asked = Counter()
        servers.intercept = { _ in asked.next() == 1 ? (429, [String: Any](), ["Retry-After": "30"]) : nil }
        let found = try await scanner().aniList.search("One")
        XCTAssertEqual(found.map(\.id), [1])
        let total = await slept.total
        XCTAssertGreaterThanOrEqual(total, 30)
    }

    func testStoppingKeepsWhatIsDone() async throws {
        for i in 1...3 { servers.addShow(i, "Show\(i)", rating: 8, seasons: [1: i == 1 ? "dd" : "oo"]) }
        servers.intercept = { request in
            if request.url?.host == "graphql.anilist.co" { throw CancellationError() }
            return nil
        }
        let outcome = try await scanner().run { _ in }
        XCTAssertTrue(outcome.stopped)
        XCTAssertEqual(outcome.seasons.filter(\.stopped).count, 2)

        var library = Library(seasons: [categorizeLocally(makeSeason("do", folder: "Show2", series: 2))])
        library.finish(outcome, only: nil)
        XCTAssertEqual(library.seasons["Show2|S1"]?.category, .needsDub, "an earlier result isn't lost")
        XCTAssertEqual(library.seasons.count, 3)
    }

    func testSonarrErrors() async throws {
        func message(_ status: Int, _ body: Any = [String: Any]()) async -> String {
            servers.intercept = { _ in (status, body, [:]) }
            do { _ = try await client().connectionSummary(); return "" } catch { return error.localizedDescription }
        }
        let rejected = await message(401), missing = await message(404), other = await message(200, ["a": 1])
        let broken = await message(500, ["message": "Disk  on fire"])
        XCTAssertTrue(rejected.contains("rejected the API key"))
        XCTAssertTrue(missing.contains("URL base"))
        XCTAssertTrue(other.contains("doesn't look like Sonarr"))
        XCTAssertTrue(broken.hasSuffix("(HTTP 500): Disk on fire"))
        do {
            _ = try await SonarrClient(address: "localhost:8989", apiKey: "k", transport: servers).connectionSummary()
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("means this device")) }
    }

    func testDroppedConnectionIsTriedAgain() async throws {
        servers.addShow(1, "One", seasons: [1: "d"])
        servers.sonarr["/api/v3/system/status"] = ["version": "4.0"]
        let asked = Counter()
        servers.intercept = { _ in
            if asked.next() == 1 { throw URLError(.networkConnectionLost) }
            return nil
        }
        let summary = try await client().connectionSummary()
        XCTAssertEqual(summary, "Connected to Sonarr 4.0. It has 1 series, 1 of them set to the Anime series type.")
    }

    // MARK: Actions

    private func writes() -> [String] { servers.sent.filter { $0.method != "GET" }.map { "\($0.method) \($0.path)" } }
    private func body(_ path: String) -> [String: Any] { servers.sent.last { $0.path == path && $0.method != "GET" }!.body }

    func testSearchForReplacements() async throws {
        servers.addShow(1, "One", seasons: [1: "doo"])
        _ = try await client().searchForReplacements(show: "One", seriesID: 1, seasons: [1], fileIDs: [1101, 1102])
        XCTAssertEqual(body("/api/v3/command")["name"] as? String, "EpisodeSearch")
        XCTAssertEqual(body("/api/v3/command")["episodeIds"] as? [Int], [51101, 51102])
        _ = try await client().searchForReplacements(show: "One", seriesID: 1, seasons: [1], fileIDs: [5])
        XCTAssertEqual(body("/api/v3/command")["name"] as? String, "SeasonSearch")
    }

    func testDeleting() async throws {
        servers.addShow(1, "One", seasons: [1: "dd", 2: "ooo"])
        let some = try await client().delete(seriesID: 1, seasons: [2], wholeShow: false, action: .files)
        XCTAssertEqual(some, 3_000_000)
        XCTAssertEqual(writes(), ["DELETE /api/v3/episodefile/bulk"])
        XCTAssertEqual(body("/api/v3/episodefile/bulk")["episodeFileIds"] as? [Int], [1200, 1201, 1202])

        try await client().delete(seriesID: 1, seasons: [2], wholeShow: false, action: .filesAndUnmonitor)
        XCTAssertEqual(writes().suffix(3), ["PUT /api/v3/episode/monitor", "PUT /api/v3/series/1", "DELETE /api/v3/episodefile/bulk"])
        let sent = body("/api/v3/series/1")
        XCTAssertEqual((sent["seasons"] as! [[String: Any]]).map { $0["monitored"] as! Bool }, [true, false])
        XCTAssertEqual(sent["monitored"] as? Bool, true)
        XCTAssertEqual(sent["qualityProfileId"] as? Int, 4, "the rest is sent back as it came")

        let all = try await client().delete(seriesID: 1, seasons: [], wholeShow: true, action: .show)
        XCTAssertEqual(all, 5_000_000)
        XCTAssertEqual(writes().last, "DELETE /api/v3/series/1")
    }

    func testTags() async throws {
        servers.addShow(1, "One", seasons: [1: "d"])
        servers.addShow(2, "Two", seasons: [1: "d"])
        servers.addShow(3, "Three", seasons: [1: "d"])
        servers.sonarr["/api/v3/tag"] = [["id": 5, "label": "no-dub"], ["id": 6, "label": "mine"]] as [[String: Any]]
        let text = try await client().applyDubTags([1: .dualAudio, 2: nil])
        XCTAssertEqual(text, "Sonarr tags: 1 dual-audio, 0 missing-dub, 0 no-dub, 0 english-only, 0 dub-pending (2 shows changed).")
        let edits = servers.sent.filter { $0.path == "/api/v3/series/editor" }.map(\.body)
        XCTAssertEqual(edits.map { $0["applyTags"] as! String }, ["add", "remove"])
        XCTAssertEqual(edits.map { $0["seriesIds"] as! [Int] }, [[1], [1, 2]], "a show that wasn't scanned is left alone")
        XCTAssertEqual(edits.map { $0["tags"] as! [Int] }, [[71], [5]])
    }

    // MARK: Library

    func testRows() {
        let seasons = [makeSeason("dd", folder: "Beta"), makeSeason("do", folder: "Beta", number: 2),
                       makeSeason("doo", folder: "alpha", series: 2), makeSeason("dd", folder: "Gamma", series: 3)]
            .map { categorizeLocally($0) }
        var library = Library(seasons: seasons)
        XCTAssertEqual(library.rows(in: .all).map(\.id), ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(library.rows(in: .needsDub).map { $0.seasons.map(\.number) }, [[1], [2]])
        XCTAssertEqual(library.rows(in: .needsDub, sort: .missing).map(\.id), ["alpha", "Beta"])
        XCTAssertEqual(library.rows(in: .all, search: "GAM").map(\.id), ["Gamma"])
        library.dismissed = ["alpha"]
        XCTAssertEqual(library.counts()[.needsDub], 1)

        var outcome = ScanOutcome()
        outcome.seasons = [seasons[0]]
        library.finish(outcome, only: ["Beta"])
        XCTAssertEqual(library.show("Beta").map(\.number), [1], "a season that's gone leaves the list")
        XCTAssertEqual(library.seasons.count, 3, "shows that weren't scanned stay")
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
