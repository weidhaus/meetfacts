import SwiftUI

/// Stands in for a control that Pro would have.
///
/// Shown in the control's place rather than as a greyed-out copy of it: a
/// disabled switch invites clicking and says nothing about why it will not
/// move. This says what the feature does, and what happens without it — the
/// second half matters, because the free tier is meant to be worth using
/// rather than a demo with the lights off.
struct ProLocked: View {
    let feature: ProFeature
    /// What still works without it.
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Image(systemName: "lock")
                .font(.system(size: 11))
                .foregroundStyle(Studio.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(feature.label) is a Pro feature")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
                Text(feature.blurb)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
