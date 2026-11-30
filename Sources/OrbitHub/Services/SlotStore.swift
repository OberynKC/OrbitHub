import Foundation
import Observation

/// Errors thrown during slot mutations, persistence, or JSON backup import/export.
public enum SlotStoreError: LocalizedError, Equatable, Sendable {
    case emptySlotsNotAllowed
    case maxSlotsExceeded(max: Int)
    case slotNotFound(UUID)
    case invalidConfigurationData
    case unsupportedSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .emptySlotsNotAllowed:
            return L10n.tr("error.slot_store.empty_slots")
        case .maxSlotsExceeded(let max):
            return L10n.tr("error.slot_store.max_slots_exceeded", max)
        case .slotNotFound:
            return L10n.tr("error.slot_store.slot_not_found")
        case .invalidConfigurationData:
            return L10n.tr("error.slot_store.invalid_backup")
        case .unsupportedSchemaVersion(let version):
            return L10n.tr("error.slot_store.unsupported_schema", version)
        }
    }
}

/// Portable JSON backup envelope bundling radial slots and global preferences.
public struct OrbitHubConfigurationBackup: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var exportedAt: Date
    public var slots: [LaunchSlot]
    public var preferences: AppPreferences

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        slots: [LaunchSlot],
        preferences: AppPreferences
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.slots = slots
        self.preferences = preferences
    }
}

/// Manages local JSON persistence (`~/Library/Application Support/OrbitHub/`), cold-start app prefill, and portable backups.
@MainActor
@Observable
public final class SlotStore {
    public static let defaultPrefillRange: ClosedRange<Int> = 6...8

    private static let curatedCommonAppBundleNames: [String] = [
        "Safari.app",
        "Mail.app",
        "Notes.app",
        "Calendar.app",
        "Reminders.app",
        "Messages.app",
        "Music.app",
        "Preview.app",
        "Photos.app",
        "System Settings.app",
        "Terminal.app",
        "Calculator.app"
    ]

    public let storageDirectoryURL: URL
    public var slotsFileURL: URL {
        storageDirectoryURL.appendingPathComponent("slots.json", isDirectory: false)
    }
    public var preferencesFileURL: URL {
        storageDirectoryURL.appendingPathComponent("preferences.json", isDirectory: false)
    }

    public private(set) var slots: [LaunchSlot] = []
    public private(set) var preferences: AppPreferences = AppPreferences()

    private let applicationSearchDirectories: [URL]
    private let fallbackApplicationURL: URL?

    public static var defaultStorageDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("OrbitHub", isDirectory: true)
    }

    public static var defaultApplicationSearchDirectories: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        ]
    }

    public init(
        storageDirectoryURL: URL? = nil,
        applicationSearchDirectories: [URL]? = nil,
        fallbackApplicationURL: URL? = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    ) {
        self.storageDirectoryURL = storageDirectoryURL ?? Self.defaultStorageDirectoryURL
        self.applicationSearchDirectories = applicationSearchDirectories ?? Self.defaultApplicationSearchDirectories
        self.fallbackApplicationURL = fallbackApplicationURL
        loadOrInitializeFromDisk()
    }

    // MARK: - Slot Mutations

    public func addSlot(_ slot: LaunchSlot) throws {
        guard slots.count < LaunchSlot.maxSlotCount else {
            throw SlotStoreError.maxSlotsExceeded(max: LaunchSlot.maxSlotCount)
        }
        var candidate = slot
        if slots.contains(where: { $0.id == candidate.id }) {
            candidate.id = UUID()
        }
        slots.append(candidate)
        try persistSlots()
    }

    public func updateSlot(_ updatedSlot: LaunchSlot) throws {
        guard let index = slots.firstIndex(where: { $0.id == updatedSlot.id }) else {
            throw SlotStoreError.slotNotFound(updatedSlot.id)
        }
        slots[index] = updatedSlot
        try persistSlots()
    }

    public func removeSlot(id: UUID) throws {
        guard let index = slots.firstIndex(where: { $0.id == id }) else {
            throw SlotStoreError.slotNotFound(id)
        }
        guard slots.count > LaunchSlot.minSlotCount else {
            throw SlotStoreError.emptySlotsNotAllowed
        }
        slots.remove(at: index)
        try persistSlots()
    }

    public func moveSlots(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        var reordered = slots
        let movingItems = source.map { reordered[$0] }
        for index in source.sorted(by: >) {
            reordered.remove(at: index)
        }
        let adjustedDestination = destination - source.filter { $0 < destination }.count
        let clampedDestination = min(max(0, adjustedDestination), reordered.count)
        reordered.insert(contentsOf: movingItems, at: clampedDestination)
        slots = reordered
        try persistSlots()
    }

    public func replaceSlots(_ newSlots: [LaunchSlot]) throws {
        let normalized = try Self.validatedSlots(newSlots)
        slots = normalized
        try persistSlots()
    }

    // MARK: - Preferences Mutation

    public func updatePreferences(_ newPreferences: AppPreferences) throws {
        preferences = newPreferences
        try persistPreferences()
    }

    // MARK: - Portable JSON Import & Export

    public func exportConfigurationData(exportedAt: Date = Date()) throws -> Data {
        let document = OrbitHubConfigurationBackup(
            schemaVersion: OrbitHubConfigurationBackup.currentSchemaVersion,
            exportedAt: exportedAt,
            slots: slots,
            preferences: preferences
        )
        return try Self.makeEncoder().encode(document)
    }

    public func exportConfiguration(to destinationURL: URL, exportedAt: Date = Date()) throws {
        let data = try exportConfigurationData(exportedAt: exportedAt)
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: .atomic)
    }

    public func importConfiguration(from data: Data) throws {
        let decoder = Self.makeDecoder()

        if let rawVersionProbe = try? JSONDecoder().decode(SchemaProbe.self, from: data),
           let version = rawVersionProbe.schemaVersion,
           version > OrbitHubConfigurationBackup.currentSchemaVersion {
            throw SlotStoreError.unsupportedSchemaVersion(version)
        }

        if let fullBackup = try? decoder.decode(OrbitHubConfigurationBackup.self, from: data) {
            if fullBackup.schemaVersion > OrbitHubConfigurationBackup.currentSchemaVersion {
                throw SlotStoreError.unsupportedSchemaVersion(fullBackup.schemaVersion)
            }
            let validated = try Self.validatedSlots(fullBackup.slots)
            slots = validated
            preferences = fullBackup.preferences
            try persistSlots()
            try persistPreferences()
            return
        }

        if let bareSlots = try? decoder.decode([LaunchSlot].self, from: data) {
            let validated = try Self.validatedSlots(bareSlots)
            slots = validated
            try persistSlots()
            return
        }

        throw SlotStoreError.invalidConfigurationData
    }

    public func importConfiguration(from sourceURL: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw SlotStoreError.invalidConfigurationData
        }
        try importConfiguration(from: data)
    }

    // MARK: - Initialization & Persistence

    private func loadOrInitializeFromDisk() {
        let fm = FileManager.default
        try? fm.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)

        let decoder = Self.makeDecoder()

        if fm.fileExists(atPath: preferencesFileURL.path),
           let prefData = try? Data(contentsOf: preferencesFileURL),
           let loadedPrefs = try? decoder.decode(AppPreferences.self, from: prefData) {
            preferences = loadedPrefs
        } else {
            preferences = AppPreferences()
            try? persistPreferences()
        }

        if fm.fileExists(atPath: slotsFileURL.path),
           let slotData = try? Data(contentsOf: slotsFileURL),
           let loadedSlots = try? decoder.decode([LaunchSlot].self, from: slotData),
           let validated = try? Self.validatedSlots(loadedSlots) {
            slots = validated
            return
        }

        let prefilled = Self.discoverInitialSlots(
            in: applicationSearchDirectories,
            maxCount: Self.defaultPrefillRange.upperBound,
            fallbackApplicationURL: fallbackApplicationURL
        )
        slots = prefilled
        if !prefilled.isEmpty {
            try? persistSlots()
        }
    }

    private func persistSlots() throws {
        try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(slots)
        try data.write(to: slotsFileURL, options: .atomic)
    }

    private func persistPreferences() throws {
        try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(preferences)
        try data.write(to: preferencesFileURL, options: .atomic)
    }

    // MARK: - Cold-Start Discovery & Validation

    public static func discoverInitialSlots(
        in searchDirectories: [URL],
        maxCount: Int = defaultPrefillRange.upperBound,
        fallbackApplicationURL: URL? = nil
    ) -> [LaunchSlot] {
        let fm = FileManager.default
        let clampedLimit = min(max(1, maxCount), LaunchSlot.maxSlotCount)
        var discoveredAppURLs: [URL] = []
        var seenIdentifiers = Set<String>()

        func appendIfEligible(_ candidateURL: URL) {
            guard discoveredAppURLs.count < clampedLimit else { return }
            guard candidateURL.pathExtension.lowercased() == "app" else { return }
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: candidateURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return
            }
            let canonicalPath = candidateURL.resolvingSymlinksInPath().standardizedFileURL.path
            let dedupeKey = Bundle(url: candidateURL)?.bundleIdentifier?.lowercased() ?? canonicalPath.lowercased()
            guard seenIdentifiers.insert(dedupeKey).inserted else { return }
            discoveredAppURLs.append(candidateURL)
        }

        // Pass 1: Curated everyday macOS apps in priority order.
        for appName in curatedCommonAppBundleNames {
            if discoveredAppURLs.count >= clampedLimit { break }
            for directoryURL in searchDirectories {
                let candidate = directoryURL.appendingPathComponent(appName, isDirectory: true)
                if fm.fileExists(atPath: candidate.path) {
                    appendIfEligible(candidate)
                    break
                }
            }
        }

        // Pass 2: If fewer than 6 curated apps were found, scan top-level `.app` bundles alphabetically.
        if discoveredAppURLs.count < defaultPrefillRange.lowerBound {
            for directoryURL in searchDirectories {
                if discoveredAppURLs.count >= clampedLimit { break }
                guard let contents = try? fm.contentsOfDirectory(
                    at: directoryURL,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continue
                }
                let sortedApps = contents
                    .filter { $0.pathExtension.lowercased() == "app" }
                    .sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                    }
                for appURL in sortedApps {
                    appendIfEligible(appURL)
                    if discoveredAppURLs.count >= clampedLimit { break }
                }
            }
        }

        // Optional fallback if all configured directories were empty.
        if discoveredAppURLs.isEmpty, let fallbackApplicationURL {
            appendIfEligible(fallbackApplicationURL)
        }

        return discoveredAppURLs.map(makeApplicationSlot(from:))
    }

    public static func makeApplicationSlot(from appURL: URL) -> LaunchSlot {
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let displayName = resolveApplicationDisplayName(for: appURL, bundle: bundle)
        return LaunchSlot(
            displayName: displayName,
            target: .application(path: appURL.path, bundleIdentifier: bundleID)
        )
    }

    private static func resolveApplicationDisplayName(for appURL: URL, bundle: Bundle?) -> String {
        let rawDisplay = FileManager.default.displayName(atPath: appURL.path)
        let strippedDisplay: String
        if rawDisplay.lowercased().hasSuffix(".app") {
            strippedDisplay = String(rawDisplay.dropLast(4))
        } else {
            strippedDisplay = rawDisplay
        }
        let trimmed = strippedDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let bundleDisplay = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !bundleDisplay.isEmpty {
            return bundleDisplay
        }
        if let bundleName = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !bundleName.isEmpty {
            return bundleName
        }
        return appURL.deletingPathExtension().lastPathComponent
    }

    private static func validatedSlots(_ candidates: [LaunchSlot]) throws -> [LaunchSlot] {
        guard !candidates.isEmpty else {
            throw SlotStoreError.emptySlotsNotAllowed
        }
        guard candidates.count <= LaunchSlot.maxSlotCount else {
            throw SlotStoreError.maxSlotsExceeded(max: LaunchSlot.maxSlotCount)
        }

        var seenIDs = Set<UUID>()
        return candidates.map { slot in
            var copy = slot
            if !seenIDs.insert(copy.id).inserted {
                copy.id = UUID()
                seenIDs.insert(copy.id)
            }
            return copy
        }
    }

    private struct SchemaProbe: Decodable {
        let schemaVersion: Int?
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
