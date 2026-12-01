import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class OrbitHubAppDelegate: NSObject, NSApplicationDelegate {
    let slotStore = SlotStore()
    let launchExecutor = LaunchExecutor()
    private var ringPreviewController: RingPreviewWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// Opens the radial ring preview, rebuilding it from the current slots each time it is reopened.
    func showRingPreview() {
        if ringPreviewController?.isVisible != true {
            ringPreviewController = RingPreviewWindowController(slotStore: slotStore, launchExecutor: launchExecutor)
        }
        ringPreviewController?.present()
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
                onPreviewRing: { appDelegate.showRingPreview() }
            )
        }
    }
}

private struct StatusBarMenuContent: View {
    let slotStore: SlotStore
    let launchExecutor: LaunchExecutor
    let onPreviewRing: () -> Void

    var body: some View {
        Text(L10n.tr("menu.slot_count_format", slotStore.slots.count))
            .font(.caption)
            .foregroundStyle(.secondary)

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
            try? slotStore.importConfiguration(from: sourceURL)
        }
    }
}
