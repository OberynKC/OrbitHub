import AppKit
import SwiftUI

// MARK: - Settings Window Controller

/// Standard titled window hosting `SettingsWindowView`; reused across openings so tab and list state persist.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let editor: SlotEditorViewModel
    private let triggerService: GlobalTriggerService
    private let launchAtLogin: LaunchAtLoginService

    init(
        editor: SlotEditorViewModel,
        triggerService: GlobalTriggerService,
        launchAtLogin: LaunchAtLoginService,
        onShowOnboarding: @escaping () -> Void
    ) {
        self.editor = editor
        self.triggerService = triggerService
        self.launchAtLogin = launchAtLogin

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("settings.title")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 840, height: 600)

        let hostingView = NSHostingView(rootView: SettingsWindowView(
            editor: editor,
            triggerService: triggerService,
            launchAtLogin: launchAtLogin,
            onShowOnboarding: onShowOnboarding
        ))
        // The window keeps its own (restorable) frame; SwiftUI content adapts to it.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.center()
        window.setFrameAutosaveName("OrbitHub.SettingsWindow")

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func refreshLocalization() {
        window?.title = L10n.tr("settings.title")
    }

    /// Brings the window to the front, optionally switching to `tab`.
    func present(tab: SettingsTab? = nil) {
        if let tab {
            editor.selectedTab = tab
        }
        refreshLocalization()
        launchAtLogin.refresh()
        triggerService.refreshAccessibilityTrust()
        editor.refreshPreview()

        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        editor.cancelEditing()
        // A shortcut recording stops when the window resigns key; this also restores triggers if it did not.
        triggerService.setSuspended(false)
    }
}

// MARK: - Settings Root

/// Settings: slot composer, appearance, triggers, and general options.
struct SettingsWindowView: View {
    let editor: SlotEditorViewModel
    let triggerService: GlobalTriggerService
    let launchAtLogin: LaunchAtLoginService
    let onShowOnboarding: () -> Void

    var body: some View {
        let localization = AppLocalization.shared
        let languageRevision = localization.revision

        TabView(selection: tabBinding) {
            SlotComposerView(editor: editor)
                .tabItem { Label(L10n.tr("settings.tab.slots"), systemImage: "circle.hexagongrid") }
                .tag(SettingsTab.slots)

            AppearanceSettingsView(editor: editor)
                .tabItem { Label(L10n.tr("settings.tab.appearance"), systemImage: "paintpalette") }
                .tag(SettingsTab.appearance)

            TriggerSettingsView(editor: editor, triggerService: triggerService)
                .tabItem { Label(L10n.tr("settings.tab.triggers"), systemImage: "keyboard") }
                .tag(SettingsTab.triggers)

            GeneralSettingsView(editor: editor, launchAtLogin: launchAtLogin, onShowOnboarding: onShowOnboarding)
                .tabItem { Label(L10n.tr("settings.tab.general"), systemImage: "gearshape") }
                .tag(SettingsTab.general)
        }
        // Rebuilds AppKit-backed tab labels and pop-up pickers immediately when the interface language changes,
        // while `editor.selectedTab` and `editor.selectedSlotID` preserve the active view state.
        .id(languageRevision)
        .environment(\.locale, localization.resolved.locale)
        .padding(12)
        .frame(minWidth: 840, minHeight: 600)
        // The slot editor sheet shows its own alert while it is open.
        .alert(L10n.tr("settings.alert.title"), isPresented: alertBinding) {
            Button(L10n.tr("common.ok")) {
                editor.alertMessage = nil
            }
        } message: {
            Text(editor.alertMessage ?? "")
        }
        // Changes made outside Settings (ring right-click menu, menu bar import) refresh the preview too.
        .onChange(of: editor.slots) { _, _ in
            editor.refreshPreview()
        }
        .onChange(of: editor.preferences) { _, _ in
            editor.refreshPreview()
        }
    }

    private var tabBinding: Binding<SettingsTab> {
        Binding(
            get: { editor.selectedTab },
            set: { editor.selectedTab = $0 }
        )
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { editor.alertMessage != nil && editor.editingDraft == nil },
            set: { if !$0 { editor.alertMessage = nil } }
        )
    }
}

// MARK: - Preference Bindings

extension SlotEditorViewModel {
    /// Two-way binding to one preference field; writes are persisted and pushed to the runtime.
    func preferenceBinding<Value: Equatable>(_ keyPath: WritableKeyPath<AppPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { self.preferences[keyPath: keyPath] },
            set: { self.setPreference(keyPath, to: $0) }
        )
    }
}

// MARK: - Appearance

struct AppearanceSettingsView: View {
    let editor: SlotEditorViewModel

    var body: some View {
        HStack(spacing: 0) {
            Form {
                Section(L10n.tr("appearance.section.cards")) {
                    Picker(L10n.tr("appearance.material"), selection: materialBinding) {
                        ForEach(SurfaceMaterial.allCases.filter(\.isSupportedOnCurrentOS), id: \.self) { material in
                            Text(material.localizedTitle).tag(material)
                        }
                    }
                    if !SurfaceMaterial.liquidGlass.isSupportedOnCurrentOS {
                        Text(L10n.tr("appearance.liquid_glass_requirement"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker(L10n.tr("appearance.size"), selection: editor.preferenceBinding(\.cardSize)) {
                        ForEach(CardSizePreset.allCases, id: \.self) { size in
                            Text(size.localizedTitle).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(L10n.tr("appearance.upright"), isOn: editor.preferenceBinding(\.keepIconsAndLettersUpright))
                    Toggle(L10n.tr("appearance.running_indicator"), isOn: editor.preferenceBinding(\.showRunningAppIndicator))
                }

                Section {
                    Toggle(L10n.tr("appearance.anchor_center"), isOn: editor.preferenceBinding(\.anchorRingAtScreenCenter))
                } header: {
                    Text(L10n.tr("appearance.section.position"))
                } footer: {
                    Text(L10n.tr("appearance.anchor_center.footer"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(L10n.tr("appearance.section.motion")) {
                    LabeledContent(L10n.tr("appearance.speed")) {
                        HStack(spacing: 8) {
                            Slider(value: editor.preferenceBinding(\.animationSpeedMultiplier), in: AppPreferences.animationSpeedRange, step: 0.1)
                                .frame(minWidth: 140)
                            Text(String(format: "%.1fx", editor.preferences.animationSpeedMultiplier))
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    Toggle(L10n.tr("appearance.haptics"), isOn: editor.preferenceBinding(\.enableHapticFeedback))
                    Button(L10n.tr("appearance.replay")) {
                        editor.previewModel.replay()
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 380, idealWidth: 420, maxWidth: 460)

            Divider()

            RingPreviewPane(editor: editor)
                .padding(16)
                .frame(minWidth: 340)
        }
    }

    /// Shows the material actually rendered, so a stored Liquid Glass choice on macOS 14/15 maps to Translucent Glass.
    private var materialBinding: Binding<SurfaceMaterial> {
        Binding(
            get: { editor.preferences.surfaceMaterial.effectiveMaterial },
            set: { editor.setPreference(\.surfaceMaterial, to: $0) }
        )
    }
}

// MARK: - Triggers

struct TriggerSettingsView: View {
    let editor: SlotEditorViewModel
    let triggerService: GlobalTriggerService

    var body: some View {
        Form {
            Section {
                Picker(L10n.tr("triggers.hold_modifier"), selection: editor.preferenceBinding(\.holdModifier)) {
                    ForEach(HoldModifierKey.allCases, id: \.self) { key in
                        Text(key.localizedTitle).tag(key)
                    }
                }

                LabeledContent(L10n.tr("triggers.threshold")) {
                    HStack(spacing: 8) {
                        Slider(
                            value: thresholdBinding,
                            in: Double(AppPreferences.holdThresholdRange.lowerBound)...Double(AppPreferences.holdThresholdRange.upperBound),
                            step: Double(AppPreferences.holdThresholdStep)
                        )
                        .frame(minWidth: 160)
                        Text(L10n.tr("triggers.threshold_value_format", editor.preferences.holdThresholdMilliseconds))
                            .monospacedDigit()
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                .disabled(editor.preferences.holdModifier == .disabled)
            } header: {
                Text(L10n.tr("triggers.section.hold"))
            } footer: {
                Text(L10n.tr("triggers.hold.footer"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent(L10n.tr("triggers.shortcut")) {
                    ShortcutRecorderView(
                        shortcut: editor.preferences.toggleShortcut,
                        onChange: { editor.setPreference(\.toggleShortcut, to: $0) },
                        onRecordingChanged: { triggerService.setSuspended($0) }
                    )
                }
            } header: {
                Text(L10n.tr("triggers.section.shortcut"))
            } footer: {
                Text(L10n.tr("triggers.shortcut.footer"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("triggers.section.permission")) {
                AccessibilityStatusRow(triggerService: triggerService)
            }
        }
        .formStyle(.grouped)
    }

    private var thresholdBinding: Binding<Double> {
        Binding(
            get: { Double(editor.preferences.holdThresholdMilliseconds) },
            set: { editor.setPreference(\.holdThresholdMilliseconds, to: Int($0.rounded())) }
        )
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    let editor: SlotEditorViewModel
    let launchAtLogin: LaunchAtLoginService
    let onShowOnboarding: () -> Void

    var body: some View {
        Form {
            Section(L10n.tr("general.section.startup")) {
                LaunchAtLoginToggle(service: launchAtLogin)
            }

            Section {
                Picker(L10n.tr("general.language"), selection: editor.preferenceBinding(\.appLanguage)) {
                    Text(systemLanguageOptionTitle).tag(AppLanguage.system)
                    Text(L10n.tr("general.language.zh_hans")).tag(AppLanguage.simplifiedChinese)
                    Text(L10n.tr("general.language.en")).tag(AppLanguage.english)
                }
            } header: {
                Text(L10n.tr("general.section.language"))
            } footer: {
                Text(L10n.tr("general.language.footer"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack(spacing: 10) {
                    Button(L10n.tr("menu.export_config")) {
                        editor.exportConfigurationInteractively()
                    }
                    Button(L10n.tr("menu.import_config")) {
                        editor.importConfigurationInteractively()
                    }
                    if let status = editor.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent(L10n.tr("general.storage_location")) {
                    HStack(spacing: 8) {
                        Text((editor.store.storageDirectoryURL.path as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button(L10n.tr("general.reveal_in_finder")) {
                            revealStorageInFinder()
                        }
                    }
                }
            } header: {
                Text(L10n.tr("general.section.backup"))
            } footer: {
                Text(L10n.tr("general.backup.footer"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("general.section.help")) {
                Button(L10n.tr("general.show_onboarding")) {
                    onShowOnboarding()
                }
            }

            Section {
                LabeledContent(L10n.tr("general.version")) {
                    Text(Self.versionString)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                LabeledContent(L10n.tr("general.license")) {
                    Text("GPL-3.0-or-later")
                }
            } header: {
                Text(L10n.tr("general.section.about"))
            } footer: {
                Text(L10n.tr("general.about.privacy"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var systemLanguageOptionTitle: String {
        let systemResolved = AppLanguage.system.resolved()
        return L10n.tr("general.language.system_format", systemResolved.nativeDisplayName)
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (shortVersion, build) {
        case let (version?, build?):
            return "\(version) (\(build))"
        case let (version?, nil):
            return version
        default:
            return L10n.tr("general.version.development")
        }
    }

    private func revealStorageInFinder() {
        let slotsFile = editor.store.slotsFileURL
        if FileManager.default.fileExists(atPath: slotsFile.path) {
            NSWorkspace.shared.activateFileViewerSelecting([slotsFile])
        } else {
            NSWorkspace.shared.open(editor.store.storageDirectoryURL)
        }
    }
}

// MARK: - Shared Rows

/// Accessibility permission status with request / open-settings actions; updates live while macOS is polled.
struct AccessibilityStatusRow: View {
    let triggerService: GlobalTriggerService

    var body: some View {
        let isTrusted = triggerService.isAccessibilityTrusted

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isTrusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(isTrusted ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 3) {
                Text(isTrusted ? L10n.tr("permission.granted") : L10n.tr("permission.missing"))
                    .font(.body.weight(.medium))
                Text(detailText(isTrusted: isTrusted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if !isTrusted {
                VStack(alignment: .trailing, spacing: 6) {
                    Button(L10n.tr("permission.request")) {
                        triggerService.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    Button(L10n.tr("permission.open_settings")) {
                        AccessibilitySettingsLink.open()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func detailText(isTrusted: Bool) -> String {
        guard isTrusted else {
            return L10n.tr("permission.missing.detail")
        }
        return triggerService.isListening ? L10n.tr("menu.trigger_active") : L10n.tr("permission.granted.not_listening")
    }
}

/// "Open at login" switch with approval and availability notes.
struct LaunchAtLoginToggle: View {
    let service: LaunchAtLoginService

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L10n.tr("general.launch_at_login"), isOn: Binding(
                get: { service.isEnabled },
                set: { service.setEnabled($0) }
            ))
            .disabled(!service.isAvailable)

            switch service.status {
            case .requiresApproval:
                HStack(spacing: 8) {
                    Text(L10n.tr("general.launch_at_login.requires_approval"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("general.launch_at_login.open_settings")) {
                        service.openSystemLoginItemsSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            case .unavailable:
                Text(L10n.tr("general.launch_at_login.unavailable"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .enabled, .disabled:
                EmptyView()
            }

            if let error = service.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// Deep link into System Settings → Privacy & Security → Accessibility.
enum AccessibilitySettingsLink {
    @MainActor
    static func open() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
