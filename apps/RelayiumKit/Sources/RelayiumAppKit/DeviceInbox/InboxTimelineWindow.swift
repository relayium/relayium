#if os(macOS)
import SwiftUI

/// Keep only ordering keys between snapshots, never a second copy of the bodies.
/// Both bounds are exclusive of hidden rows. An insertion at the head should
/// neither evict a row someone is reading nor change a deep search location.
struct InboxTimelineWindow: Hashable {
    private static let pageSize = 30

    struct Cursor: Hashable, Comparable {
        let date: Date
        let id: String

        init(_ entry: InboxTimelineEntry) {
            date = entry.at
            id = entry.id
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.date, lhs.id) < (rhs.date, rhs.id)
        }

        // Upper bound in the store's descending (at, id) order. Still valid
        // if a deletion removed the cursor itself.
        func end(in entries: [InboxTimelineEntry]) -> Int {
            var low = 0
            var high = entries.count
            while low < high {
                let mid = low + (high - low) / 2
                if Cursor(entries[mid]) >= self {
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

    /// Put a deep hit between two small batches, with context on both sides.
    static func open(_ entries: [InboxTimelineEntry], focusID: String?) -> Self {
        let initial = Self(entries, focusID: focusID)
        return initial.before == nil ? initial : initial.newer(in: entries)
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

/// A row's measured position in the viewport, before older rows are inserted.
/// Aligning the same fraction of row and viewport restores even a clipped row.
struct InboxTimelineAnchor: Equatable {
    let id: String
    let y: CGFloat

    init(id: String, frame: CGRect, height: CGFloat) {
        self.id = id
        let space = height - frame.height
        y = abs(space) < 1 ? 0 : frame.minY / space
    }
}

private struct TimelineFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Shared with the fixed toolbar so the action never covers a message.
public struct InboxTimelineNavigation: Equatable {
    public enum Position { case latest, history, newActivity }
    public internal(set) var position: Position = .latest
    fileprivate var revision = 0
    private var newest: InboxTimelineWindow.Cursor?

    mutating func updateNewest(_ value: InboxTimelineWindow.Cursor?) {
        if let newest, let value, newest < value, position == .history {
            position = .newActivity
        }
        newest = value
    }

    public init() {}

    public mutating func jumpToLatest() {
        revision &+= 1
    }
}

/// The store and sidebar keep their newest-first ordering. Only the rendered
/// slice runs forward in time. Key the viewport by account, peer and search hit.
public struct InboxTimelineList<Row: View>: View {
    private let entries: [InboxTimelineEntry]
    private let focusID: String?
    private let reading: (String?) -> Void
    private let row: (InboxTimelineEntry) -> Row
    @State private var window: InboxTimelineWindow?
    @State private var anchor: InboxTimelineAnchor?
    @Binding private var navigation: InboxTimelineNavigation
    @State private var jump = 0
    @State private var aligningLatest: String?

    public init(entries: [InboxTimelineEntry], focusID: String?,
                navigation: Binding<InboxTimelineNavigation>,
                reading: @escaping (String?) -> Void = { _ in },
                @ViewBuilder row: @escaping (InboxTimelineEntry) -> Row) {
        self.entries = entries
        self.focusID = focusID
        self._navigation = navigation
        self.reading = reading
        self.row = row
    }

    public var body: some View {
        let current = window ?? InboxTimelineWindow.open(entries, focusID: focusID)
        let page = current.visible(in: entries)
        let newest = entries.first.map(InboxTimelineWindow.Cursor.init)
        GeometryReader { bounds in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(page.reversed()) { entry in
                            row(entry)
                                .background {
                                    GeometryReader { geo in
                                        Color.clear.preference(key: TimelineFrames.self, value: [
                                            entry.id: geo.frame(in: .named("inbox-history"))
                                        ])
                                    }
                                }
                                .id(entry.id)
                        }
                    }
                    .frame(minHeight: bounds.size.height, alignment: .bottom)
                }
                .coordinateSpace(name: "inbox-history")
                .onAppear {
                    guard window == nil else { return }
                    window = current
                    navigation.updateNewest(newest)
                    if let focusID, page.contains(where: { $0.id == focusID }) {
                        navigation.position = .history
                        proxy.scrollTo(focusID, anchor: .top)
                    } else {
                        scrollToLatest(entries.first?.id, proxy)
                    }
                }
                .onChange(of: anchor) { position in
                    guard let position else { return }
                    proxy.scrollTo(position.id, anchor: UnitPoint(x: 0.5, y: position.y))
                    anchor = nil
                }
                .onChange(of: navigation.revision) { _ in
                    // A deep search may not have the newest row mounted yet.
                    window = InboxTimelineWindow(entries)
                    jump &+= 1
                }
                .onChange(of: jump) { _ in
                    aligningLatest = entries.first?.id
                    scrollToLatest(entries.first?.id, proxy)
                }
                .onChange(of: bounds.size) { _ in
                    if navigation.position == .latest { scrollToLatest(entries.first?.id, proxy) }
                }
                .onChange(of: newest) { latest in
                    // The macOS 13 overload can capture the previous snapshot.
                    navigation.updateNewest(latest)
                    if navigation.position == .latest { scrollToLatest(latest?.id, proxy) }
                }
                .onPreferenceChange(TimelineFrames.self) { frames in
                    guard window == current, anchor == nil, !frames.isEmpty else { return }
                    // A jump across slices uses estimated heights. Correct once
                    // when the actual last row has been laid out.
                    if let id = aligningLatest, let frame = frames[id] {
                        aligningLatest = nil
                        if frame.maxY > bounds.size.height + 3 {
                            scrollToLatest(id, proxy)
                            return
                        }
                    }
                    observe(frames, height: bounds.size.height, current: current, page: page)
                }
            }
        }
    }

    private func scrollToLatest(_ latest: String?, _ proxy: ScrollViewProxy) {
        navigation.position = .latest
        reading(nil)
        if let latest { proxy.scrollTo(latest, anchor: .bottom) }
    }

    private func observe(_ frames: [String: CGRect], height: CGFloat,
                         current: InboxTimelineWindow, page: ArraySlice<InboxTimelineEntry>) {
        guard height > 0, let first = page.last, let last = page.first,
              let top = frames.first(where: { $0.value.minY <= 1 && $0.value.maxY > 1 })
                ?? frames.filter({ $0.value.maxY > 0 && $0.value.minY < height })
                    .min(by: { $0.value.minY < $1.value.minY }) else { return }
        let atEnd = page.startIndex == 0 && (frames[last.id]?.maxY ?? .infinity) <= height + 3
        if atEnd && navigation.position != .latest {
            navigation.position = .latest
        } else if !atEnd && navigation.position == .latest {
            navigation.position = .history
        }
        reading(atEnd ? nil : top.key)

        if let frame = frames[first.id], frame.minY >= -80,
           let older = current.next(in: entries) {
            anchor = InboxTimelineAnchor(id: top.key, frame: top.value, height: height)
            window = older
        } else if page.startIndex > 0, let frame = frames[last.id], frame.maxY <= height + 80 {
            window = current.newer(in: entries)
        }
    }
}
#endif
