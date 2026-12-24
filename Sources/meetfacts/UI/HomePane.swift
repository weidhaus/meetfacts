import AppKit
import SwiftUI

/// Settings' first page: what Meetfacts is set to, and every other page one
/// click away. HoldFn's Home, in Meetfacts' words.
struct HomePane: View {
    /// What the page shows, read as it is made (`current`), or fixed in a
    /// snapshot.
    struct Status: Equatable {
        var speech: String
        var summaries: String
        var plan: String
        var destinations: Int

        @MainActor
        static func current() -> Status {
            let speech: String
            switch Config.transcriptionEngine() {
            case "parakeet-v2": speech = "Parakeet v2 · English"
            case "cohere-nano": speech = "Cohere 2 Nano · 14 languages"
            case "omlx": speech = "oMLX · " + (Config.transcriptionModel() ?? "Automatic")
            default: speech = "Parakeet v3 · 25 languages"
            }
            let summaries: String
            switch Config.summaryModelChoice() {
            case nil: summaries = "Automatic"
            case Summarizer.appleChoice?: summaries = "Apple Intelligence"
            case let name?: summaries = name
            }
            let plan: String
            switch LicenceCache.shared.entitlement() {
            case .pro: plan = "Meetfacts Pro"
            case .trial(let days): plan = "Pro trial · \(days) \(days == 1 ? "day" : "days") left"
            case .free: plan = RunPro.latched ? "Meetfacts Pro" : "Meetfacts Free"
            }
            return Status(
                speech: speech, summaries: summaries, plan: plan,
                destinations: Config.exportDestinations().filter(\.enabled).count)
        }
    }

    var status: Status = .current()
    let choose: (SettingsSheet.Tab) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    private static let icon = AppIcon.image(points: 56)

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            hero
            HStack(alignment: .top, spacing: Studio.Space.m) {
                fact("Transcripts", status.speech, symbol: "waveform", opens: .models)
                fact("Summaries", status.summaries, symbol: "sparkles", opens: .summaries)
                fact(
                    "Export", status.destinations == 0 ? "Stays on this Mac"
                        : "\(status.destinations) \(status.destinations == 1 ? "destination" : "destinations")",
                    symbol: "square.and.arrow.up", opens: .export)
                fact("Plan", status.plan, symbol: "key", opens: .licence)
            }
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                Text("Everything in Meetfacts")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Studio.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 230), spacing: Studio.Space.m, alignment: .top)],
                    alignment: .leading, spacing: Studio.Space.m
                ) {
                    ForEach(SettingsSheet.Tab.allCases.filter { $0 != .home }) { tile($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: Studio.Space.xl) {
            Image(nsImage: Self.icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                Text("Every meeting, written down.")
                    .font(.system(size: 26, weight: .bold))
                    .kerning(-0.4)
                    .foregroundStyle(Studio.textPrimary)
                Text("Record from the menu bar. Transcripts and summaries stay on this Mac.")
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Studio.Space.m)
            Button("Open Library") { SessionsWindowController.shared.show() }
                .controlSize(.large)
        }
        .padding(Studio.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(contrast)
    }

    /// One setting at a glance, which opens its page.
    private func fact(_ title: String, _ value: String, symbol: String, opens tab: SettingsSheet.Tab) -> some View {
        Button { choose(tab) } label: {
            HStack(alignment: .top, spacing: Studio.Space.m) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Studio.accentInk)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                    Text(value)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Studio.textPrimary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(Studio.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .card(contrast)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens \(tab.rawValue)")
    }

    /// A page, as a tile: its symbol, name and what it is for.
    private func tile(_ tab: SettingsSheet.Tab) -> some View {
        Button { choose(tab) } label: {
            HStack(alignment: .top, spacing: Studio.Space.m) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Studio.onAccentFill)
                    .frame(width: 32, height: 32)
                    .background(Studio.accentFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                    Text(tab.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(Studio.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .card(contrast)
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// A raised card, as Settings' sections are.
    func card(_ contrast: ColorSchemeContrast) -> some View {
        background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
            .raisedCardEdge(contrast)
    }
}
