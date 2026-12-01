import AppKit
import SwiftUI

@MainActor
final class OrbitHubAppDelegate: NSObject, NSApplicationDelegate {
    let slotStore: SlotStore
    let launchExecutor: LaunchExecutor
    let airDropService: AirDropService
    let globalTriggerService: GlobalTriggerService
    let overlayPanelController: OverlayPanelController
    let launchAtLoginService: LaunchAtLoginService
    let slotEditor: SlotEditorViewModel

    private var ringPreviewController: RingPreviewWindowController?
    private var settingsController: SettingsWindowController?
    private var onboardingController: OnboardingWindowController?

    override init() {
        let store = SlotStore()
        AppLocalization.shared.apply(store.preferences.appLanguage, persistAppleLanguages: true)

        let executor = LaunchExecutor()
        let airDrop = AirDropService()
        let trigger = GlobalTriggerService(preferences: store.preferences)
        let overlay = OverlayPanelController(
            slotStore: store,
            launchExecutor: executor,
            airDropService: airDrop
        )

        self.slotStore = store
        self.launchExecutor = executor
        self.airDropService = airDrop
        self.globalTriggerService = trigger
        self.overlayPanelController = overlay
        self.launchAtLoginService = LaunchAtLoginService()
        self.slotEditor = SlotEditorViewModel(store: store, launchExecutor: executor)

        super.init()
        wireRuntimeServices()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        _ = globalTriggerService.start()

        if !slotStore.preferences.hasCompletedOnboarding {
            showOnboarding()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalTriggerService.stop()
        launchExecutor.stopObserving()
    }

    /// Opening OrbitHub again from Finder or Launchpad while it is running brings up Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func openRadialRingFromMenu() {
        overlayPanelController.present(mode: .shortcutPinned)
    }

    /// Opens the radial ring preview, rebuilding it from the current slots each time it is reopened.
    func showRingPreview() {
        if ringPreviewController?.isVisible != true {
            ringPreviewController = RingPreviewWindowController(slotStore: slotStore, launchExecutor: launchExecutor)
        }
        ringPreviewController?.present()
    }

    func showSettings(tab: SettingsTab? = nil) {
        if settingsController == nil {
            settingsController = SettingsWindowController(
                editor: slotEditor,
                triggerService: globalTriggerService,
                launchAtLogin: launchAtLoginService,
                onShowOnboarding: { [weak self] in
                    self?.showOnboarding()
                }
            )
        }
        settingsController?.present(tab: tab)
    }

    func showOnboarding() {
        if onboardingController == nil {
            onboardingController = OnboardingWindowController(
                editor: slotEditor,
                triggerService: globalTriggerService,
                launchAtLogin: launchAtLoginService,
                onOpenSettings: { [weak self] in
                    self?.showSettings(tab: .slots)
                },
                onClose: { [weak self] in
                    self?.completeOnboarding()
                }
            )
        }
        onboardingController?.present()
    }

    func requestAccessibilityPermission() {
        _ = globalTriggerService.requestAccessibilityPermission()
    }

    func exportConfigurationFromMenu() {
        slotEditor.exportConfigurationInteractively()
        presentPendingAlertIfNeeded()
    }

    func importConfigurationFromMenu() {
        slotEditor.importConfigurationInteractively()
        presentPendingAlertIfNeeded()
    }

    func syncConfigurationToRuntime() {
        AppLocalization.shared.apply(slotStore.preferences.appLanguage, persistAppleLanguages: true)
        globalTriggerService.updatePreferences(slotStore.preferences)
        overlayPanelController.syncFromStore()
        settingsController?.refreshLocalization()
        onboardingController?.refreshLocalization()
        ringPreviewController?.refreshLocalization()
    }

    // MARK: - Ring Right-Click Actions

    private func handleSlotContextAction(_ action: SlotContextAction, slot: LaunchSlot) {
        switch action {
        case .edit:
            slotEditor.beginEditing(slotID: slot.id)
            showSettings(tab: .slots)
        case .replaceTarget:
            slotEditor.chooseReplacementTarget(forSlotID: slot.id)
            presentPendingAlertIfNeeded()
        case .remove:
            slotEditor.removeSlot(id: slot.id)
            presentPendingAlertIfNeeded()
        case .openSettings:
            showSettings()
        }
    }

    /// Shows an editor error as a standalone alert when the Settings window is not there to display it.
    private func presentPendingAlertIfNeeded() {
        guard let message = slotEditor.alertMessage, settingsController?.isVisible != true else { return }
        slotEditor.alertMessage = nil

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("settings.alert.title")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.tr("common.ok"))
        NSApp.activate()
        alert.runModal()
    }

    private func completeOnboarding() {
        slotEditor.setPreference(\.hasCompletedOnboarding, to: true)
        // Release the window controller after its close notification has finished.
        Task { @MainActor [weak self] in
            self?.onboardingController = nil
        }
    }

    private func wireRuntimeServices() {
        globalTriggerService.onSummonHold = { [weak self] in
            self?.overlayPanelController.present(mode: .holdModifier)
        }

        globalTriggerService.onReleaseHold = { [weak self] in
            self?.overlayPanelController.handleHoldModifierReleased()
        }

        globalTriggerService.onToggleShortcut = { [weak self] in
            self?.overlayPanelController.togglePinned()
        }

        globalTriggerService.onKeyboardCommand = { [weak self] command in
            self?.overlayPanelController.handleKeyboardCommand(command)
        }

        overlayPanelController.onVisibilityChanged = { [weak self] isOpen, mode in
            self?.globalTriggerService.updateRingState(isOpen: isOpen, mode: mode)
        }

        overlayPanelController.onSlotContextAction = { [weak self] action, slot in
            self?.handleSlotContextAction(action, slot: slot)
        }

        slotEditor.onConfigurationChanged = { [weak self] in
            self?.syncConfigurationToRuntime()
        }
    }
}

@main
struct OrbitHubApp: App {
    @NSApplicationDelegateAdaptor(OrbitHubAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra(L10n.tr("app.name"), systemImage: "circle.hexagongrid") {
            StatusBarMenuContent(
                slotStore: appDelegate.slotStore,
                launchExecutor: appDelegate.launchExecutor,
                globalTriggerService: appDelegate.globalTriggerService,
                onOpenRadialRing: { appDelegate.openRadialRingFromMenu() },
                onOpenSettings: { appDelegate.showSettings() },
                onPreviewRing: { appDelegate.showRingPreview() },
                onRequestAccessibility: { appDelegate.requestAccessibilityPermission() },
                onExportConfiguration: { appDelegate.exportConfigurationFromMenu() },
                onImportConfiguration: { appDelegate.importConfigurationFromMenu() }
            )
        }
    }
}

private struct StatusBarMenuContent: View {
    let slotStore: SlotStore
    let launchExecutor: LaunchExecutor
    let globalTriggerService: GlobalTriggerService
    let onOpenRadialRing: () -> Void
    let onOpenSettings: () -> Void
    let onPreviewRing: () -> Void
    let onRequestAccessibility: () -> Void
    let onExportConfiguration: () -> Void
    let onImportConfiguration: () -> Void

    var body: some View {
        let _ = AppLocalization.shared.revision

        Text(L10n.tr("menu.slot_count_format", slotStore.slots.count))
            .font(.caption)
            .foregroundStyle(.secondary)

        if !globalTriggerService.isAccessibilityTrusted {
            Button(L10n.tr("menu.grant_accessibility")) {
                onRequestAccessibility()
            }
        } else if globalTriggerService.isListening {
            Text(L10n.tr("menu.trigger_active"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Divider()

        Button(openRingButtonTitle) {
            onOpenRadialRing()
        }

        Divider()

        if slotStore.slots.isEmpty {
            Text(L10n.tr("menu.empty_slots"))
                .disabled(true)
        } else {
            ForEach(slotStore.slots) { slot in
                Button("[\(slot.effectiveShortcutLetter)] \(slot.displayName)") {
                    Task { @MainActor in
                        try? await launchExecutor.execute(slot)
                    }
                }
            }
        }

        Divider()

        Button(L10n.tr("menu.settings")) {
            onOpenSettings()
        }
        .keyboardShortcut(",", modifiers: [.command])

        Button(L10n.tr("menu.preview_ring")) {
            onPreviewRing()
        }

        Divider()

        Button(L10n.tr("menu.export_config")) {
            onExportConfiguration()
        }

        Button(L10n.tr("menu.import_config")) {
            onImportConfiguration()
        }

        Divider()

        Button(L10n.tr("menu.quit")) {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: [.command])
    }

    private var openRingButtonTitle: String {
        let shortcut = slotStore.preferences.toggleShortcut
        if shortcut.isEnabled {
            return L10n.tr("menu.open_ring_format", shortcut.displayString)
        }
        return L10n.tr("menu.open_ring")
    }
}
