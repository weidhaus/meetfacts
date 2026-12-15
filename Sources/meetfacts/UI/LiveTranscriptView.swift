import SwiftUI

/// The recording running now, as it is said: who spoke, Me or Them, and
/// their words, the newest few seconds in the secondary ink while they may
/// still change. In place of "Recording…" on the session's page.
struct LiveTranscriptView: View {
    let live: LiveTranscript

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if live.turns.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text(emptyTitle).font(.title2.weight(.semibold))
                    } icon: {
                        Image(systemName: "waveform")
                    }
                    .foregroundStyle(Studio.textPrimary)
                } description: {
                    Text(emptyMessage).foregroundStyle(Studio.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                turns
            }
        }
    }

    private var header: some View {
        HStack(spacing: Studio.Space.s) {
            Circle().fill(Studio.recordingInk).frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text("Live Transcript").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("A draft. The full transcript, with speakers, is written when you stop.")
                .font(.callout)
                .foregroundStyle(Studio.textSecondary)
        }
        .padding(.horizontal, Studio.Space.xl)
        .padding(.vertical, Studio.Space.m)
    }

    private var turns: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Studio.Space.l) {
                    ForEach(live.turns) { turn in
                        TurnRow(turn: turn)
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .frame(maxWidth: Studio.readingMeasure, alignment: .leading)
                .padding(Studio.Space.xl)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: live.turns) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
        }
    }

    private static let bottom = "live-bottom"

    private var emptyTitle: String {
        switch live.state {
        case .starting: "Getting Ready…"
        case .unavailable: "No Live Transcript"
        default: "Listening…"
        }
    }

    private var emptyMessage: String {
        switch live.state {
        case .starting: "Loading the speech model. What is said is recorded meanwhile."
        case .unavailable(let why): why
        default: "Words appear here a moment after they are said."
        }
    }
}

private struct TurnRow: View {
    let turn: LiveTurn

    private var ink: Color {
        (turn.track == .me ? Studio.Tokens.trackYouInk : Studio.Tokens.trackThemInk).color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text(turn.track.label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink)
            Text("\(Text(turn.text).foregroundStyle(Studio.textPrimary))\(Text(spaced).foregroundStyle(Studio.textSecondary))")
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var spaced: String {
        turn.text.isEmpty || turn.pending.isEmpty ? turn.pending : " " + turn.pending
    }
}
