import SwiftUI

/// Coloured dot plus label used in the sidebar, toolbar and menu bar.
struct StatusIndicator: View {
    var status: DaemonStatus
    var showsLabel = true

    private var color: Color {
        switch status.phase {
        case .running: .green
        case .starting: .orange
        case .stopped: .secondary
        case .failed: .red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
            if showsLabel {
                Text(status.summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help(status.summary)
    }
}

/// Banner for the last action's result.
struct NoticeBanner: View {
    var notice: AppState.Notice
    var onDismiss: () -> Void

    private var tint: Color {
        switch notice.kind {
        case .info: .accentColor
        case .success: .green
        case .failure: .red
        }
    }

    private var symbol: String {
        switch notice.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(notice.text)
                .textSelection(.enabled)
                .font(.callout)
            Spacer(minLength: 8)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// List of validation problems, shown above the editors.
struct IssueList: View {
    var issues: [ValidationIssue]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(issues) { issue in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: issue.severity.symbolName)
                        .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                    Text(issue.message)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
