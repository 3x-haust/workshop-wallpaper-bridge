import Foundation
import Combine
import WorkshopWallpaperCore

@MainActor
final class WorkshopViewModel: ObservableObject {
    @Published private(set) var account: String?
    @Published private(set) var hasSavedSession = false
    /// A saved sign-in is waiting to try again after Steam could not be reached.
    @Published private(set) var isReconnecting = false
    @Published private(set) var operation: String? { didSet { if operation == nil { continueWhenIdle() } } }
    @Published private(set) var rows: [String: WorkshopRow.Content] = [:]
    /// Items asked about, with their authors and scores.
    @Published private(set) var about: [String: WorkshopItem] = [:]
    @Published private(set) var listing: WorkshopListing?
    @Published private(set) var statusKey = "workshop.ready"
    @Published private(set) var qrURL: String?
    @Published private(set) var authPrompt: String?
    @Published private(set) var items: [WorkshopItem] = []
    @Published private(set) var detail: WorkshopItem?
    @Published private(set) var page = 1
    @Published private(set) var total = 0
    @Published private(set) var pageCount: Int?
    @Published private(set) var hasNextPage = false
    @Published private(set) var completedBytes: UInt64 = 0
    @Published private(set) var totalBytes: UInt64 = 0
    @Published private(set) var downloads: [WorkshopDownload] = []
    @Published private(set) var selectedDownloadID: String?
    @Published private(set) var selectedAsset: WallpaperAsset?
    @Published private(set) var retryItem: WorkshopItem?
    @Published private(set) var preparationProgress: Double?
    @Published var filters: WorkshopSearchFilters
    @Published var query = ""
    @Published var sort = "popular"
    @Published var kindFilter = "all"
    @Published var genreFilter = ""
    @Published var pendingRemoval: WorkshopDownload?

    private weak var library: AppViewModel?
    private let client: SteamHelperTransport
    private let storage: WorkshopDownloads
    private let authentication: SteamAuthenticationStorage
    private let userDefaults: UserDefaults
    private static let filtersKey = "steamWorkshopSearchFilters"
    private static let automaticLoginKey = "steamWorkshopAutomaticLogin"
    private var requestID: String?
    /// Rows load one at a time behind everything the user asks for.
    private enum Question: Equatable { case row(WorkshopRow), about(String) }
    /// Asked one at a time while nothing else is.
    private var waiting: [Question] = []
    private var rowRequestID: String?
    /// The helper answers one request at a time, so this one follows the running row.
    private var heldCommand: SteamCommand?
    private var downloading: WorkshopItem?
    private var staging: URL?
    private let root: URL
    private var assetsStaging: URL?
    private var assetsAnswer: CheckedContinuation<Bool, Never>?
    private var stopping = false
    private var isResuming = false
    private var resumeFailures = 0
    private var resumeRetry: Task<Void, Never>?
    private let limitDelay: Duration
    private let resumeDelays: [Duration]
    private var reconnectAfterApplication = false
    private var applicationIntent: UUID?
    private var downloadIntent: UUID?
    private var pendingSelectionID: String?
    private var pendingSearch: SteamCommand?
    private var pageDetails: [String: WorkshopItem] = [:]
    private var requestedPlaybackID: String?
    private var playbackObservation: AnyCancellable?

    init(library: AppViewModel, root: URL, client: SteamHelperTransport? = nil, userDefaults: UserDefaults = .standard,
         resumeDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)], limitDelay: Duration = .seconds(1800)) {
        self.limitDelay = limitDelay
        self.library = library
        self.root = root
        self.userDefaults = userDefaults
        self.resumeDelays = resumeDelays
        filters = userDefaults.data(forKey: Self.filtersKey)
            .flatMap { try? JSONDecoder().decode(WorkshopSearchFilters.self, from: $0) } ?? WorkshopSearchFilters()
        storage = WorkshopDownloads(root: root.appending(path: "WorkshopDownloads"))
        authentication = SteamAuthenticationStorage(directory: root.appending(path: "Steam"))
        self.client = client ?? SteamHelperClient(authenticationDirectory: authentication.directory)
        self.client.onEvent = { [weak self] event in self?.receive(event) }
        self.client.onExit = { [weak self] in self?.helperExited() }
        hasSavedSession = authentication.hasSavedSession
        library.activeWorkshop = self
        refreshDownloads()
        playbackObservation = library.$playbackEvent.sink { [weak self] event in
            guard let self, let event, let id = requestedPlaybackID, selectedDownloadID == id else { return }
            switch event {
            case .ready(let assetID) where assetID == id:
                statusKey = "workshop.play.ready"
            case .failed(let assetID, _) where assetID == id:
                statusKey = "workshop.error.play"
            default: break
            }
        }
        if hasSavedSession, automaticLoginEnabled {
            begin(SteamCommand(id: UUID().uuidString, command: "resume"), operation: "login")
        }
    }

    var pageNumbers: [Int] {
        guard let pageCount, page <= pageCount else { return [page] }
        let count = min(5, pageCount)
        let start = min(max(1, page - 2), pageCount - count + 1)
        return Array(start...(start + (count - 1)))
    }

    private var automaticLoginEnabled: Bool {
        userDefaults.object(forKey: Self.automaticLoginKey) == nil || userDefaults.bool(forKey: Self.automaticLoginKey)
    }

    var isBusy: Bool { operation != nil }
    /// Steam is turning sign-ins away for a while.
    var isRateLimited: Bool { isReconnecting && statusKey == Self.rateLimitedKey }
    var isAuthenticated: Bool { account != nil }
    /// The user is typing or scanning, as opposed to the saved session reconnecting by itself.
    var isSigningIn: Bool { operation == "login" && !isResuming }
    var isChangingLibraryFiles: Bool {
        ["download", "finalizing", "inspecting", "importing", "preparing"].contains(operation)
    }
    var hasStoredAuthentication: Bool { authentication.hasStoredAuthentication }
    var canCancel: Bool { (requestID != nil || applicationIntent != nil) && !stopping }
    var selectedDownload: WorkshopDownload? { downloads.first { $0.id == selectedDownloadID } }
    var libraryAsset: WallpaperAsset? {
        guard let id = selectedDownloadID else { return nil }
        return library?.libraryAssets.first { $0.id == id }
    }

    func loginQR() {
        guard !isBusy else { return }
        userDefaults.set(true, forKey: Self.automaticLoginKey)
        begin(SteamCommand(id: UUID().uuidString, command: "loginQR"), operation: "login")
    }

    func login(username: String, password: String) {
        guard !isBusy, !username.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
        userDefaults.set(true, forKey: Self.automaticLoginKey)
        begin(SteamCommand(id: UUID().uuidString, command: "loginPassword", username: username, password: password), operation: "login")
    }

    func resume() {
        guard !isBusy else { return }
        userDefaults.set(true, forKey: Self.automaticLoginKey)
        begin(SteamCommand(id: UUID().uuidString, command: "resume"), operation: "login")
    }

    func submitGuard(_ code: String) {
        guard let id = requestID, operation == "login", !code.isEmpty else { return }
        do {
            try client.send(SteamCommand(id: id, command: "guard", code: code))
            authPrompt = nil
            statusKey = "workshop.auth.waiting"
        } catch { fail("workshop.error.connection") }
    }

    func search(page: Int = 1) {
        guard isAuthenticated, page > 0 else { return }
        let command = SteamCommand(id: UUID().uuidString, command: "search", query: query, page: page,
                                   sort: listing.map { $0.isSort ? $0.rawValue : sort } ?? sort,
                                   list: listing.flatMap { $0.isSort ? nil : $0.rawValue }, kind: kindFilter, genre: genreFilter,
                                   tagGroups: filters.tagGroups, excludedTags: filters.excludedTags.sorted())
        // Serialize helper requests, keeping only the latest requested page/filter combination.
        if operation == "search" {
            pendingSearch = command
        } else {
            begin(command, operation: "search")
        }
    }

    func show(_ listing: WorkshopListing?) {
        self.listing = listing
        query = ""
        search(page: 1)
    }

    func applyFilters() {
        search(page: 1)
    }

    func updateFilters(_ filters: WorkshopSearchFilters) {
        let ages = Set(WorkshopSearchFilters.Category.ageRating.tags)
        let previous = self.filters
        self.filters = filters.normalized()
        // Rows follow the allowed ages.
        if previous.includedTags.intersection(ages) != self.filters.includedTags.intersection(ages)
            || previous.excludedTags.intersection(ages) != self.filters.excludedTags.intersection(ages) { rows = [:] }
        if let data = try? JSONEncoder().encode(self.filters) {
            userDefaults.set(data, forKey: Self.filtersKey)
        }
        kindFilter = "all"
        genreFilter = ""
        search(page: 1)
    }

    // MARK: Discovery

    func load(_ row: WorkshopRow) {
        if case .items = rows[row.id] { return }
        guard !waiting.contains(.row(row)) else { return }
        rows[row.id] = nil
        waiting.append(.row(row))
        loadNextRow()
    }

    /// Asks who made an item and how it is rated.
    func loadAbout(_ id: String) {
        guard Self.validID(id), about[id] == nil, !waiting.contains(.about(id)) else { return }
        waiting.insert(.about(id), at: rowRequestID == nil ? 0 : min(1, waiting.count))
        loadNextRow()
    }

    /// Opens the row's search in the Workshop tab, where it can be paged and refined.
    func showAll(_ row: WorkshopRow) {
        listing = nil
        filters = row.filters(ages: filters)
        query = row.query
        sort = row.sort
        kindFilter = "all"
        genreFilter = ""
        search(page: 1)
    }

    func item(_ id: String?) -> WorkshopItem? {
        guard let id else { return nil }
        if let item = items.first(where: { $0.id == id }) { return item }
        for case .items(let items) in rows.values {
            if let item = items.first(where: { $0.id == id }) { return item }
        }
        return nil
    }

    private func continueWhenIdle() {
        loadNextRow()
        // After the change that ended the operation is complete.
        if library?.needsSceneAssets == true { Task { fetchNeededSceneAssets() } }
    }

    private func loadNextRow() {
        guard rowRequestID == nil, requestID == nil, isAuthenticated, !stopping, let next = waiting.first else { return }
        let command: SteamCommand
        switch next {
        case .row(let row):
            let filters = row.filters(ages: filters)
            command = SteamCommand(id: UUID().uuidString, command: "search", query: row.query, page: 1, sort: row.sort,
                                   kind: "all", genre: "", tagGroups: filters.tagGroups, excludedTags: filters.excludedTags.sorted())
        case .about(let id): command = SteamCommand(id: UUID().uuidString, command: "details", itemID: id)
        }
        rowRequestID = command.id
        do { try client.send(command) }
        catch {
            rowRequestID = nil
            waiting.removeAll()
        }
    }

    private func receiveRow(_ event: SteamEvent) {
        if event.type == "error", event.code?.lowercased() == "disconnected" {
            helperExited()
            return
        }
        guard ["items", "detail", "error"].contains(event.type) else { return }
        rowRequestID = nil
        if !waiting.isEmpty {
            switch waiting.removeFirst() {
            case .row(let row):
                let items = (event.items ?? []).filter { Self.validID($0.id) }
                rows[row.id] = event.type == "items" ? .items(items) : .failed
            case .about(let id):
                if let item = event.item, item.id == id { about[id] = item }
            }
        }
        if let command = heldCommand {
            heldCommand = nil
            send(command)
        } else {
            loadNextRow()
        }
    }

    private func send(_ command: SteamCommand) {
        do { try client.send(command) }
        catch { stop(status: "workshop.error.helper", deleteCredentials: false, reconnect: isAuthenticated) }
    }

    func showDetails(_ item: WorkshopItem) {
        guard !isBusy, isAuthenticated, Self.validID(item.id) else { return }
        if let cached = pageDetails[item.id] {
            detail = cached
            statusKey = "workshop.detail.ready"
            return
        }
        detail = item
        begin(SteamCommand(id: UUID().uuidString, command: "details", itemID: item.id), operation: "details")
    }

    func download(_ item: WorkshopItem) {
        guard !isBusy, isAuthenticated, Self.validID(item.id) else { return }
        guard !downloads.contains(where: { $0.id == item.id }) else {
            selectDownload(item.id)
            return
        }
        do {
            let directory = try storage.begin(itemID: item.id)
            requestedPlaybackID = nil
            applicationIntent = library?.beginApplicationIntent()
            downloadIntent = applicationIntent
            staging = directory
            downloading = item
            retryItem = nil
            completedBytes = 0
            totalBytes = 0
            begin(SteamCommand(id: UUID().uuidString, command: "download", itemID: item.id, directory: directory.path), operation: "download")
        } catch { statusKey = "workshop.error.storage" }
    }

    // MARK: Scene assets

    /// Gets the shared files of the account's own Wallpaper Engine once a scene needs them.
    func fetchNeededSceneAssets() {
        guard let library, library.needsSceneAssets else { return }
        fetchSceneAssets()
    }

    func fetchSceneAssets() {
        guard !isBusy, !stopping, isAuthenticated else { return }
        operation = "assets"
        Task {
            _ = await downloadSceneAssets()
            finishApplication()
        }
    }

    /// Part of a running operation, which goes on afterwards unless the connection was stopped.
    private func downloadSceneAssets() async -> Bool {
        guard let library, isAuthenticated, !stopping else { return false }
        operation = "assets"
        statusKey = "workshop.working.assets"
        completedBytes = 0
        totalBytes = 0
        library.sceneAssetsWereRequested()
        let directory = root.appending(path: Self.assetsStagingPrefix + UUID().uuidString, directoryHint: .isDirectory)
        do {
            removeSceneAssetsStaging()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            statusKey = "workshop.error.storage"
            return false
        }
        assetsStaging = directory
        let command = SteamCommand(id: UUID().uuidString, command: "assets", directory: directory.path)
        requestID = command.id
        let isComplete = await withCheckedContinuation { answer in
            assetsAnswer = answer
            if rowRequestID == nil { send(command) } else { heldCommand = command }
        }
        guard !stopping else { return false }
        defer { removeSceneAssetsStaging() }
        guard isComplete else { return false }
        do {
            try library.installSceneAssets(from: directory.appending(path: "assets", directoryHint: .isDirectory))
            statusKey = "workshop.assets.ready"
            return true
        } catch {
            statusKey = "workshop.error.assets"
            return false
        }
    }

    private func answerSceneAssets(_ isComplete: Bool) {
        assetsAnswer?.resume(returning: isComplete)
        assetsAnswer = nil
    }

    private static let assetsStagingPrefix = ".scene-assets-"

    /// Also those an earlier run of the app left behind.
    private func removeSceneAssetsStaging() {
        assetsStaging = nil
        let found = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for url in found where url.lastPathComponent.hasPrefix(Self.assetsStagingPrefix) { try? FileManager.default.removeItem(at: url) }
    }

    func retryDownload() {
        guard let retryItem else { return }
        download(retryItem)
    }

    func cancel() {
        guard canCancel else { return }
        library?.beginApplicationIntent()
        applicationIntent = nil
        requestedPlaybackID = nil
        pendingSelectionID = nil
        if operation == "login" { userDefaults.set(false, forKey: Self.automaticLoginKey) }
        if ["finalizing", "inspecting", "importing", "preparing"].contains(operation) {
            // Let the current file operation finish before releasing its write/delete gate.
            statusKey = "workshop.cancelled"
        } else {
            stop(status: "workshop.cancelled", deleteCredentials: false, reconnect: isAuthenticated && operation != "login")
        }
    }

    func logout() {
        guard !isBusy else { return }
        userDefaults.set(false, forKey: Self.automaticLoginKey)
        stop(status: "workshop.loggedOut", deleteCredentials: false)
    }

    func deleteSavedAuthentication() {
        guard !isBusy else { return }
        userDefaults.set(false, forKey: Self.automaticLoginKey)
        stop(status: "workshop.auth.deleted", deleteCredentials: true)
    }

    private func begin(_ command: SteamCommand, operation: String) {
        guard !isBusy else { return }
        cancelResumeRetry()
        isResuming = command.command == "resume"
        // Details belong only to the current result page and authenticated session.
        if operation == "search" || operation == "login" { pageDetails.removeAll() }
        self.operation = operation
        if operation == "login" { account = nil }
        requestID = command.id
        statusKey = "workshop.working.\(operation)"
        qrURL = nil
        authPrompt = nil
        if rowRequestID == nil { send(command) } else { heldCommand = command }
    }

    private func receive(_ event: SteamEvent) {
        if event.type == "disconnected" {
            // A new login closes any preceding connection before authenticating.
            if operation != "login" { helperExited() }
            return
        }
        if event.id == rowRequestID, !stopping {
            receiveRow(event)
            return
        }
        guard event.id == requestID, !stopping else { return }
        switch event.type {
        case "qr" where operation == "login":
            guard let value = event.url, let url = URL(string: value),
                  url.scheme == "https", url.host == "s.team" else {
                fail("workshop.error.protocol")
                return
            }
            qrURL = value
            statusKey = "workshop.auth.scan"
        case "authPrompt" where operation == "login":
            guard let prompt = event.prompt, ["emailCode", "twoFactor", "mobileApproval"].contains(prompt) else {
                fail("workshop.error.authentication")
                return
            }
            authPrompt = prompt
            statusKey = "workshop.auth.\(prompt)"
        case "authenticated" where operation == "login":
            guard let account = event.account, !account.isEmpty else {
                fail("workshop.error.protocol")
                return
            }
            self.account = account
            resumeFailures = 0
            finishRequest(status: "workshop.auth.connected")
            hasSavedSession = authentication.hasSavedSession
        case "items" where operation == "search":
            guard let items = event.items, let page = event.page, page > 0,
                  items.allSatisfy({ Self.validID($0.id) }) else {
                fail("workshop.error.protocol")
                return
            }
            if let command = pendingSearch {
                pendingSearch = nil
                finishRequest(status: "workshop.search.finished")
                begin(command, operation: "search")
                return
            }
            self.items = items
            self.page = page
            total = max(0, event.total ?? items.count)
            if let pageSize = event.pageSize, pageSize > 0 {
                pageCount = total > 0 ? (total - 1) / pageSize + 1 : 1
            } else {
                pageCount = nil
            }
            hasNextPage = pageCount.map { page < $0 } ?? false
            finishRequest(status: items.isEmpty ? "workshop.search.empty" : "workshop.search.finished")
        case "detail" where operation == "details":
            guard let item = event.item, item.id == detail?.id else {
                fail("workshop.error.protocol")
                return
            }
            detail = item
            about[item.id] = item
            if self.item(item.id) != nil { pageDetails[item.id] = item }
            finishRequest(status: "workshop.detail.ready")
        case "progress" where operation == "download" || operation == "assets":
            completedBytes = event.completed ?? 0
            totalBytes = UInt64(max(0, event.total ?? 0))
        case "completed" where operation == "download":
            guard let item = downloading, event.itemID == item.id, let staging else {
                fail("workshop.error.protocol")
                return
            }
            requestID = nil
            operation = "finalizing"
            let storage = self.storage
            let intent = downloadIntent
            Task {
                do {
                    let downloaded = try await Task.detached {
                        try storage.finish(itemID: item.id, title: item.title, staging: staging)
                    }.value
                    self.staging = nil
                    downloading = nil
                    downloadIntent = nil
                    refreshDownloads()
                    if statusKey == "workshop.working.download" { statusKey = "workshop.download.finished" }
                    if let intent, isCurrentIntent(intent) {
                        selectedDownloadID = downloaded.id
                        selectedAsset = nil
                        statusKey = "workshop.download.finished"
                        await inspectAndApply(downloaded, intent: intent)
                    }
                    finishApplication()
                } catch { fail("workshop.error.project") }
            }
        case "completed" where operation == "assets":
            requestID = nil
            answerSceneAssets(true)
        case "error":
            switch event.code?.lowercased() {
            case "disconnected": helperExited()
            case "credentialstoragefailed": stop(status: "workshop.error.storage", deleteCredentials: false)
            default:
                let key = Self.errorKey(event.code)
                let assetsKey = key == "workshop.error.access" ? "workshop.error.assets.access" : "workshop.error.assets"
                fail(operation == "assets" && key != "workshop.error.authentication" ? assetsKey : key)
            }
        default:
            fail("workshop.error.protocol")
        }
    }

    private func finishRequest(status: String) {
        requestID = nil
        operation = nil
        qrURL = nil
        authPrompt = nil
        statusKey = status
    }

    private func fail(_ key: String) {
        let invalidSession = operation == "login" || ["workshop.error.authentication", "workshop.error.protocol", "workshop.error.connection"].contains(key)
        guard isAuthenticated, !invalidSession else {
            stop(status: key, deleteCredentials: false, reconnect: reconnectAfterApplication && !invalidSession)
            return
        }
        // A completed request error does not invalidate an otherwise live Steam session.
        if operation == "assets" {
            requestID = nil
            statusKey = key
            answerSceneAssets(false)
            return
        }
        applicationIntent = nil
        downloadIntent = nil
        pendingSelectionID = nil
        pendingSearch = nil
        retryItem = downloading ?? retryItem
        finishRequest(status: discardStaging(status: key))
    }

    private func helperExited() {
        let wasAuthenticated = isAuthenticated
        account = nil
        rowRequestID = nil
        heldCommand = nil
        qrURL = nil
        authPrompt = nil
        hasSavedSession = authentication.hasSavedSession
        guard !stopping else { return }
        if ["finalizing", "inspecting", "importing", "preparing"].contains(operation) {
            // Recovery must not release the local file-write gate while work is suspended.
            reconnectAfterApplication = reconnectAfterApplication || (wasAuthenticated && hasSavedSession && automaticLoginEnabled)
            return
        }
        stop(status: requestID == nil ? "workshop.disconnected" : "workshop.error.connection",
             deleteCredentials: false, reconnect: wasAuthenticated)
    }

    private func discardStaging(status: String) -> String {
        var finalStatus = status
        if let staging {
            do { try storage.discard(staging: staging) }
            catch { finalStatus = "workshop.error.cleanup" }
        }
        staging = nil
        downloading = nil
        return finalStatus
    }

    /// Steam drops connections and refuses some sign-ins for a while; the saved session is still good.
    /// Only repeated refusals mean that it has really expired.
    private func scheduleResumeRetry(after status: String) {
        let isRefusal = status == "workshop.error.authentication"
        let isLimited = status == Self.rateLimitedKey
        guard status == "workshop.error.connection" || isRefusal || isLimited, hasSavedSession, automaticLoginEnabled,
              !resumeDelays.isEmpty, !isRefusal || resumeFailures < 2 else {
            resumeFailures = 0
            return
        }
        // More tries would only make Steam wait longer.
        let delay = isLimited ? limitDelay : resumeDelays[min(resumeFailures, resumeDelays.count - 1)]
        resumeFailures += 1
        isReconnecting = true
        resumeRetry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.isBusy, !self.isAuthenticated else { return }
            self.begin(SteamCommand(id: UUID().uuidString, command: "resume"), operation: "login")
        }
    }

    private func cancelResumeRetry() {
        resumeRetry?.cancel()
        resumeRetry = nil
        isReconnecting = false
    }

    private func stop(status: String, deleteCredentials: Bool, reconnect: Bool = false) {
        guard !stopping else { return }
        stopping = true
        cancelResumeRetry()
        rowRequestID = nil
        heldCommand = nil
        let resumeFailed = operation == "login" && isResuming
        account = nil
        reconnectAfterApplication = false
        applicationIntent = nil
        downloadIntent = nil
        pendingSelectionID = nil
        pendingSearch = nil
        requestID = nil
        operation = "stopping"
        qrURL = nil
        authPrompt = nil
        retryItem = downloading ?? retryItem
        answerSceneAssets(false)
        Task {
            await client.stop()
            if assetsStaging != nil { removeSceneAssetsStaging() }
            var finalStatus = discardStaging(status: status)
            if deleteCredentials {
                do { try authentication.deleteSavedSession() }
                catch { finalStatus = "workshop.error.credentials" }
            }
            hasSavedSession = authentication.hasSavedSession
            stopping = false
            finishRequest(status: finalStatus)
            if reconnect, hasSavedSession, automaticLoginEnabled {
                begin(SteamCommand(id: UUID().uuidString, command: "resume"), operation: "login")
            } else if resumeFailed {
                scheduleResumeRetry(after: finalStatus)
            }
        }
    }

    func selectDownload(_ id: String) {
        guard let download = downloads.first(where: { $0.id == id }), !stopping else { return }
        guard !isBusy || ["download", "finalizing", "inspecting", "importing", "assets"].contains(operation) else { return }
        requestedPlaybackID = nil
        applicationIntent = library?.beginApplicationIntent()
        selectedDownloadID = id
        selectedAsset = nil
        if isBusy {
            pendingSelectionID = id
            return
        }
        guard let intent = applicationIntent else { return }
        operation = "inspecting"
        Task {
            await inspectAndApply(download, intent: intent)
            finishApplication()
        }
    }

    private func isCurrentIntent(_ intent: UUID) -> Bool {
        applicationIntent == intent && library?.applicationIntentID == intent
    }

    private func inspectAndApply(_ download: WorkshopDownload, intent: UUID) async {
        operation = "inspecting"
        let storage = self.storage
        let asset: WallpaperAsset
        do { asset = try await Task.detached { try storage.scan(download) }.value }
        catch {
            if isCurrentIntent(intent) { statusKey = "workshop.error.project" }
            return
        }
        guard isCurrentIntent(intent), let library else { return }
        selectedAsset = asset
        guard !library.isWorking else {
            statusKey = "workshop.error.busy"
            return
        }
        operation = "importing"
        do {
            let imported = try await library.importAssets([asset], preservingExisting: true)
            guard isCurrentIntent(intent), let retained = imported.first else { return }
            guard retained.supportStatus == .playable else {
                statusKey = "workshop.play.unsupported"
                return
            }
            var missingAssets: String?
            if retained.kind == .scene, SceneEngineRendererConfiguration.assetsDirectoryURL() == nil {
                // Without them the scene is prepared as far as it goes.
                if await !downloadSceneAssets() {
                    missingAssets = statusKey
                    library.sceneAssetsWereRefused(for: retained.id)
                }
                guard isCurrentIntent(intent), !stopping else { return }
            }
            operation = "preparing"
            statusKey = "workshop.working.preparing"
            preparationProgress = nil
            do {
                try await library.prepareWorkshopAsset(retained, intent: intent) { [weak self] progress in
                    guard let self, self.isCurrentIntent(intent) else { return }
                    self.preparationProgress = min(1, max(0, progress))
                }
            } catch {
                if isCurrentIntent(intent) {
                    statusKey = missingAssets ?? (error is SceneVideoRenderError
                        ? "workshop.error.prepare.renderer" : "workshop.error.prepare")
                }
                return
            }
            guard isCurrentIntent(intent) else { return }
            // Content readiness is still separate from a completed render.
            requestPlayback(retained.id, library: library)
        } catch {
            if isCurrentIntent(intent) {
                statusKey = (error as? SteamBridgeError) == .busy ? "workshop.error.busy" : "workshop.error.import"
            }
        }
    }

    private func finishApplication() {
        // Stopping clears the rest by itself.
        guard !stopping else { return }
        let id = applicationIntent == library?.applicationIntentID ? pendingSelectionID : nil
        pendingSelectionID = nil
        operation = nil
        preparationProgress = nil
        applicationIntent = nil
        if let id { selectDownload(id) }
        if !isBusy, reconnectAfterApplication {
            stop(status: "workshop.disconnected", deleteCredentials: false, reconnect: true)
        }
    }

    func importSelected() {
        guard !isBusy, let id = selectedDownloadID else { return }
        selectDownload(id)
    }

    func applySelected() {
        guard !isBusy, let asset = libraryAsset, let library else { return }
        guard asset.supportStatus == .playable else {
            statusKey = "workshop.play.unsupported"
            return
        }
        guard !library.isWorking else {
            statusKey = "workshop.error.busy"
            return
        }
        requestPlayback(asset.id, library: library)
    }

    private func requestPlayback(_ id: String, library: AppViewModel) {
        requestedPlaybackID = id
        statusKey = "workshop.play.requested"
        if !library.selectAndApplyLibraryAsset(id) {
            requestedPlaybackID = nil
            statusKey = "workshop.error.play"
        }
    }

    func removeDownloaded(_ download: WorkshopDownload) {
        guard !isBusy else { return }
        pendingRemoval = nil
        do {
            try storage.remove(download)
            if selectedDownloadID == download.id {
                selectedDownloadID = nil
                selectedAsset = nil
            }
            refreshDownloads()
            statusKey = "workshop.download.removed"
        } catch { statusKey = "workshop.error.storage" }
    }

    func refreshDownloads() {
        do {
            downloads = try storage.load()
            if let selectedDownloadID, !downloads.contains(where: { $0.id == selectedDownloadID }) {
                self.selectedDownloadID = nil
                selectedAsset = nil
                requestedPlaybackID = nil
            }
        }
        catch { statusKey = "workshop.error.storage" }
    }

    static let rateLimitedKey = "workshop.error.rateLimited"

    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) } && UInt64(value).map { $0 > 0 } == true
    }

    private static func errorKey(_ code: String?) -> String {
        switch code?.lowercased() {
        case "ratelimited": rateLimitedKey
        case "accessdenied", "license", "ownership", "access_denied": "workshop.error.access"
        case "authentication", "invalidpassword", "expired", "revoked", "auth_failed",
             "authenticationrequired", "authenticationfailed", "credentialsunavailable": "workshop.error.authentication"
        case "wrong_app", "wrongapp", "unsupported", "collection": "workshop.error.unsupported"
        case "unsafe_path", "unsafepath", "path", "credentialstoragefailed": "workshop.error.storage"
        case "missingmanifest", "integrityfailed", "downloadfailed": "workshop.error.project"
        case "unavailable", "requestfailed", "invalidrequest", "busy": "workshop.error.request"
        default: "workshop.error.connection"
        }
    }
}
