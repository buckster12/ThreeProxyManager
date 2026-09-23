import SwiftUI

/// Placeholder for an empty list.
///
/// Deliberately **not** `ContentUnavailableView`. Inside the `.overlay` of a `List` that has no
/// height limit — the shape both the service and user lists have — it demands enough room to
/// push everything else out: the tab picker disappears and `NavigationSplitView` collapses the
/// sidebar, leaving the placeholder alone in the window. `RuleListEditor` gets away with it only
/// because its list is pinned to `maxHeight: 180`.
///
/// This one is built from plain views, so its minimum size is the text it contains and it
/// stretches only when given the room.
struct EmptyStateView: View {
    var title: String
    var systemImage: String
    var message: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 30))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
