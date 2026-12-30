import AppKit
import ShareThingCore
import SwiftUI

/// The messages to list, oldest first, and what their rows show.
struct MessageSource {
    /// The filter that was used. When it changes, the list starts again at the newest message.
    let filter: MessageFilter
    let messages: [ChatMessage]
    /// Changes when there are other messages, or when they say something else.
    let version: Int
    /// Positions of the messages to list. Nil for all.
    let matches: [Int]?
    let model: (_ message: ChatMessage, _ previous: ChatMessage?, _ query: String) -> RowModel

    var count: Int { matches?.count ?? messages.count }

    subscript(index: Int) -> ChatMessage { messages[matches?[index] ?? index] }

    func row(_ index: Int) -> RowModel {
        model(self[index], index > 0 ? self[index - 1] : nil, filter.query)
    }
}

/// Connects the list to the button that returns to its end.
@MainActor final class TranscriptPosition: ObservableObject {
    @Published fileprivate(set) var isFarFromEnd = false
    fileprivate weak var list: MessageListView?

    func scrollToEnd() { list?.scrollToEnd() }
}

/// A scrolling list of messages that only has views for the rows near the visible part.
struct MessageList: NSViewRepresentable {
    let source: MessageSource
    let position: TranscriptPosition
    /// Sending a message returns to the end.
    let lastSent: Date?
    let actions: RowActions

    func makeNSView(context: Context) -> MessageListView {
        let view = MessageListView(actions: actions)
        view.position = position
        position.list = view
        return view
    }

    func updateNSView(_ view: MessageListView, context: Context) {
        view.update(source, lastSent: lastSent)
    }
}

/// Lays out rows from the bottom up: the end of the newest message is at 0, and older messages are above it.
///
/// This way, adding older messages moves nothing that is already there, and a list that is scrolled to its
/// end stays there when a message arrives or a preview loads. Rows are measured the first time they come
/// near the visible part. Rows that are far away again lose their view but keep their place.
final class MessageListView: NSScrollView {
    private struct Slot {
        let id: UUID
        var bottom: CGFloat = 0
        var height: CGFloat
        var top: CGFloat { bottom + height }
    }

    private static let padding: CGFloat = 16
    /// For messages that arrive out of view. Corrected when they come near it.
    private static let estimatedHeight: CGFloat = 24
    /// Closer to the end than this counts as being there.
    private static let endDistance: CGFloat = 20

    weak var position: TranscriptPosition?
    private let actions: RowActions
    private let document = Document()
    private var source: MessageSource?
    private var lastSent: Date?
    /// Every row that has been measured, newest first.
    private var slots: [Slot] = []
    private var rows: [UUID: RowView] = [:]
    private var rowWidth: CGFloat = 0
    private var wasAtEnd = true
    private var isArranging = false
    private var isArrangingScheduled = false
    /// The row under the pointer.
    private(set) var hoveredRow: UUID?

    /// Where the rows are that have a view.
    var rowFrames: [UUID: NSRect] { rows.mapValues(\.frame) }

    init(actions: RowActions) {
        self.actions = actions
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        document.list = self
        documentView = document
        contentView.postsBoundsChangedNotifications = true
        contentView.postsFrameChangedNotifications = true
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
        center.addObserver(
            self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    // MARK: Pointer

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        followPointer()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        followPointer()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        followPointer()
    }

    private func followPointer() {
        guard let window else { return }
        hover(at: window.isKeyWindow ? window.mouseLocationOutsideOfEventStream : nil)
    }

    /// - Parameter point: In the window. Nil if the pointer is elsewhere.
    func hover(at point: NSPoint?) {
        var row: UUID?
        if let point, contentView.bounds.contains(contentView.convert(point, from: nil)) {
            let place = document.convert(point, from: nil)
            row = rows.first { $0.value.frame.contains(place) }?.key
        }
        guard row != hoveredRow else { return }
        if let hoveredRow { rows[hoveredRow]?.setHovering(false) }
        hoveredRow = row
        if let row { rows[row]?.setHovering(true) }
    }

    // MARK: Changes

    func update(_ new: MessageSource, lastSent: Date?) {
        let old = source
        // Not when the newest one was deleted, which leaves an earlier date.
        let sent = lastSent.map { $0 > self.lastSent ?? .distantPast } ?? false
        self.lastSent = lastSent
        let listChanged = old?.version != new.version || old?.count != new.count
        let restarts = old?.filter != new.filter
        let anchor = restarts || sent ? nil : currentAnchor()
        source = new
        if restarts {
            slots = []
        } else if listChanged {
            replaceSlots(new)
        }
        if restarts || sent {
            isArranging = true
            scroll(toOffset: 0)
            isArranging = false
        }
        arrange(keeping: anchor, refreshing: true, listChanged: listChanged)
    }

    func scrollToEnd() {
        scroll(toOffset: 0)
        arrange(keeping: nil)
    }

    @objc private func scrolled() { arrange(keeping: currentAnchor()) }

    @objc private func resized() { arrange(keeping: wasAtEnd ? nil : currentAnchor()) }

    fileprivate func rowsChanged() { arrange(keeping: currentAnchor()) }

    /// Finds places for new messages among the measured ones, and closes the gaps that deleted ones leave.
    private func replaceSlots(_ source: MessageSource) {
        guard let oldest = slots.last?.id else { return }
        let heights = Dictionary(slots.map { ($0.id, $0.height) }, uniquingKeysWith: { first, _ in first })
        var new: [Slot] = []
        var measuredCount = 0
        for index in stride(from: source.count - 1, through: 0, by: -1) {
            let id = source[index].id
            new.append(Slot(id: id, height: heights[id] ?? Self.estimatedHeight))
            if heights[id] != nil { measuredCount = new.count }
            if id == oldest { break }
        }
        // If the oldest one is gone, this went on too far.
        slots = Array(new.prefix(measuredCount))
    }

    /// Makes room for rows that changed by themselves, such as when a preview loaded.
    ///
    /// They tell us in the middle of a layout pass, when asking for another one can have no effect.
    private func scheduleArranging() {
        guard !isArrangingScheduled else { return }
        isArrangingScheduled = true
        Task { [weak self] in
            guard let self else { return }
            isArrangingScheduled = false
            if rows.values.contains(where: \.needsMeasuring) { arrange(keeping: currentAnchor()) }
        }
    }

    // MARK: Layout

    private struct Anchor {
        let id: UUID
        let bottom: CGFloat
    }

    /// The lowest visible row, which should stay where it is. Nil at the end of the list, which should stay visible.
    private func currentAnchor() -> Anchor? {
        let offset = contentView.bounds.minY
        guard offset > Self.endDistance, !slots.isEmpty else { return nil }
        let slot = slots[slotIndex(at: offset)]
        return Anchor(id: slot.id, bottom: slot.bottom)
    }

    /// The slot at a height, or the nearest one.
    private func slotIndex(at y: CGFloat) -> Int {
        var (low, high) = (0, slots.count - 1)
        while low < high {
            let middle = (low + high) / 2
            if slots[middle].top <= y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func arrange(keeping anchor: Anchor?, refreshing: Bool = false, listChanged: Bool = false) {
        let size = contentView.bounds.size
        guard !isArranging, let source, size.width > 0, size.height > 0 else { return }
        isArranging = true
        defer { isArranging = false }

        let start = contentView.bounds.minY
        var offset = start
        var heightsChanged = listChanged
        if size.width != rowWidth {
            rowWidth = size.width
            heightsChanged = true
            for row in rows.values { row.setWidth(rowWidth) }
            // Older rows are measured again when they come near.
            if !slots.isEmpty {
                slots.removeSubrange((slotIndex(at: max(0, start) + 2 * size.height) + 1)...)
            }
        }

        // Rows that were estimated can turn out to have another height, which can bring others near.
        for _ in 0..<20 {
            let measured = measureRows(refreshing: refreshing)
            restack()
            if let anchor, let slot = slots.first(where: { $0.id == anchor.id }) {
                offset = start + slot.bottom - anchor.bottom
            } else if anchor == nil, heightsChanged || measured {
                offset = min(start, 0)
            }
            let loaded = loadRows(from: offset - size.height, to: offset + 2 * size.height, source: source)
            heightsChanged = heightsChanged || measured || loaded
            if !loaded { break }
        }

        let height = slots.isEmpty ? 0 : slots[slots.count - 1].top + Self.padding
        let frame = NSRect(x: 0, y: 0, width: size.width, height: height)
        if document.frame != frame { document.frame = frame }
        placeRows(from: offset - 1.5 * size.height, to: offset + 2.5 * size.height)
        // Deleting can leave less than there was to scroll.
        let highest = max(0, height - size.height)
        if offset != start || listChanged && offset > highest {
            scroll(toOffset: min(offset, highest))
        }
        wasAtEnd = contentView.bounds.minY <= Self.endDistance
        followPointer()
        reportPosition()
    }

    /// Updates rows that have a view. Returns whether any height changed.
    private func measureRows(refreshing: Bool) -> Bool {
        guard let source, refreshing || rows.values.contains(where: \.needsMeasuring) else { return false }
        var changed = false
        for index in slots.indices {
            guard let row = rows[slots[index].id] else { continue }
            if refreshing { row.show(source.row(source.count - 1 - index)) }
            row.measureIfNeeded()
            if slots[index].height != row.height {
                slots[index].height = row.height
                changed = true
            }
        }
        return changed
    }

    private func restack() {
        var bottom = Self.padding
        for index in slots.indices {
            slots[index].bottom = bottom
            bottom = slots[index].top
        }
    }

    /// Makes views for the rows in a part of the list, and measures further back in time if it isn't filled.
    /// Returns whether rows that already had a place changed height.
    private func loadRows(from low: CGFloat, to high: CGFloat, source: MessageSource) -> Bool {
        var changed = false
        if !slots.isEmpty {
            for index in slotIndex(at: low)..<slots.count {
                if slots[index].bottom > high { break }
                let height = row(at: index, source: source).height
                if slots[index].height != height {
                    slots[index].height = height
                    changed = true
                }
            }
        }
        if changed { return true }
        while slots.count < source.count, (slots.last?.top ?? 0) < high {
            let bottom = slots.last?.top ?? Self.padding
            slots.append(Slot(id: source[source.count - 1 - slots.count].id, bottom: bottom, height: 0))
            slots[slots.count - 1].height = row(at: slots.count - 1, source: source).height
        }
        return false
    }

    private func row(at index: Int, source: MessageSource) -> RowView {
        let id = slots[index].id
        if let row = rows[id] {
            // After a new filter, rows can be left from before it.
            if row.filter != source.filter {
                row.filter = source.filter
                row.show(source.row(source.count - 1 - index))
            }
            row.measureIfNeeded()
            return row
        }
        let row = RowView(rootView: RowContent(
            model: source.row(source.count - 1 - index), actions: actions, width: rowWidth))
        row.filter = source.filter
        row.contentChanged = { [weak self] in self?.scheduleArranging() }
        row.measureIfNeeded()
        rows[id] = row
        document.addSubview(row)
        return row
    }

    /// Moves views to their places, and removes those outside a part of the list.
    private func placeRows(from low: CGFloat, to high: CGFloat) {
        var kept: Set<UUID> = []
        if !slots.isEmpty {
            for index in slotIndex(at: low)..<slots.count {
                let slot = slots[index]
                if slot.bottom > high { break }
                guard let row = rows[slot.id] else { continue }
                kept.insert(slot.id)
                let frame = NSRect(x: 0, y: slot.bottom, width: rowWidth, height: slot.height)
                if row.frame != frame { row.frame = frame }
            }
        }
        for (id, row) in rows where !kept.contains(id) {
            row.contentChanged = {}
            row.removeFromSuperview()
            rows[id] = nil
        }
    }

    private func scroll(toOffset offset: CGFloat) {
        guard contentView.bounds.minY != offset else { return }
        contentView.scroll(to: NSPoint(x: 0, y: offset))
        reflectScrolledClipView(contentView)
    }

    private var isFarFromEnd: Bool { contentView.bounds.minY > contentView.bounds.height }

    private func reportPosition() {
        guard position?.isFarFromEnd != isFarFromEnd else { return }
        // Not during a view update.
        Task { [weak self] in
            guard let self, position?.isFarFromEnd != isFarFromEnd else { return }
            position?.isFarFromEnd = isFarFromEnd
        }
    }

    // MARK: Views

    private final class Document: NSView {
        weak var list: MessageListView?

        override func layout() {
            super.layout()
            list?.rowsChanged()
        }

        /// Oldest first, as they are read.
        override func accessibilityChildren() -> [Any]? {
            NSAccessibility.unignoredChildren(from: subviews.sorted { $0.frame.minY > $1.frame.minY })
        }
    }

    private struct RowContent: View {
        var model: RowModel
        let actions: RowActions
        var width: CGFloat
        var isHovering = false
        var heightChanged: (CGFloat) -> Void = { _ in }

        var body: some View {
            MessageRow(model: model, actions: actions, isHovering: isHovering)
                .padding(.leading, MessageListView.padding)
                // Text stays clear of the floating filter button.
                .padding(.trailing, 52)
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .onAppear { heightChanged(geometry.size.height) }
                            .onChange(of: geometry.size.height) { heightChanged($0) }
                    }
                }
                .font(.lexend())
                .foregroundStyle(.ink)
                .tint(.ink)
        }
    }

    private final class RowView: NSHostingView<RowContent> {
        var contentChanged: () -> Void = {}
        var filter = MessageFilter()
        private(set) var height: CGFloat = 0
        private(set) var needsMeasuring = true

        required init(rootView: RowContent) {
            super.init(rootView: rootView)
            sizingOptions = .intrinsicContentSize
            self.rootView.heightChanged = { [weak self] in self?.drawn(height: $0) }
        }

        required init?(coder: NSCoder) { fatalError("Not used") }

        func show(_ model: RowModel) {
            guard rootView.model != model else { return }
            rootView.model = model
            needsMeasuring = true
        }

        func setWidth(_ width: CGFloat) {
            rootView.width = width
            needsMeasuring = true
        }

        func setHovering(_ isHovering: Bool) { rootView.isHovering = isHovering }

        func measureIfNeeded() {
            guard needsMeasuring else { return }
            height = intrinsicContentSize.height.rounded(.up)
            needsMeasuring = false
        }

        /// The content was drawn with a height, which may not be the one that was measured.
        private func drawn(height: CGFloat) {
            guard height.rounded(.up) != self.height else { return }
            needsMeasuring = true
            contentChanged()
        }

        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            needsMeasuring = true
            contentChanged()
        }

        // Rows pass under the title bar while they are out of view, which must not change their size.
        override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
        override var safeAreaRect: NSRect { bounds }

        // Leave dropped files to the window.
        override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
    }
}
