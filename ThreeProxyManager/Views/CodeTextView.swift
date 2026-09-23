import AppKit
import SwiftUI

/// Read-only monospaced text pane backed by `NSTextView`.
///
/// SwiftUI's `ScrollView` + `Text` was the wrong tool here: with both scroll axes the content
/// is offered an unbounded size, so `maxWidth/maxHeight: .infinity` collapse to the text's own
/// size and it ends up floating in the middle. A text view starts at the top-left because that
/// is what a text view does, and it renders a long log without building a view per line.
struct CodeTextView: NSViewRepresentable {
    var text: String
    /// Keeps the view pinned to the end as new lines arrive — what a log pane should do.
    var followsTail = false

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        // No wrapping: config lines carry long absolute paths, and a wrapped path is harder to
        // read than a scrolled one.
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                              height: CGFloat.greatestFiniteMagnitude)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              textView.string != text
        else { return }

        // Preserve the selection so a redraw does not yank text out from under the user.
        let selected = textView.selectedRange()
        textView.string = text
        if selected.location + selected.length <= text.utf16.count {
            textView.setSelectedRange(selected)
        }
        if followsTail {
            textView.scrollRangeToVisible(NSRange(location: text.utf16.count, length: 0))
        }
    }
}
