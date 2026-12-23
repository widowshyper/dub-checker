import DubCheckerCore
import SwiftUI

/// Pick the right AniList entry for a season.
struct FixMatchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var results: [Media] = []
    @State private var problem: String?
    @State private var isSearching = false
    let season: Season

    init(season: Season) {
        self.season = season
        _text = State(initialValue: season.number > 1 ? "\(season.showTitle) \(season.name)" : season.showTitle)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Title, AniList link or ID", text: $text)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await search() } }
                } footer: {
                    Text("Search for the right entry, or paste its AniList link.")
                }
                if let id = parseAniListID(text) {
                    Button("Use AniList entry \(String(id))") { choose(id) }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                Section {
                    ForEach(results) { media in
                        Button { choose(media.id) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(media.name).foregroundStyle(Color.primary)
                                    Text(media.subtitle).font(.caption).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                if media.id == season.match?.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                if model.hasManualMatch(season) {
                    Section { Button("Match Automatically Again") { choose(nil) } }
                }
            }
            .overlay { if isSearching { ProgressView() } }
            .navigationTitle(season.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await search() }
        }
    }

    private func search() async {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, parseAniListID(text) == nil, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            results = try await model.searchAniList(text)
            problem = results.isEmpty ? "Nothing found. Try a shorter title." : nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func choose(_ id: Int?) {
        model.setMatch(season, to: id)
        dismiss()
    }
}

/// Choose how to delete a show or a season. Nothing is chosen for you.
struct DeleteView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var action: SonarrClient.DeleteAction?
    let seasons: [Season]

    private var all: [Season] { model.library.show(seasons[0].folderName) }
    private var isWhole: Bool { seasons.count == all.count }
    private var size: Int { (action == .show ? all : seasons).reduce(0) { $0 + $1.size } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    option(.show, "Delete the show entirely",
                           "Sonarr removes the whole show\(isWhole ? "" : " (every season, not just \(seasons[0].name))") and deletes its folder.")
                    option(.filesAndUnmonitor, "Delete the episodes and unmonitor",
                           "Sonarr deletes the episode files of \(target) and doesn't download them again. The show stays in Sonarr.")
                    option(.files, "Just delete the episodes",
                           "Sonarr deletes the episode files of \(target), and may download them again.")
                } header: {
                    Text(isWhole ? seasons[0].showTitle : seasons[0].displayTitle)
                } footer: {
                    Text(action == nil ? "Choose what to delete." : "This frees about \(sizeText(size)). Deleted files can't be brought back.")
                }
                Section {
                    Button("Delete", role: .destructive) {
                        if let action { model.delete(seasons, action: action) }
                        dismiss()
                    }
                    .disabled(action == nil)
                }
            }
            .navigationTitle("Delete from Sonarr")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private var target: String { isWhole ? "every season" : seasons[0].name }

    private func option(_ value: SonarrClient.DeleteAction, _ title: String, _ explanation: String) -> some View {
        Button { action = value } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    Text(explanation).font(.caption).foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: action == value ? "checkmark.circle.fill" : "circle")
            }
        }
        .accessibilityAddTraits(action == value ? .isSelected : [])
    }
}
