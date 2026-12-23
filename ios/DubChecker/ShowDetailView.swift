import DubCheckerCore
import SwiftUI

struct ShowDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var fixing: Season?
    @State private var deleting: Deletion?
    @State private var replacing: Replacement?
    let folder: String

    struct Deletion: Identifiable {
        let id = UUID()
        var seasons: [Season]
    }

    struct Replacement {
        var seasons: [Season]
        var status: FileStatus
        var count: Int { seasons.reduce(0) { $0 + $1.count(status) } }
    }

    private var isBusy: Bool { model.isScanning || model.busy != nil }

    var body: some View {
        let seasons = model.library.show(folder)
        if let first = seasons.first {
            List {
                summary(first, seasons)
                ForEach(seasons) { season in
                    SeasonSection(season: season, startsOpen: seasons.count == 1) { seasonMenu(season) }
                }
            }
            .navigationTitle(first.showTitle)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { ProgressPanel() }
            .toolbar {
                Menu("Actions", systemImage: "ellipsis.circle") { showMenu(first, seasons) }
            }
            .sheet(item: $fixing) { FixMatchView(season: $0) }
            .sheet(item: $deleting) { DeleteView(seasons: $0.seasons) }
            .confirmationDialog("Search for replacements?", isPresented: .init(get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
                                titleVisibility: .visible, presenting: replacing) { wanted in
                Button("Search for \(plural(wanted.count, "Episode"))") { model.searchReplacements(wanted.seasons, for: wanted.status) }
            } message: { wanted in
                Text("Sonarr replaces a file only when it finds a release it rates higher under your quality profile. To make it "
                     + "prefer \(wanted.status == .englishOnly ? "dual-audio" : "dual-audio or English") releases, give them a "
                     + "higher score with a custom format in Sonarr.")
            }
        }
    }

    private func summary(_ first: Season, _ seasons: [Season]) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(first.showTitle).font(.title2.bold())
                AudioBar(seasons: seasons)
                if let rating = first.rating {
                    let from = rating.source == .sonarr ? "Sonarr" : "AniList"
                    Label("\(String(format: "%.1f", rating.value)) from \(from)", systemImage: "star.fill").labelStyle(RatingLabel())
                }
                Text([first.showYear.map(String.init), plural(seasons.count, "season"),
                      sizeText(seasons.reduce(0) { $0 + $1.size })].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: Menus

    @ViewBuilder
    private func replacementButtons(_ seasons: [Season]) -> some View {
        if seasons.contains(where: { $0.count(.originalOnly) > 0 }) {
            Button("Search for English Audio", systemImage: "magnifyingglass") {
                replacing = Replacement(seasons: seasons, status: .originalOnly)
            }
            .disabled(isBusy)
        }
        if seasons.contains(where: { $0.count(.englishOnly) > 0 }) {
            Button("Search for Dual Audio", systemImage: "magnifyingglass") {
                replacing = Replacement(seasons: seasons, status: .englishOnly)
            }
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private func showMenu(_ first: Season, _ seasons: [Season]) -> some View {
        Section("Sonarr") {
            replacementButtons(seasons)
            if let url = model.sonarr.pageURL(for: first) {
                Button("Open in Sonarr", systemImage: "safari") { openURL(url) }
            }
        }
        Section {
            ForEach(searchNames(first, seasons), id: \.self) { name in
                Button("Nyaa: \(name)", systemImage: "globe") { openURL(nyaaSearchURL(name)) }
            }
        }
        Section {
            Button("Dismiss Show", systemImage: "eye.slash") { model.dismiss(folder, title: first.showTitle) }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = Deletion(seasons: seasons) }
                .disabled(isBusy)
        }
    }

    @ViewBuilder
    private func seasonMenu(_ season: Season) -> some View {
        replacementButtons([season])
        Button("Fix Match…", systemImage: "wand.and.stars") { fixing = season }.disabled(isBusy)
        if let match = season.match {
            Button("Open on AniList", systemImage: "safari") { openURL(match.url) }
        }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = Deletion(seasons: [season]) }
            .disabled(isBusy)
    }

    /// The show's name, then AniList's romaji title if it's another one, as releases are often named with that.
    private func searchNames(_ first: Season, _ seasons: [Season]) -> [String] {
        let romaji = seasons.compactMap(\.match?.romaji).first { !$0.isEmpty }
        guard let romaji, romaji.caseInsensitiveCompare(first.showTitle) != .orderedSame else { return [first.showTitle] }
        return [first.showTitle, romaji]
    }
}

private struct SeasonSection<Actions: View>: View {
    @Environment(AppModel.self) private var model
    @State private var isOpen: Bool
    let season: Season
    let actions: Actions

    init(season: Season, startsOpen: Bool, @ViewBuilder actions: () -> Actions) {
        self.season = season
        self.actions = actions()
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        let timing = model.library.timing(season)
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    GroupBadge(tab: model.library.group(season))
                    Spacer()
                    Text(sizeText(season.size)).font(.subheadline).foregroundStyle(.secondary)
                }
                AudioBar(seasons: [season])
                ForEach((timing.coming ? [timing.note] : []) + season.notes, id: \.self) { note in
                    Text(note).font(.subheadline)
                }
            }
            .padding(.vertical, 4)
            if let match = season.match {
                LabeledContent("AniList") {
                    VStack(alignment: .trailing) {
                        Text(match.title).multilineTextAlignment(.trailing)
                        Text(match.manual ? "Your pick" : "\(Int(match.confidence.rounded()))% match").font(.caption)
                    }
                }
            }
            if let dub = season.dub, dub.exists == true {
                LabeledContent("Dub confirmed by", value: dub.sources.map(\.rawValue).joined(separator: ", "))
            }
            if let air = season.air { LabeledContent("Air status", value: airText(air)) }
            DisclosureGroup("Episodes (\(season.files.count))", isExpanded: $isOpen) {
                ForEach(Array(season.files.enumerated()), id: \.element.id) { index, file in
                    EpisodeRow(file: file, isPending: timing.pending.contains(index))
                }
            }
        } header: {
            HStack {
                Text(season.name).font(.headline).foregroundStyle(.primary)
                Spacer()
                Menu { actions } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).accessibilityLabel("Actions for \(season.name)")
                }
            }
            .textCase(nil)
        }
    }
}

private struct EpisodeRow: View {
    let file: EpisodeFile
    let isPending: Bool

    private var tracks: String {
        file.tracks.enumerated().map { index, track in
            let name = track.lang == .unknown ? (track.language.isEmpty ? "No label" : track.language) : track.lang.rawValue
            return ([name] + [track.codec, track.channels].filter { !$0.isEmpty }).joined(separator: " ")
        }.joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(isPending ? .purple : file.status.color)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.label).font(.subheadline)
                Text(file.statusText + (isPending ? ", dub on its way" : ""))
                    .font(.caption).foregroundStyle(isPending ? .purple : file.status.color)
                if !tracks.isEmpty { Text(tracks).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(sizeText(file.size)).font(.caption).foregroundStyle(.secondary)
        }
    }
}
