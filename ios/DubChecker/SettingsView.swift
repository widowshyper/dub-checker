import DubCheckerCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var settings = AppSettings()
    @State private var apiKey = ""
    @State private var testResult: (text: String, worked: Bool)?
    @State private var isTesting = false
    @State private var confirmsTags = false
    @State private var confirmsClear = false

    var body: some View {
        NavigationStack {
            Form {
                sonarr
                scanning
                sonarrTags
                if !model.choices.dismissed.isEmpty { dismissedShows }
                Section {
                    Button("Clear Saved Online Info") { model.clearOnlineAnswers() }
                    Button("Clear Results", role: .destructive) { confirmsClear = true }
                        .disabled(model.isScanning || model.library.isEmpty)
                } footer: {
                    Text("AniList's answers are kept for 30 days so rescans are quick. Clearing your results doesn't change "
                         + "anything in Sonarr.\n\nVersion \(version)")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                settings = model.settings
                apiKey = model.apiKey
            }
            .onDisappear { model.save(settings, apiKey: apiKey) }
            .confirmationDialog("Clear your scan results?", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("Clear Results", role: .destructive) { model.clearResults() }
            }
        }
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    private var sonarr: some View {
        Section {
            TextField("Address, e.g. http://192.168.1.20:8989", text: $settings.address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API key", text: $apiKey)
            Button {
                Task { await test() }
            } label: {
                HStack {
                    Text("Test Connection")
                    if isTesting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isTesting || settings.address.isEmpty || apiKey.isEmpty)
            if let testResult {
                Text(testResult.text).font(.subheadline).foregroundStyle(testResult.worked ? .green : .red)
            }
            Toggle("Only series of the Anime type", isOn: $settings.scan.animeOnly)
        } header: {
            Text("Sonarr")
        } footer: {
            Text("Use the address of the computer Sonarr runs on, not “localhost”. The API key is in Sonarr under Settings > "
                 + "General, and is kept in this device's Keychain. The first time, iOS asks to allow Dub Checker on your local "
                 + "network; allow it, then test again. Away from home, a VPN such as Tailscale reaches Sonarr too.")
        }
    }

    private var scanning: some View {
        Section {
            Picker("Air status from", selection: $settings.scan.airSource) {
                Text("Sonarr").tag(AirSource.sonarr)
                Text("AniList (slower)").tag(AirSource.aniList)
                Text("Off").tag(AirSource.off)
            }
            Toggle("AniList ratings when Sonarr has none", isOn: $settings.scan.aniListRatings)
            Stepper("Match confidence: \(settings.scan.confidenceThreshold)%", value: $settings.scan.confidenceThreshold,
                    in: 50...100, step: 5)
            Stepper(settings.scan.dubGraceDays == 0 ? "Dub delay: off" : "Dub delay: \(plural(settings.scan.dubGraceDays, "day"))",
                    value: $settings.scan.dubGraceDays, in: 0...90)
        } header: {
            Text("Scanning")
        } footer: {
            Text("AniList matches below the confidence go to Check Manually. An episode that aired within the dub delay counts as "
                 + "waiting for its dub, not missing it. Keep Dub Checker open while it scans.")
        }
    }

    private var sonarrTags: some View {
        Section {
            Toggle("Tag shows after every scan", isOn: $settings.tagAfterScan)
            Button("Tag Shows Now") { confirmsTags = true }
                .disabled(model.library.isEmpty || !model.isConfigured || model.isScanning || model.busy != nil)
                .confirmationDialog("Tag your shows in Sonarr?", isPresented: $confirmsTags, titleVisibility: .visible) {
                    Button("Tag Shows") {
                        model.tagShows()
                        dismiss()
                    }
                } message: {
                    Text("A show whose tag changes loses its old one. Your other Sonarr tags aren't touched.")
                }
        } header: {
            Text("Sonarr tags")
        } footer: {
            Text("Gives each show one of \(DubTag.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
    }

    private var dismissedShows: some View {
        Section("Dismissed shows") {
            ForEach(model.choices.dismissed.sorted { $0.value < $1.value }, id: \.key) { folder, title in
                HStack {
                    Text(title)
                    Spacer()
                    Button("Restore") { model.restore(folder) }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func test() async {
        isTesting = true
        defer { isTesting = false }
        do {
            testResult = (try await SonarrClient(address: settings.address, apiKey: apiKey).connectionSummary(), true)
        } catch {
            testResult = (error.localizedDescription, false)
        }
    }
}
