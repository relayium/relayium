import AppKit
import SwiftUI
import RelayiumAppKit

/// Intercept only an explicit paste into the composer. Normal text, including
/// links and paths typed as text, goes through the system editing machinery.
struct InboxPasteEditor: NSViewRepresentable {
    @Binding var text: String
    let acceptsText: Bool
    let attach: ([URL], [Data]) throws -> Void
    let refused: () -> Void

    final class Editor: NSTextView, NSTextViewDelegate {
        var owner: InboxPasteEditor?
        override func paste(_ sender: Any?) {
            if owner?.pasteAttachments(from: .general) == true { return }
            super.paste(sender)
        }
        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            super.readablePasteboardTypes + [.fileURL, .png, .tiff]
        }
        func textDidChange(_ notification: Notification) { owner?.text = string }
    }

    @MainActor
    @discardableResult
    func pasteAttachments(from board: NSPasteboard) -> Bool {
        let items = board.pasteboardItems ?? []
        let types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
        guard items.contains(where: { $0.availableType(from: types) != nil }) else { return false }
        do {
            var urls: [URL] = []
            var images: [Data] = []
            for item in items {
                if item.types.contains(.fileURL) {
                    guard let url = droppedFileURL(from: item.string(forType: .fileURL)) else {
                        throw CocoaError(.fileReadNoPermission)
                    }
                    urls.append(url)
                } else if let bytes = item.data(forType: .png) ?? item.data(forType: .tiff),
                          let image = NSBitmapImageRep(data: bytes),
                          let png = image.representation(using: .png, properties: [:]) {
                    images.append(png)
                } else { throw CocoaError(.fileReadCorruptFile) }
            }
            try attach(urls, images)
        } catch { refused() }
        return true
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor(frame: .zero)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.font = .preferredFont(forTextStyle: .body)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = editor
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        editor.owner = self
        editor.isEditable = acceptsText
        if editor.string != text && !editor.hasMarkedText() { editor.string = text }
    }
}
