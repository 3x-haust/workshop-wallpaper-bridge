import SwiftUI
import WorkshopWallpaperCore

private enum BrowserPage: String, CaseIterable, Hashable {
    case library, discover, workshop

    var titleKey: String {
        switch self {
        case .library: "tab.library"
        case .discover: "tab.discover"
        case .workshop: "tab.workshop"
        }
    }

    var symbol: BrowserSymbol {
        switch self {
        case .library: .image
        case .discover: .compass
        case .workshop: .steam
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject private var workshop: WorkshopViewModel
    @State private var selectedPage: BrowserPage
    @State private var workshopItemID: String?
    @State private var showsAccount = false
    @State private var showsDisplays = false
    @State private var showsDetails = false
    @AppStorage(DisplaySelectionPanel.showsAtStartKey) private var showsDisplaysAtStart = true

    init(model: AppViewModel) {
        self.model = model
        self.workshop = model.workshop
        var page = model.libraryAssets.isEmpty ? BrowserPage.workshop : .library
        #if DEBUG
        page = DevSession.selectedTab.flatMap(BrowserPage.init) ?? page
        #endif
        _selectedPage = State(initialValue: page)
    }

    var body: some View {
        GeometryReader { geometry in
            let hasInspector = geometry.size.width >= 900
            HStack(spacing: 0) {
                browser(hasInspector: hasInspector)
                    .blur(radius: showsDisplays ? 14 : 0)
                    .disabled(showsDisplays)
                    .overlay(alignment: .top) {
                        if showsDisplays {
                            ZStack(alignment: .top) {
                                Color.black.opacity(0.08).contentShape(Rectangle())
                                    .onTapGesture { showsDisplays = false }
                                DisplaySelectionPanel(model: model) { showsDisplays = false }
                            }
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .clipped()
                if hasInspector { inspectorColumn(width: max(305, geometry.size.width * 0.2)) }
            }
            .animation(.easeOut(duration: 0.18), value: showsDisplays)
            .modifier(BrowserDialogs(model: model))
            .sheet(isPresented: $showsDetails) { detailSheet }
        }
        .frame(minWidth: 640, minHeight: 560)
        .background(BrowserPalette.background)
        .ignoresSafeArea()
        .foregroundStyle(BrowserPalette.text)
        .preferredColorScheme(.dark)
        .tint(BrowserPalette.accent)
        .modifier(LibraryRemovalConfirmation(model: model, isActive: !showsDetails))
        .sheet(isPresented: $showsAccount) {
            WorkshopAuthenticationView(model: model, workshop: workshop)
        }
        .alert(item: $model.updateAlert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text(model.L("common.ok"))))
        }
        .onChange(of: model.isBrowsing, initial: true) { _, isBrowsing in
            if isBrowsing { model.chooseDisplay() }
            showsDisplays = isBrowsing && showsDisplaysAtStart && model.connectedDisplays.count > 1 && model.requestedPage == nil
        }
        .onChange(of: model.requestedPage, initial: true) { _, page in
            guard let page else { return }
            showsDisplays = false
            selectedPage = page == .workshop ? .workshop : .library
            model.requestedPage = nil
        }
        #if DEBUG
        .onChange(of: selectedPage) { _, page in DevSession.selectedTab = page.rawValue }
        #endif
    }

    // MARK: Browser column

    private func browser(hasInspector: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrowserTitle(text: model.L("app.title"))
                Spacer(minLength: 8)
                if !hasInspector { accountButton }
            }
            .font(.browser(14))
            // Room for the window's close, minimize and zoom buttons.
            .padding(.leading, 72)
            .frame(height: 29)
            if model.connectedDisplays.count > 1 { displayTitle }
            tabBar
            Group {
                switch selectedPage {
                case .library:
                    LibraryTabView(model: model, showsDetails: hasInspector ? nil : $showsDetails)
                case .discover:
                    DiscoverTabView(
                        model: model, workshop: workshop, selectedItemID: $workshopItemID, showsAccount: $showsAccount,
                        showsDetails: hasInspector ? nil : $showsDetails
                    ) { selectedPage = .workshop }
                case .workshop:
                    WorkshopTabView(
                        model: model, workshop: workshop, selectedItemID: $workshopItemID,
                        showsAccount: $showsAccount, showsDetails: hasInspector ? nil : $showsDetails
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            BrowserStatusStrip(model: model, workshop: workshop)
            PlaylistBar(model: model)
            LibraryAddBar(model: model) {
                if !hasInspector { closeButtons }
            }
        }
        .padding(.horizontal, 15).padding(.bottom, 14)
    }

    /// Which display the choices below are for.
    private var displayTitle: some View {
        let number = model.connectedDisplays.firstIndex { $0.id == model.selectedDisplayID }.map { $0 + 1 }
        return HStack(spacing: 17) {
            Text(number.map { String(format: model.L("displays.number"), $0) } ?? model.L("displays.all"))
                .font(.browserHeading(28))
            Button(model.L("displays.title")) { showsDisplays = true }.buttonStyle(BrowserButtonStyle()).fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.leading, 14).frame(height: 33)
    }

    private var tabBar: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(BrowserPage.allCases, id: \.self) { page in
                BrowserTab(title: model.L(page.titleKey), symbol: page.symbol, isSelected: selectedPage == page, menu: page == .library ? libraryMenu : []) {
                    selectedPage = page
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                BrowserHeaderButton(title: model.L("displays.open"), symbol: .display) { showsDisplays = true }
                BrowserHeaderButton(title: model.L("tab.settings"), symbol: .gear) { SettingsWindowCoordinator.shared.showSettings(model: model) }
                    .keyboardShortcut(",")
            }
            .padding(.bottom, 5)
        }
        .padding(.leading, 14).frame(height: 44, alignment: .bottom)
        .overlay(alignment: .bottom) { Capsule().fill(BrowserPalette.accent).frame(height: 3).offset(y: 3) }
        .padding(.bottom, 3)
    }

    private var libraryMenu: [BrowserMenuItem] {
        [
            BrowserMenuItem(title: model.L("library.wallpapers"), symbol: .image, isChecked: true) { selectedPage = .library },
            BrowserMenuItem(title: model.L("library.screenSaver"), symbol: .moon) { model.openScreenSaverSettings() }
        ]
    }

    // MARK: Inspector column

    private func inspectorColumn(width: CGFloat) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                HStack { Spacer(); accountButton }.frame(height: 29)
                inspector
            }
            HStack(spacing: 8) { Spacer(); closeButtons }
        }
        .padding(.trailing, 15).padding(.bottom, 14)
        .frame(width: width + 15)
    }

    @ViewBuilder
    private var inspector: some View {
        switch selectedPage {
        case .library: LibraryBrowserDetailView(model: model)
        case .discover, .workshop:
            WorkshopInspector(model: model, workshop: workshop, selectedItemID: workshopItemID, showsAccount: $showsAccount)
        }
    }

    private var detailSheet: some View {
        VStack(spacing: 12) {
            inspector
            HStack {
                Spacer()
                Button(model.L("common.close")) { showsDetails = false }
                    .buttonStyle(BrowserButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(15).frame(width: 380, height: 600)
        .background(BrowserPalette.background).foregroundStyle(BrowserPalette.text)
        .tint(BrowserPalette.accent)
        .modifier(BrowserDialogs(model: model))
        .modifier(LibraryRemovalConfirmation(model: model))
    }

    private var closeButtons: some View {
        HStack(spacing: 9) {
            Button(model.L("common.ok")) { SettingsWindowCoordinator.shared.close() }
                .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 95)
            Button(model.L("common.cancel")) { SettingsWindowCoordinator.shared.cancel(model: model) }
                .buttonStyle(BrowserButtonStyle(fills: true)).frame(width: 95)
        }
    }

    private var isConnecting: Bool {
        workshop.isReconnecting || (workshop.operation == "login" && workshop.hasSavedSession)
    }

    private var accountButton: some View {
        Button { showsAccount = true } label: {
            HStack(spacing: 6) {
                Circle().fill(workshop.isAuthenticated ? BrowserPalette.online : BrowserPalette.secondary.opacity(0.6))
                    .frame(width: 7, height: 7)
                Text(workshop.isAuthenticated ? "Steam" : model.L(isConnecting ? "workshop.browser.connecting" : "workshop.browser.connect")).lineLimit(1)
            }
            .font(.browserBold(11)).foregroundStyle(workshop.isAuthenticated ? BrowserPalette.dimmed.opacity(0.6) : BrowserPalette.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay { TitleRowClicks { showsAccount = true } }
        .accessibilityLabel(model.L("workshop.browser.account"))
        .accessibilityValue(workshop.account ?? model.L("workshop.browser.signInRequired"))
        .help(workshop.account ?? model.L("workshop.browser.account"))
    }
}

// MARK: - Footer

private struct LibraryAddBar<Trailing: View>: View {
    @ObservedObject var model: AppViewModel
    @ViewBuilder var trailing: Trailing
    @State private var showsImport = false

    var body: some View {
        HStack(spacing: 8) {
            BrowserMenu(items: [
                BrowserMenuItem(title: model.L("library.open.folder"), symbol: .folder) { showsImport = true },
                BrowserMenuItem(title: model.L("library.open.video"), symbol: .film, isEnabled: !model.isWorking) { model.chooseVideoFile() }
            ]) {
                BrowserLabel(model.L("library.open"), .upload)
            }
            .buttonStyle(BrowserButtonStyle(fills: true)).frame(maxWidth: 250)
            Spacer(minLength: 0)
            trailing
        }
        .sheet(isPresented: $showsImport) { LibraryImportSheet(model: model) }
    }
}

/// Progress and failures only; there is nothing to say while idle.
private struct BrowserStatusStrip: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel

    private var mutationsDisabled: Bool { workshop.isBusy || model.isWorking }
    private var isFailure: Bool { workshop.statusKey.contains(".error") }
    private var isWorkshopVisible: Bool {
        (isFailure && !workshop.isReconnecting) || workshop.retryItem != nil
            || (workshop.isBusy && !["search", "details", "login"].contains(workshop.operation))
    }

    var body: some View {
        if isWorkshopVisible {
            strip(text: model.L(workshop.statusKey), isFailure: isFailure && !workshop.isBusy, isBusy: workshop.isBusy) {
                progress
                if workshop.canCancel {
                    Button(model.L("common.cancel")) { workshop.cancel() }
                        .help(model.L(workshop.operation == "preparing" ? "workshop.prepare.cancel.help" : "workshop.cancel.help"))
                }
                if workshop.statusKey.hasPrefix("workshop.error.prepare"), let download = workshop.selectedDownload {
                    Button(model.L("workshop.prepare.retry")) { workshop.selectDownload(download.id) }
                        .disabled(mutationsDisabled)
                }
                if workshop.retryItem != nil {
                    Button(model.L("workshop.download.retry")) { workshop.retryDownload() }
                        .disabled(mutationsDisabled || !workshop.isAuthenticated)
                }
            }
        } else if model.isWorking {
            strip(text: model.status, isFailure: false, isBusy: true) {
                if let progress = model.importProgress {
                    ProgressView(value: progress.fraction).frame(width: 160)
                }
            }
        } else if let failure = model.failureMessage {
            strip(text: failure, isFailure: true, isBusy: false) {
                Button { model.dismissFailure() } label: { BrowserIcon(.close) }
                    .help(model.L("status.dismiss")).accessibilityLabel(model.L("status.dismiss"))
            }
        } else if let progress = model.visibleSceneRender {
            strip(text: model.L("status.scene.preparing"), isFailure: false, isBusy: true) {
                ProgressView(value: progress).frame(width: 160)
                Text(progress, format: .percent.precision(.fractionLength(0))).font(.browser(12.6))
            }
        }
    }

    private func strip<Actions: View>(text: String, isFailure: Bool, isBusy: Bool, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            if isBusy { ProgressView().controlSize(.small) }
            if isFailure { BrowserIcon(.warning).foregroundStyle(BrowserPalette.warning) }
            Text(text).font(.browser(14)).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actions()
        }
        .buttonStyle(BrowserButtonStyle())
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(BrowserPalette.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
        .padding(.top, 6)
    }

    @ViewBuilder
    private var progress: some View {
        if workshop.operation == "preparing", let value = workshop.preparationProgress, value.isFinite {
            let fraction = min(max(value, 0), 1)
            ProgressView(value: fraction).frame(width: 160)
            Text(fraction, format: .percent.precision(.fractionLength(0))).font(.browser(12.6))
        } else if workshop.operation == "download" || workshop.operation == "assets" {
            if workshop.totalBytes > 0 {
                ProgressView(value: Double(min(workshop.completedBytes, workshop.totalBytes)), total: Double(workshop.totalBytes))
                    .frame(width: 160)
            }
            Text("\(WorkshopInspector.byteCount(workshop.completedBytes)) / \(WorkshopInspector.byteCount(workshop.totalBytes))")
                .font(.browser(12.6)).fixedSize()
        }
    }
}

/// A small "?" that reveals an explanation in a popover.
struct HelpPopoverButton: View {
    let title: String
    let message: String
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            BrowserIcon(.question, size: 11)
                .frame(width: 16, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(BrowserPalette.accent)
        .accessibilityLabel(title)
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.browserBold(14))
                Text(message).font(.browser(14)).fixedSize(horizontal: false, vertical: true)
            }
            .padding().frame(width: 300)
        }
    }
}
