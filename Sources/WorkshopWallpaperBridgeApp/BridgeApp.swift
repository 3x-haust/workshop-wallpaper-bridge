import AppKit
import Darwin
import SwiftUI

@main
@MainActor
enum WorkshopWallpaperBridgeEntryPoint {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--scene-script-worker"] {
            SceneScriptWorkerRuntime.run()
        } else {
            WorkshopWallpaperBridgeApplication.main()
        }
    }
}

struct WorkshopWallpaperBridgeApplication: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var model = AppViewModel()

    var body: some Scene {
        MenuBarExtra {
            StatusMenu(model: model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.menu)
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    private let instanceLock = DevSession.lockPath.map(AppInstanceLock.init(lockPath:)) ?? AppInstanceLock()
    #else
    private let instanceLock = AppInstanceLock()
    #endif

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard instanceLock.acquire() else {
            NSApp.terminate(nil)
            return
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Task.detached(priority: .background) { SceneVideoRenderer.removeAbandonedRecordings() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // macOS's own picture comes back once the person quits; at a restart the still stays until the wallpaper plays again.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        guard reason == nil, SystemWallpaperMode.isAvailable else { return }
        let mode = SystemWallpaperMode()
        if !mode.shownPictures().isEmpty { try? mode.restore() }
    }

    func applicationDidHide(_ notification: Notification) {
        restoreWallpaperWindows()
    }

    func applicationDidUnhide(_ notification: Notification) {
        restoreWallpaperWindows()
    }

    private func restoreWallpaperWindows() {
        Task { @MainActor in
            WallpaperPlayer.shared.restoreVisibleWindowsAfterAppWindowChange()
        }
    }
}

final class AppInstanceLock {
    private let lockPath: String
    private var fileDescriptor: Int32 = -1

    init(
        lockPath: String = URL(filePath: NSTemporaryDirectory())
            .appending(path: "com.workshop-wallpaper-bridge.app.lock")
            .path
    ) {
        self.lockPath = lockPath
    }

    func acquire() -> Bool {
        guard fileDescriptor < 0 else {
            return true
        }
        let descriptor = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            return false
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return false
        }
        fileDescriptor = descriptor
        return true
    }

    deinit {
        guard fileDescriptor >= 0 else {
            return
        }
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var model: AppViewModel
    @State private var didOpenInitialSettings = false

    var body: some View {
        Image(systemName: "photo.on.rectangle.angled")
            .accessibilityLabel("Workshop Wallpaper Bridge")
            .task {
                openInitialSettings()
            }
    }

    @MainActor
    private func openInitialSettings() {
        guard !didOpenInitialSettings else {
            return
        }
        didOpenInitialSettings = true
        SettingsWindowCoordinator.shared.show(model: model)
    }
}
