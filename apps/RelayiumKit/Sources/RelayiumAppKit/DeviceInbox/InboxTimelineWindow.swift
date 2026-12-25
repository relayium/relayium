#if os(macOS) || os(iOS)
import SwiftUI

/// Keep only ordering keys between snapshots, never a second copy of the bodies.
/// Both bounds are exclusive of hidden rows. An insertion at the head should
/// neither evict a row someone is reading nor change a deep search location.
struct InboxTimelineWindow: Hashable {
    private static let pageSize = 30
    static let capacity = 180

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
        return entries[start...].prefix(max(Self.pageSize, end - start)).suffix(Self.capacity)
    }

    func next(in entries: [InboxTimelineEntry]) -> Self? {
        let page = visible(in: entries)
        guard page.endIndex < entries.count else { return nil }
        return Self(entries[page.startIndex...].prefix(page.count + Self.pageSize).suffix(Self.capacity), in: entries)
    }

    func newer(in entries: [InboxTimelineEntry]) -> Self {
        let page = visible(in: entries)
        return Self(entries[..<page.endIndex].suffix(page.count + Self.pageSize).prefix(Self.capacity), in: entries)
    }
}

/// A row's measured position in the viewport, before older rows are inserted.
/// Aligning the same fraction of row and viewport restores even a clipped row.
struct InboxTimelineAnchor: Equatable {
    let id: String
    let y: CGFloat

    init(topOf id: String) {
        self.id = id
        y = 0
    }

    init(id: String, frame: CGRect, height: CGFloat) {
        self.id = id
        let space = height - frame.height
        y = abs(space) < 1 ? 0 : frame.minY / space
    }
}

private struct TimelineFrames: PreferenceKey {
    struct Value: Equatable {
        var viewport: CGSize
        var rows: [String: CGRect]
    }
    static let defaultValue = Value(viewport: .zero, rows: [:])
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        guard !next.rows.isEmpty else { return }
        value.viewport = next.viewport
        value.rows.merge(next.rows, uniquingKeysWith: { _, new in new })
    }
}

/// Shared with the fixed toolbar so the action never covers a message.
public struct InboxTimelineNavigation: Equatable {
    public enum Position { case latest, history, newActivity }
    public internal(set) var position: Position = .latest
    fileprivate var revision = 0
    fileprivate var newest: InboxTimelineWindow.Cursor?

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
    private let visible: (Set<String>) -> Void
    private let row: (InboxTimelineEntry, Bool) -> Row
    @State private var window: InboxTimelineWindow?
    @State private var anchor: InboxTimelineAnchor?
    @Binding private var navigation: InboxTimelineNavigation
    @State private var jump = 0
    @State private var aligningLatest: String?
    #if os(macOS)
    @State private var measuredLatest: String?
    #endif
    @State private var aligningFocus: String?
    @State private var previousBottom: CGFloat?
    @State private var measuredViewport: CGSize?

    public init(entries: [InboxTimelineEntry], focusID: String?,
                navigation: Binding<InboxTimelineNavigation>,
                reading: @escaping (String?) -> Void = { _ in },
                visible: @escaping (Set<String>) -> Void = { _ in },
                @ViewBuilder row: @escaping (InboxTimelineEntry, Bool) -> Row) {
        self.entries = entries
        self.focusID = focusID
        self._navigation = navigation
        self.reading = reading
        self.visible = visible
        self.row = row
    }

    public var body: some View {
        let current = window ?? InboxTimelineWindow.open(entries, focusID: focusID)
        let page = current.visible(in: entries)
        let newest = entries.first.map(InboxTimelineWindow.Cursor.init)
        let days = Self.dayStarts(page, in: entries)
        GeometryReader { bounds in
            ScrollViewReader { proxy in
                ScrollView {
                    TimelineStack(spacing: 0) {
                        ForEach(page.reversed()) { entry in
                            row(entry, days.contains(entry.id))
                                .background {
                                    GeometryReader { geo in
                                        Color.clear.preference(key: TimelineFrames.self, value: .init(
                                            viewport: bounds.size,
                                            rows: [entry.id: geo.frame(in: .named("inbox-history"))]
                                        ))
                                    }
                                }
                                .id(entry.id)
                        }
                        #if os(iOS)
                        Color.clear.frame(height: 1).id(TimelineBottom.marker)
                        #endif
                    }
                    #if os(macOS)
                    .padding(.top, 28)
                    .overlay(alignment: .top) {
                        if let first = page.last {
                            if page.endIndex < entries.count {
                                Button(L10n.t(.inboxEarlier)) {
                                    extendHistory(current, first: first.id)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("inbox-earlier")
                                .frame(height: 28)
                                .background {
                                    // This has its own measurement and task, independent
                                    // of the lazy rows' preference and alignment callbacks.
                                    GeometryReader { geo in
                                        let edge = geo.frame(in: .named("inbox-history")).maxY
                                        Color.clear.task(id: edge > 0 ? first.id : nil) {
                                            guard edge > 0 else { return }
                                            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                                            guard !Task.isCancelled else { return }
                                            extendHistory(current, first: first.id)
                                        }
                                    }
                                }
                            } else {
                                Text(L10n.t(.inboxOldest)).font(.caption).foregroundStyle(.secondary)
                                    .frame(height: 28)
                                    .accessibilityIdentifier("inbox-local-start")
                            }
                        }
                    }
                    #endif
                    .frame(minHeight: bounds.size.height, alignment: .bottom)
                }
                #if os(iOS)
                .modifier(TimelineStart(atBottom: focusID == nil))
                #endif
                .coordinateSpace(name: "inbox-history")
                .onAppear {
                    guard window == nil else { return }
                    window = current
                    measuredViewport = bounds.size
                    navigation.updateNewest(newest)
                    if let focusID, page.contains(where: { $0.id == focusID }) {
                        navigation.position = .history
                        aligningFocus = focusID
                        proxy.scrollTo(focusID, anchor: .top)
                    } else {
                        #if os(iOS)
                        // LazyVStack estimates off-screen row heights before it
                        // measures the last bubble. Recheck its bottom once.
                        aligningLatest = entries.first?.id
                        #endif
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
                    aligningFocus = nil
                    #if os(macOS)
                    measuredLatest = nil
                    #endif
                    aligningLatest = entries.first?.id
                    window = InboxTimelineWindow(entries)
                    jump &+= 1
                }
                .onChange(of: jump) { _ in
                    scrollToLatest(entries.first?.id, proxy)
                }
                .onChange(of: newest) { latest in
                    // The macOS 13 overload can capture the previous snapshot.
                    navigation.updateNewest(latest)
                    #if os(macOS)
                    measuredLatest = nil
                    #endif
                    aligningLatest = navigation.position == .latest ? latest?.id : nil
                    if navigation.position == .latest {
                        if page.startIndex > 0 {
                            window = InboxTimelineWindow(entries)
                            jump &+= 1
                        } else { scrollToLatest(latest?.id, proxy) }
                    }
                }
                .onPreferenceChange(TimelineFrames.self) { layout in
                    let frames = layout.rows
                    let height = layout.viewport.height
                    guard window == current, anchor == nil, !frames.isEmpty, height > 0 else { return }
                    // Preferences can arrive before onChange updates the cursor.
                    // A new last row below the old viewport is not a scroll away.
                    if navigation.position == .latest, navigation.newest != newest { return }
                    // Adding attachments changes the composer and the viewport
                    // together. Compare positions with the height measured in
                    // the same layout pass, never a captured GeometryProxy.
                    if measuredViewport != layout.viewport {
                        measuredViewport = layout.viewport
                        if navigation.position == .latest, let id = entries.first?.id,
                           (frames[id]?.maxY ?? .infinity) > height + 3 {
                            // The resized viewport can report the old row offset
                            // once more before scrolling takes effect. Consume it
                            // like the intermediate layout after a jump.
                            previousBottom = frames[id]?.maxY
                            scrollToLatest(id, proxy)
                            return
                        }
                    }
                    if let previousBottom {
                        // Multiple passes can differ by a fraction of a point.
                        // A real scroll away must still enter history immediately.
                        if navigation.position == .latest, let id = entries.first?.id,
                           let bottom = frames[id]?.maxY, bottom > height + 3,
                           abs(bottom - previousBottom) <= 3 {
                            scrollToLatest(id, proxy)
                            return
                        }
                        self.previousBottom = nil
                    }
                    // A replaced lazy stack may publish its first screen before
                    // scrollTo has materialized a distant search hit. Expanding
                    // history here would anchor the first row instead of the hit.
                    if let id = aligningFocus {
                        if page.contains(where: { $0.id == id }),
                           frames[id].map({ $0.maxY > 0 && $0.minY < height }) != true {
                            proxy.scrollTo(id, anchor: .top)
                            return
                        }
                        aligningFocus = nil
                    }
                    if let id = aligningLatest {
                        // Discard measurements from the intermediate layout at
                        // the old offset. It is not a user scroll or a read.
                        #if os(macOS)
                        // A lazy stack can settle without another preference after
                        // scrollTo. Once the target has been measured, scrolling
                        // it out of the stack must resume history observation.
                        if frames[id] == nil, measuredLatest == id {
                            aligningLatest = nil
                            observe(frames, height: height, current: current, page: page)
                            return
                        }
                        #endif
                        guard let frame = frames[id] else { return }
                        #if os(macOS)
                        if measuredLatest != id { measuredLatest = id }
                        #endif
                        if frame.maxY > height + 3 {
                            // More than one estimated layout can arrive during
                            // a deep jump. Keep the pending target until settled.
                            scrollToLatest(id, proxy)
                            return
                        }
                        aligningLatest = nil
                    }
                    observe(frames, height: height, current: current, page: page)
                }
            }
        }
    }

    #if os(macOS)
    private func extendHistory(_ current: InboxTimelineWindow, first: String) {
        guard window == current, anchor == nil, let older = current.next(in: entries) else { return }
        aligningFocus = nil
        aligningLatest = nil
        previousBottom = nil
        navigation.position = .history
        anchor = InboxTimelineAnchor(topOf: first)
        window = older
    }
    #endif

    /// Compare with the real preceding entry, including at a slice boundary.
    static func dayStarts(_ page: ArraySlice<InboxTimelineEntry>, in entries: [InboxTimelineEntry],
                          calendar: Calendar = .current) -> Set<String> {
        var starts = Set<String>()
        for index in page.indices where index + 1 == entries.count ||
            !calendar.isDate(entries[index].at, inSameDayAs: entries[index + 1].at) {
            starts.insert(entries[index].id)
        }
        return starts
    }

    private func scrollToLatest(_ latest: String?, _ proxy: ScrollViewProxy) {
        navigation.position = .latest
        reading(nil)
        #if os(iOS)
        if latest != nil { proxy.scrollTo(TimelineBottom.marker, anchor: .bottom) }
        #else
        if let latest { proxy.scrollTo(latest, anchor: .bottom) }
        #endif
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
        visible(Set(frames.compactMap { id, frame in
            let exposed = min(height, frame.maxY) - max(0, frame.minY)
            return exposed >= min(44, frame.height * 0.6) && frame.height > 0 ? id : nil
        }))

        if let frame = frames[first.id], frame.minY >= -80,
           let older = current.next(in: entries) {
            anchor = InboxTimelineAnchor(id: top.key, frame: top.value, height: height)
            window = older
        } else if page.startIndex > 0, let frame = frames[last.id], frame.maxY <= height + 80 {
            let newer = current.newer(in: entries)
            if newer.visible(in: entries).endIndex != page.endIndex {
                anchor = InboxTimelineAnchor(id: top.key, frame: top.value, height: height)
            }
            window = newer
        }
    }
}
#if os(iOS)
// Measure the loaded rows before anchoring. On iOS 26 lazy estimates can
// leave the last attachment entirely below the composer on first open.
private typealias TimelineStack = VStack

private enum TimelineBottom { case marker }

private struct TimelineStart: ViewModifier {
    let atBottom: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.defaultScrollAnchor(atBottom ? .bottom : nil, for: .initialOffset)
        } else {
            content
        }
    }
}
#else
private typealias TimelineStack = LazyVStack
#endif
#endif
