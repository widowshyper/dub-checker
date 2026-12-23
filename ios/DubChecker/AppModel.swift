import DubCheckerCore
import Foundation
import Observation
import UIKit

/// Something to tell the user, shown as an alert.
struct Notice: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

@MainActor @Observable
final class AppModel {
    var library: Library
    private(set) var settings: AppSettings
    private(set) var apiKey: String
    private(set) var choices: SavedChoices
    private(set) var lastScan: Date?

    /// Set while a scan is running.
    private(set) var progress: ScanProgress?
    /// Something else being done in Sonarr or on AniList, in words.
    private(set) var busy: String?
    var notice: Notice?

    @ObservationIgnored private var scanWork: Task<ScanOutcome, Error>?
    @ObservationIgnored private let aniList = AniListClient(cacheFolder: Storage.aniListCache)
    @ObservationIgnored private var isDemo = false

    var isScanning: Bool { progress != nil }
    var isConfigured: Bool { !settings.address.isEmpty && !apiKey.isEmpty }
    var sonarr: SonarrClient { SonarrClient(address: settings.address, apiKey: apiKey) }

    init() {
        let settings = Storage.load(AppSettings.self, "settings.json") ?? AppSettings()
        let results = Storage.load(SavedResults.self, "results.json") ?? SavedResults()
        let choices = Storage.load(SavedChoices.self, "choices.json") ?? SavedChoices()
        self.settings = settings
        self.choices = choices
        apiKey = Keychain.read()
        lastScan = results.date
        library = Library(seasons: results.seasons, dismissed: Set(choices.dismissed.keys), graceDays: settings.scan.dubGraceDays)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            isDemo = true
            library = Demo.library
            lastScan = .now
            self.settings.address = "http://192.168.1.20:8989"
            apiKey = "demo"
        }
        #endif
        let aniList = aniList
        Task.detached(priority: .background) { await aniList.removeExpiredAnswers() }
    }

    // MARK: Saving

    func saveResults() {
        if isDemo { return }
        Storage.save(SavedResults(seasons: Array(library.seasons.values), date: lastScan), "results.json")
    }

    private func saveChoices() {
        library.dismissed = Set(choices.dismissed.keys)
        if !isDemo { Storage.save(choices, "choices.json") }
    }

    func save(_ new: AppSettings, apiKey newKey: String) {
        let newKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if newKey != apiKey {
            apiKey = newKey
            if !isDemo && !Keychain.save(newKey) {
                notice = Notice(title: "Couldn't save the API key",
                                message: "It works until Dub Checker is closed. Enter it again in Settings to retry.")
            }
        }
        if new != settings {
            settings = new
            library.refreshTimings(graceDays: new.scan.dubGraceDays)
            if !isDemo { Storage.save(new, "settings.json") }
        }
    }

    // MARK: Scanning

    private func makeScanner() -> LibraryScanner {
        LibraryScanner(sonarr: sonarr, aniList: aniList, malDubsFile: Storage.malDubs, settings: settings.scan,
                manualMatches: choices.manualMatches)
    }

    /// Scan every show, or only the ones in a list.
    func scan(_ tab: ShowList = .all) {
        guard isConfigured, !isScanning, busy == nil else { return }
        let only = tab == .all ? nil : library.folders(in: tab)
        if only?.isEmpty == true { return }
        let scanner = makeScanner()
        let (events, feed) = AsyncStream.makeStream(of: ScanEvent.self)
        progress = ScanProgress(step: "Starting", detail: "", fraction: nil)
        let work = Task.detached {
            defer { feed.finish() }
            return try await scanner.run(only: only) { feed.yield($0) }
        }
        scanWork = work
        Task {
            // Scanning needs the app open: iOS pauses apps soon after you leave them.
            UIApplication.shared.isIdleTimerDisabled = true
            let background = BackgroundTime()
            for await event in events {
                switch event {
                case .progress(let now): progress = now
                case .seasons(let seasons): library.update(seasons)
                }
            }
            await finishScan(work, only: only)
            background.end()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func stopScan() { scanWork?.cancel() }

    private func finishScan(_ work: Task<ScanOutcome, Error>, only: Set<String>?) async {
        scanWork = nil
        defer { progress = nil }
        let outcome: ScanOutcome
        do {
            outcome = try await work.value
        } catch is CancellationError {
            return  // stopped before anything was found
        } catch {
            notice = Notice(title: "Couldn't scan", message: error.localizedDescription)
            return
        }
        library.finish(outcome, only: only)
        if !outcome.stopped && only == nil { lastScan = .now }
        saveResults()
        var messages = outcome.warnings
        if settings.tagAfterScan && !outcome.stopped {
            progress = ScanProgress(step: "Tagging your shows in Sonarr", detail: "", fraction: nil)
            do {
                _ = try await sonarr.applyDubTags(library.dubTags())
            } catch {
                messages.append("Couldn't tag shows in Sonarr: \(error.localizedDescription)")
            }
        }
        if !messages.isEmpty { notice = Notice(title: "Scan finished", message: messages.joined(separator: "\n\n")) }
    }

    // MARK: Actions

    /// Do something online, showing `doing` meanwhile and what came of it afterwards.
    private func perform(_ doing: String, done: String, failed: String, _ action: @escaping () async throws -> String?) {
        guard busy == nil, !isScanning else { return }
        busy = doing
        Task {
            defer { busy = nil }
            do {
                if let message = try await action() { notice = Notice(title: done, message: message) }
            } catch {
                notice = Notice(title: failed, message: error.localizedDescription)
            }
        }
    }

    /// Ask Sonarr to look for new releases of the episodes that only have this audio.
    func searchReplacements(_ seasons: [Season], for status: FileStatus) {
        let affected = seasons.filter { $0.count(status) > 0 }
        guard let first = affected.first else { return }
        let files = Set(affected.flatMap { $0.files.filter { $0.status == status }.map(\.id) })
        let sonarr = sonarr
        perform("Asking Sonarr to search", done: "Search started", failed: "Couldn't ask Sonarr to search") {
            try await sonarr.searchForReplacements(show: first.showTitle, seriesID: first.seriesID,
                                                   seasons: affected.map(\.number), fileIDs: files)
        }
    }

    /// Delete a show, or these seasons of it, from Sonarr and its disk.
    func delete(_ seasons: [Season], action: SonarrClient.DeleteAction) {
        guard let first = seasons.first else { return }
        let all = library.show(first.folderName)
        let whole = seasons.count == all.count
        let gone = action == .show ? all : seasons
        let sonarr = sonarr
        perform("Deleting in Sonarr", done: "Deleted", failed: "Couldn't delete in Sonarr") { [self] in
            let freed = try await sonarr.delete(seriesID: first.seriesID, seasons: Set(seasons.map(\.number)),
                                                wholeShow: whole, action: action)
            library.remove(gone.map(\.id))
            saveResults()
            return "\(first.showTitle): freed \(sizeText(freed))."
        }
    }

    func tagShows() {
        let tags = library.dubTags()
        let sonarr = sonarr
        perform("Tagging your shows in Sonarr", done: "Shows tagged", failed: "Couldn't tag shows in Sonarr") {
            try await sonarr.applyDubTags(tags)
        }
    }

    func searchAniList(_ text: String) async throws -> [Media] { try await aniList.search(text) }

    /// Choose the AniList entry of a season, or nil to match it automatically again.
    func setMatch(_ season: Season, to id: Int?) {
        guard busy == nil, !isScanning else { return }
        choices.manualMatches[season.id] = id
        saveChoices()
        let scanner = makeScanner()
        perform("Checking \(season.displayTitle)", done: "", failed: "Couldn't check this season") { [self] in
            library.update([try await scanner.recheck(season)])
            saveResults()
            return nil
        }
    }

    func hasManualMatch(_ season: Season) -> Bool { choices.manualMatches[season.id] != nil }

    func dismiss(_ folder: String, title: String) {
        choices.dismissed[folder] = title
        saveChoices()
    }

    func restore(_ folder: String) {
        choices.dismissed[folder] = nil
        saveChoices()
    }

    func clearOnlineAnswers() { Task { await aniList.clearCache() } }

    func clearResults() {
        library = Library(dismissed: library.dismissed, graceDays: library.graceDays)
        lastScan = nil
        saveResults()
    }
}

/// Asks iOS for a little more time when the app is left during a scan, so a short one can finish.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Scan") { [weak self] in self?.end() } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
