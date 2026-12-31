import SwiftUI
import WorkshopWallpaperCore

/// The panel that lies over the settings while one part of them is edited.
private struct SettingsPanel<Content: View, Buttons: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.browserHeading(17.6)).padding(.horizontal, 15).frame(height: 56)
            Rectangle().fill(BrowserPalette.border).frame(height: 1)
            content.padding(15).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(BrowserPalette.border).frame(height: 1)
            HStack(spacing: 9) { Spacer(); buttons }.padding(15)
        }
        .frame(height: 515)
        .background(BrowserPalette.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BrowserPalette.border) }
        .padding(.horizontal, 10).padding(.top, 30)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.black.opacity(0.15))
    }
}

struct AppRulesEditor: View {
    @ObservedObject var model: AppViewModel
    @Binding var rules: [AppRule]
    let onDone: () -> Void
    @State private var editing: AppRule?

    var body: some View {
        if let editing {
            AppRuleEditor(model: model, rule: editing, isNew: !rules.contains { $0.id == editing.id }) { done in
                if let done {
                    if let index = rules.firstIndex(where: { $0.id == done.id }) { rules[index] = done } else { rules.append(done) }
                }
                self.editing = nil
            }
        } else { list }
    }

    private var list: some View {
        SettingsPanel(title: model.L("settings.rules")) {
            VStack(alignment: .leading, spacing: 14) {
                Button(model.L("settings.rules.new")) { editing = AppRule() }.buttonStyle(BrowserButtonStyle(fills: true))
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(rules) { rule in
                            HStack(alignment: .top, spacing: 4) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.app).font(.browser(16))
                                    fact("settings.rules.condition", model.L("settings.rules.condition.\(rule.condition.rawValue)"))
                                    fact("settings.rules.action", [model.L("settings.rules.action.\(rule.action.rawValue)"), name(of: rule)].compactMap { $0 }.joined(separator: " · "))
                                }
                                Spacer()
                                Button { editing = rule } label: { BrowserIcon(.edit) }
                                    .buttonStyle(BrowserButtonStyle()).accessibilityLabel(model.L("settings.edit"))
                                Button { rules.removeAll { $0.id == rule.id } } label: { BrowserIcon(.trash) }
                                    .buttonStyle(BrowserButtonStyle(kind: .destructive)).accessibilityLabel(model.L("settings.rules.delete"))
                            }
                            .padding(.horizontal, 5)
                        }
                    }
                    .browserScroller()
                }
            }
        } buttons: {
            Button(model.L("common.ok"), action: onDone).buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).keyboardShortcut(.defaultAction)
        }
    }

    private func fact(_ key: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(model.L(key)).foregroundStyle(BrowserPalette.dimmed).frame(width: 82, alignment: .trailing)
            Text(value).lineLimit(1)
        }
        .font(.browser(14))
    }

    private func name(of rule: AppRule) -> String? {
        rule.action == .wallpaper ? model.libraryAssets.first { $0.id == rule.target }?.title : rule.target
    }

}

private struct AppRuleEditor: View {
    @ObservedObject var model: AppViewModel
    @State var rule: AppRule
    let isNew: Bool
    /// Nil when it is given up.
    let onDone: (AppRule?) -> Void
    @State private var running: [(name: String, icon: NSImage?)] = []

    var body: some View {
        SettingsPanel(title: model.L("settings.rules")) {
            VStack(alignment: .leading, spacing: 15) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(running, id: \.name) { app in
                            Button { rule.app = app.name } label: {
                                HStack(spacing: 6) {
                                    if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                                    Text(app.name).font(.browser(14))
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .browserScroller()
                }
                field("settings.rules.app") {
                    HStack(spacing: 0) {
                        TextField(model.L("settings.rules.app"), text: $rule.app).textFieldStyle(BrowserTextFieldStyle())
                        Button { rule.app = "" } label: { BrowserIcon(.close) }
                            .buttonStyle(BrowserButtonStyle(kind: .destructive, height: 28)).accessibilityLabel(model.L("settings.clear"))
                    }
                }
                field("settings.rules.condition") {
                    BrowserDropdown(title: model.L("settings.rules.condition"), selection: $rule.condition, options: conditions)
                }
                field("settings.rules.action") {
                    BrowserDropdown(title: model.L("settings.rules.action"), selection: Binding { rule.action } set: { new in
                        rule.action = new
                        rule.target = targets(new).first?.value
                    }, options: AppRule.Action.allCases.filter { !$0.needsTarget || !targets($0).isEmpty }.map { ($0, model.L("settings.rules.action.\($0.rawValue)")) })
                }
                if rule.action.needsTarget {
                    field("settings.rules.target") {
                        BrowserDropdown(title: model.L("settings.rules.target"), selection: $rule.target, options: targets(rule.action))
                    }
                }
            }
        } buttons: {
            Button(model.L(isNew ? "settings.rules.create" : "common.ok")) { onDone(rule) }
            .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).disabled(!rule.isComplete).keyboardShortcut(.defaultAction)
            Button(model.L("common.cancel")) { onDone(nil) }.buttonStyle(BrowserButtonStyle(fills: true)).frame(width: 100).keyboardShortcut(.cancelAction)
        }
        .onAppear {
            running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                .compactMap { app in app.localizedName.map { ($0, app.icon) } }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        }
    }

    private var conditions: [(value: AppRule.Condition, label: String)] {
        AppRule.Condition.allCases.filter { condition in
            if condition == .audio, #unavailable(macOS 14.2) { false } else { true }
        }.map { ($0, model.L("settings.rules.condition.\($0.rawValue)")) }
    }

    private func targets(_ action: AppRule.Action) -> [(value: String?, label: String)] {
        switch action {
        case .wallpaper: model.libraryAssets.filter { $0.supportStatus == .playable }.map { ($0.id, $0.title) }
        case .playlist: model.savedPlaylists.map { ($0.name, $0.name) }
        case .profile: model.displayProfiles.map { ($0.name, $0.name) }
        case .mute, .pause, .stop: []
        }
    }

    private func field<Control: View>(_ key: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(model.L(key)).font(.browser(14))
            Spacer()
            control().frame(width: 368)
        }
    }
}

struct ShortcutsEditor: View {
    @ObservedObject var model: AppViewModel
    @Binding var shortcuts: [ShortcutAction: Shortcut]
    let onDone: () -> Void

    var body: some View {
        SettingsPanel(title: model.L("settings.shortcuts")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.L("settings.shortcuts.help")).font(.browser(14)).foregroundStyle(BrowserPalette.dimmed).fixedSize(horizontal: false, vertical: true)
                    ForEach(ShortcutAction.groups, id: \.name) { group in
                        Text(model.L("settings.shortcuts.\(group.name)")).font(.browser(16)).padding(.top, 3).padding(.bottom, 4)
                        ForEach(group.actions, id: \.self) { action in row(action) }
                    }
                }
                .browserScroller()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } buttons: {
            Button(model.L("common.ok"), action: onDone).buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).keyboardShortcut(.defaultAction)
        }
    }

    private func row(_ action: ShortcutAction) -> some View {
        let shortcut = shortcuts[action], name = model.L("settings.shortcuts.\(action.rawValue)")
        let isTaken = shortcut != nil && (shortcuts.filter { $0.value.label == shortcut?.label }.count > 1
            || (model.refusedShortcuts.contains(action) && model.shortcuts[action] == shortcut))
        return HStack(spacing: 0) {
            Text(name).font(.browser(14)).foregroundStyle(BrowserPalette.text.opacity(0.8)).frame(width: 230, alignment: .leading)
            ShortcutField(label: name, shortcut: Binding { shortcuts[action] } set: { shortcuts[action] = $0 })
                .frame(width: 196, height: 28)
                .background(BrowserPalette.field)
                .overlay { Rectangle().strokeBorder(shortcut?.isValid == false || isTaken ? BrowserPalette.destructive : BrowserPalette.border) }
            Button { shortcuts[action] = nil } label: { BrowserIcon(.close, size: 16).frame(width: 19) }
                .buttonStyle(BrowserButtonStyle(height: 28)).accessibilityLabel(model.L("settings.clear"))
        }
        .padding(.leading, 10)
    }
}

/// Takes the next keys pressed while it is chosen.
struct ShortcutField: NSViewRepresentable {
    let label: String
    @Binding var shortcut: Shortcut?

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.shortcut = shortcut
        view.onChange = { shortcut = $0 }
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(shortcut?.label)
        view.needsDisplay = true
    }

    final class KeyView: NSView {
        var shortcut: Shortcut?
        var onChange: ((Shortcut?) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { bounds.fill() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .textField }

        override func keyDown(with event: NSEvent) { take(event) }
        /// Keys with Command come this way, before any menu sees them.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            take(event)
            return true
        }

        private func take(_ event: NSEvent) {
            let isPlain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            switch event.keyCode {
            case 48 where isPlain: window?.selectNextKeyView(nil)
            case 53 where isPlain: window?.makeFirstResponder(nil)
            case 51 where isPlain, 117 where isPlain: onChange?(nil)
            default: onChange?(Shortcut(event))
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let shortcut else { return }
            let text = NSAttributedString(string: shortcut.label, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 0.94, alpha: 1)])
            text.draw(at: CGPoint(x: 9, y: (bounds.height - text.size().height) / 2))
        }
    }
}
