import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import RelayiumAppKit

struct ConversationDivider: View {
    let date: Date?

    private var title: String {
        guard let date else { return L10n.t(.inboxUnreadLine) }
        if Calendar.current.isDateInToday(date) { return L10n.t(.inboxToday) }
        if Calendar.current.isDateInYesterday(date) { return L10n.t(.inboxYesterday) }
        return L10n.date(date, dateStyle: .medium, timeStyle: .none)
    }

    var body: some View {
        HStack {
            Rectangle().opacity(0.25).frame(height: 1)
            Text(title).font(.caption.weight(.medium)).fixedSize(horizontal: true, vertical: false)
            Rectangle().opacity(0.25).frame(height: 1)
        }.foregroundStyle(date == nil ? Color.accentColor : Palette.supportingLabel).padding(.vertical, 6)
    }
}

struct ConversationThumbnail: View {
    static let height: CGFloat = 116
    let url: URL
    let name: String
    @State private var image: CGImage?
    @State private var loading = true

    var body: some View {
        // A stable container starts the task before the first image exists.
        ZStack {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
            } else if loading {
                ProgressView()
            } else {
                Image(systemName: "doc") // nonlocalized: SF Symbol name
            }
        }
        .frame(maxWidth: 200).frame(height: Self.height)
        .accessibilityLabel(name)
        .task(id: url) {
            image = nil
            loading = true
            let thumbnail = await Task.detached(priority: .utility) { [url] () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 440
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            if !Task.isCancelled {
                image = thumbnail
                loading = false
            }
        }
    }
}
