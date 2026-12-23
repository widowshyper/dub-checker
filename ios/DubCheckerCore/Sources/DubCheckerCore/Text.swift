import Foundation

// Text helpers. The rules here and in Matching.swift are ports of the desktop app's, and are tested against
// its answers (Tests/.../Fixtures/golden.json).

/// Shorthand for the regular expressions the rules are written in. The patterns are all constants.
struct Regex {
    private let regex: NSRegularExpression

    init(_ pattern: String) {
        regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private func range(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }

    func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: range(text)) != nil }

    /// The first match's first group.
    func capture(_ text: String) -> String? {
        guard let match = regex.firstMatch(in: text, range: range(text)),
              let group = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[group])
    }

    /// The part of the text before the first match, or all of it.
    func before(_ text: String) -> String {
        guard let match = regex.firstMatch(in: text, range: range(text)),
              let found = Range(match.range, in: text) else { return text }
        return String(text[..<found.lowerBound])
    }

    func replace(_ text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(in: text, range: range(text),
                                       withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var words: [String] { split(whereSeparator: \.isWhitespace).map(String.init) }
    var foldedCase: String { lowercased().replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ς", with: "σ") }
}

/// The last part of a path (a series folder or a file name), for either slash style.
func lastPathPart(_ path: String) -> String {
    String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "")
}

private let idTag = Regex(#"\s*[\[{(]\s*(?:tvdb|tmdb|imdb|tvdbid|tmdbid|imdbid|anidb|anilist|mal)(?:id)?\s*[-_=: ]\s*[^\]})]*[\]})]"#)
private let spaces = Regex(#"\s{2,}"#)

/// Remove Plex/Sonarr ID tags such as `{tvdb-123}`.
func stripIDTags(_ name: String) -> String { spaces.replace(idTag.replace(name, with: ""), with: " ").trimmed }

private func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
         .decimalNumber, .letterNumber, .otherNumber: return true
    default: return false
    }
}

/// Lower case, full-width letters made plain, and everything but letters and numbers turned into spaces.
func normalise(_ text: String) -> String {
    let plain = text.precomposedStringWithCompatibilityMapping.foldedCase
        .replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "×", with: " x ")
    var out = String.UnicodeScalarView()
    var gap = false
    for scalar in plain.unicodeScalars {
        if isWordScalar(scalar) {
            if gap && !out.isEmpty { out.append(" ") }
            gap = false
            out.append(scalar)
        } else {
            gap = true
        }
    }
    return String(out)
}

/// How alike two texts are, 0-100: twice their longest common subsequence over their total length.
/// (The same as rapidfuzz's `fuzz.ratio`, which the desktop app uses.)
func ratio(_ a: String, _ b: String) -> Double {
    let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
    guard !x.isEmpty || !y.isEmpty else { return 100 }
    var row = [Int](repeating: 0, count: y.count + 1)
    for scalar in x {
        var diagonal = 0
        for j in 0..<y.count {
            let above = row[j + 1]
            row[j + 1] = scalar == y[j] ? diagonal + 1 : max(above, row[j])
            diagonal = above
        }
    }
    return 200 * Double(row[y.count]) / Double(x.count + y.count)
}

func tokenSortRatio(_ a: String, _ b: String) -> Double {
    func sorted(_ text: String) -> String {
        text.words.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }.joined(separator: " ")
    }
    return ratio(sorted(a), sorted(b))
}

private let episodeCode = Regex(#"(?<![a-z0-9])s\d{1,2}[\s._-]?e(\d{1,4})(?![0-9])"#)

/// 5 for "Show - S02E05.mkv".
func episodeNumber(_ fileName: String) -> Int? { episodeCode.capture(fileName).flatMap { Int($0) } }

func naturallyPrecedes(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: [.numeric, .caseInsensitive]) == .orderedAscending
}

private let isoWithFraction: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()
private let iso = ISO8601DateFormatter()

/// Sonarr's "2026-10-03T15:30:00Z".
func sonarrDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    return iso.date(from: text) ?? isoWithFraction.date(from: text)
}

func sonarrDateText(_ date: Date) -> String { iso.string(from: date) }
