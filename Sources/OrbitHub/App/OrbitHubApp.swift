import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class OrbitHubAppDelegate: NSObject, NSApplicationDelegate {
    let slotStore: SlotStore
    let launchExecutor: LaunchExecutor
    let airDropService: AirDropService
    let globalTriggerService: GlobalTriggerService
    let overlayPanelController: OverlayPanelController
    private var ringPreviewController: RingPreviewWindowController?

    override init() {
        let store = SlotStore()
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

        super.init()
        wireRuntimeServices()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        _ = globalTriggerService.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalTriggerService.stop()
        launchExecutor.stopObserving()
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

    func requestAccessibilityPermission() {
        _ = globalTriggerService.requestAccessibilityPermission()
    }

    func syncConfigurationToRuntime() {
        globalTriggerService.updatePreferences(slotStore.preferences)
        overlayPanelController.syncFromStore()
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
                onPreviewRing: { appDelegate.showRingPreview() },
                onRequestAccessibility: { appDelegate.requestAccessibilityPermission() },
                onConfigurationImported: { appDelegate.syncConfigurationToRuntime() }
            )
        }
    }
}

private struct StatusBarMenuContent: View {
    let slotStore: SlotStore
    let launchExecutor: LaunchExecutor
    let globalTriggerService: GlobalTriggerService
    let onOpenRadialRing: () -> Void
    let onPreviewRing: () -> Void
    let onRequestAccessibility: () -> Void
    let onConfigurationImported: () -> Void

    var body: some View {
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

        Button(L10n.tr("menu.preview_ring")) {
            onPreviewRing()
        }

        Divider()

        Button(L10n.tr("menu.export_config")) {
            exportConfigurationInteractively()
        }

        Button(L10n.tr("menu.import_config")) {
            importConfigurationInteractively()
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

    @MainActor
    private func exportConfigurationInteractively() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.json]
        savePanel.nameFieldStringValue = "OrbitHub-Config.json"
        savePanel.canCreateDirectories = true

        NSApp.activate()
        if savePanel.runModal() == .OK, let destinationURL = savePanel.url {
            try? slotStore.exportConfiguration(to: destinationURL)
        }
    }

    @MainActor
    private func importConfigurationInteractively() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.json]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false

        NSApp.activate()
        if openPanel.runModal() == .OK, let sourceURL = openPanel.url {
            if (try? slotStore.importConfiguration(from: sourceURL)) != nil {
                onConfigurationImported()
            }
        }
    }
}
