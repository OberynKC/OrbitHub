import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

// MARK: - Settings Navigation

/// Tabs of the Settings window.
public enum SettingsTab: String, CaseIterable, Hashable, Sendable {
    case slots
    case appearance
    case triggers
    case general
}

// MARK: - URL Input

/// Turns what a user types into the URL field into a launchable URL string.
public enum URLInputNormalizer {
    /// Returns the URL string to store, or `nil` when the input cannot be opened.
    ///
    /// - Explicit schemes are kept as typed (`https://…`, `obsidian://open?vault=…`, `mailto:…`).
    /// - Bare web addresses such as `github.com/orbithub` or `localhost:8080` receive an `https://` prefix.
    /// - `http` / `https` links must name a host.
    public static func normalize(_ rawValue: String) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }

        if let scheme = explicitScheme(of: trimmed) {
            guard let parsed = URL(string: trimmed), parsed.scheme != nil else { return nil }
            if scheme == "http" || scheme == "https" {
                guard let host = parsed.host, !host.isEmpty else { return nil }
            }
            return trimmed
        }

        let candidate = "https://" + trimmed
        guard let parsed = URL(string: candidate),
              let host = parsed.host,
              host.contains(".") || host.lowercased() == "localhost" else {
            return nil
        }
        return candidate
    }

    /// Lowercased scheme when the input starts with `scheme:`; `host:port` inputs are not treated as schemes.
    static func explicitScheme(of text: String) -> String? {
        guard let colonIndex = text.firstIndex(of: ":") else { return nil }
        let candidate = text[..<colonIndex]
        guard let first = candidate.first, first.isASCII, first.isLetter else { return nil }
        let allowedCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-.")
        guard candidate.unicodeScalars.allSatisfy({ allowedCharacters.contains($0) }) else { return nil }

        let remainder = text[text.index(after: colonIndex)...]
        if !remainder.hasPrefix("//") {
            // `localhost:8080/path` or `example.com:443`: the part after the colon is a port number.
            let portCandidate = remainder.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if !portCandidate.isEmpty, portCandidate.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return nil
            }
        }
        return candidate.lowercased()
    }
}

// MARK: - SF Symbols

/// Curated SF Symbols offered by the icon picker; names unavailable on the running macOS version are dropped.
@MainActor
public enum SFSymbolCatalog {
    private static let curatedNames: [String] = [
        "globe", "link", "safari", "envelope", "bubble.left.and.bubble.right", "phone", "video",
        "calendar", "clock", "note.text", "doc.text", "doc.richtext", "folder", "tray.full",
        "archivebox", "externaldrive", "server.rack", "terminal", "chevron.left.forwardslash.chevron.right",
        "hammer", "wrench.and.screwdriver", "gearshape", "slider.horizontal.3", "magnifyingglass",
        "book", "books.vertical", "newspaper", "graduationcap", "building.columns", "briefcase",
        "signature", "checklist", "chart.bar", "chart.pie", "dollarsign.circle", "cart", "creditcard",
        "music.note", "play.rectangle", "photo", "camera", "paintbrush", "pencil", "map", "location",
        "airplane", "car", "house", "heart", "star", "bolt", "flame", "leaf", "sparkles", "cloud",
        "lock", "key", "person.crop.circle", "person.2", "gamecontroller", "cup.and.saucer"
    ]

    public static let availableNames: [String] = curatedNames.filter { isAvailable($0) }

    public nonisolated static func isAvailable(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil
    }
}

// MARK: - Slot Draft

/// Reason a slot draft cannot be saved yet.
public enum SlotDraftIssue: LocalizedError, Equatable, Sendable {
    case missingApplication
    case missingFileSystemItem
    case missingURL
    case invalidURL
    case invalidSymbolName
    case missingCustomImage

    public var errorDescription: String? {
        switch self {
        case .missingApplication:
            return L10n.tr("editor.issue.missing_application")
        case .missingFileSystemItem:
            return L10n.tr("editor.issue.missing_file")
        case .missingURL:
            return L10n.tr("editor.issue.missing_url")
        case .invalidURL:
            return L10n.tr("editor.issue.invalid_url")
        case .invalidSymbolName:
            return L10n.tr("editor.issue.invalid_symbol")
        case .missingCustomImage:
            return L10n.tr("editor.issue.missing_image")
        }
    }
}

/// Editable copy of a slot backing the slot editor sheet.
///
/// Fields for every target kind are kept side by side so switching the kind back and forth does not lose input.
public struct SlotDraft: Identifiable, Equatable, Sendable {
    public enum IconMode: String, CaseIterable, Hashable, Sendable {
        case automatic
        case sfSymbol
        case customImage

        public var localizedTitle: String {
            switch self {
            case .automatic:
                return L10n.tr("editor.icon.automatic")
            case .sfSymbol:
                return L10n.tr("editor.icon.symbol")
            case .customImage:
                return L10n.tr("editor.icon.custom_image")
            }
        }
    }

    public let id: UUID
    public let isNew: Bool
    public var kind: LaunchTargetKind
    public var displayName: String
    public var applicationPath: String
    public var applicationBundleIdentifier: String?
    public var fileSystemPath: String
    public var fileSystemIsDirectory: Bool
    public var urlString: String
    public var customLetter: String
    public var iconMode: IconMode
    public var symbolName: String
    public var customImagePath: String

    public init(
        id: UUID = UUID(),
        isNew: Bool,
        kind: LaunchTargetKind,
        displayName: String = "",
        applicationPath: String = "",
        applicationBundleIdentifier: String? = nil,
        fileSystemPath: String = "",
        fileSystemIsDirectory: Bool = false,
        urlString: String = "",
        customLetter: String = "",
        iconMode: IconMode = .automatic,
        symbolName: String = "",
        customImagePath: String = ""
    ) {
        self.id = id
        self.isNew = isNew
        self.kind = kind
        self.displayName = displayName
        self.applicationPath = applicationPath
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.fileSystemPath = fileSystemPath
        self.fileSystemIsDirectory = fileSystemIsDirectory
        self.urlString = urlString
        self.customLetter = customLetter
        self.iconMode = iconMode
        self.symbolName = symbolName
        self.customImagePath = customImagePath
    }

    /// Draft pre-filled from an existing slot.
    public init(slot: LaunchSlot) {
        self.init(id: slot.id, isNew: false, kind: slot.target.kind, displayName: slot.displayName)
        customLetter = slot.customShortcutLetter ?? ""

        switch slot.target {
        case .application(let path, let bundleIdentifier):
            applicationPath = path
            applicationBundleIdentifier = bundleIdentifier
        case .fileSystem(let path, let isDirectory):
            fileSystemPath = path
            fileSystemIsDirectory = isDirectory
        case .url(let urlString):
            self.urlString = urlString
        }

        switch slot.iconOverride {
        case .automatic:
            iconMode = .automatic
        case .sfSymbol(let name):
            iconMode = .sfSymbol
            symbolName = name
        case .customImage(let path):
            iconMode = .customImage
            customImagePath = path
        }
    }

    /// Empty draft for a new custom URL slot.
    public static func newCustomURL() -> SlotDraft {
        SlotDraft(isNew: true, kind: .url, iconMode: .automatic)
    }

    /// Target described by the fields of the active kind, or `nil` while they are incomplete.
    public var resolvedTarget: LaunchTarget? {
        switch kind {
        case .application:
            let path = applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            return .application(path: path, bundleIdentifier: applicationBundleIdentifier)
        case .fileSystem:
            let path = fileSystemPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            return .fileSystem(path: path, isDirectory: fileSystemIsDirectory)
        case .url:
            guard let normalized = URLInputNormalizer.normalize(urlString) else { return nil }
            return .url(urlString: normalized)
        }
    }

    /// Icon override described by the icon fields, or `nil` while they are incomplete.
    @MainActor
    public var resolvedIconOverride: SlotIconOverride? {
        switch iconMode {
        case .automatic:
            return .automatic
        case .sfSymbol:
            let name = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
            return SFSymbolCatalog.isAvailable(name) ? .sfSymbol(name: name) : nil
        case .customImage:
            let path = customImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : .customImage(path: path)
        }
    }

    /// Name used when the display name field is left empty.
    @MainActor
    public var suggestedDisplayName: String {
        resolvedTarget.map(SlotEditorViewModel.suggestedDisplayName(for:)) ?? ""
    }

    /// First problem that blocks saving, or `nil` when the draft is complete.
    @MainActor
    public var validationIssue: SlotDraftIssue? {
        if resolvedTarget == nil {
            switch kind {
            case .application:
                return .missingApplication
            case .fileSystem:
                return .missingFileSystemItem
            case .url:
                return urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .missingURL : .invalidURL
            }
        }
        if resolvedIconOverride == nil {
            return iconMode == .sfSymbol ? .invalidSymbolName : .missingCustomImage
        }
        return nil
    }

    /// Builds the slot to save; throws the first `SlotDraftIssue` when the draft is incomplete.
    @MainActor
    public func makeSlot() throws -> LaunchSlot {
        if let issue = validationIssue {
            throw issue
        }
        guard let target = resolvedTarget, let icon = resolvedIconOverride else {
            throw SlotDraftIssue.missingApplication
        }
        return LaunchSlot(
            id: id,
            displayName: resolvedDisplayName(for: target),
            target: target,
            customShortcutLetter: customLetter,
            iconOverride: icon
        )
    }

    /// Best-effort slot for the live icon and letter preview; incomplete fields fall back to neutral values.
    @MainActor
    public var previewSlot: LaunchSlot {
        let target = resolvedTarget ?? .url(urlString: "")
        return LaunchSlot(
            id: id,
            displayName: resolvedDisplayName(for: target),
            target: target,
            customShortcutLetter: customLetter,
            iconOverride: resolvedIconOverride ?? .automatic
        )
    }

    /// Points the draft at an item chosen in Finder. An automatic name (empty, or equal to the previous
    /// suggestion) follows the new target; a name the user typed is kept.
    @MainActor
    public mutating func applyChosenItem(at url: URL) {
        guard let template = SlotEditorViewModel.makeSlot(forFileURL: url) else { return }
        let currentName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameIsAutomatic = currentName.isEmpty || currentName == suggestedDisplayName

        switch template.target {
        case .application(let path, let bundleIdentifier):
            kind = .application
            applicationPath = path
            applicationBundleIdentifier = bundleIdentifier
        case .fileSystem(let path, let isDirectory):
            kind = .fileSystem
            fileSystemPath = path
            fileSystemIsDirectory = isDirectory
        case .url:
            return
        }

        if nameIsAutomatic {
            displayName = template.displayName
        }
    }

    @MainActor
    private func resolvedDisplayName(for target: LaunchTarget) -> String {
        let typed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            return typed
        }
        let suggestion = SlotEditorViewModel.suggestedDisplayName(for: target)
        return suggestion.isEmpty ? target.fallbackLabel : suggestion
    }
}

// MARK: - Addition Report

/// Result of adding Finder items to the ring.
public struct SlotAdditionReport: Equatable, Sendable {
    public var addedSlotIDs: [UUID] = []
    public var skippedDuplicates: Int = 0
    public var skippedOverCapacity: Int = 0
    public var skippedUnavailable: Int = 0

    public init() {}

    /// One-line localized summary, or `nil` when nothing was dropped.
    public var summary: String? {
        var parts: [String] = []
        if !addedSlotIDs.isEmpty {
            parts.append(L10n.tr("composer.status.added_format", addedSlotIDs.count))
        }
        if skippedDuplicates > 0 {
            parts.append(L10n.tr("composer.status.duplicates_format", skippedDuplicates))
        }
        if skippedOverCapacity > 0 {
            parts.append(L10n.tr("composer.status.full_format", LaunchSlot.maxSlotCount, skippedOverCapacity))
        }
        if skippedUnavailable > 0 {
            parts.append(L10n.tr("composer.status.unavailable_format", skippedUnavailable))
        }
        return parts.isEmpty ? nil : parts.joined(separator: L10n.tr("composer.status.separator"))
    }
}

// MARK: - Slot Editor View Model

/// Backs the Settings window and the ring's right-click actions: slot add / edit / reorder / remove,
/// preference changes, JSON backup, and the live ring preview.
///
/// Every successful change is persisted through `SlotStore` and announced through `onConfigurationChanged`
/// so the global trigger service and the overlay pick it up immediately.
@MainActor
@Observable
public final class SlotEditorViewModel {
    public let store: SlotStore
    /// Side-effect-free ring shown in the composer and appearance tabs.
    public let previewModel: RadialRingViewModel

    public var selectedTab: SettingsTab = .slots
    public var selectedSlotID: UUID? {
        didSet { syncPreviewHighlight() }
    }
    /// Draft shown in the slot editor sheet; `nil` while the sheet is closed.
    public var editingDraft: SlotDraft?
    /// Error waiting to be shown to the user.
    public var alertMessage: String?
    /// Short feedback line shown under the slot list (for example after a Finder drop).
    public private(set) var statusMessage: String?

    @ObservationIgnored public var onConfigurationChanged: (() -> Void)?

    @ObservationIgnored private let iconResolver: IconResolver
    @ObservationIgnored private var previewArea: CGSize = .zero
    @ObservationIgnored private var statusClearTask: Task<Void, Never>?

    public init(
        store: SlotStore,
        launchExecutor: LaunchExecutor? = nil,
        iconResolver: IconResolver? = nil,
        haptics: HapticService? = nil
    ) {
        self.store = store
        self.iconResolver = iconResolver ?? IconResolver.shared
        let preview = RadialRingViewModel(
            slots: store.slots,
            preferences: store.preferences,
            launchExecutor: launchExecutor,
            haptics: haptics
        )
        // In Settings, card drags would only play the quit animation without quitting anything.
        preview.allowsCardDragging = false
        self.previewModel = preview

        preview.onLaunchRequested = { [weak self] slot in
            self?.selectedSlotID = slot.id
        }
    }

    // MARK: Derived State

    public var slots: [LaunchSlot] { store.slots }
    public var preferences: AppPreferences { store.preferences }
    public var canAddSlot: Bool { store.slots.count < LaunchSlot.maxSlotCount }
    public var canRemoveSlot: Bool { store.slots.count > LaunchSlot.minSlotCount }
    public var selectedSlot: LaunchSlot? { selectedSlotID.flatMap { id in store.slots.first { $0.id == id } } }

    /// Folder holding custom icon images copied in from the editor.
    public var iconStorageDirectoryURL: URL {
        store.storageDirectoryURL.appendingPathComponent("Icons", isDirectory: true)
    }

    // MARK: Preferences

    /// Writes one preference field, persists it, and notifies the runtime.
    public func setPreference<Value: Equatable>(_ keyPath: WritableKeyPath<AppPreferences, Value>, to value: Value) {
        guard store.preferences[keyPath: keyPath] != value else { return }
        var updated = store.preferences
        updated[keyPath: keyPath] = value
        perform { try store.updatePreferences(updated) }
    }

    // MARK: Adding Slots

    /// Adds Finder items (apps, folders, files) at `insertionIndex` (default: end), skipping duplicates,
    /// missing paths, and anything beyond the 12-slot limit.
    @discardableResult
    public func addSlots(fromFileURLs urls: [URL], at insertionIndex: Int? = nil) -> SlotAdditionReport {
        var report = SlotAdditionReport()
        var knownTargets = Set(store.slots.map { Self.identityKey(for: $0.target) })
        var newSlots: [LaunchSlot] = []

        for url in urls {
            guard let slot = Self.makeSlot(forFileURL: url) else {
                report.skippedUnavailable += 1
                continue
            }
            guard knownTargets.insert(Self.identityKey(for: slot.target)).inserted else {
                report.skippedDuplicates += 1
                continue
            }
            guard store.slots.count + newSlots.count < LaunchSlot.maxSlotCount else {
                report.skippedOverCapacity += 1
                continue
            }
            newSlots.append(slot)
        }

        if !newSlots.isEmpty {
            var combined = store.slots
            let index = min(max(0, insertionIndex ?? combined.count), combined.count)
            combined.insert(contentsOf: newSlots, at: index)
            if perform({ try store.replaceSlots(combined) }) {
                report.addedSlotIDs = newSlots.map(\.id)
                selectedSlotID = newSlots.last?.id
            }
        }

        showStatus(report.summary)
        return report
    }

    /// Opens the editor sheet with an empty custom URL slot.
    public func beginNewURLSlot() {
        guard canAddSlot else {
            alertMessage = SlotStoreError.maxSlotsExceeded(max: LaunchSlot.maxSlotCount).errorDescription
            return
        }
        editingDraft = .newCustomURL()
    }

    // MARK: Editing Slots

    public func beginEditing(slotID: UUID) {
        guard let slot = store.slots.first(where: { $0.id == slotID }) else { return }
        selectedSlotID = slotID
        editingDraft = SlotDraft(slot: slot)
    }

    public func cancelEditing() {
        editingDraft = nil
    }

    /// Saves the open draft. Custom icon images are copied into `iconStorageDirectoryURL` first so the slot
    /// keeps its icon even if the original picture is moved or deleted.
    @discardableResult
    public func commitEditing() -> Bool {
        guard let draft = editingDraft else { return false }
        do {
            var slot = try draft.makeSlot()
            slot.iconOverride = try storedIconOverride(for: slot.iconOverride)
            if draft.isNew {
                try store.addSlot(slot)
                slot = store.slots.last ?? slot
            } else {
                try store.updateSlot(slot)
            }
            // SlotEditorSheet clears the draft from `onDismiss`, after SwiftUI has torn down the field bindings.
            selectedSlotID = slot.id
            iconResolver.invalidateCache(for: slot.id)
            afterConfigurationChange()
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    /// Points an existing slot at a different app, folder, or file. The name and icon follow the new target.
    @discardableResult
    public func replaceTarget(ofSlotID slotID: UUID, withFileURL url: URL) -> Bool {
        guard var slot = store.slots.first(where: { $0.id == slotID }) else {
            alertMessage = SlotStoreError.slotNotFound(slotID).errorDescription
            return false
        }
        guard let template = Self.makeSlot(forFileURL: url) else {
            alertMessage = LaunchExecutionError.fileSystemPathNotFound(url.path).errorDescription
            return false
        }
        slot.target = template.target
        slot.displayName = template.displayName
        slot.customShortcutLetter = nil
        slot.iconOverride = .automatic

        let didSave = perform { try store.updateSlot(slot) }
        if didSave {
            selectedSlotID = slotID
            iconResolver.invalidateCache(for: slotID)
        }
        return didSave
    }

    // MARK: Removing & Reordering

    public func removeSlot(id: UUID) {
        guard canRemoveSlot else {
            alertMessage = SlotStoreError.emptySlotsNotAllowed.errorDescription
            return
        }
        let removedIndex = store.slots.firstIndex { $0.id == id }
        guard perform({ try store.removeSlot(id: id) }) else { return }

        if selectedSlotID == id || selectedSlotID == nil {
            if let removedIndex, !store.slots.isEmpty {
                selectedSlotID = store.slots[min(removedIndex, store.slots.count - 1)].id
            } else {
                selectedSlotID = nil
            }
        }
    }

    public func moveSlots(fromOffsets source: IndexSet, toOffset destination: Int) {
        perform { try store.moveSlots(fromOffsets: source, toOffset: destination) }
    }

    /// Moves a slot one position counter-clockwise (`-1`) or clockwise (`+1`).
    public func moveSlot(id: UUID, by delta: Int) {
        guard let index = store.slots.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard store.slots.indices.contains(target), delta != 0 else { return }
        moveSlots(fromOffsets: IndexSet(integer: index), toOffset: delta > 0 ? target + 1 : target)
    }

    // MARK: Finder Panels

    /// Lets the user pick apps, folders, or files to append to the ring.
    public func chooseItemsToAdd() {
        guard canAddSlot else {
            alertMessage = SlotStoreError.maxSlotsExceeded(max: LaunchSlot.maxSlotCount).errorDescription
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.message = L10n.tr("composer.add_panel.message")
        panel.prompt = L10n.tr("composer.add_panel.prompt")

        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        addSlots(fromFileURLs: panel.urls)
    }

    /// Lets the user pick a new app, folder, or file for an existing slot (ring right-click → Change Target).
    public func chooseReplacementTarget(forSlotID slotID: UUID) {
        guard let slot = store.slots.first(where: { $0.id == slotID }) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.message = L10n.tr("editor.replace_panel.message_format", slot.displayName)
        panel.prompt = L10n.tr("editor.replace_panel.prompt")

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        replaceTarget(ofSlotID: slotID, withFileURL: url)
    }

    /// Picks the app (or folder / file) for the open draft.
    public func chooseTargetForDraft() {
        guard let draft = editingDraft else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        switch draft.kind {
        case .application:
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.message = L10n.tr("editor.target_panel.application_message")
        case .fileSystem, .url:
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.message = L10n.tr("editor.target_panel.file_message")
        }
        panel.prompt = L10n.tr("editor.target_panel.prompt")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        editingDraft?.applyChosenItem(at: url)
    }

    /// Picks a custom icon picture for the open draft.
    public func chooseCustomImageForDraft() {
        guard editingDraft != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.message = L10n.tr("editor.image_panel.message")
        panel.prompt = L10n.tr("editor.target_panel.prompt")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        editingDraft?.iconMode = .customImage
        editingDraft?.customImagePath = url.path
    }

    // MARK: JSON Backup

    public func exportConfigurationInteractively() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OrbitHub-Config.json"
        panel.canCreateDirectories = true
        panel.message = L10n.tr("backup.export_panel.message")
        panel.prompt = L10n.tr("backup.export_panel.prompt")

        NSApp.activate()
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            try store.exportConfiguration(to: destinationURL)
            showStatus(L10n.tr("settings.backup.exported"))
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public func importConfigurationInteractively() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L10n.tr("backup.import_panel.message")
        panel.prompt = L10n.tr("backup.import_panel.prompt")

        NSApp.activate()
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        if perform({ try store.importConfiguration(from: sourceURL) }) {
            selectedSlotID = nil
            iconResolver.clearCache()
            showStatus(L10n.tr("settings.backup.imported"))
        }
    }

    // MARK: Live Preview

    /// Pushes the stored slots and preferences into the preview ring.
    public func refreshPreview() {
        previewModel.update(slots: store.slots, preferences: store.preferences)
        if let id = selectedSlotID, !store.slots.contains(where: { $0.id == id }) {
            selectedSlotID = nil
        }
        fitPreview(in: previewArea)
        syncPreviewHighlight()
    }

    /// Scales the preview ring geometry so the whole ring fits `area`.
    public func fitPreview(in area: CGSize) {
        previewArea = area
        guard area.width > 0, area.height > 0 else { return }
        let fullSide = RingLayout(slotCount: store.slots.count, cardSize: store.preferences.cardSize).panelSide
        previewModel.setViewportScale(min(area.width, area.height) / fullSide)
    }

    /// Expands the preview ring the first time a preview pane appears.
    public func showPreviewRing() {
        refreshPreview()
        previewModel.expand(mode: .shortcutPinned)
        syncPreviewHighlight()
    }

    // MARK: Helpers

    /// Slot for an app bundle, folder, or file in Finder; `nil` when the path does not exist.
    public static func makeSlot(forFileURL url: URL) -> LaunchSlot? {
        guard url.isFileURL else { return nil }
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else {
            return nil
        }
        if isDirectory.boolValue, standardized.pathExtension.lowercased() == "app" {
            return SlotStore.makeApplicationSlot(from: standardized)
        }
        let target = LaunchTarget.fileSystem(path: standardized.path, isDirectory: isDirectory.boolValue)
        return LaunchSlot(displayName: suggestedDisplayName(for: target), target: target)
    }

    /// Name proposed for a target: the Finder display name for apps and files, the host for web links.
    public static func suggestedDisplayName(for target: LaunchTarget) -> String {
        switch target {
        case .application(let path, _):
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                return SlotStore.makeApplicationSlot(from: url).displayName
            }
            return url.deletingPathExtension().lastPathComponent
        case .fileSystem(let path, _):
            if FileManager.default.fileExists(atPath: path) {
                return FileManager.default.displayName(atPath: path)
            }
            return URL(fileURLWithPath: path).lastPathComponent
        case .url:
            let label = target.fallbackLabel
            return label.lowercased().hasPrefix("www.") ? String(label.dropFirst(4)) : label
        }
    }

    /// Key that identifies the same app, path, or link regardless of slot name or icon.
    static func identityKey(for target: LaunchTarget) -> String {
        switch target {
        case .application(let path, let bundleIdentifier):
            if let bundleIdentifier, !bundleIdentifier.isEmpty {
                return "app:" + bundleIdentifier.lowercased()
            }
            return "app:" + canonicalPath(path)
        case .fileSystem(let path, _):
            return "fs:" + canonicalPath(path)
        case .url(let urlString):
            return "url:" + urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    /// Copies a custom icon picture into the OrbitHub support folder unless it already lives there.
    private func storedIconOverride(for override: SlotIconOverride) throws -> SlotIconOverride {
        guard case .customImage(let path) = override else { return override }
        let iconsDirectory = iconStorageDirectoryURL.standardizedFileURL
        let sourceURL = URL(fileURLWithPath: path).standardizedFileURL
        if sourceURL.path.hasPrefix(iconsDirectory.path + "/") {
            return override
        }

        do {
            try FileManager.default.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
            let fileExtension = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension.lowercased()
            let destinationURL = iconsDirectory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return .customImage(path: destinationURL.path)
        } catch {
            throw SlotEditorError.iconCopyFailed(sourceURL.lastPathComponent)
        }
    }

    @discardableResult
    private func perform(_ mutation: () throws -> Void) -> Bool {
        do {
            try mutation()
            afterConfigurationChange()
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    private func afterConfigurationChange() {
        if AppLocalization.shared.preference != store.preferences.appLanguage {
            AppLocalization.shared.apply(store.preferences.appLanguage)
        }
        refreshPreview()
        onConfigurationChanged?()
    }

    private func syncPreviewHighlight() {
        previewModel.restingHighlightSlotID = selectedSlotID
        previewModel.highlightSlot(selectedSlotID)
    }

    private func showStatus(_ message: String?) {
        statusClearTask?.cancel()
        statusMessage = message
        guard message != nil else { return }
        statusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            self.statusMessage = nil
        }
    }
}

/// Errors raised by the slot editor outside of `SlotStore`.
public enum SlotEditorError: LocalizedError, Equatable, Sendable {
    case iconCopyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .iconCopyFailed(let fileName):
            return L10n.tr("error.editor.icon_copy_failed", fileName)
        }
    }
}
