import AppKit
import SwiftUI
import Observation

/// Owns the public AppKit status item; SwiftUI owns the content of both surfaces.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let cameraManager = CameraManager(autoStart: false)
    let viewModel = CameraViewModel()
    private let hotKeys = PresetHotKeys()
    let globalShortcutStore = GlobalShortcutStore()
    private let globalActionHotKeys = GlobalActionHotKeys()
    private let previewController = CameraPreviewController()
    private lazy var diagnosticsViewModel = CameraDiagnosticsViewModel(cameraViewModel: viewModel)
    let textSize = AppTextSize()

    private lazy var automationService: CameraAutomationService = {
        let service = CameraAutomationService(
            cameraManager: cameraManager,
            viewModel: viewModel,
            openWindow: { [weak self] target in
                self?.openAutomationTarget(target)
            }
        )
        service.onStateChanged = { [weak self] in
            self?.syncWidgetSnapshot()
        }
        return service
    }()

    private lazy var automationURLRouter = AutomationURLRouter(service: automationService)
    private var ipcServer: AutomationIPCServer?
    private var shortcutMonitor: Any?
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var mainWindow: NSWindow?
    private var diagnosticsWindow: NSWindow?
    private var automationWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let raw = UserDefaults.standard.string(forKey: "appearanceMode") ?? ""
        (AppearanceMode(rawValue: raw) ?? .system).apply()

        guard NSClassFromString("XCTestCase") == nil else { return }
        CameraAutomationService.shared = automationService
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted unit tests use isolated settings and mock cameras. Never restore
        // real hardware settings or register the user's shortcuts in the test host.
        guard NSClassFromString("XCTestCase") == nil else { return }
        CameraAutomationService.shared = automationService

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "Camera Controls")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        popover.behavior = .transient
        // The status item popover can be active without an application menu.
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, NSApp.modalWindow == nil else { return event }
            // Leave text editing, sheets and unrelated windows to the responder chain.
            if let window = event.window, !(window.firstResponder is NSTextView),
               (window === self.mainWindow && !self.viewModel.showingSettings ||
                window === self.popover.contentViewController?.view.window),
               AppShortcuts.handleHistory(event, model: self.viewModel) {
                return nil
            }
            let handled = AppShortcuts.handle(
                event,
                textSize: self.textSize,
                openDiagnostics: self.showDiagnosticsWindow,
                openAutomation: self.showAutomationWindow
            )
            return handled ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(reevaluateRules(_:)), name: name, object: nil)
        }
        hotKeys.start(viewModel)
        globalActionHotKeys.start(store: globalShortcutStore) { [weak self] action in
            guard let self else { return }
            Task { @MainActor in
                _ = await self.automationService.execute(action.automationCommand)
            }
        }
        startAutomationIPCServer()
        observeCameras()
        observeWidgetSnapshot()
        Task { @MainActor [weak self] in
            self?.cameraManager.startDiscovery()
        }
    }

    @objc private func reevaluateRules(_ notification: Notification) {
        viewModel.ruleEngine.evaluate()
        if notification.name == NSWorkspace.didWakeNotification {
            Task { await viewModel.ruleEngine.checkCamera() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        hotKeys.stop()
        globalActionHotKeys.stop()
        ipcServer?.stop()
        ipcServer = nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        for url in urls {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.automationURLRouter.handle(url)
            }
        }
    }

    private func startAutomationIPCServer() {
        let service = automationService
        let server = AutomationIPCServer { request in
            await service.execute(request.command)
        }
        do {
            try server.start()
            ipcServer = server
        } catch {
            #if DEBUG
            print("[AutomationIPC] Failed to start local IPC server: \(error)")
            #endif
        }
    }

    private func ensurePopoverContent() {
        guard popover.contentViewController == nil else { return }
        popover.contentViewController = NSHostingController(rootView:
            MenuBarView(
                openFullControls: { [weak self] in self?.showMainWindow(settings: false) },
                openSettings: { [weak self] in self?.showMainWindow(settings: true) }
            )
            .environment(cameraManager)
            .environment(viewModel)
            .environment(previewController)
            .appTextSize(textSize)
        )
    }

    private func observeCameras() {
        let cameras = withObservationTracking {
            cameraManager.cameras
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeCameras() }
        }
        handleCameraListChange(cameras)
    }

    private func observeWidgetSnapshot() {
        withObservationTracking {
            _ = viewModel.selectedCamera?.id
            _ = viewModel.selectedCamera?.name
            _ = viewModel.presets
            _ = viewModel.activePresetID
            _ = viewModel.activePresetModified
            _ = viewModel.hasAnyAutoModeSupported
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeWidgetSnapshot() }
        }
        syncWidgetSnapshot()
    }

    private func syncWidgetSnapshot() {
        let cameraID = viewModel.selectedCamera?.id
        let cameraName = viewModel.selectedCamera?.name
        let items = viewModel.presets.map { preset in
            let url = AutomationURLScheme.url(for: .applyPreset(query: preset.id.uuidString, camera: cameraID))?.absoluteString
                ?? AutomationCommandFormatter.urlString(for: preset, cameraName: cameraName)
            return WidgetPresetItem(
                id: preset.id,
                name: preset.name,
                icon: preset.icon ?? "camera",
                tint: (preset.tint ?? .blue).rawValue,
                favorite: preset.favorite == true,
                isActive: viewModel.activePresetID == preset.id,
                isModified: viewModel.activePresetID == preset.id && viewModel.activePresetModified,
                applyURL: url
            )
        }
        let snapshot = WidgetPresetSnapshot(
            updatedAt: Date(),
            cameraID: cameraID,
            cameraName: cameraName,
            hasAnyAutoModeSupported: viewModel.hasAnyAutoModeSupported,
            presets: items
        )
        WidgetSnapshotStore.save(snapshot)
        WidgetSnapshotStore.reloadWidgets()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        viewModel.presetSync.refreshIfAutomatic()
        cameraManager.checkPermissionState()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        cameraManager.checkPermissionState()
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover.performClose(nil)
            viewModel.presetSync.refreshIfAutomatic()
            let menu = buildQuickActionsMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
        } else {
            togglePopover(relativeTo: sender)
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton? = nil) {
        guard let anchor = button ?? statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            viewModel.presetSync.refreshIfAutomatic()
            ensurePopoverContent()
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    // MARK: - Menu Bar Quick Actions Context Menu

    private func buildQuickActionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.font = .systemFont(ofSize: textSize.size)

        // Camera selection header / submenu
        if !cameraManager.cameras.isEmpty {
            let cameraTitle = viewModel.selectedCamera.map { "Camera: \($0.name)" } ?? "Select Camera"
            let cameraMenuItem = NSMenuItem(title: cameraTitle, action: nil, keyEquivalent: "")
            let cameraSubmenu = NSMenu()
            cameraSubmenu.font = .systemFont(ofSize: textSize.size)
            for camera in cameraManager.cameras {
                let item = NSMenuItem(title: camera.name, action: #selector(quickSelectCamera(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = camera.id
                item.state = (camera.id == viewModel.selectedCameraID) ? .on : .off
                cameraSubmenu.addItem(item)
            }
            cameraMenuItem.submenu = cameraSubmenu
            menu.addItem(cameraMenuItem)
        } else {
            let noCamera = NSMenuItem(title: "No Cameras Connected", action: nil, keyEquivalent: "")
            noCamera.isEnabled = false
            menu.addItem(noCamera)
        }

        // Presets quick actions
        if !viewModel.presets.isEmpty {
            menu.addItem(.separator())
            let favorites = viewModel.presets.filter { $0.favorite == true }
            for preset in favorites {
                let item = makePresetMenuItem(preset)
                menu.addItem(item)
            }

            let allPresetsItem = NSMenuItem(title: favorites.isEmpty ? "Presets" : "All Presets", action: nil, keyEquivalent: "")
            let presetsSubmenu = NSMenu()
            presetsSubmenu.font = .systemFont(ofSize: textSize.size)
            for preset in viewModel.presets {
                presetsSubmenu.addItem(makePresetMenuItem(preset))
            }
            allPresetsItem.submenu = presetsSubmenu
            menu.addItem(allPresetsItem)

            if !favorites.isEmpty {
                let cycle = NSMenuItem(title: "Next Favorite Preset", action: #selector(quickCycleFavoritePreset), keyEquivalent: "")
                cycle.target = self
                menu.addItem(cycle)
            }
        }

        // Hardware quick actions
        if viewModel.selectedCamera?.uvcDevice != nil {
            menu.addItem(.separator())

            if viewModel.hasAnyAutoModeSupported {
                let autoLock = NSMenuItem(
                    title: viewModel.isAutoLocking ? "Auto Adjust & Lock…" : "Auto Adjust & Lock",
                    action: #selector(quickAutoLock),
                    keyEquivalent: ""
                )
                autoLock.target = self
                autoLock.isEnabled = !viewModel.isAutoLocking && !viewModel.isLoading
                menu.addItem(autoLock)
            }

            if viewModel.autoExposureSupported {
                let item = NSMenuItem(title: "Auto Exposure", action: #selector(quickToggleAutoExposure), keyEquivalent: "")
                item.target = self
                item.state = viewModel.autoExposureEnabled ? .on : .off
                menu.addItem(item)
            }
            if viewModel.whiteBalanceAutoSupported {
                let item = NSMenuItem(title: "Auto White Balance", action: #selector(quickToggleAutoWhiteBalance), keyEquivalent: "")
                item.target = self
                item.state = viewModel.whiteBalanceAutoEnabled ? .on : .off
                menu.addItem(item)
            }
            if viewModel.focusAutoSupported {
                let item = NSMenuItem(title: "Auto Focus", action: #selector(quickToggleAutoFocus), keyEquivalent: "")
                item.target = self
                item.state = viewModel.focusAutoEnabled ? .on : .off
                menu.addItem(item)
            }

            let undo = NSMenuItem(title: "Undo Last Change", action: #selector(quickUndo), keyEquivalent: "")
            undo.target = self
            undo.isEnabled = viewModel.canUndo
            menu.addItem(undo)
            let redo = NSMenuItem(title: "Redo Last Change", action: #selector(quickRedo), keyEquivalent: "")
            redo.target = self
            redo.isEnabled = viewModel.canRedo
            menu.addItem(redo)

            if viewModel.hasSupportedControls {
                let reset = NSMenuItem(title: "Reset All Controls", action: #selector(quickResetAll), keyEquivalent: "")
                reset.target = self
                menu.addItem(reset)
            }
        }

        menu.addItem(.separator())
        let controls = menu.addItem(withTitle: "Open Full Controls", action: #selector(openFullControls), keyEquivalent: "o")
        controls.target = self
        let automation = menu.addItem(withTitle: "Automation & Integrations…", action: #selector(openAutomation), keyEquivalent: "A")
        automation.target = self
        let diagnostics = menu.addItem(withTitle: "Camera Diagnostics…", action: #selector(openDiagnostics), keyEquivalent: "D")
        diagnostics.target = self
        let settings = menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MacWebcamController", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private func makePresetMenuItem(_ preset: CameraPreset) -> NSMenuItem {
        let title = (viewModel.activePresetID == preset.id && viewModel.activePresetModified)
            ? "\(preset.name) (Modified)"
            : preset.name
        let item = NSMenuItem(title: title, action: #selector(quickApplyPreset(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = preset.id.uuidString
        item.isEnabled = viewModel.canApply(preset)
        item.state = (viewModel.activePresetID == preset.id) ? .on : .off
        if let image = NSImage(systemSymbolName: preset.icon ?? "camera", accessibilityDescription: nil) {
            image.isTemplate = true
            item.image = image
        }
        return item
    }

    @objc private func quickSelectCamera(_ sender: NSMenuItem) {
        guard let cameraID = sender.representedObject as? String,
              let camera = cameraManager.cameras.first(where: { $0.id == cameraID }) else { return }
        viewModel.selectCamera(camera)
    }

    @objc private func quickApplyPreset(_ sender: NSMenuItem) {
        guard let rawID = sender.representedObject as? String,
              let presetID = UUID(uuidString: rawID),
              let preset = viewModel.presets.first(where: { $0.id == presetID }) else { return }
        viewModel.applyPreset(preset)
    }

    @objc private func quickCycleFavoritePreset() {
        viewModel.cyclePreset(favoritesOnly: true)
    }

    @objc private func quickAutoLock() {
        Task { @MainActor in
            await viewModel.performAutoLock()
        }
    }

    @objc private func quickToggleAutoExposure() {
        viewModel.setAutoExposure(!viewModel.autoExposureEnabled)
    }

    @objc private func quickToggleAutoWhiteBalance() {
        viewModel.setWhiteBalanceAuto(!viewModel.whiteBalanceAutoEnabled)
    }

    @objc private func quickToggleAutoFocus() {
        viewModel.setFocusAuto(!viewModel.focusAutoEnabled)
    }

    @objc private func quickRedo() {
        viewModel.redoCameraChange()
    }

    @objc private func quickUndo() {
        viewModel.undoCameraChange()
    }

    @objc private func quickResetAll() {
        viewModel.resetToDefaults()
    }

    @objc private func openFullControls() { showMainWindow(settings: false) }
    @objc fileprivate func openSettings() { showMainWindow(settings: true) }
    @objc private func openDiagnostics() { showDiagnosticsWindow() }
    @objc fileprivate func openAutomation() { showAutomationWindow() }

    private func openAutomationTarget(_ target: AppWindowTarget) {
        switch target {
        case .controls:    showMainWindow(settings: false)
        case .settings:    showMainWindow(settings: true)
        case .diagnostics: showDiagnosticsWindow()
        case .automation:  showAutomationWindow()
        case .popover:     togglePopover()
        }
    }

    private func showMainWindow(settings: Bool) {
        popover.performClose(nil)
        viewModel.showingSettings = settings
        cameraManager.checkPermissionState()
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Camera Controls"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 400, height: 500)
            window.contentViewController = NSHostingController(rootView:
                MainWindowView(
                    openDiagnostics: { [weak self] in self?.showDiagnosticsWindow() },
                    openAutomation: { [weak self] in self?.showAutomationWindow() }
                )
                .environment(cameraManager)
                .environment(viewModel)
                .environment(previewController)
                .appTextSize(textSize)
            )
            window.center()
            mainWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        mainWindow?.deminiaturize(nil)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate func showDiagnosticsWindow() {
        popover.performClose(nil)
        cameraManager.checkPermissionState()
        if diagnosticsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Camera Diagnostics & Compatibility"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 720, height: 520)
            window.contentViewController = NSHostingController(rootView:
                DiagnosticsView()
                    .environment(cameraManager)
                    .environment(diagnosticsViewModel)
                    .appTextSize(textSize)
            )
            window.center()
            diagnosticsWindow = window
        }
        diagnosticsViewModel.refresh(
            cameraManager: cameraManager,
            preferredCameraID: viewModel.selectedCameraID
        )
        NSApp.setActivationPolicy(.regular)
        diagnosticsWindow?.deminiaturize(nil)
        diagnosticsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate func showAutomationWindow() {
        popover.performClose(nil)
        if automationWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Automation & Integrations"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 560, height: 540)
            window.contentViewController = NSHostingController(rootView:
                AutomationSettingsView(
                    ipcRunning: ipcServer?.isRunning ?? false,
                    ipcSocketPath: ipcServer?.socketPath ?? AutomationIPC.defaultSocketPath(),
                    onRefreshWidget: { [weak self] in self?.syncWidgetSnapshot() }
                )
                .environment(viewModel)
                .environment(globalShortcutStore)
                .appTextSize(textSize)
            )
            window.center()
            automationWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        automationWindow?.deminiaturize(nil)
        automationWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func windowClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === mainWindow || window === diagnosticsWindow || window === automationWindow else { return }
        if window === diagnosticsWindow {
            diagnosticsViewModel.cancelProbe()
            diagnosticsWindow = nil
        }
        let openWindows = [mainWindow, diagnosticsWindow, automationWindow].compactMap { $0 }
        if !openWindows.contains(where: { $0 !== window && $0.isVisible }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func handleCameraListChange(_ cameras: [CameraInfo]) {
        if let selected = viewModel.selectedCamera {
            if let refreshed = cameras.first(where: { $0.id == selected.id }) {
                if refreshed != selected { viewModel.selectCamera(refreshed) }
                return
            }
            viewModel.selectCamera(nil)
            viewModel.errorMessage = "Camera \"\(selected.name)\" was disconnected."
        }

        // Only a serial-backed identity can authorize migration across ports.
        let physicalMatches = cameras.filter {
            guard let identity = viewModel.lastSelectedPhysicalCameraID else { return false }
            return $0.uvcDevice?.persistentIdentity == identity
        }
        if physicalMatches.count > 1 {
            viewModel.errorMessage = "Multiple cameras report the same serial identity. Select a camera explicitly."
            return
        }
        if let sameCamera = physicalMatches.first {
            if let oldCameraID = viewModel.lastSelectedCameraID {
                SettingsPersistence().migrateCameraData(from: oldCameraID, to: sameCamera.id)
            }
            viewModel.selectCamera(sameCamera)
        } else if let sameCamera = cameras.first(where: { $0.id == viewModel.lastSelectedCameraID }),
                  viewModel.lastSelectedPhysicalCameraID == nil ||
                    sameCamera.uvcDevice?.persistentIdentity == viewModel.lastSelectedPhysicalCameraID {
            viewModel.selectCamera(sameCamera)
        } else if cameras.count == 1 {
            viewModel.selectCamera(cameras.first)
        } else if cameras.filter({ $0.uvcDevice != nil }).count == 1,
                  let singleUVC = cameras.first(where: { $0.uvcDevice != nil }) {
            viewModel.selectCamera(singleUVC)
        }
    }

}

@MainActor
enum AppShortcuts {
    static func handleHistory(_ event: NSEvent, model: CameraViewModel) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
        switch event.modifierFlags.intersection([.command, .shift, .control, .option]) {
        case .command where model.canUndo: model.undoCameraChange()
        case [.command, .shift] where model.canRedo: model.redoCameraChange()
        default: return false
        }
        return true
    }

    /// Match the typed character, so both a dedicated + key and Shift-= work.
    static func handle(
        _ event: NSEvent,
        textSize: AppTextSize,
        openDiagnostics: () -> Void,
        openAutomation: () -> Void = {}
    ) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard event.type == .keyDown, modifiers.contains(.command) else { return false }
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case ("+", .command), ("+", [.command, .shift]), ("=", .command): textSize.increase()
        case ("-", .command): textSize.decrease()
        case ("0", .command): textSize.reset()
        case ("d", [.command, .shift]): openDiagnostics()
        case ("a", [.command, .shift]): openAutomation()
        default: return false
        }
        return true
    }
}

@main
struct MacWebcamControllerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsView(
                openDiagnostics: { appDelegate.showDiagnosticsWindow() },
                openAutomation: { appDelegate.showAutomationWindow() }
            )
            .environment(appDelegate.viewModel)
            .appTextSize(appDelegate.textSize)
            .frame(width: 440, height: 560)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                Button("Automation & Integrations…") { appDelegate.openAutomation() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
        }
    }
}
