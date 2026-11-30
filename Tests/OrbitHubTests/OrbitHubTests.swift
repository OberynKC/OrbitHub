import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OrbitHub

// MARK: - Test Fixtures & Mocks

private func makeTemporaryDirectory(prefix: String = "OrbitHubTests") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func createMockAppBundle(
    in parentDirectory: URL,
    bundleName: String,
    bundleIdentifier: String,
    displayName: String? = nil
) throws -> URL {
    let appURL = parentDirectory.appendingPathComponent("\(bundleName).app", isDirectory: true)
    let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

    var plist: [String: Any] = [
        "CFBundleIdentifier": bundleIdentifier,
        "CFBundleName": displayName ?? bundleName,
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1"
    ]
    if let displayName {
        plist["CFBundleDisplayName"] = displayName
    }

    let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
    return appURL
}

@MainActor
private final class MockRunningApp: RunningApplicationControlling {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let bundleURL: URL?
    var isHidden: Bool
    var isTerminated: Bool

    var terminateSavesProcessImmediately: Bool
    private(set) var unhideCallCount = 0
    private(set) var activateCallCount = 0
    private(set) var terminateCallCount = 0
    private(set) var forceTerminateCallCount = 0

    init(
        pid: pid_t = 4242,
        bundleIdentifier: String?,
        bundleURL: URL?,
        isHidden: Bool = false,
        isTerminated: Bool = false,
        terminateSavesProcessImmediately: Bool = true
    ) {
        self.processIdentifier = pid
        self.bundleIdentifier = bundleIdentifier
        self.bundleURL = bundleURL
        self.isHidden = isHidden
        self.isTerminated = isTerminated
        self.terminateSavesProcessImmediately = terminateSavesProcessImmediately
    }

    func unhide() {
        unhideCallCount += 1
        isHidden = false
    }

    func activateApplication() -> Bool {
        activateCallCount += 1
        return true
    }

    func terminate() -> Bool {
        terminateCallCount += 1
        if terminateSavesProcessImmediately {
            isTerminated = true
        }
        return true
    }

    func forceTerminate() -> Bool {
        forceTerminateCallCount += 1
        isTerminated = true
        return true
    }
}

@MainActor
private final class MockLaunchWorkspace: LaunchWorkspaceManaging {
    var mockRunningApps: [MockRunningApp] = []
    var resolvableAppsByPath: [String: URL] = [:]
    var resolvableAppsByBundleID: [String: URL] = [:]
    var existingFilePaths: [String: Bool] = [:] // path -> isDirectory
    var visibleWindowPIDs: Set<pid_t> = []

    private(set) var openedApplicationURLs: [URL] = []
    private(set) var openedFileSystemURLs: [URL] = []
    private(set) var openedCustomURLs: [URL] = []

    func runningApplications() -> [any RunningApplicationControlling] {
        mockRunningApps
    }

    func resolveApplicationURL(path: String, bundleIdentifier: String?) -> URL? {
        if let url = resolvableAppsByPath[path] {
            return url
        }
        if let bundleIdentifier, let url = resolvableAppsByBundleID[bundleIdentifier] {
            return url
        }
        return nil
    }

    func openApplication(at url: URL) async throws {
        openedApplicationURLs.append(url)
    }

    func openFileSystemItem(at url: URL, isDirectory: Bool) throws {
        openedFileSystemURLs.append(url)
    }

    func openURL(_ url: URL) throws {
        openedCustomURLs.append(url)
    }

    func pathExists(_ path: String) -> (exists: Bool, isDirectory: Bool) {
        if let isDir = existingFilePaths[path] {
            return (true, isDir)
        }
        return (false, false)
    }

    func hasVisibleStandardWindow(forPID pid: pid_t) -> Bool {
        visibleWindowPIDs.contains(pid)
    }
}

// MARK: - Phase 1 Test Suites

@Suite("Localization & Models")
struct ModelsAndLocalizationTests {
    @Test("Bilingual strings exist in both English and Simplified Chinese")
    func bilingualLocalizationLookup() {
        let keys = [
            "app.name",
            "menu.settings",
            "menu.quit",
            "target.kind.application",
            "material.translucentGlass",
            "size.medium"
        ]

        for key in keys {
            let enValue = L10n.tr(key, localeIdentifier: "en")
            let zhValue = L10n.tr(key, localeIdentifier: "zh-Hans")
            #expect(enValue != key)
            #expect(zhValue != key)
            #expect(!enValue.isEmpty)
            #expect(!zhValue.isEmpty)
        }
        #expect(L10n.tr("material.pureLight", localeIdentifier: "en") == "Pure Light")
        #expect(L10n.tr("material.pureLight", localeIdentifier: "zh-Hans") == "纯净浅白")
    }

    @Test("Shortcut initial extraction handles English, digits, Chinese Pinyin, emojis, and overrides")
    func shortcutLetterExtraction() {
        #expect(ShortcutLetterResolver.deriveInitial(from: "Safari") == "S")
        #expect(ShortcutLetterResolver.deriveInitial(from: "1Password") == "1")
        #expect(ShortcutLetterResolver.deriveInitial(from: "访达") == "F")
        #expect(ShortcutLetterResolver.deriveInitial(from: "微信") == "W")
        #expect(ShortcutLetterResolver.deriveInitial(from: "系统设置") == "X")
        #expect(ShortcutLetterResolver.deriveInitial(from: "备忘录") == "B")
        #expect(ShortcutLetterResolver.deriveInitial(from: "音乐") == "Y")
        #expect(ShortcutLetterResolver.deriveInitial(from: "重庆银行") == "C")
        #expect(ShortcutLetterResolver.deriveInitial(from: "  🚀 飞书") == "F")

        // Fallback to URL host when title only contains symbols/emojis
        let webSlot = LaunchSlot(
            displayName: "🌐",
            target: .url(urlString: "https://github.com/orbithub")
        )
        #expect(webSlot.effectiveShortcutLetter == "G")

        // Manual single-letter override takes priority and normalizes to uppercase
        var overriddenSlot = LaunchSlot(
            displayName: "Visual Studio Code",
            target: .application(path: "/Applications/Visual Studio Code.app", bundleIdentifier: "com.microsoft.VSCode"),
            customShortcutLetter: " c "
        )
        #expect(overriddenSlot.effectiveShortcutLetter == "C")

        overriddenSlot.customShortcutLetter = "   "
        #expect(overriddenSlot.customShortcutLetter == nil)
        #expect(overriddenSlot.effectiveShortcutLetter == "V")
    }

    @Test("AppPreferences clamps numeric ranges and decodes partial JSON cleanly")
    func preferencesClampingAndDecoding() throws {
        var prefs = AppPreferences(
            holdThresholdMilliseconds: 20,
            animationSpeedMultiplier: 4.5
        )
        #expect(prefs.holdThresholdMilliseconds == 100)
        #expect(prefs.animationSpeedMultiplier == 2.0)
        #expect(prefs.toggleShortcut == .defaultOptionSpace)
        #expect(prefs.toggleShortcut.displayString == "⌥Space")

        prefs.holdThresholdMilliseconds = 999
        prefs.animationSpeedMultiplier = 0.1
        #expect(prefs.holdThresholdMilliseconds == 300)
        #expect(prefs.animationSpeedMultiplier == 0.5)

        let minimalJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: minimalJSON)
        #expect(decoded == AppPreferences())
    }
}

@Suite("InteractionState Debounce & Zones")
struct InteractionStateTests {
    @Test("0.5pt sub-pixel drag debounce suppresses micro-jitter and commits real movement")
    func subPixelDragDebounce() {
        let slotID = UUID()
        var state = InteractionState(phase: .open(.shortcutPinned))
        state.beginCardDrag(slotID: slotID, isRunningApplication: true)

        // hypot(0.3, 0.3) = 0.424 < 0.5 -> suppressed
        let microStep = state.updateCardDrag(
            translation: CGSize(width: 0.3, height: 0.3),
            cardDistanceFromRingCenter: 120
        )
        #expect(microStep.didUpdateOffset == false)
        #expect(state.activeCardDrag?.displayOffset == .zero)
        #expect(state.activeCardDrag?.rawOffset == CGSize(width: 0.3, height: 0.3))

        // hypot(0.4, 0.4) = 0.566 >= 0.5 -> committed
        let realStep = state.updateCardDrag(
            translation: CGSize(width: 0.4, height: 0.4),
            cardDistanceFromRingCenter: 118
        )
        #expect(realStep.didUpdateOffset == true)
        #expect(state.activeCardDrag?.displayOffset == CGSize(width: 0.4, height: 0.4))
    }

    @Test("Safe cancel zone, running-app center vortex, and external file AirDrop transitions")
    func centerHubTransitions() {
        let runningSlotID = UUID()
        let folderSlotID = UUID()
        var state = InteractionState(phase: .open(.holdModifier))

        // Hover over ring sector
        state.updatePointerHover(candidateSlotID: runningSlotID, distanceFromCenter: 130, outerCancelRadius: 240)
        #expect(state.hoveredSlotID == runningSlotID)
        #expect(state.centerHubState == .idle)

        // Move into center blank (< 60pt) -> clears hover & enters safe cancel zone
        state.updatePointerHover(candidateSlotID: runningSlotID, distanceFromCenter: 45, outerCancelRadius: 240)
        #expect(state.hoveredSlotID == nil)
        #expect(state.centerHubState == .safeCancelZone)

        // Move outside outer ring (> 240pt) -> also clears hover & enters safe cancel zone
        state.updatePointerHover(candidateSlotID: runningSlotID, distanceFromCenter: 280, outerCancelRadius: 240)
        #expect(state.hoveredSlotID == nil)
        #expect(state.centerHubState == .safeCancelZone)

        // Non-running/folder card drag does NOT trigger quit vortex
        state.beginCardDrag(slotID: folderSlotID, isRunningApplication: false)
        _ = state.updateCardDrag(translation: CGSize(width: 10, height: -90), cardDistanceFromRingCenter: 30)
        #expect(state.centerHubState == .idle)
        #expect(state.endCardDrag(releasedDistanceFromCenter: 30) == false)

        // Running app card drag triggers vortex and dissolves when released inside < 60pt
        state.beginCardDrag(slotID: runningSlotID, isRunningApplication: true)
        let boundaryCross = state.updateCardDrag(
            translation: CGSize(width: 0, height: -100),
            cardDistanceFromRingCenter: 42
        )
        #expect(boundaryCross.didCrossCriticalBoundary == true)
        #expect(state.centerHubState == .appQuitVortex(slotID: runningSlotID, isInsideCriticalZone: true))
        #expect(state.endCardDrag(releasedDistanceFromCenter: 42) == true)
        #expect(state.centerHubState == .appDissolving(slotID: runningSlotID))
        state.finishAppDissolve()
        #expect(state.centerHubState == .idle)

        // External file drag activates AirDrop zone inside < 80pt
        state.updateExternalFileDrag(isDraggingFiles: true, distanceFromCenter: 95)
        #expect(state.centerHubState == .externalFileAirDrop(isInsideDropZone: false))
        state.updateExternalFileDrag(isDraggingFiles: true, distanceFromCenter: 65)
        #expect(state.centerHubState == .externalFileAirDrop(isInsideDropZone: true))
    }
}

@Suite("SlotStore Persistence, Prefill & Backup")
@MainActor
struct SlotStoreTests {
    @Test("Cold-start scans search directories, prefills up to 8 apps, and persists slots.json")
    func coldStartPrefillAndReload() throws {
        let tempRoot = try makeTemporaryDirectory(prefix: "OrbitHubStore")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appsDir = tempRoot.appendingPathComponent("MockApplications", isDirectory: true)
        let storageDir = tempRoot.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        for idx in 1...10 {
            _ = try createMockAppBundle(
                in: appsDir,
                bundleName: String(format: "App%02d", idx),
                bundleIdentifier: "org.orbithub.mock.app\(idx)"
            )
        }

        let store = SlotStore(
            storageDirectoryURL: storageDir,
            applicationSearchDirectories: [appsDir],
            fallbackApplicationURL: nil
        )

        #expect(store.slots.count == 8)
        #expect(FileManager.default.fileExists(atPath: store.slotsFileURL.path))

        // Mutate to 2 custom slots and verify reload does NOT overwrite user configuration
        let customSlots = [
            LaunchSlot(displayName: "Downloads", target: .fileSystem(path: "/Users/Shared", isDirectory: true)),
            LaunchSlot(displayName: "GitHub", target: .url(urlString: "https://github.com"))
        ]
        try store.replaceSlots(customSlots)

        let reloadedStore = SlotStore(
            storageDirectoryURL: storageDir,
            applicationSearchDirectories: [appsDir],
            fallbackApplicationURL: nil
        )
        #expect(reloadedStore.slots.count == 2)
        #expect(reloadedStore.slots.map(\.displayName) == ["Downloads", "GitHub"])
    }

    @Test("Enforces 1...12 slot boundaries and supports portable JSON export/import")
    func slotBoundariesAndBackupRoundTrip() throws {
        let tempRoot = try makeTemporaryDirectory(prefix: "OrbitHubBackup")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storageA = tempRoot.appendingPathComponent("StoreA", isDirectory: true)
        let storageB = tempRoot.appendingPathComponent("StoreB", isDirectory: true)
        let backupFile = tempRoot.appendingPathComponent("Export/backup.json", isDirectory: false)
        let mockApp = try createMockAppBundle(
            in: tempRoot,
            bundleName: "Notes",
            bundleIdentifier: "org.orbithub.mock.notes"
        )

        let storeA = SlotStore(
            storageDirectoryURL: storageA,
            applicationSearchDirectories: [],
            fallbackApplicationURL: mockApp
        )
        #expect(storeA.slots.count == 1)

        // Cannot delete the last remaining slot
        let soleID = try #require(storeA.slots.first?.id)
        #expect(throws: SlotStoreError.emptySlotsNotAllowed) {
            try storeA.removeSlot(id: soleID)
        }

        // Fill up to 12 slots, then verify 13th is rejected
        for idx in 2...12 {
            try storeA.addSlot(
                LaunchSlot(displayName: "Item \(idx)", target: .url(urlString: "https://example.com/\(idx)"))
            )
        }
        #expect(storeA.slots.count == 12)
        #expect(throws: SlotStoreError.maxSlotsExceeded(max: 12)) {
            try storeA.addSlot(
                LaunchSlot(displayName: "Overflow", target: .url(urlString: "https://example.com/13"))
            )
        }

        // Update preferences and export full JSON backup
        let customPrefs = AppPreferences(
            holdModifier: .command,
            holdThresholdMilliseconds: 240,
            surfaceMaterial: .deepCharcoal,
            cardSize: .large,
            anchorRingAtScreenCenter: true,
            keepIconsAndLettersUpright: true,
            showRunningAppIndicator: false,
            animationSpeedMultiplier: 1.4,
            enableHapticFeedback: false,
            hasCompletedOnboarding: true
        )
        try storeA.updatePreferences(customPrefs)
        try storeA.exportConfiguration(to: backupFile)

        // Import into a separate store instance
        let storeB = SlotStore(
            storageDirectoryURL: storageB,
            applicationSearchDirectories: [],
            fallbackApplicationURL: mockApp
        )
        try storeB.importConfiguration(from: backupFile)

        #expect(storeB.slots == storeA.slots)
        #expect(storeB.preferences == customPrefs)

        // Reject future schema versions gracefully
        let futureJSON = Data(#"{"schemaVersion": 99, "slots": []}"#.utf8)
        #expect(throws: SlotStoreError.unsupportedSchemaVersion(99)) {
            try storeB.importConfiguration(from: futureJSON)
        }
    }
}

@Suite("IconResolver & LaunchExecutor")
@MainActor
struct ServicesExecutionTests {
    @Test("IconResolver resolves SF Symbols, custom images, and reuses NSCache entries")
    func iconResolutionAndCaching() throws {
        let tempRoot = try makeTemporaryDirectory(prefix: "OrbitHubIcons")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Write a tiny valid PNG image for customImage override testing
        let customPNG = tempRoot.appendingPathComponent("custom.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try #require(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: customPNG)

        let resolver = IconResolver(countLimit: 32)
        let customSlot = LaunchSlot(
            displayName: "Custom Link",
            target: .url(urlString: "https://example.org"),
            iconOverride: .customImage(path: customPNG.path)
        )

        let firstFetch = resolver.icon(for: customSlot, pointSize: 48)
        let secondFetch = resolver.icon(for: customSlot, pointSize: 48)
        #expect(firstFetch.size == NSSize(width: 48, height: 48))
        #expect(firstFetch === secondFetch)

        resolver.invalidateCache(for: customSlot.id)
        let postInvalidateFetch = resolver.icon(for: customSlot, pointSize: 48)
        #expect(firstFetch !== postInvalidateFetch)

        let symbolSlot = LaunchSlot(
            displayName: "Folder",
            target: .fileSystem(path: tempRoot.path, isDirectory: true),
            iconOverride: .sfSymbol(name: "star.fill")
        )
        let symbolImage = resolver.icon(for: symbolSlot, pointSize: 64)
        #expect(symbolImage.size == NSSize(width: 64, height: 64))
    }

    @Test("LaunchExecutor handles cold launch, active focus, windowless reopen, URLs, and quit timeout escalation")
    func launchAndQuitLifecycle() async throws {
        let workspace = MockLaunchWorkspace()
        let appURL = URL(fileURLWithPath: "/Applications/MockEditor.app", isDirectory: true)
        workspace.resolvableAppsByPath[appURL.path] = appURL
        workspace.existingFilePaths["/Users/Shared/Docs"] = true

        let executor = LaunchExecutor(workspace: workspace, observeWorkspaceNotifications: false)
        let appSlot = LaunchSlot(
            displayName: "MockEditor",
            target: .application(path: appURL.path, bundleIdentifier: "org.orbithub.mock.editor")
        )

        // 1. Not running -> launches directly
        let coldOutcome = try await executor.execute(appSlot)
        #expect(coldOutcome == .launchedApplication)
        #expect(workspace.openedApplicationURLs == [appURL])

        // 2. Running WITH visible window -> unhides & activates without calling openApplication again
        let runningWithWindow = MockRunningApp(
            pid: 1001,
            bundleIdentifier: "org.orbithub.mock.editor",
            bundleURL: appURL,
            isHidden: true
        )
        workspace.mockRunningApps = [runningWithWindow]
        workspace.visibleWindowPIDs = [1001]
        executor.refreshRunningApplications()
        #expect(executor.isRunning(appSlot) == true)

        let activeOutcome = try await executor.execute(appSlot)
        #expect(activeOutcome == .activatedExistingApplication(reopenedMainWindow: false))
        #expect(runningWithWindow.unhideCallCount == 1)
        #expect(runningWithWindow.activateCallCount == 1)
        #expect(workspace.openedApplicationURLs.count == 1)

        // 3. Running WITHOUT visible standard window -> triggers openApplication to recreate main window
        workspace.visibleWindowPIDs.removeAll()
        let reopenOutcome = try await executor.execute(appSlot)
        #expect(reopenOutcome == .activatedExistingApplication(reopenedMainWindow: true))
        #expect(workspace.openedApplicationURLs.count == 2)

        // 4. Folder & URL execution + validation errors
        let folderSlot = LaunchSlot(
            displayName: "Docs",
            target: .fileSystem(path: "/Users/Shared/Docs", isDirectory: true)
        )
        #expect(try await executor.execute(folderSlot) == .openedFileSystemItem)
        #expect(workspace.openedFileSystemURLs.count == 1)

        let urlSlot = LaunchSlot(displayName: "Ray", target: .url(urlString: "raycast://confetti"))
        #expect(try await executor.execute(urlSlot) == .openedURL)
        #expect(workspace.openedCustomURLs.first?.absoluteString == "raycast://confetti")

        let invalidURLSlot = LaunchSlot(displayName: "Bad", target: .url(urlString: "not a url"))
        await #expect(throws: LaunchExecutionError.self) {
            _ = try await executor.execute(invalidURLSlot)
        }

        // 5. Graceful quit succeeds immediately
        let gracefulResult = await executor.quitRunningApplication(for: appSlot, timeout: 0.08, pollInterval: 0.01)
        #expect(gracefulResult == .terminatedGracefully)
        #expect(runningWithWindow.terminateCallCount == 1)
        #expect(runningWithWindow.forceTerminateCallCount == 0)

        // 6. Hung app escalates to forceTerminate() after timeout
        let hungApp = MockRunningApp(
            pid: 2002,
            bundleIdentifier: "org.orbithub.mock.editor",
            bundleURL: appURL,
            terminateSavesProcessImmediately: false
        )
        workspace.mockRunningApps = [hungApp]
        executor.refreshRunningApplications()

        let forcedResult = await executor.quitRunningApplication(for: appSlot, timeout: 0.05, pollInterval: 0.01)
        #expect(forcedResult == .forceTerminated)
        #expect(hungApp.terminateCallCount == 1)
        #expect(hungApp.forceTerminateCallCount == 1)
        #expect(executor.isRunning(appSlot) == false)
    }
}
