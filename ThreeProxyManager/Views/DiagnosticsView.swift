import AppKit
import SwiftUI

/// The diagnostics report: one line per link in the chain, worst news first to act on.
///
/// The copy button is not a nicety. The failures this app produces look identical from the
/// outside, and the machine where one happens is usually not the machine where it gets
/// discussed; a report that pastes into a message is the whole point.
struct DiagnosticsView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss

    private var model: DiagnosticsModel { state.diagnostics }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 620, height: 480)
        .task {
            if model.steps.isEmpty { await state.runDiagnostics() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "stethoscope")
                .imageScale(.large)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Диагностика")
                    .font(.headline)
                Text(model.isRunning
                     ? "Проверяем цепочку целиком…"
                     : (model.summary ?? "Проверка всей цепочки — от локального прокси до выхода наружу."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.isRunning {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.steps) { step in
                    row(step)
                    Divider()
                }
                if model.steps.isEmpty, !model.isRunning {
                    Text("Нажмите «Проверить ещё раз».")
                        .foregroundStyle(.secondary)
                        .padding(20)
                }
            }
        }
    }

    private func row(_ step: DiagnosticStep) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(step.outcome))
                .foregroundStyle(colour(step.outcome))
                .imageScale(.large)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.title)
                    .font(.callout.weight(.medium))
                Text(step.outcome.detail)
                    .font(.callout)
                    .foregroundStyle(colour(step.outcome))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let advice = step.advice {
                    Text(advice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack {
            Button("Скопировать отчёт") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(state.diagnosticsReport, forType: .string)
            }
            .disabled(model.steps.isEmpty || model.isRunning)
            Spacer()
            Button("Проверить ещё раз") {
                Task { await state.runDiagnostics() }
            }
            .disabled(model.isRunning)
            Button("Закрыть") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private func symbol(_ outcome: DiagnosticStep.Outcome) -> String {
        switch outcome {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .skipped: "minus.circle"
        }
    }

    private func colour(_ outcome: DiagnosticStep.Outcome) -> Color {
        switch outcome {
        case .ok: .green
        case .warning: .orange
        case .failed: .red
        case .skipped: .secondary
        }
    }
}
