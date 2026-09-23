import AppKit
import SwiftUI

/// Menu-bar icon tinted by daemon state — green when traffic is flowing, red when 3proxy
/// died, grey when it is off.
///
/// Built as an `NSImage` with `isTemplate = false` on purpose: the menu bar renders template
/// images as a flat monochrome mask, which would throw the colour away. A palette symbol
/// configuration keeps it.
enum MenuBarIcon {
    static func image(for status: DaemonStatus) -> NSImage {
        let symbol = status.isRunning ? "globe.americas.fill" : "globe.americas"
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color(for: status)]))

        let fallback = NSImage(size: NSSize(width: 16, height: 16))
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: status.summary),
              let tinted = base.withSymbolConfiguration(configuration)
        else { return fallback }
        tinted.isTemplate = false
        return tinted
    }

    /// Same mapping as `StatusIndicator`, so the dot and the menu-bar icon never disagree.
    private static func color(for status: DaemonStatus) -> NSColor {
        switch status.phase {
        case .running: .systemGreen
        case .starting: .systemOrange
        case .stopped: .secondaryLabelColor
        case .failed: .systemRed
        }
    }
}

/// The `MenuBarExtra` label. A view so it re-renders when the status changes.
struct MenuBarLabel: View {
    var status: DaemonStatus

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: status))
            .help(status.summary)
    }
}
