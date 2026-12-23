import DubCheckerCore
import SwiftUI

extension ShowList {
    var symbol: String {
        switch self {
        case .all: return "square.stack"
        case .needsDub: return "speaker.slash"
        case .dubComing: return "clock"
        case .noDub: return "nosign"
        case .fullyDubbed: return "checkmark.circle"
        case .check: return "questionmark.circle"
        case .englishOnly: return "speaker.wave.2"
        case .airing: return "antenna.radiowaves.left.and.right"
        }
    }

    var color: Color {
        switch self {
        case .all: return .accentColor
        case .needsDub: return .red
        case .dubComing: return .purple
        case .noDub: return .gray
        case .fullyDubbed: return .green
        case .check: return .orange
        case .englishOnly: return .blue
        case .airing: return .teal
        }
    }
}

extension FileStatus {
    var color: Color {
        switch self {
        case .dual: return .green
        case .originalOnly: return .red
        case .englishOnly: return .blue
        case .unlabeled: return .orange
        }
    }

    var name: String {
        switch self {
        case .dual: return "Dual audio"
        case .originalOnly: return "Original language only"
        case .englishOnly: return "English only"
        case .unlabeled: return "Unlabeled"
        }
    }
}

/// One coloured block per episode, like the desktop app's.
struct AudioBar: View {
    @Environment(AppModel.self) private var model
    let seasons: [Season]

    private var colors: [Color] {
        seasons.flatMap { season -> [Color] in
            let pending = model.library.timing(season).pending
            return season.files.enumerated().map { pending.contains($0) ? .purple : $1.status.color }
        }
    }

    private var summary: String {
        FileStatus.allCases.compactMap { status in
            let count = seasons.reduce(0) { $0 + $1.count(status) }
            return count == 0 ? nil : "\(count) \(status.name.lowercased())"
        }.joined(separator: ", ")
    }

    var body: some View {
        let colors = colors
        Canvas { context, size in
            // Neighbours of the same colour are drawn as one when there are too many to tell apart.
            let width = size.width / CGFloat(max(colors.count, 1))
            let gap: CGFloat = width >= 5 ? 1.5 : 0
            var start = 0
            while start < colors.count {
                var end = start + 1
                while gap == 0, end < colors.count, colors[end] == colors[start] { end += 1 }
                let block = CGRect(x: CGFloat(start) * width, y: 0, width: CGFloat(end - start) * width - gap, height: size.height)
                context.fill(Path(block), with: .color(colors[start]))
                start = end
            }
        }
        .frame(height: 7)
        .clipShape(.rect(cornerRadius: 2))
        .accessibilityElement()
        .accessibilityLabel("Episodes: \(summary)")
    }
}

struct GroupBadge: View {
    let tab: ShowList

    var body: some View {
        Text(tab.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tab.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tab.color.opacity(0.15), in: .capsule)
    }
}

/// What's going on right now, at the bottom of the lists.
struct ProgressPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let progress = model.progress {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.step).font(.subheadline.weight(.semibold))
                    if !progress.detail.isEmpty {
                        Text(progress.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let fraction = progress.fraction {
                        ProgressView(value: min(max(fraction, 0), 1))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Button("Stop", role: .cancel) { model.stopScan() }
                    .buttonStyle(.bordered)
            }
            .modifier(Panel())
        } else if let busy = model.busy {
            HStack(spacing: 12) {
                ProgressView()
                Text(busy).font(.subheadline)
                Spacer()
            }
            .modifier(Panel())
        }
    }

    private struct Panel: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding()
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }
}

func airText(_ air: AirInfo) -> String {
    guard let date = air.nextAiring else { return air.status.label }
    let episode = air.nextEpisode.map { "ep \($0)" } ?? "next episode"
    return "\(air.status.label), \(episode) \(date > .now ? "on" : "aired") \(shortDate(date))"
}
