import XCTest
@testable import DubCheckerCore

/// The rules have to give the same answers as the desktop app's (see make_golden.py).
final class GoldenTests: XCTestCase {
    private static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "golden", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    private func rows(_ name: String) -> [[Any]] { Self.golden[name] as! [[Any]] }
    private func cases(_ name: String) -> [[String: Any]] { Self.golden[name] as! [[String: Any]] }

    private func checkText(_ name: String, _ rule: (String) -> String) {
        XCTAssertFalse(rows(name).isEmpty)
        for row in rows(name) { XCTAssertEqual(rule(row[0] as! String), row[1] as? String, "\(name): \(row[0])") }
    }

    func testText() {
        checkText("normalise", normalise)
        checkText("stripIDTags", stripIDTags)
        checkText("shortTitle", shortTitle)
        checkText("languages") { classifyLanguage($0).rawValue }
    }

    func testScores() {
        for row in rows("scores") {
            let media = Media(id: 1, title: .init(romaji: row[1] as? String))
            XCTAssertEqual(titleScore(row[0] as! String, media), (row[2] as! NSNumber).doubleValue, accuracy: 1e-6,
                           "\(row[0]) / \(row[1])")
        }
    }

    func testSeasonMarkers() {
        for row in rows("seasonMarkers") {
            let title = row[0] as! String, n = row[1] as! Int
            XCTAssertEqual(hasSeasonMarker(title, n), row[2] as! Bool, "\(title), \(n)")
            XCTAssertEqual(stripSeasonMarker(title, n), row[3] as! String, "\(title), \(n)")
        }
    }

    func testAniListIDs() {
        for row in rows("aniListIDs") { XCTAssertEqual(parseAniListID(row[0] as! String), row[1] as? Int, "\(row[0])") }
    }

    func testNyaaSearches() {
        for row in rows("nyaa") {
            let mine = URLComponents(url: nyaaSearchURL(row[0] as! String), resolvingAgainstBaseURL: false)!.queryItems
            let wanted = URLComponents(string: (row[1] as! String).replacingOccurrences(of: "+", with: "%20"))!.queryItems
            XCTAssertEqual(mine, wanted)
        }
    }

    private let categoryNames: [String: SeasonGroup] =
        ["NEEDS_DUB": .needsDub, "NO_DUB": .noDub, "FULLY_DUBBED": .fullyDubbed, "CHECK": .check]

    func testCategories() {
        let malDubs: [String: MalDubs.Status] = ["dubbed": .dubbed, "incomplete": .incomplete, "not_listed": .notListed]
        for row in cases("categories") {
            let season = makeSeason(row["files"] as! String)
            var match: AniListMatch?
            if let confidence = (row["confidence"] as? NSNumber)?.doubleValue {
                match = AniListMatch(id: 1, title: "Show")
                match!.confidence = confidence
            }
            let lookup = Lookup(match: match, englishCast: row["cast"] as? Bool,
                                malDubs: (row["mal"] as? String).flatMap { malDubs[$0] }, notes: ["A note"])
            let result = needsLookup(season.files) ? categorize(season, lookup: lookup, threshold: 80)
                                                   : categorizeLocally(season)
            XCTAssertEqual(result.category, categoryNames[row["category"] as! String], "\(row)")
            XCTAssertEqual(result.dub?.exists, row["exists"] as? Bool, "\(row)")
            XCTAssertEqual(result.dub?.sources.map(\.rawValue), row["sources"] as? [String], "\(row)")
            XCTAssertEqual(result.notes, row["notes"] as? [String], "\(row)")
            XCTAssertEqual(DubTag.tag(for: [result], graceDays: 0)?.rawValue, row["tag"] as? String, "\(row)")
        }
    }

    func testDubTiming() {
        let now = Date(timeIntervalSince1970: Double(Self.golden["now"] as! Int))
        for row in cases("timings") {
            var season = makeSeason(row["files"] as! String)
            for (i, aired) in ((row["aired"] as? [Any]) ?? []).enumerated() {
                season.files[i].airedAt = (aired as? Int).map { Date(timeIntervalSince1970: Double($0)) }
            }
            season = categorizeLocally(season)
            season.air = (row["air"] as? String).flatMap(AirStatus.init).map { AirInfo(status: $0) }
            let grace = row["grace"] as! Int
            let timing = DubTiming(season, graceDays: grace, now: now)
            XCTAssertEqual(timing.coming, row["coming"] as! Bool, "\(row)")
            XCTAssertEqual(timing.expected.map { Int($0.timeIntervalSince1970) }, row["expected"] as? Int, "\(row)")
            XCTAssertEqual(timing.pending.sorted(), row["pending"] as! [Int], "\(row)")
            XCTAssertEqual(DubTag.tag(for: [season], graceDays: grace, now: now)?.rawValue, row["tag"] as? String, "\(row)")
        }
    }
}

/// A season from one letter per episode: d(ual), o(riginal), e(nglish), u(nlabeled), k(orean).
func makeSeason(_ code: String, folder: String = "Show", series: Int = 1, number: Int = 1) -> Season {
    let languages: [Character: [String]] = ["d": ["jpn", "eng"], "o": ["jpn"], "e": ["eng"], "u": [""], "k": ["kor"]]
    let files = code.enumerated().map { i, letter in
        EpisodeFile(id: series * 1000 + number * 100 + i, path: "/tv/\(folder)/\(folder) - S0\(number)E0\(i + 1).mkv", size: 10,
                    tracks: languages[letter]!.map { AudioTrack(language: $0) })
    }
    return Season(seriesID: series, folderName: folder, showTitle: folder, number: number, files: files)
}
