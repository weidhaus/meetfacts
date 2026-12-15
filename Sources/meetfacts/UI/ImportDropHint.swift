import SwiftUI

/// Over the library while audio or video is dragged onto it: what letting
/// go will do. Draws only; the drop itself is the window's.
struct ImportDropHint: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Studio.accentInk.opacity(0.06))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Studio.accentInk.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            VStack(spacing: 8) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Studio.accentInk)
                Text("Drop to transcribe")
                    .font(.title3.weight(.semibold))
                Text("Each file becomes a session, with speakers told apart.\nTranscribed on this Mac. Your files stay where they are.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(10)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
