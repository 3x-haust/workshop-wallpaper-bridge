import AppKit
import SwiftUI

/// A closed field with the chosen value; its flat list opens right below it.
struct BrowserDropdown<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    var height: CGFloat = 28
    var isCentered = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isOpen = false

    private var index: Int? { options.firstIndex { $0.value == selection } }
    private var label: String { index.map { options[$0].label } ?? "" }

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                if isCentered { Spacer(minLength: 0) }
                Text(label).lineLimit(1)
                Spacer(minLength: 0)
                BrowserIcon(.caretDown, size: 11)
            }
            .font(.browser(13.3))
            .foregroundStyle(BrowserPalette.text)
            .padding(.horizontal, 6).frame(height: height)
            .background(isOpen ? BrowserPalette.pressed : BrowserPalette.surface, in: RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(isOpen ? BrowserPalette.surface : BrowserPalette.edge) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(DropdownAnchor(isOpen: $isOpen, labels: options.map(\.label), selected: index, isCentered: isCentered) { selection = options[$0].value })
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(title)
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            guard let index else { return }
            let next = index + (direction == .increment ? 1 : -1)
            if options.indices.contains(next) { selection = options[next].value }
        }
    }
}

/// One line of a menu.
struct BrowserMenuItem {
    var title = ""
    var symbol: BrowserSymbol?
    var isChecked = false
    var isDestructive = false
    var isEnabled = true
    /// Shown in place of the menu when this line is chosen.
    var children: [BrowserMenuItem] = []
    var action: () -> Void = {}

    static var separator: BrowserMenuItem { BrowserMenuItem() }
    var isSeparator: Bool { title.isEmpty }
}

@MainActor
private final class DropdownState: ObservableObject {
    let items: [BrowserMenuItem]
    let isMenu: Bool
    let isCentered: Bool
    let pick: (Int) -> Void
    @Published var marked: Int?

    init(items: [BrowserMenuItem], isMenu: Bool, isCentered: Bool, marked: Int?, pick: @escaping (Int) -> Void) {
        self.items = items; self.isMenu = isMenu; self.isCentered = isCentered; self.marked = marked; self.pick = pick
    }

    var row: CGFloat { isMenu ? 26 : 30 }
    var height: CGFloat { items.reduce(12) { $0 + ($1.isSeparator ? 19 : row) } }
    var width: CGFloat {
        let font = NSFont(name: "ArialMT", size: 14) ?? .systemFont(ofSize: 14)
        return (items.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 38 + 30
    }

    func move(_ step: Int) {
        var index = marked ?? (step > 0 ? -1 : items.count)
        repeat { index += step } while items.indices.contains(index) && (items[index].isSeparator || !items[index].isEnabled)
        if items.indices.contains(index) { marked = index }
    }
}

private struct DropdownList: View {
    @ObservedObject var state: DropdownState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(state.items.indices, id: \.self) { index in
                        let item = state.items[index]
                        if item.isSeparator {
                            Rectangle().fill(BrowserPalette.background.opacity(0.35)).frame(height: 1).frame(height: 19)
                        } else {
                            Button { if item.isEnabled { state.pick(index) } } label: { label(item, isMarked: state.marked == index && item.isEnabled) }
                                .buttonStyle(.plain).id(index)
                                .onHover { if $0 { state.marked = index } else if state.isMenu, state.marked == index { state.marked = nil } }
                                .accessibilityLabel(item.title).disabled(!item.isEnabled)
                        }
                    }
                }
                .padding(.vertical, 6)
                .browserScroller()
            }
            .onAppear { state.marked.map { proxy.scrollTo($0, anchor: .center) } }
        }
        .foregroundStyle(BrowserPalette.text)
        .background(BrowserPalette.list)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay { if state.isMenu { RoundedRectangle(cornerRadius: 3).strokeBorder(BrowserPalette.background.opacity(0.25)) } }
        .preferredColorScheme(.dark)
    }

    private func label(_ item: BrowserMenuItem, isMarked: Bool) -> some View {
        HStack(spacing: 6) {
            if state.isMenu { Group { if let symbol = item.symbol { BrowserIcon(symbol) } }.frame(width: 18) }
            if state.isCentered { Spacer(minLength: 0) }
            Text(item.title).lineLimit(1)
            Spacer(minLength: 0)
            if item.isChecked { BrowserIcon(.check, size: 12) }
            if !item.children.isEmpty { BrowserIcon(.next, size: 11) }
        }
        .font(.browser(14))
        .padding(.leading, state.isMenu ? 15 : 7).padding(.trailing, state.isMenu ? 12 : 7)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: state.row)
        .background(item.isDestructive ? BrowserPalette.destructive.opacity(isMarked ? 1 : 0.92) : isMarked ? BrowserPalette.hovered : .clear)
        .opacity(item.isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

/// Holds the list in a window of its own, so that nothing cuts it off.
private struct DropdownAnchor: NSViewRepresentable {
    @Binding var isOpen: Bool
    let labels: [String]
    let selected: Int?
    let isCentered: Bool
    let onPick: (Int) -> Void

    func makeNSView(context: Context) -> DropdownAnchorView { DropdownAnchorView() }

    func updateNSView(_ view: DropdownAnchorView, context: Context) {
        view.onClose = { isOpen = false }
        guard isOpen != (view.panel != nil) else { return }
        // Windows must not change in the middle of an update.
        DispatchQueue.main.async {
            if isOpen { view.open(labels.map { BrowserMenuItem(title: $0) }, isMenu: false, isCentered: isCentered, marked: selected, onPick) } else { view.close() }
        }
    }

    static func dismantleNSView(_ view: DropdownAnchorView, coordinator: ()) { view.close() }
}

private class DropdownAnchorView: NSView {
    var onClose: (() -> Void)?
    private(set) var panel: NSPanel?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Below the view, or beside `point` when a press opened it there.
    func open(_ items: [BrowserMenuItem], isMenu: Bool, isCentered: Bool = false, marked: Int? = nil, at point: CGPoint? = nil, _ onPick: @escaping (Int) -> Void) {
        guard panel == nil, let window, !items.isEmpty else { return }
        let state = DropdownState(items: items, isMenu: isMenu, isCentered: isCentered, marked: marked) { [weak self] index in
            let children = items[index].children
            self?.close(movesOn: !children.isEmpty)
            if children.isEmpty { onPick(index) } else { self?.open(children, isMenu: true, at: point) { children[$0].action() } }
        }
        let place = window.convertToScreen(convert(point.map { CGRect(origin: $0, size: .zero) } ?? bounds, to: nil))
        let room = window.screen?.visibleFrame ?? window.frame
        let below = place.minY - room.minY - 8, above = room.maxY - place.maxY - 8
        let opensDown = below >= min(state.height, 200) || below >= above
        let height = min(state.height, max(state.row * 3, opensDown ? below : above))
        let width = isMenu ? max(state.width, 90) : place.width
        let x = isMenu ? min(place.minX, room.maxX - width - 4) : place.minX
        let panel = NSPanel(contentRect: CGRect(x: x, y: opensDown ? place.minY - height : place.maxY, width: width, height: height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = NSHostingView(rootView: DropdownList(state: state))
        window.addChildWindow(panel, ordered: .above)
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            self?.handle(event, state) ?? event
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
    }

    /// Nil keeps the event from going on.
    private func handle(_ event: NSEvent, _ state: DropdownState) -> NSEvent? {
        switch event.type {
        case .keyDown:
            switch event.keyCode {
            case 125: state.move(1)
            case 126: state.move(-1)
            case 36, 49, 76: if let marked = state.marked { state.pick(marked) } else { close() }
            default: close()
            }
            return nil
        default:
            guard event.window !== panel else { return event }
            close()
            // A press on the field itself only closes the list.
            let isOwn = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            return isOwn && event.type == .leftMouseDown ? nil : event
        }
    }

    func close(movesOn: Bool = false) {
        guard let panel else { return }
        self.panel = nil
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel.parent?.removeChildWindow(panel)
        panel.close()
        if !movesOn { onClose?() }
    }
}

// MARK: - Menus

/// A button that opens a flat menu below it.
struct BrowserMenu<Label: View>: View {
    let items: [BrowserMenuItem]
    @ViewBuilder let label: Label
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: { label }.background(MenuAnchor(isOpen: $isOpen, items: items))
    }
}

private struct MenuAnchor: NSViewRepresentable {
    @Binding var isOpen: Bool
    let items: [BrowserMenuItem]

    func makeNSView(context: Context) -> DropdownAnchorView { DropdownAnchorView() }

    func updateNSView(_ view: DropdownAnchorView, context: Context) {
        view.onClose = { isOpen = false }
        guard isOpen != (view.panel != nil) else { return }
        DispatchQueue.main.async {
            if isOpen { view.open(items, isMenu: true) { items[$0].action() } } else { view.close() }
        }
    }

    static func dismantleNSView(_ view: DropdownAnchorView, coordinator: ()) { view.close() }
}

extension View {
    /// The flat menu under the pointer on a secondary click.
    func browserContextMenu(_ items: @escaping () -> [BrowserMenuItem]) -> some View {
        overlay(ContextMenuArea(items: items))
            .accessibilityActions {
                ForEach(items().filter { !$0.isSeparator && $0.isEnabled }, id: \.title) { item in Button(item.title, action: item.action) }
            }
    }
}

private struct ContextMenuArea: NSViewRepresentable {
    let items: () -> [BrowserMenuItem]

    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) { view.items = items }
    static func dismantleNSView(_ view: AreaView, coordinator: ()) { view.close() }

    final class AreaView: DropdownAnchorView {
        var items: () -> [BrowserMenuItem] = { [] }

        /// Everything but secondary clicks goes to what lies below.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, bounds.contains(convert(point, from: superview)) else { return nil }
            let isSecondary = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isSecondary ? self : nil
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func rightMouseDown(with event: NSEvent) { show(event) }
        override func mouseDown(with event: NSEvent) { show(event) }

        private func show(_ event: NSEvent) {
            let items = items()
            open(items, isMenu: true, at: convert(event.locationInWindow, from: nil)) { items[$0].action() }
        }
    }
}

// MARK: - Scroll bar

extension View {
    /// Put on what is inside a scroll view: a thin bar in the accent colour, as the original has.
    func browserScroller() -> some View { background(ScrollerStyler().frame(width: 0, height: 0).accessibilityHidden(true)) }
}

private struct ScrollerStyler: NSViewRepresentable {
    func makeNSView(context: Context) -> StylingView { StylingView() }
    func updateNSView(_ view: StylingView, context: Context) { view.style() }

    final class StylingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            styleSoon()
        }

        /// A sheet lays its scroll view out only after it has come in, and may set its bar anew.
        private func styleSoon(tries: Int = 8) {
            guard tries > 0, window != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 8 ? 0 : 0.12)) { [weak self] in
                self?.style()
                self?.styleSoon(tries: tries - 1)
            }
        }

        func style() {
            guard let scroll = enclosingScrollView else { return }
            if scroll.scrollerStyle != .legacy { scroll.scrollerStyle = .legacy }
            if !(scroll.verticalScroller is AccentScroller) {
                scroll.verticalScroller = AccentScroller()
                scroll.drawsBackground = false
            }
            if !scroll.hasVerticalScroller { scroll.hasVerticalScroller = true }
            scroll.tile()
            scroll.reflectScrolledClipView(scroll.contentView)
            scroll.verticalScroller?.needsDisplay = true
        }
    }
}

final class AccentScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 10 }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        guard knobProportion < 1 else { return }
        let knob = rect(for: .knob)
        NSColor(BrowserPalette.accent).setFill()
        NSBezierPath(roundedRect: CGRect(x: bounds.maxX - 7, y: knob.minY + 1, width: 6, height: knob.height - 2), xRadius: 3, yRadius: 3).fill()
    }
}
