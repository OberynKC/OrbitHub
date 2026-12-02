import AppKit
import CoreGraphics
import Foundation
import ServiceManagement
import SwiftUI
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
    func bilingualLocalizationLookup() throws {
        let enPath = try #require(L10n.bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: "en.lproj"))
        let zhPath = try #require(L10n.bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: "zh-Hans.lproj"))
        let enTable = try #require(NSDictionary(contentsOfFile: enPath) as? [String: String])
        let zhTable = try #require(NSDictionary(contentsOfFile: zhPath) as? [String: String])

        #expect(!enTable.isEmpty)
        #expect(Set(enTable.keys) == Set(zhTable.keys))
        for (key, enValue) in enTable {
            let zhValue = zhTable[key] ?? ""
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

// MARK: - Phase 2 Test Suites

@MainActor
private final class MockHapticPerformer: HapticFeedbackPerforming {
    private(set) var performedPatterns: [NSHapticFeedbackManager.FeedbackPattern] = []

    func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        performedPatterns.append(pattern)
    }
}

private func isApproximately(_ lhs: CGFloat, _ rhs: CGFloat, tolerance: CGFloat = 0.001) -> Bool {
    abs(lhs - rhs) <= tolerance
}

/// Polls `condition` on the main actor until it holds or `timeout` elapses, tolerating a busy main thread.
@MainActor
private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

@Suite("Sector Geometry & Radial Layout")
struct SectorGeometryTests {
    @Test("Step angle adapts to slot count and the ring grows once the fan exceeds 270°")
    func adaptiveStepAndArcScaling() {
        #expect(RingLayout.stepDegrees(forSlotCount: 1) == 30)
        #expect(RingLayout.stepDegrees(forSlotCount: 6) == 30)
        #expect(RingLayout.stepDegrees(forSlotCount: 7) == 28)
        #expect(RingLayout.stepDegrees(forSlotCount: 8) == 28)
        #expect(RingLayout.stepDegrees(forSlotCount: 9) == 26)
        #expect(RingLayout.stepDegrees(forSlotCount: 12) == 26)

        let ten = RingLayout(slotCount: 10)
        let eleven = RingLayout(slotCount: 11)
        let twelve = RingLayout(slotCount: 12)
        #expect(ten.arcScale == 1.0)
        #expect(isApproximately(eleven.arcScale, 286.0 / 270.0))
        #expect(isApproximately(twelve.arcScale, 312.0 / 270.0))
        #expect(isApproximately(twelve.outerRadius, RingLayout.baseOuterRadius * 312.0 / 270.0))
        #expect(twelve.panelSide > ten.panelSide)

        // Card size presets scale radii; out-of-range counts are clamped to 1...12.
        let large = RingLayout(slotCount: 6, cardSize: .large)
        #expect(isApproximately(large.innerRadius, RingLayout.baseInnerRadius * 1.15))
        #expect(RingLayout(slotCount: 0).slotCount == 1)
        #expect(RingLayout(slotCount: 40).slotCount == 12)

        // Inner radius always stays clear of the 60pt center cancel zone.
        #expect(RingLayout(slotCount: 3, cardSize: .small).innerRadius > InteractionState.centerCriticalRadius)
    }

    @Test("Slot 1 sits at 12 o'clock, slots run clockwise, and hit-testing picks the nearest axis")
    func slotPlacementAndHitTesting() {
        let layout = RingLayout(slotCount: 6)
        let d = layout.cardBoxCenterDistance

        let first = layout.cardCenterOffset(forSlot: 0)
        #expect(isApproximately(first.width, 0))
        #expect(isApproximately(first.height, -d))

        // Slot 4 (index 3) at 90° lies to the right of the center (screen y grows downward).
        let fourth = layout.cardCenterOffset(forSlot: 3)
        #expect(isApproximately(fourth.width, d))
        #expect(isApproximately(fourth.height, 0))

        #expect(isApproximately(RingLayout.clockwiseAngle(of: CGSize(width: -10, height: 0)).degrees, 270))
        #expect(layout.slotIndex(atOffset: layout.cardCenterOffset(forSlot: 2)) == 2)
        // 44° is nearest to the 30° axis (index 1, Δ14°); 46° is nearest to the 60° axis (index 2, Δ14°).
        #expect(layout.slotIndex(atOffset: RingLayout.polarOffset(angle: .degrees(44), distance: 140)) == 1)
        #expect(layout.slotIndex(atOffset: RingLayout.polarOffset(angle: .degrees(46), distance: 140)) == 2)
        // A small wrap-around margin left of 12 o'clock still selects slot 1.
        #expect(layout.slotIndex(atOffset: RingLayout.polarOffset(angle: .degrees(352), distance: 140)) == 0)
        // The empty back arc behind the last slot (150°) selects nothing.
        #expect(layout.slotIndex(atOffset: RingLayout.polarOffset(angle: .degrees(250), distance: 140)) == nil)
        #expect(layout.slotIndex(atOffset: .zero) == nil)
    }

    @Test("Cards are broad leaning-edge slices with arcsin fillets that overlap their neighbours")
    func sectorPathFilletsAndOverlap() {
        let layout = RingLayout(slotCount: 6)
        let shape = layout.cardShape
        let box = layout.cardBoxSize
        let rect = CGRect(origin: .zero, size: box)
        let path = shape.path(in: rect).cgPath
        let ringCenter = CGPoint(x: rect.midX, y: layout.outerRadius)

        func screenPoint(radius: CGFloat, clockwiseDegrees: Double) -> CGPoint {
            let offset = RingLayout.polarOffset(angle: .degrees(clockwiseDegrees), distance: radius)
            return CGPoint(x: ringCenter.x + offset.width, y: ringCenter.y + offset.height)
        }

        // The card is broad: roughly as wide as it is deep, and wider at the outer edge than the inner edge.
        #expect(box.width > layout.radialDepth * 0.85)
        let bounds = path.boundingBoxOfPath
        #expect(bounds.minX >= -0.01 && bounds.maxX <= box.width + 0.01)
        #expect(bounds.minY >= -0.01 && bounds.maxY <= box.height + 0.01)

        // Body is filled; the ring center and the area beyond the outer arc are not.
        #expect(path.contains(screenPoint(radius: (layout.innerRadius + layout.outerRadius) / 2, clockwiseDegrees: 0)))
        #expect(path.contains(screenPoint(radius: layout.outerRadius - 1, clockwiseDegrees: 0)))
        #expect(!path.contains(ringCenter))
        #expect(!path.contains(screenPoint(radius: layout.outerRadius + 2, clockwiseDegrees: 0)))

        // Side edges lean only 10° from the axis, so near the inner arc the card is far wider than a radial wedge.
        let wedgeHalfAngle = layout.outerHalfAngleDegrees
        #expect(path.contains(screenPoint(radius: layout.innerRadius + 14, clockwiseDegrees: wedgeHalfAngle + 3)))

        // The sharp outer-right corner (edge ∩ outer arc) is trimmed away by the fillet.
        let d = SectorShape.sideEdgeOffset(outerRadius: layout.outerRadius, outerWidth: layout.outerWidth, sideTilt: layout.sideTilt)
        let tau = layout.sideTilt.radians
        let cornerMathAngle = -tau + acos(Double(d / layout.outerRadius))
        let corner = CGPoint(
            x: ringCenter.x + layout.outerRadius * CGFloat(cos(cornerMathAngle)),
            y: ringCenter.y - layout.outerRadius * CGFloat(sin(cornerMathAngle))
        )
        let towardCenter = CGPoint(x: rect.midX - corner.x, y: rect.midY - corner.y)
        let length = hypot(towardCenter.x, towardCenter.y)
        let nearCorner = CGPoint(x: corner.x + towardCenter.x / length * 1.5, y: corner.y + towardCenter.y / length * 1.5)
        #expect(layout.cornerRadius > 0)
        #expect(!path.contains(nearCorner))

        // Neighbouring outer edges overlap slightly for every slot count, giving the stacked fan.
        for count in 1...12 {
            let candidate = RingLayout(slotCount: count)
            #expect(candidate.outerHalfAngleDegrees > candidate.stepDegrees / 2)
            #expect(candidate.outerHalfAngleDegrees < candidate.stepDegrees)
        }

        // Corner radius is clamped so fillets never reach across the card axis.
        let clamped = SectorShape.clampedCornerRadius(500, innerRadius: 86, outerRadius: 196, outerWidth: 108, sideTilt: .degrees(10))
        #expect(clamped > 0 && clamped < 54)
        #expect(SectorShape.clampedCornerRadius(12, innerRadius: 0, outerRadius: 196, outerWidth: 108, sideTilt: .degrees(10)) == 0)
    }

    @Test("Radial drag damping keeps tangential travel free and damps the radial edge linearly")
    func radialEdgeDamping() {
        let axis = Angle.degrees(0) // card points to 12 o'clock: outward = −y, tangential = x
        let tangential = RadialDragDamping.apply(
            translation: CGSize(width: 40, height: 0),
            axisAngle: axis,
            allowsInwardTravel: false,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(tangential.width, 40))
        #expect(isApproximately(tangential.height, 0))

        let outward = RadialDragDamping.apply(
            translation: CGSize(width: 0, height: -50),
            axisAngle: axis,
            allowsInwardTravel: true,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(outward.height, -50 * RadialDragDamping.dampingFactor))

        let outwardCapped = RadialDragDamping.apply(
            translation: CGSize(width: 0, height: -400),
            axisAngle: axis,
            allowsInwardTravel: true,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(outwardCapped.height, -28))

        let inwardRunning = RadialDragDamping.apply(
            translation: CGSize(width: 0, height: 90),
            axisAngle: axis,
            allowsInwardTravel: true,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(inwardRunning.height, 90))

        let inwardCappedAtCenter = RadialDragDamping.apply(
            translation: CGSize(width: 0, height: 400),
            axisAngle: axis,
            allowsInwardTravel: true,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(inwardCappedAtCenter.height, 140))

        let inwardStatic = RadialDragDamping.apply(
            translation: CGSize(width: 0, height: 50),
            axisAngle: axis,
            allowsInwardTravel: false,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(inwardStatic.height, 50 * RadialDragDamping.dampingFactor))

        // Rotated axis: slot at 90° (3 o'clock) treats +x as outward.
        let rotated = RadialDragDamping.apply(
            translation: CGSize(width: 30, height: 20),
            axisAngle: .degrees(90),
            allowsInwardTravel: false,
            maximumInwardTravel: 140,
            maximumDampedTravel: 28
        )
        #expect(isApproximately(rotated.width, 30 * RadialDragDamping.dampingFactor))
        #expect(isApproximately(rotated.height, 20))
    }
}

@Suite("Animation Timing & Center Effects")
struct AnimationAndEffectsTests {
    @Test("Expansion staggers 20ms in slot order, collapse runs in reverse, and the speed multiplier scales both")
    func staggeredTiming() {
        let normal = RingAnimationTiming(speedMultiplier: 1.0)
        #expect(isApproximately(CGFloat(normal.staggerInterval), 0.020))
        #expect(isApproximately(CGFloat(normal.expandDelay(forIndex: 3)), 0.060))
        #expect(normal.collapseDelay(forIndex: 4, slotCount: 5) == 0)
        #expect(isApproximately(CGFloat(normal.collapseDelay(forIndex: 0, slotCount: 5)), 0.080))
        #expect(isApproximately(CGFloat(normal.dissolveDuration), 0.8))
        #expect(RingAnimationTiming.fadeInFraction == 0.14)

        let fast = RingAnimationTiming(speedMultiplier: 2.0)
        #expect(isApproximately(CGFloat(fast.expandDelay(forIndex: 3)), 0.030))
        #expect(isApproximately(CGFloat(fast.expandTotalDuration(slotCount: 6)), CGFloat(normal.expandTotalDuration(slotCount: 6) / 2)))

        #expect(RingAnimationTiming(speedMultiplier: 9).speedMultiplier == 2.0)
        #expect(RingAnimationTiming(speedMultiplier: 0.1).speedMultiplier == 0.5)
        #expect(RingAnimationTiming(speedMultiplier: .nan).speedMultiplier == 1.0)
    }

    @Test("Dissolve particles start at the card, converge on the center, and vanish at 0.8s")
    func dissolveParticleField() {
        let origin = CGSize(width: 0, height: -140)
        let start = CenterEffectsMath.dissolveParticles(progress: 0.02, origin: origin, spread: 30)
        let end = CenterEffectsMath.dissolveParticles(progress: 1.0, origin: origin, spread: 30)

        #expect(start == CenterEffectsMath.dissolveParticles(progress: 0.02, origin: origin, spread: 30))
        for particle in start {
            #expect(hypot(particle.offset.x - origin.width, particle.offset.y - origin.height) <= 36)
        }
        for particle in end {
            #expect(particle.opacity == 0)
            #expect(hypot(particle.offset.x, particle.offset.y) <= 4.01)
        }

        let effect = DissolveEffect(slotID: UUID(), origin: origin, startDate: Date(timeIntervalSince1970: 100), duration: 0.8, spread: 30)
        #expect(isApproximately(CGFloat(effect.progress(at: Date(timeIntervalSince1970: 100.4))), 0.5))
        #expect(effect.progress(at: Date(timeIntervalSince1970: 105)) == 1)
    }

    @Test("Vortex particles stay inside the well and the vortex clock accelerates without jumps")
    func vortexFieldAndClock() {
        for particle in CenterEffectsMath.vortexParticles(time: 12.3, outerRadius: 72, intensity: 1) {
            #expect(hypot(particle.offset.x, particle.offset.y) <= 72.01)
            #expect(particle.opacity >= 0 && particle.opacity <= 1)
        }

        var clock = VortexClock(startTime: 10, intensity: 0)
        #expect(isApproximately(CGFloat(clock.effectiveTime(at: 12)), 2))
        let beforeRetarget = clock.effectiveTime(at: 12)
        clock.retarget(to: 1, at: 12)
        #expect(isApproximately(CGFloat(clock.effectiveTime(at: 12)), CGFloat(beforeRetarget)))
        #expect(isApproximately(CGFloat(clock.intensity(at: 12.125)), 0.5))
        #expect(clock.intensity(at: 13) == 1)
        // At full intensity the clock runs (1 + gain) times faster.
        let rate = (clock.effectiveTime(at: 14) - clock.effectiveTime(at: 13)) / 1
        #expect(isApproximately(CGFloat(rate), CGFloat(1 + VortexClock.intensityTimeGain)))
    }

    @Test("AirDrop pulse rings stay inside the drop zone and pulse faster once the file is inside")
    func airDropPulse() {
        let rings = CenterEffectsMath.airDropRings(time: 3.7, isInsideDropZone: false, maxRadius: 80)
        #expect(rings.count == 3)
        for ring in rings {
            #expect(ring.radius >= 80 * 0.28 - 0.01 && ring.radius <= 80.01)
        }
        #expect(CenterEffectsMath.airDropPulsePeriod(isInsideDropZone: true) < CenterEffectsMath.airDropPulsePeriod(isInsideDropZone: false))
        let breath = CenterEffectsMath.breathingScale(time: 0.275, isInsideDropZone: true)
        #expect(breath > 1.0 && breath <= 1.08)
    }
}

@Suite("Haptics & Radial Ring View Model")
@MainActor
struct RingInteractionTests {
    @Test("HapticService honours the preference switch and thins out rapid selection ticks")
    func hapticThrottling() {
        var now: TimeInterval = 100
        let performer = MockHapticPerformer()
        let service = HapticService(isEnabled: true, performer: performer, clock: { now })

        #expect(service.perform(.selectionTick))
        now += 0.010
        #expect(!service.perform(.selectionTick))
        #expect(service.perform(.criticalZoneEntry))
        now += 0.030
        #expect(service.perform(.selectionTick))
        #expect(performer.performedPatterns == [.alignment, .levelChange, .alignment])

        service.isEnabled = false
        now += 1
        #expect(!service.perform(.dissolveCommit))
        #expect(performer.performedPatterns.count == 3)
    }

    @Test("Hover ticks once per new card and clears in the center and outside the ring")
    func hoverSelectionFlow() async {
        let slots = (1...6).map { LaunchSlot(displayName: "Item \($0)", target: .url(urlString: "https://example.com/\($0)")) }
        let performer = MockHapticPerformer()
        let model = RadialRingViewModel(
            slots: slots,
            preferences: AppPreferences(animationSpeedMultiplier: 2.0),
            haptics: HapticService(performer: performer, clock: { ProcessInfo.processInfo.systemUptime })
        )

        // Hidden rings ignore the pointer.
        model.updatePointer(offsetFromCenter: model.layout.cardCenterOffset(forSlot: 1))
        #expect(model.interaction.hoveredSlotID == nil)

        model.expand()
        #expect(model.cardsAreExtended)
        model.updatePointer(offsetFromCenter: model.layout.cardCenterOffset(forSlot: 1))
        #expect(model.interaction.hoveredSlotID == slots[1].id)
        #expect(model.centerCaption == "Item 2")
        model.updatePointer(offsetFromCenter: model.layout.cardCenterOffset(forSlot: 1))
        #expect(performer.performedPatterns.count == 1)

        model.updatePointer(offsetFromCenter: CGSize(width: 10, height: 10))
        #expect(model.interaction.hoveredSlotID == nil)
        #expect(model.interaction.centerHubState == .safeCancelZone)

        model.updatePointer(offsetFromCenter: CGSize(width: 0, height: -model.layout.outerHoverRadius - 5))
        #expect(model.interaction.hoveredSlotID == nil)

        // Stays in `.expanding` until the last staggered card has settled.
        #expect(model.interaction.phase == .expanding(.shortcutPinned))
        #expect(await waitUntil(timeout: 3) { model.interaction.phase == .open(.shortcutPinned) })

        var collapsed = false
        model.collapse { collapsed = true }
        #expect(model.interaction.phase == .collapsing)
        #expect(!model.cardsAreExtended)
        #expect(await waitUntil(timeout: 3) { collapsed })
        #expect(model.interaction.phase == .hidden)
    }

    @Test("Running app card triggers the vortex, buzzes on entry, dissolves in the center, and fades back in")
    func runningAppDragDissolve() async {
        let workspace = MockLaunchWorkspace()
        let appURL = URL(fileURLWithPath: "/Applications/MockEditor.app", isDirectory: true)
        workspace.mockRunningApps = [MockRunningApp(pid: 77, bundleIdentifier: "org.orbithub.mock.editor", bundleURL: appURL)]
        let executor = LaunchExecutor(workspace: workspace, observeWorkspaceNotifications: false)

        let appSlot = LaunchSlot(displayName: "MockEditor", target: .application(path: appURL.path, bundleIdentifier: "org.orbithub.mock.editor"))
        let folderSlot = LaunchSlot(displayName: "Docs", target: .fileSystem(path: "/Users/Shared", isDirectory: true))
        let performer = MockHapticPerformer()
        let model = RadialRingViewModel(
            slots: [appSlot, folderSlot],
            preferences: AppPreferences(animationSpeedMultiplier: 2.0),
            launchExecutor: executor,
            haptics: HapticService(performer: performer)
        )
        var quitRequests: [UUID] = []
        model.onQuitRequested = { quitRequests.append($0.id) }
        model.expand()

        // A folder card is damped toward the center and springs back without a vortex.
        model.updateCardDrag(slotID: folderSlot.id, translation: CGSize(width: 0, height: 0))
        model.updateCardDrag(slotID: folderSlot.id, translation: RingLayout.polarOffset(angle: .degrees(210), distance: 100))
        #expect(model.interaction.centerHubState == .idle)
        model.endCardDrag(slotID: folderSlot.id)
        #expect(model.interaction.activeCardDrag == nil)
        #expect(quitRequests.isEmpty)

        // Slot 1 points to 12 o'clock, so dragging straight down moves it toward the center.
        let toCenter = model.layout.cardBoxCenterDistance
        model.updateCardDrag(slotID: appSlot.id, translation: CGSize(width: 0, height: 20))
        #expect(model.interaction.centerHubState == .appQuitVortex(slotID: appSlot.id, isInsideCriticalZone: false))
        #expect(model.centerCaption == L10n.tr("ring.hint.drag_to_quit", "MockEditor"))

        model.updateCardDrag(slotID: appSlot.id, translation: CGSize(width: 0, height: toCenter - 20))
        #expect(model.interaction.centerHubState == .appQuitVortex(slotID: appSlot.id, isInsideCriticalZone: true))
        #expect(model.isShaking(appSlot.id))
        #expect(performer.performedPatterns.contains(.levelChange))

        model.endCardDrag(slotID: appSlot.id)
        #expect(model.interaction.centerHubState == .appDissolving(slotID: appSlot.id))
        #expect(model.hiddenSlotID == appSlot.id)
        #expect(model.dissolveEffect?.slotID == appSlot.id)
        #expect(quitRequests == [appSlot.id])
        #expect(performer.performedPatterns.last == .generic)

        #expect(await waitUntil(timeout: 3) { model.dissolveEffect == nil })
        #expect(model.interaction.centerHubState == .idle)
        #expect(model.dissolveEffect == nil)
        #expect(model.hiddenSlotID == nil)
    }

    @Test("External file drags show the AirDrop indicator and only deliver drops inside the 80pt zone")
    func externalFileAirDropState() {
        let model = RadialRingViewModel(
            slots: [LaunchSlot(displayName: "Web", target: .url(urlString: "https://example.com"))],
            preferences: AppPreferences(),
            haptics: HapticService(performer: MockHapticPerformer())
        )
        var delivered: [URL] = []
        model.onFilesDropped = { delivered = $0 }
        model.expand()

        model.updateExternalFileDrag(offsetFromCenter: CGSize(width: 0, height: 120))
        #expect(model.interaction.centerHubState == .externalFileAirDrop(isInsideDropZone: false))
        model.updateExternalFileDrag(offsetFromCenter: CGSize(width: 20, height: 30))
        #expect(model.interaction.centerHubState == .externalFileAirDrop(isInsideDropZone: true))
        #expect(model.centerCaption == L10n.tr("ring.hint.release_to_airdrop"))
        #expect(model.isInsideAirDropZone(offsetFromCenter: CGSize(width: 20, height: 30)))
        #expect(!model.isInsideAirDropZone(offsetFromCenter: CGSize(width: 0, height: 90)))

        model.endExternalFileDrag()
        #expect(model.interaction.centerHubState == .idle)
        model.deliverDroppedFiles([URL(fileURLWithPath: "/tmp/report.pdf")])
        #expect(delivered.map(\.lastPathComponent) == ["report.pdf"])
    }
}

// MARK: - Phase 3 Test Suites

@MainActor
private final class MockAirDropPerformer: AirDropSharingPerforming {
    var isAvailable: Bool = true
    private(set) var sharedBatches: [[URL]] = []

    func canPerformAirDrop(with urls: [URL]) -> Bool {
        isAvailable && !urls.isEmpty
    }

    func performAirDrop(with urls: [URL]) {
        sharedBatches.append(urls)
    }
}

@Suite("GlobalTriggerEngine & Keyboard Parser")
struct GlobalTriggerEngineTests {
    @Test("Hold modifier arms, summons on timer, and emits releaseHold when released while open")
    func holdModifierFullLifecycle() {
        var engine = GlobalTriggerEngine(preferences: AppPreferences(
            holdModifier: .option,
            holdThresholdMilliseconds: 180
        ))

        let press = engine.handle(.flagsChanged(modifiers: [.option]))
        #expect(!press.shouldConsumeEvent)
        #expect(press.actions == [.startHoldTimer(durationMilliseconds: 180)])
        #expect(engine.holdPhase == .arming)

        let summon = engine.holdTimerFired()
        #expect(summon == [.summonHold])
        #expect(engine.holdPhase == .triggered)

        engine.updateRingState(isOpen: true, mode: .holdModifier)
        let release = engine.handle(.flagsChanged(modifiers: []))
        #expect(release.actions == [.releaseHold])
        #expect(engine.holdPhase == .idle)
    }

    @Test("Early release, intervening keys, extra modifiers, and mouse clicks cancel hold arming cleanly")
    func holdModifierCancellationGuards() {
        var engine = GlobalTriggerEngine(preferences: AppPreferences(
            holdModifier: .option,
            holdThresholdMilliseconds: 200
        ))

        // 1. Released before threshold elapses
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let earlyRelease = engine.handle(.flagsChanged(modifiers: []))
        #expect(earlyRelease.actions == [.cancelHoldTimer])
        #expect(engine.holdTimerFired().isEmpty)

        // 2. Intervening regular key (e.g. Option+C) cancels timer and passes event through
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let keyDuringHold = engine.handle(.keyDown(keyCode: 8, modifiers: [.option], characters: "c", isAutoRepeat: false))
        #expect(!keyDuringHold.shouldConsumeEvent)
        #expect(keyDuringHold.actions == [.cancelHoldTimer])
        #expect(engine.holdPhase == .disqualified)
        #expect(engine.holdTimerFired().isEmpty)
        _ = engine.handle(.flagsChanged(modifiers: []))
        #expect(engine.holdPhase == .idle)

        // 3. Adding another modifier (Option+Command) cancels timer and stays disqualified until Option is released
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let addedCommand = engine.handle(.flagsChanged(modifiers: [.option, .command]))
        #expect(addedCommand.actions == [.cancelHoldTimer])
        #expect(engine.holdPhase == .disqualified)
        let releasedCommandOnly = engine.handle(.flagsChanged(modifiers: [.option]))
        #expect(releasedCommandOnly.actions.isEmpty)
        #expect(engine.holdPhase == .disqualified)
        _ = engine.handle(.flagsChanged(modifiers: []))
        #expect(engine.holdPhase == .idle)

        // 4. Mouse click during hold window (Option+Click) cancels timer
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let clickDuringHold = engine.handle(.mouseDown)
        #expect(clickDuringHold.actions == [.cancelHoldTimer])
        #expect(engine.holdPhase == .disqualified)
        _ = engine.handle(.flagsChanged(modifiers: []))

        // 5. Disabled hold modifier never starts a timer
        _ = engine.applyPreferences(AppPreferences(holdModifier: .disabled))
        let disabledPress = engine.handle(.flagsChanged(modifiers: [.option]))
        #expect(disabledPress.actions.isEmpty)
    }

    @Test("Toggle shortcut cancels pending hold timer, consumes event, ignores repeats, and respects suspension")
    func toggleShortcutAndSuspension() {
        var engine = GlobalTriggerEngine(preferences: AppPreferences(
            holdModifier: .option,
            holdThresholdMilliseconds: 180,
            toggleShortcut: .defaultOptionSpace
        ))

        // Pressing Option starts hold timer; pressing Space cancels it and triggers toggle shortcut
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let toggle = engine.handle(.keyDown(
            keyCode: KeyShortcut.spaceVirtualKeyCode,
            modifiers: [.option],
            characters: " ",
            isAutoRepeat: false
        ))
        #expect(toggle.shouldConsumeEvent)
        #expect(toggle.actions == [.cancelHoldTimer, .toggleShortcutPressed])

        // Auto-repeat stays consumed without double-toggling
        let repeatToggle = engine.handle(.keyDown(
            keyCode: KeyShortcut.spaceVirtualKeyCode,
            modifiers: [.option],
            characters: " ",
            isAutoRepeat: true
        ))
        #expect(repeatToggle.shouldConsumeEvent)
        #expect(repeatToggle.actions.isEmpty)

        // Releasing Option after opening pinned mode does NOT emit releaseHold
        engine.updateRingState(isOpen: true, mode: .shortcutPinned)
        let releaseAfterToggle = engine.handle(.flagsChanged(modifiers: []))
        #expect(releaseAfterToggle.actions.isEmpty)

        // Suspending while recording shortcuts passes all events through untouched
        engine.updateRingState(isOpen: false, mode: nil)
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        let cancelOnSuspend = engine.setSuspended(true)
        #expect(cancelOnSuspend == [.cancelHoldTimer])

        let suspendedToggle = engine.handle(.keyDown(
            keyCode: KeyShortcut.spaceVirtualKeyCode,
            modifiers: [.option],
            characters: " ",
            isAutoRepeat: false
        ))
        #expect(!suspendedToggle.shouldConsumeEvent)
        #expect(suspendedToggle.actions.isEmpty)
    }

    @Test("Open-ring keyboard commands parse Esc in all modes and arrows/Tab/digits/letters in pinned mode")
    func openRingKeyboardCommands() {
        var engine = GlobalTriggerEngine(preferences: AppPreferences())

        // In hold mode: Esc cancels and disqualifies the active hold; letters are not hijacked
        _ = engine.handle(.flagsChanged(modifiers: [.option]))
        _ = engine.holdTimerFired()
        engine.updateRingState(isOpen: true, mode: .holdModifier)

        let escInHold = engine.handle(.keyDown(keyCode: 53, modifiers: [.option], characters: nil, isAutoRepeat: false))
        #expect(escInHold.shouldConsumeEvent)
        #expect(escInHold.actions == [.ringKeyboardCommand(.cancel)])
        #expect(engine.holdPhase == .disqualified)

        // Releasing Option after Esc does not trigger releaseHold
        engine.updateRingState(isOpen: false, mode: nil)
        #expect(engine.handle(.flagsChanged(modifiers: [])).actions.isEmpty)

        // In pinned mode: Tab, Shift-Tab, arrows, digits 1–9, letters, and Enter all parse and consume
        engine.updateRingState(isOpen: true, mode: .shortcutPinned)

        let tabNext = engine.handle(.keyDown(keyCode: 48, modifiers: [], characters: "\t", isAutoRepeat: false))
        #expect(tabNext.shouldConsumeEvent && tabNext.actions == [.ringKeyboardCommand(.stepSelection(delta: 1))])

        let shiftTabPrev = engine.handle(.keyDown(keyCode: 48, modifiers: [.shift], characters: "\t", isAutoRepeat: false))
        #expect(shiftTabPrev.shouldConsumeEvent && shiftTabPrev.actions == [.ringKeyboardCommand(.stepSelection(delta: -1))])

        let arrowLeft = engine.handle(.keyDown(keyCode: 123, modifiers: [], characters: nil, isAutoRepeat: false))
        #expect(arrowLeft.shouldConsumeEvent && arrowLeft.actions == [.ringKeyboardCommand(.stepSelection(delta: -1))])

        let digit3 = engine.handle(.keyDown(keyCode: 20, modifiers: [], characters: "3", isAutoRepeat: false))
        #expect(digit3.shouldConsumeEvent && digit3.actions == [.ringKeyboardCommand(.activateNumber(3))])

        // Chinese IME fallback via ANSI keyCode (keyCode 1 = S even when characters is nil/non-ASCII)
        let letterS = engine.handle(.keyDown(keyCode: 1, modifiers: [], characters: "ㄙ", isAutoRepeat: false))
        #expect(letterS.shouldConsumeEvent && letterS.actions == [.ringKeyboardCommand(.selectLetter("S"))])

        let enterKey = engine.handle(.keyDown(keyCode: 36, modifiers: [], characters: "\r", isAutoRepeat: false))
        #expect(enterKey.shouldConsumeEvent && enterKey.actions == [.ringKeyboardCommand(.confirmSelection)])

        // Command-modified keys are not hijacked as letter lookups
        let cmdQ = engine.handle(.keyDown(keyCode: 12, modifiers: [.command], characters: "q", isAutoRepeat: false))
        #expect(!cmdQ.shouldConsumeEvent && cmdQ.actions.isEmpty)

        // CGEventFlags conversion ignores CapsLock and NumericPad
        let flags: CGEventFlags = [.maskAlternate, .maskAlphaShift, .maskNumericPad]
        #expect(ShortcutModifiers(cgEventFlags: flags) == [.option])
    }
}

@Suite("AirDropService & Overlay Geometry")
@MainActor
struct AirDropAndOverlayGeometryTests {
    @Test("AirDropService deduplicates existing file URLs, reads pasteboards, and reports delivery outcomes")
    func airDropFilteringAndDelivery() throws {
        let tempRoot = try makeTemporaryDirectory(prefix: "OrbitHubAirDrop")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = tempRoot.appendingPathComponent("Contract.pdf")
        let fileB = tempRoot.appendingPathComponent("Notes.txt")
        let missing = tempRoot.appendingPathComponent("Missing.pdf")
        try Data("pdf".utf8).write(to: fileA)
        try Data("txt".utf8).write(to: fileB)

        let performer = MockAirDropPerformer()
        let service = AirDropService(performer: performer)

        let webURL = try #require(URL(string: "https://example.com"))
        let filtered = service.filterExistingFileURLs([fileA, missing, webURL, fileA, fileB])
        #expect(filtered == [fileA.standardizedFileURL, fileB.standardizedFileURL])

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([fileA as NSURL, fileB as NSURL])
        let extracted = service.extractFileURLs(from: pasteboard)
        #expect(extracted == [fileA.standardizedFileURL, fileB.standardizedFileURL])

        #expect(service.sendViaAirDrop([fileA, missing, fileB]) == .started(fileCount: 2))
        #expect(performer.sharedBatches.count == 1)
        #expect(performer.sharedBatches[0] == [fileA.standardizedFileURL, fileB.standardizedFileURL])

        #expect(service.sendViaAirDrop([missing, webURL]) == .noValidFiles)

        performer.isAvailable = false
        #expect(service.sendViaAirDrop([fileA]) == .serviceUnavailable)
    }

    @Test("OverlayPanelGeometry anchors at cursor or screen center, clamps to screen bounds, and flips y-axis")
    func overlayPanelPlacementAndCoordinates() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Cursor near middle -> centered directly on cursor
        let midFrame = OverlayPanelGeometry.panelFrame(
            side: 500,
            cursorLocation: CGPoint(x: 700, y: 450),
            screenFrame: screen,
            anchorAtScreenCenter: false
        )
        #expect(midFrame == CGRect(x: 450, y: 200, width: 500, height: 500))

        // Cursor near bottom-left corner -> clamped inside screenFrame
        let clampedFrame = OverlayPanelGeometry.panelFrame(
            side: 500,
            cursorLocation: CGPoint(x: 40, y: 30),
            screenFrame: screen,
            anchorAtScreenCenter: false
        )
        #expect(clampedFrame == CGRect(x: 0, y: 0, width: 500, height: 500))

        // Screen-center anchoring ignores cursor position
        let centeredFrame = OverlayPanelGeometry.panelFrame(
            side: 500,
            cursorLocation: CGPoint(x: 40, y: 30),
            screenFrame: screen,
            anchorAtScreenCenter: true
        )
        #expect(centeredFrame == CGRect(x: 470, y: 200, width: 500, height: 500))

        // Viewport scale stays 1.0 on roomy screens and shrinks cleanly on compact screens
        #expect(OverlayPanelGeometry.viewportScale(fullPanelSide: 520, screenFrame: screen) == 1.0)
        let smallScreen = CGRect(x: 0, y: 0, width: 500, height: 400)
        let scaled = OverlayPanelGeometry.viewportScale(fullPanelSide: 700, screenFrame: smallScreen, margin: 20)
        #expect(isApproximately(scaled, 360.0 / 700.0))

        // AppKit y-up (above center) converts to ring y-down (negative height = 12 o'clock)
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 500)
        let twelveOClock = OverlayPanelGeometry.ringOffsetFromAppKitPoint(CGPoint(x: 250, y: 390), viewBounds: bounds)
        #expect(isApproximately(twelveOClock.width, 0))
        #expect(isApproximately(twelveOClock.height, -140))

        let screenTop = OverlayPanelGeometry.ringOffsetFromScreenPoint(
            CGPoint(x: midFrame.midX + 30, y: midFrame.midY + 120),
            panelFrame: midFrame
        )
        #expect(isApproximately(screenTop.width, 30))
        #expect(isApproximately(screenTop.height, -120))
    }
}

@Suite("Phase 3 Overlay Interaction & Keyboard Navigation")
@MainActor
struct OverlayInteractionTests {
    @Test("Keyboard navigation cycles slots, jumps by shortcut letter with duplicate cycling, and launches via 1–9 or Enter")
    func keyboardNavigationAndDirectLaunch() {
        let slots = [
            LaunchSlot(displayName: "Safari", target: .url(urlString: "https://apple.com")),
            LaunchSlot(displayName: "Mail", target: .url(urlString: "https://mail.example.com")),
            LaunchSlot(displayName: "System Settings", target: .url(urlString: "https://settings.example.com")),
            LaunchSlot(displayName: "备忘录", target: .url(urlString: "https://notes.example.com"))
        ]
        let performer = MockHapticPerformer()
        let model = RadialRingViewModel(
            slots: slots,
            preferences: AppPreferences(),
            haptics: HapticService(performer: performer)
        )

        var launched: [UUID] = []
        var cancelCount = 0
        model.onLaunchRequested = { launched.append($0.id) }
        model.onCancelRequested = { cancelCount += 1 }
        model.expand(mode: .shortcutPinned)

        // Step forward wraps 0 -> 1, step backward from 0 wraps to last
        #expect(model.handleKeyboardCommand(.stepSelection(delta: 1)))
        #expect(model.interaction.hoveredSlotID == slots[0].id)
        #expect(model.handleKeyboardCommand(.stepSelection(delta: -1)))
        #expect(model.interaction.hoveredSlotID == slots[3].id)

        // Letter "S" cycles between Safari (index 0) and System Settings (index 2)
        #expect(model.handleKeyboardCommand(.selectLetter("s")))
        #expect(model.interaction.hoveredSlotID == slots[0].id)
        #expect(model.handleKeyboardCommand(.selectLetter("S")))
        #expect(model.interaction.hoveredSlotID == slots[2].id)
        #expect(model.handleKeyboardCommand(.selectLetter("S")))
        #expect(model.interaction.hoveredSlotID == slots[0].id)

        // Pinyin initial "B" matches 备忘录
        #expect(model.handleKeyboardCommand(.selectLetter("B")))
        #expect(model.interaction.hoveredSlotID == slots[3].id)

        // Enter launches the selected slot
        #expect(model.handleKeyboardCommand(.confirmSelection))
        #expect(launched == [slots[3].id])

        // Digit 2 launches slot 2 directly; out-of-range digit 9 is ignored
        #expect(model.handleKeyboardCommand(.activateNumber(2)))
        #expect(launched == [slots[3].id, slots[1].id])
        #expect(!model.handleKeyboardCommand(.activateNumber(9)))

        // Esc cancels
        #expect(model.handleKeyboardCommand(.cancel))
        #expect(cancelCount == 1)
    }

    @Test("Hold release launches hovered slot, safely cancels in blank center, and overlay handles quit & AirDrop")
    func overlayControllerEndToEndFlows() async throws {
        let tempRoot = try makeTemporaryDirectory(prefix: "OrbitHubOverlay")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storageDir = tempRoot.appendingPathComponent("Storage", isDirectory: true)
        let appURL = try createMockAppBundle(
            in: tempRoot,
            bundleName: "MockBrowser",
            bundleIdentifier: "org.orbithub.mock.browser"
        )
        let droppedFile = tempRoot.appendingPathComponent("Brief.pdf")
        try Data("brief".utf8).write(to: droppedFile)

        let store = SlotStore(
            storageDirectoryURL: storageDir,
            applicationSearchDirectories: [],
            fallbackApplicationURL: appURL
        )
        try store.updatePreferences(AppPreferences(animationSpeedMultiplier: 2.0))
        try store.addSlot(LaunchSlot(displayName: "GitHub", target: .url(urlString: "https://github.com")))

        let workspace = MockLaunchWorkspace()
        workspace.resolvableAppsByPath[appURL.path] = appURL
        let runningBrowser = MockRunningApp(
            pid: 909,
            bundleIdentifier: "org.orbithub.mock.browser",
            bundleURL: appURL
        )
        workspace.mockRunningApps = [runningBrowser]
        workspace.visibleWindowPIDs = [909]
        let executor = LaunchExecutor(workspace: workspace, observeWorkspaceNotifications: false)

        let airDropPerformer = MockAirDropPerformer()
        let airDropService = AirDropService(performer: airDropPerformer)

        let controller = OverlayPanelController(
            slotStore: store,
            launchExecutor: executor,
            airDropService: airDropService,
            haptics: HapticService(performer: MockHapticPerformer())
        )
        defer { controller.dismiss(restorePreviousApplication: false) }

        var visibilityHistory: [(Bool, InvocationMode?)] = []
        controller.onVisibilityChanged = { isOpen, mode in
            visibilityHistory.append((isOpen, mode))
        }

        // 1. Hold-summon -> cursor inside < 60pt center safe-cancel zone -> release does NOT launch
        controller.present(mode: .holdModifier)
        controller.viewModel.updatePointer(offsetFromCenter: CGSize(width: 12, height: 15))
        #expect(controller.viewModel.resolveHoldModifierRelease() == nil)
        controller.handleHoldModifierReleased()
        #expect(await waitUntil(timeout: 3) { controller.viewModel.interaction.phase == .hidden })
        #expect(workspace.openedCustomURLs.isEmpty)
        #expect(runningBrowser.activateCallCount == 0)

        // 2. Hold-summon -> glide to slot 2 (GitHub) -> release launches URL and dismisses
        controller.present(mode: .holdModifier)
        controller.viewModel.updatePointer(offsetFromCenter: controller.viewModel.layout.cardCenterOffset(forSlot: 1))
        #expect(controller.viewModel.resolveHoldModifierRelease()?.displayName == "GitHub")
        controller.handleHoldModifierReleased()
        #expect(await waitUntil(timeout: 3) { workspace.openedCustomURLs.count == 1 })
        #expect(workspace.openedCustomURLs.first?.absoluteString == "https://github.com")
        #expect(await waitUntil(timeout: 3) { controller.viewModel.interaction.phase == .hidden })

        // 3. Pinned mode -> drag running app card into center vortex -> terminates app & keeps ring open while dissolving
        controller.present(mode: .shortcutPinned)
        let appSlot = store.slots[0]
        #expect(executor.isRunning(appSlot))
        let toCenter = controller.viewModel.layout.cardBoxCenterDistance
        controller.viewModel.updateCardDrag(slotID: appSlot.id, translation: CGSize(width: 0, height: toCenter - 15))
        controller.viewModel.endCardDrag(slotID: appSlot.id)
        #expect(await waitUntil(timeout: 3) { !executor.isRunning(appSlot) })
        #expect(runningBrowser.terminateCallCount == 1)
        #expect(controller.viewModel.cardsAreExtended)
        #expect(await waitUntil(timeout: 3) { controller.viewModel.hiddenSlotID == nil })

        // 4. External Finder file drop inside < 80pt triggers AirDrop and dismisses overlay
        controller.viewModel.updateExternalFileDrag(offsetFromCenter: CGSize(width: 10, height: 10))
        controller.viewModel.deliverDroppedFiles([droppedFile])
        #expect(airDropPerformer.sharedBatches.count == 1)
        #expect(airDropPerformer.sharedBatches[0] == [droppedFile.standardizedFileURL])
        #expect(await waitUntil(timeout: 3) { controller.viewModel.interaction.phase == .hidden })

        // Verify visibility callbacks paired cleanly
        #expect(visibilityHistory.first?.0 == true)
        #expect(visibilityHistory.last?.0 == false)
    }

    @Test("Stage 3 bilingual strings exist in English and Simplified Chinese")
    func stage3BilingualStrings() {
        let keys = [
            "menu.open_ring",
            "menu.open_ring_format",
            "menu.trigger_active",
            "menu.grant_accessibility"
        ]
        for key in keys {
            let en = L10n.tr(key, localeIdentifier: "en")
            let zh = L10n.tr(key, localeIdentifier: "zh-Hans")
            #expect(en != key && !en.isEmpty)
            #expect(zh != key && !zh.isEmpty)
        }
    }
}

// MARK: - Phase 4 Test Suites

@MainActor
private final class MockLoginItemController: LoginItemControlling {
    var currentStatus: LaunchAtLoginStatus
    var registrationError: Error?
    private(set) var registerCallCount = 0
    private(set) var unregisterCallCount = 0

    init(status: LaunchAtLoginStatus) {
        self.currentStatus = status
    }

    func register() throws {
        registerCallCount += 1
        if let registrationError {
            throw registrationError
        }
        currentStatus = .enabled
    }

    func unregister() throws {
        unregisterCallCount += 1
        currentStatus = .disabled
    }

    func openSystemLoginItemsSettings() {}
}

private struct MockLoginItemError: LocalizedError {
    var errorDescription: String? { "denied" }
}

@Suite("Phase 4 Input Rules: URL Normalization & Shortcut Recording")
struct SettingsInputRuleTests {
    @Test("URL input keeps explicit schemes, prefixes bare web addresses, and rejects unusable text")
    func urlNormalization() {
        #expect(URLInputNormalizer.normalize("https://github.com") == "https://github.com")
        #expect(URLInputNormalizer.normalize("  github.com/orbithub  ") == "https://github.com/orbithub")
        #expect(URLInputNormalizer.normalize("localhost:8080/docs") == "https://localhost:8080/docs")
        #expect(URLInputNormalizer.normalize("obsidian://open?vault=Work") == "obsidian://open?vault=Work")
        #expect(URLInputNormalizer.normalize("mailto:team@example.com") == "mailto:team@example.com")

        #expect(URLInputNormalizer.normalize("") == nil)
        #expect(URLInputNormalizer.normalize("https://") == nil)
        #expect(URLInputNormalizer.normalize("hello world") == nil)
        #expect(URLInputNormalizer.normalize("justtext") == nil)
    }

    @Test("Recorder accepts modifier combos and F-keys, cancels on Esc, clears on Delete, and refuses system shortcuts")
    func shortcutRecordingRules() {
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 53, modifiers: []) == .cancelled)
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 51, modifiers: []) == .cleared)
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 117, modifiers: []) == .cleared)

        #expect(ShortcutRecordingValidator.evaluate(keyCode: 49, modifiers: [.option]) == .accepted(.defaultOptionSpace))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 40, modifiers: [.control, .option])
            == .accepted(KeyShortcut(keyCode: 40, modifiers: [.control, .option])))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 96, modifiers: [])
            == .accepted(KeyShortcut(keyCode: 96, modifiers: [])))

        #expect(ShortcutRecordingValidator.evaluate(keyCode: 0, modifiers: []) == .rejected(.requiresModifier))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 0, modifiers: [.shift]) == .rejected(.requiresModifier))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 49, modifiers: [.command]) == .rejected(.reservedBySystem))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 12, modifiers: [.command]) == .rejected(.reservedBySystem))
        #expect(ShortcutRecordingValidator.evaluate(keyCode: 21, modifiers: [.command, .shift]) == .rejected(.reservedBySystem))

        #expect(KeyShortcut(keyCode: 40, modifiers: [.control, .option]).displayString == "⌃⌥K")
        #expect(KeyShortcut.keyLabel(for: 96) == "F5")
        #expect(KeyShortcut.keyLabel(for: 24) == "=")
        #expect(KeyShortcut.keyLabel(for: 200) == "Key(200)")
    }
}

@Suite("Phase 4 Slot Editor, Composer & Settings Services")
@MainActor
struct SlotEditorTests {
    private func makeEditor(
        in root: URL,
        fallbackApp: URL
    ) -> (SlotStore, SlotEditorViewModel) {
        let store = SlotStore(
            storageDirectoryURL: root.appendingPathComponent("Storage", isDirectory: true),
            applicationSearchDirectories: [],
            fallbackApplicationURL: fallbackApp
        )
        let editor = SlotEditorViewModel(
            store: store,
            iconResolver: IconResolver(),
            haptics: HapticService(performer: MockHapticPerformer())
        )
        return (store, editor)
    }

    @Test("Slot drafts round-trip existing slots and validate URL, symbol, and image input")
    func slotDraftValidation() throws {
        let existing = LaunchSlot(
            displayName: "Docs",
            target: .application(path: "/Applications/Docs.app", bundleIdentifier: "org.example.docs"),
            customShortcutLetter: "d",
            iconOverride: .sfSymbol(name: "doc.text")
        )
        let roundTrip = SlotDraft(slot: existing)
        #expect(roundTrip.kind == .application)
        #expect(roundTrip.customLetter == "D")
        #expect(roundTrip.iconMode == .sfSymbol)
        #expect(try roundTrip.makeSlot() == existing)

        var draft = SlotDraft.newCustomURL()
        #expect(draft.isNew)
        #expect(draft.validationIssue == .missingURL)
        draft.urlString = "not a url"
        #expect(draft.validationIssue == .invalidURL)
        draft.urlString = "www.github.com"
        #expect(draft.validationIssue == nil)
        let urlSlot = try draft.makeSlot()
        #expect(urlSlot.target == .url(urlString: "https://www.github.com"))
        #expect(urlSlot.displayName == "github.com")
        #expect(urlSlot.effectiveShortcutLetter == "G")

        draft.customLetter = "x"
        draft.displayName = "  Code Hosting  "
        let customized = try draft.makeSlot()
        #expect(customized.displayName == "Code Hosting")
        #expect(customized.effectiveShortcutLetter == "X")

        draft.iconMode = .sfSymbol
        draft.symbolName = "definitely.not.a.symbol"
        #expect(draft.validationIssue == .invalidSymbolName)
        draft.symbolName = "star"
        #expect(draft.validationIssue == nil)
        draft.iconMode = .customImage
        #expect(draft.validationIssue == .missingCustomImage)
        #expect(throws: SlotDraftIssue.missingCustomImage) {
            try draft.makeSlot()
        }
    }

    @Test("Finder items are classified, inserted at the drop index, deduplicated, and capped at 12 slots")
    func addSlotsFromFinderItems() throws {
        let root = try makeTemporaryDirectory(prefix: "OrbitHubComposer")
        defer { try? FileManager.default.removeItem(at: root) }

        let appURL = try createMockAppBundle(in: root, bundleName: "Ledger", bundleIdentifier: "org.orbithub.mock.ledger")
        let folderURL = root.appendingPathComponent("Case Files", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileURL = root.appendingPathComponent("Brief.txt")
        try Data("brief".utf8).write(to: fileURL)
        let missingURL = root.appendingPathComponent("Missing.pdf")

        let (store, editor) = makeEditor(in: root, fallbackApp: appURL)
        #expect(store.slots.count == 1)

        var changeCount = 0
        editor.onConfigurationChanged = { changeCount += 1 }

        let report = editor.addSlots(fromFileURLs: [appURL, folderURL, fileURL, missingURL, folderURL], at: 0)
        #expect(report.addedSlotIDs.count == 2)
        #expect(report.skippedDuplicates == 2)
        #expect(report.skippedUnavailable == 1)
        #expect(report.summary != nil)
        #expect(changeCount == 1)

        #expect(store.slots.count == 3)
        #expect(store.slots[0].target == .fileSystem(path: folderURL.standardizedFileURL.path, isDirectory: true))
        #expect(store.slots[1].target == .fileSystem(path: fileURL.standardizedFileURL.path, isDirectory: false))
        #expect(store.slots[2].target.kind == .application)
        #expect(editor.selectedSlotID == store.slots[1].id)

        // Fill up to the 12-slot limit; extra items are reported as over capacity.
        var extraFiles: [URL] = []
        for number in 1...11 {
            let extra = root.appendingPathComponent("Exhibit-\(number).txt")
            try Data("\(number)".utf8).write(to: extra)
            extraFiles.append(extra)
        }
        let fillReport = editor.addSlots(fromFileURLs: extraFiles)
        #expect(fillReport.addedSlotIDs.count == 9)
        #expect(fillReport.skippedOverCapacity == 2)
        #expect(store.slots.count == LaunchSlot.maxSlotCount)
        #expect(!editor.canAddSlot)

        editor.beginNewURLSlot()
        #expect(editor.editingDraft == nil)
        #expect(editor.alertMessage != nil)
    }

    @Test("Editor saves new and edited slots, copies custom icons, replaces targets, reorders, and guards removal")
    func editorCommitFlows() throws {
        let root = try makeTemporaryDirectory(prefix: "OrbitHubEditor")
        defer { try? FileManager.default.removeItem(at: root) }

        let appURL = try createMockAppBundle(in: root, bundleName: "Ledger", bundleIdentifier: "org.orbithub.mock.ledger")
        let otherAppURL = try createMockAppBundle(in: root, bundleName: "Atlas", bundleIdentifier: "org.orbithub.mock.atlas")
        let (store, editor) = makeEditor(in: root, fallbackApp: appURL)

        var changeCount = 0
        editor.onConfigurationChanged = { changeCount += 1 }

        // Removing the only slot is refused.
        editor.removeSlot(id: store.slots[0].id)
        #expect(store.slots.count == 1)
        #expect(editor.alertMessage == SlotStoreError.emptySlotsNotAllowed.errorDescription)
        editor.alertMessage = nil

        // New URL slot.
        editor.beginNewURLSlot()
        editor.editingDraft?.urlString = "github.com/orbithub"
        #expect(editor.commitEditing())
        // SlotEditorSheet clears the draft after its dismissal animation completes.
        editor.cancelEditing()
        #expect(editor.editingDraft == nil)
        #expect(store.slots.count == 2)
        #expect(store.slots[1].target == .url(urlString: "https://github.com/orbithub"))
        #expect(editor.selectedSlotID == store.slots[1].id)

        // Edit with a custom image: the picture is copied into the support folder.
        let imageURL = root.appendingPathComponent("logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imageURL)
        editor.beginEditing(slotID: store.slots[1].id)
        editor.editingDraft?.displayName = "Repository"
        editor.editingDraft?.iconMode = .customImage
        editor.editingDraft?.customImagePath = imageURL.path
        #expect(editor.commitEditing())
        #expect(store.slots[1].displayName == "Repository")
        guard case .customImage(let storedPath) = store.slots[1].iconOverride else {
            Issue.record("expected a custom image icon")
            return
        }
        #expect(storedPath.hasPrefix(editor.iconStorageDirectoryURL.standardizedFileURL.path + "/"))
        #expect(FileManager.default.fileExists(atPath: storedPath))

        // Change target: name follows the new app, custom letter and icon reset.
        var lettered = store.slots[0]
        lettered.customShortcutLetter = "Q"
        try store.updateSlot(lettered)
        #expect(editor.replaceTarget(ofSlotID: lettered.id, withFileURL: otherAppURL))
        #expect(store.slots[0].displayName == "Atlas")
        #expect(store.slots[0].customShortcutLetter == nil)
        #expect(store.slots[0].iconOverride == .automatic)
        #expect(!editor.replaceTarget(ofSlotID: lettered.id, withFileURL: root.appendingPathComponent("Missing.app")))
        editor.alertMessage = nil

        // Reorder and remove; the selection moves to the neighbouring slot.
        let urlSlotID = store.slots[1].id
        editor.moveSlot(id: urlSlotID, by: -1)
        #expect(store.slots[0].id == urlSlotID)
        editor.selectedSlotID = urlSlotID
        editor.removeSlot(id: urlSlotID)
        #expect(store.slots.count == 1)
        #expect(editor.selectedSlotID == store.slots[0].id)

        // Preference writes persist and notify the runtime only when the value changes.
        let before = changeCount
        editor.setPreference(\.cardSize, to: .large)
        editor.setPreference(\.cardSize, to: .large)
        #expect(store.preferences.cardSize == .large)
        #expect(changeCount == before + 1)
        #expect(editor.previewModel.preferences.cardSize == .large)
    }

    @Test("Preview ring mirrors list selection, ignores drags, and the live ring pins on right-click")
    func previewAndContextMenuBehaviour() async throws {
        let slots = (0..<4).map { index in
            LaunchSlot(displayName: "Slot \(index)", target: .url(urlString: "https://example.com/\(index)"))
        }
        let preview = RadialRingViewModel(
            slots: slots,
            preferences: AppPreferences(animationSpeedMultiplier: 2.0),
            haptics: HapticService(performer: MockHapticPerformer())
        )
        preview.allowsCardDragging = false
        preview.expand(mode: .shortcutPinned)

        preview.restingHighlightSlotID = slots[2].id
        preview.highlightSlot(slots[2].id)
        #expect(preview.interaction.hoveredSlotID == slots[2].id)
        preview.updatePointer(offsetFromCenter: preview.layout.cardCenterOffset(forSlot: 0))
        #expect(preview.interaction.hoveredSlotID == slots[0].id)
        preview.pointerExited()
        #expect(preview.interaction.hoveredSlotID == slots[2].id)

        preview.updateCardDrag(slotID: slots[1].id, translation: CGSize(width: 30, height: 0))
        #expect(preview.interaction.activeCardDrag == nil)

        #expect(preview.slot(atOffset: preview.layout.cardCenterOffset(forSlot: 3))?.id == slots[3].id)
        #expect(preview.slot(atOffset: CGSize(width: 10, height: 10)) == nil)

        // A hold-modifier session becomes pinned so releasing the key no longer launches anything.
        let live = RadialRingViewModel(
            slots: slots,
            preferences: AppPreferences(animationSpeedMultiplier: 2.0),
            haptics: HapticService(performer: MockHapticPerformer())
        )
        live.expand(mode: .holdModifier)
        live.updatePointer(offsetFromCenter: live.layout.cardCenterOffset(forSlot: 1))
        #expect(live.resolveHoldModifierRelease()?.id == slots[1].id)
        #expect(live.pinToShortcutMode())
        #expect(live.invocationMode == .shortcutPinned)
        #expect(live.resolveHoldModifierRelease() == nil)
        #expect(!live.pinToShortcutMode())

        // Right-click menu: four actions, Remove disabled for the last slot, items call back with their action.
        _ = NSApplication.shared
        var chosen: [SlotContextAction] = []
        let menu = SectorCardContextMenu(slot: slots[0], canRemove: false) { chosen.append($0) }
        let actionItems = menu.menu.items.filter { $0.representedObject is String }
        #expect(actionItems.count == SlotContextAction.allCases.count)
        #expect(actionItems.first { ($0.representedObject as? String) == SlotContextAction.remove.rawValue }?.isEnabled == false)
        if let editIndex = menu.menu.items.firstIndex(where: { ($0.representedObject as? String) == SlotContextAction.edit.rawValue }) {
            menu.menu.performActionForItem(at: editIndex)
        }
        #expect(chosen == [.edit])
    }

    @Test("Launch-at-login service registers, reports approval states, and surfaces failures")
    func launchAtLoginService() {
        // A fresh app bundle reports .notFound before it registers, so the switch must stay usable.
        #expect(SystemLoginItemController.status(for: .notFound) == .disabled)
        #expect(SystemLoginItemController.status(for: .notRegistered) == .disabled)
        #expect(SystemLoginItemController.status(for: .enabled) == .enabled)
        #expect(SystemLoginItemController.status(for: .requiresApproval) == .requiresApproval)

        let unavailable = MockLoginItemController(status: .unavailable)
        let unavailableService = LaunchAtLoginService(controller: unavailable)
        unavailableService.setEnabled(true)
        #expect(unavailable.registerCallCount == 0)
        #expect(!unavailableService.isAvailable)

        let controller = MockLoginItemController(status: .disabled)
        let service = LaunchAtLoginService(controller: controller)
        #expect(!service.isEnabled)
        service.setEnabled(true)
        #expect(controller.registerCallCount == 1)
        #expect(service.status == .enabled)
        service.setEnabled(true)
        #expect(controller.registerCallCount == 1)
        service.setEnabled(false)
        #expect(controller.unregisterCallCount == 1)
        #expect(service.status == .disabled)

        controller.currentStatus = .requiresApproval
        service.refresh()
        #expect(service.isEnabled)

        controller.currentStatus = .disabled
        controller.registrationError = MockLoginItemError()
        service.setEnabled(true)
        #expect(service.lastErrorMessage?.contains("denied") == true)
        #expect(service.status == .disabled)
    }

    @Test("Stage 4 bilingual strings exist in English and Simplified Chinese")
    func stage4BilingualStrings() {
        let keys = [
            "settings.title",
            "settings.tab.slots",
            "composer.preview.accessibility_label",
            "editor.issue.invalid_url",
            "ring.menu.edit",
            "ring.menu.replace_target",
            "ring.menu.remove",
            "ring.menu.open_settings",
            "recorder.rejected.reserved",
            "permission.missing.detail",
            "general.launch_at_login",
            "general.section.language",
            "general.language",
            "general.language.system_format",
            "general.language.footer",
            "backup.export_panel.message",
            "backup.import_panel.message",
            "onboarding.welcome.title",
            "onboarding.finish"
        ]
        for key in keys {
            let en = L10n.tr(key, localeIdentifier: "en")
            let zh = L10n.tr(key, localeIdentifier: "zh-Hans")
            #expect(en != key && !en.isEmpty)
            #expect(zh != key && !zh.isEmpty)
            #expect(en != zh)
        }
        #expect(L10n.tr("ring.menu.remove", localeIdentifier: "zh-Hans") == "移除此槽位")
    }

    @Test("AppLanguage resolves Simplified Chinese only for zh-Hans system locales and English otherwise")
    func appLanguageResolutionAndPersistence() throws {
        // Simplified Chinese system languages -> zh-Hans
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hans-CN"]) == .simplifiedChinese)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hans"]) == .simplifiedChinese)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hans-US", "en-US"]) == .simplifiedChinese)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh_CN"]) == .simplifiedChinese)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-SG"]) == .simplifiedChinese)

        // Any other primary system language (including Traditional Chinese, English, Japanese, empty) -> English
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hant-TW"]) == .english)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hant-HK"]) == .english)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["en-US", "zh-Hans-CN"]) == .english)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["ja-JP"]) == .english)
        #expect(AppLanguage.system.resolved(preferredLanguages: []) == .english)

        // Explicit user overrides always win over system preferences
        #expect(AppLanguage.simplifiedChinese.resolved(preferredLanguages: ["en-US"]) == .simplifiedChinese)
        #expect(AppLanguage.english.resolved(preferredLanguages: ["zh-Hans-CN"]) == .english)

        // AppPreferences encodes/decodes appLanguage and defaults older JSON to `.system`
        let legacyDecoded = try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8))
        #expect(legacyDecoded.appLanguage == .system)

        let explicit = AppPreferences(appLanguage: .english)
        let encoded = try JSONEncoder().encode(explicit)
        let roundTrip = try JSONDecoder().decode(AppPreferences.self, from: encoded)
        #expect(roundTrip.appLanguage == .english)

        // Isolated UserDefaults sync for AppleLanguages
        let suiteName = "org.orbithub.tests.language.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppLocalization.syncAppleLanguagesDefault(for: .simplifiedChinese, userDefaults: defaults)
        #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] as? [String] == ["zh-Hans"])

        AppLocalization.syncAppleLanguagesDefault(for: .english, userDefaults: defaults)
        #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] as? [String] == ["en"])

        AppLocalization.syncAppleLanguagesDefault(for: .system, userDefaults: defaults)
        #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] == nil)
    }

    @Test("Live language switching updates L10n lookup and increments localization revision")
    func liveLanguageSwitching() {
        let original = L10n.currentLanguage
        let localization = AppLocalization.shared
        defer { localization.apply(original) }

        localization.apply(.english)
        let revisionAfterEnglish = localization.revision
        #expect(L10n.tr("settings.title") == "OrbitHub Settings")
        #expect(localization.resolved == .english)

        localization.apply(.simplifiedChinese)
        #expect(localization.revision == revisionAfterEnglish + 1)
        #expect(L10n.tr("settings.title") == "OrbitHub 设置")
        #expect(localization.resolved == .simplifiedChinese)
    }
}

// MARK: - Phase 5 Packaging, Cask & CI/CD Metadata

@Suite("Phase 5 Packaging, Cask & CI/CD Metadata")
struct Phase5PackagingTests {
    private var repositoryRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Info.plist and OrbitHub.entitlements match macOS 14.6 accessory bundle contract")
    func bundleMetadataAndEntitlementsContract() throws {
        let infoPlistURL = repositoryRootURL.appendingPathComponent("Config/Info.plist")
        let infoData = try Data(contentsOf: infoPlistURL)
        let infoPlist = try #require(
            try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        )

        #expect(infoPlist["CFBundleIdentifier"] as? String == "org.orbithub.OrbitHub")
        #expect(infoPlist["CFBundleExecutable"] as? String == "OrbitHub")
        #expect(infoPlist["LSMinimumSystemVersion"] as? String == "14.6")
        #expect(infoPlist["LSUIElement"] as? Bool == true)
        #expect(infoPlist["CFBundleLocalizations"] as? [String] == ["en", "zh-Hans"])

        let entitlementsURL = repositoryRootURL.appendingPathComponent("Config/OrbitHub.entitlements")
        let entitlementsData = try Data(contentsOf: entitlementsURL)
        let entitlements = try #require(
            try PropertyListSerialization.propertyList(from: entitlementsData, format: nil) as? [String: Any]
        )

        #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == false)
        #expect(entitlements["com.apple.security.automation.apple-events"] as? Bool == true)
    }

    @Test("Packaging scripts, Homebrew Cask template, and GitHub workflows exist and align")
    func packagingScriptsCaskAndWorkflowsContract() throws {
        let fm = FileManager.default

        let buildAppURL = repositoryRootURL.appendingPathComponent("scripts/build_app.sh")
        let buildDmgURL = repositoryRootURL.appendingPathComponent("scripts/build_dmg.sh")
        #expect(fm.isExecutableFile(atPath: buildAppURL.path))
        #expect(fm.isExecutableFile(atPath: buildDmgURL.path))

        let buildDmgScript = try String(contentsOf: buildDmgURL, encoding: .utf8)
        #expect(buildDmgScript.contains("UNIVERSAL=\"${UNIVERSAL:-1}\""))
        #expect(buildDmgScript.contains("APPLE_TEAM_ID"))
        #expect(buildDmgScript.contains("NOTARY_PROFILE"))
        #expect(buildDmgScript.contains("notarytool"))
        #expect(buildDmgScript.contains("stapler"))
        #expect(buildDmgScript.contains("shasum -a 256"))

        let caskURL = repositoryRootURL.appendingPathComponent("Casks/orbithub.rb")
        let caskSource = try String(contentsOf: caskURL, encoding: .utf8)
        #expect(caskSource.contains("cask \"orbithub\""))
        #expect(caskSource.contains("app \"OrbitHub.app\""))
        #expect(caskSource.contains("org.orbithub.OrbitHub"))
        #expect(caskSource.contains("~/Library/Application Support/OrbitHub"))
        #expect(caskSource.contains("com.apple.quarantine"))

        let ciURL = repositoryRootURL.appendingPathComponent(".github/workflows/ci.yml")
        let releaseURL = repositoryRootURL.appendingPathComponent(".github/workflows/release.yml")
        let ciWorkflow = try String(contentsOf: ciURL, encoding: .utf8)
        let releaseWorkflow = try String(contentsOf: releaseURL, encoding: .utf8)

        #expect(ciWorkflow.contains("swift test"))
        #expect(ciWorkflow.contains("./scripts/build_dmg.sh"))
        #expect(releaseWorkflow.contains("v[0-9]+.[0-9]+.[0-9]*"))
        #expect(releaseWorkflow.contains("./scripts/build_dmg.sh"))
        #expect(releaseWorkflow.contains("build/OrbitHub.dmg"))
        #expect(releaseWorkflow.contains("build/orbithub.rb"))
    }
}
