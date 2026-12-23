import DubCheckerCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab: ShowList?
    @State private var show: String?
    @State private var showsSettings = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView(tab: $tab, showsSettings: $showsSettings)
        } content: {
            if let tab {
                ShowListView(tab: tab, selection: $show)
            } else {
                ContentUnavailableView("Choose a list", systemImage: "sidebar.left")
            }
        } detail: {
            if let show, !model.library.show(show).isEmpty {
                ShowDetailView(folder: show).id(show)
            } else {
                ContentUnavailableView("Choose a show", systemImage: "play.rectangle.on.rectangle")
            }
        }
        .onChange(of: tab) { show = nil }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .alert(model.notice?.title ?? "", isPresented: .init(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
               presenting: model.notice) { _ in
            Button("OK") {}
        } message: { Text($0.message) }
        .onAppear {
            if tab == nil && sizeClass == .regular { tab = .needsDub }  // there's room for a list beside the sidebar
            #if DEBUG
            if let name = UserDefaults.standard.string(forKey: "demoTab") { tab = ShowList(rawValue: name) }
            if let name = UserDefaults.standard.string(forKey: "demoShow") {
                Task { show = name }  // after the list has appeared, as changing it clears the show
            }
            if UserDefaults.standard.bool(forKey: "demoSettings") { showsSettings = true }
            #endif
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var tab: ShowList?
    @Binding var showsSettings: Bool

    var body: some View {
        let counts = model.library.counts()
        List(selection: $tab) {
            if !model.isConfigured {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect to Sonarr").font(.headline)
                        Text("Dub Checker asks your Sonarr server which audio languages your episodes have, then checks "
                             + "online which shows have an English dub.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Set Up Sonarr") { showsSettings = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 6)
                }
            }
            Section {
                ForEach(ShowList.allCases) { tab in
                    Label { Text(tab.title) } icon: { Image(systemName: tab.symbol).foregroundStyle(tab.color) }
                        .badge(Text((counts[tab] ?? 0).formatted()))
                        .tag(tab)
                }
            } header: {
                Text("Library")
            } footer: {
                if let date = model.lastScan {
                    Text("Last full scan \(date.formatted(.relative(presentation: .named)))")
                }
            }
            Section("Audio bar colours") {
                ForEach(FileStatus.allCases, id: \.self) { legend($0.name, $0.color) }
                legend("Dub on its way", .purple)
            }
        }
        .navigationTitle("Dub Checker")
        .safeAreaInset(edge: .bottom) { ProgressPanel() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Scan", systemImage: "arrow.clockwise") { model.scan() }
                    .disabled(!model.isConfigured || model.isScanning || model.busy != nil)
            }
        }
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        Label { Text(name).font(.subheadline).foregroundStyle(.secondary) } icon: {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 12)
        }
        .selectionDisabled()
    }
}
