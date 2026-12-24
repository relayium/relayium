#if os(macOS)
import SwiftUI

/// Keep only ordering keys between snapshots, never a second copy of the bodies.
/// Both bounds are exclusive of hidden rows. An insertion at the head should
/// neither evict a row someone is reading nor change a deep search location.
struct InboxTimelineWindow: Hashable {
    private static let pageSize = 30

    private struct Cursor: Hashable {
        let date: Date
        let id: String

        init(_ entry: InboxTimelineEntry) {
            date = entry.at
            id = entry.id
        }

        // Upper bound in the store's descending (at, id) order. Still valid
        // if a deletion removed the cursor itself.
        func end(in entries: [InboxTimelineEntry]) -> Int {
            var low = 0
            var high = entries.count
            while low < high {
                let mid = low + (high - low) / 2
                let entry = entries[mid]
                if entry.at > date || (entry.at == date && entry.id >= id) {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return low
        }
    }

    private let before: Cursor?
    private let through: Cursor?

    init(_ entries: [InboxTimelineEntry], focusID: String? = nil) {
        // Start at the hit. LazyVStack cannot reliably estimate the heights
        // of thousands of mixed file and text rows above an offscreen target.
        let start = focusID.flatMap { id in entries.firstIndex { $0.id == id } } ?? 0
        self.init(entries[start...].prefix(Self.pageSize), in: entries)
    }

    private init(_ page: ArraySlice<InboxTimelineEntry>, in entries: [InboxTimelineEntry]) {
        before = page.startIndex > 0 ? Cursor(entries[page.startIndex - 1]) : nil
        through = page.last.map(Cursor.init)
    }

    func visible(in entries: [InboxTimelineEntry]) -> ArraySlice<InboxTimelineEntry> {
        let start = before?.end(in: entries) ?? 0
        let end = through?.end(in: entries) ?? 0
        guard start < entries.count else { return entries.suffix(Self.pageSize) }
        return entries[start...].prefix(max(Self.pageSize, end - start))
    }

    func next(in entries: [InboxTimelineEntry]) -> Self? {
        let page = visible(in: entries)
        guard page.endIndex < entries.count else { return nil }
        return Self(entries[page.startIndex...].prefix(page.count + Self.pageSize), in: entries)
    }

    func newer(in entries: [InboxTimelineEntry]) -> Self {
        let page = visible(in: entries)
        return Self(entries[..<page.endIndex].suffix(page.count + Self.pageSize), in: entries)
    }
}

/// Lives inside the destination's existing vertical scroll view. Key the list
/// by account, peer and search selection, never by the changing entry count.
public struct InboxTimelineList<Row: View>: View {
    private let entries: [InboxTimelineEntry]
    private let focusID: String?
    private let row: (InboxTimelineEntry) -> Row
    @State private var window: InboxTimelineWindow?

    public init(entries: [InboxTimelineEntry], focusID: String?,
                @ViewBuilder row: @escaping (InboxTimelineEntry) -> Row) {
        self.entries = entries
        self.focusID = focusID
        self.row = row
    }

    public var body: some View {
        let current = window ?? InboxTimelineWindow(entries, focusID: focusID)
        let visible = current.visible(in: entries)
        LazyVStack(spacing: 0) {
            if visible.startIndex > 0 {
                HStack {
                    Button(L10n.t(.inboxTimelineNewer)) { window = current.newer(in: entries) }
                        .accessibilityIdentifier("inbox-timeline-newer")
                    Button(L10n.t(.inboxTimelineLatest)) { window = InboxTimelineWindow(entries) }
                        .accessibilityIdentifier("inbox-timeline-latest")
                }
                .padding(.vertical, 8)
            }
            ForEach(visible) { entry in
                row(entry).id(entry.id)
            }
            if visible.endIndex < entries.count {
                Color.clear.frame(height: 1)
                    .accessibilityHidden(true)
                    .onAppear {
                        guard window == nil || window == current else { return }
                        window = current.next(in: entries)
                    }
                    .id(current)
            }
        }
        .onAppear { if window == nil { window = current } }
    }
}
#endif
