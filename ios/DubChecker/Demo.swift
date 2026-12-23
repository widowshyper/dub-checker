#if DEBUG
import DubCheckerCore
import Foundation

/// Made-up results for screenshots and trying the screens without Sonarr: run with the argument `-demo`.
enum Demo {
    static let library = Library(seasons: [
        season(1, "Attack on Titan", 2013, 1, "dddddddddddd", .fullyDubbed, 8.9),
        season(1, "Attack on Titan", 2013, 2, "oooooooooooo", .needsDub, 8.9),
        season(2, "Frieren - Beyond Journey's End", 2023, 1, "ddddddddddddddddddddoooooooo", .needsDub, 9.0),
        season(3, "Link Click", 2021, 1, "dddddcccccc", .needsDub, 8.5),
        season(4, "Odd Taxi", 2021, 1, "ooooooooooooo", .needsDub, 8.3),
        season(5, "Spy x Family", 2022, 1, "dddddddddddd", .fullyDubbed, 8.3),
        season(5, "Spy x Family", 2022, 2, "ddddoooooooo", .needsDub, 8.3),
        season(6, "Dandadan", 2024, 1, "ddddddooo", .needsDub, 8.6, airing: true),
        season(7, "Cowboy Bebop", 1998, 1, "eeeeeeeeeeeeeeeeeeeeeeeeee", .fullyDubbed, 8.8),
        season(8, "Mononoke", 2007, 1, "oooooooooooo", .noDub, 8.4),
        season(9, "Kaiba", 2008, 1, "oooouuoooooo", .check, 8.0),
        season(10, "Vinland Saga", 2019, 1, "dddddddddddddddddddddddd", .fullyDubbed, 8.7),
    ])

    private static func season(_ series: Int, _ title: String, _ year: Int, _ number: Int, _ code: String,
                               _ category: SeasonGroup, _ rating: Double, airing: Bool = false) -> Season {
        let languages: [Character: [String]] = ["d": ["jpn", "eng"], "o": ["jpn"], "e": ["eng"], "u": [""], "c": ["chi"]]
        let files = code.enumerated().map { i, letter in
            var file = EpisodeFile(id: series * 1000 + number * 100 + i,
                                   path: "/tv/\(title)/\(title) - S0\(number)E\(String(format: "%02d", i + 1)).mkv",
                                   size: 1_150_000_000 + (i * 7919 % 13) * 21_000_000,
                                   tracks: languages[letter]!.enumerated().map {
                                       AudioTrack(language: $1, codec: $0 == 0 ? "AAC" : "", channels: $0 == 0 ? "2.0" : "")
                                   })
            if airing && letter == "o" { file.airedAt = .now - Double((9 - i) * 5) * 86400 }
            return file
        }
        var season = Season(seriesID: series, folderName: title, showTitle: title, slug: "demo", showYear: year,
                            number: number, files: files)
        season.category = category
        season.sonarrRating = Rating(value: rating, source: .sonarr, votes: 1200)
        season.air = airing ? AirInfo(status: .releasing, nextEpisode: 10, nextAiring: .now + 4 * 86400) : AirInfo(status: .finished)
        let missing = season.count(.originalOnly)
        if missing > 0 { season.notes = ["\(missing) of \(files.count) episodes only have \(code.contains("c") ? "Chinese" : "Japanese") audio"] }
        if category == .noDub { season.notes.append("No English dub found on AniList or the MAL-Dubs list") }
        if !code.contains("d") {
            season.match = AniListMatch(id: 1, title: number > 1 ? "\(title) Season \(number)" : title)
            season.match!.confidence = 100
        }
        season.dub = DubInfo(exists: category != .noDub, sources: category == .noDub ? [] : [code.contains("d") ? .files : .aniList])
        return season
    }
}
#endif
