import DubCheckerCore
import SwiftUI

struct ShowListView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sort") private var sort = ShowSort.name
    @State private var search = ""
    let tab: ShowList
    @Binding var selection: String?

    var body: some View {
        let rows = model.library.rows(in: tab, search: search, sort: sort)
        List(selection: $selection) {
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        ShowRowView(row: row, showsBadge: tab == .all || tab == .airing || tab == .englishOnly)
                            .tag(row.id)
                            .swipeActions {
                                Button("Dismiss", systemImage: "eye.slash") { model.dismiss(row.id, title: row.title) }
                                    .tint(.gray)
                            }
                    }
                } header: {
                    Text(tab.explanation).textCase(nil).font(.subheadline)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if rows.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Nothing here", systemImage: tab.symbol,
                                           description: Text(model.library.isEmpty ? ShowList.all.emptyText : tab.emptyText))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .searchable(text: $search, prompt: "Title or year")
        .navigationTitle(tab.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { ProgressPanel() }
        .toolbar {
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort by", selection: $sort) {
                    ForEach(ShowSort.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Button(tab == .all ? "Scan" : "Scan these shows", systemImage: "arrow.clockwise") { model.scan(tab) }
                .disabled(!model.isConfigured || model.isScanning || model.busy != nil || (tab != .all && rows.isEmpty))
        }
    }
}

struct ShowRowView: View {
    @Environment(AppModel.self) private var model
    let row: ShowRow
    /// In lists that cut across the groups, say which group the show is in.
    let showsBadge: Bool

    private var details: String {
        let episodes = row.seasons.reduce(0) { $0 + $1.files.count }
        var parts = [row.missing > 0 ? "\(row.missing) of \(plural(episodes, "episode")) missing English"
                                     : plural(episodes, "episode")]
        if row.allSeasons.count > 1 {
            parts.append(row.seasons.count == row.allSeasons.count ? plural(row.seasons.count, "season")
                                                                   : row.seasons.map(\.name).joined(separator: ", "))
        }
        parts.append(sizeText(row.size))
        return parts.joined(separator: " · ")
    }

    private var groups: [ShowList] {
        let found = Set(row.seasons.map(model.library.group))
        return ShowList.allCases.filter(found.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title).font(.headline)
                if let year = row.year { Text(String(year)).font(.subheadline).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if let rating = row.rating {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        .labelStyle(RatingLabel())
                        .accessibilityLabel("Rated \(String(format: "%.1f", rating)) out of 10")
                }
            }
            AudioBar(seasons: row.seasons)
            Text(details).font(.caption).foregroundStyle(.secondary)
            if showsBadge {
                HStack { ForEach(groups) { GroupBadge(tab: $0) } }
            }
        }
        .padding(.vertical, 4)
    }
}

struct RatingLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small).foregroundStyle(.yellow)
            configuration.title.monospacedDigit()
        }
        .font(.subheadline)
    }
}
