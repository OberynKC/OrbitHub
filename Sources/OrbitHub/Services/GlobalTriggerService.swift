import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import Observation

// MARK: - Keyboard Commands

/// Keyboard commands recognized while the radial ring overlay is visible (`DESIGN.md` §2.1).
public enum RingKeyboardCommand: Equatable, Sendable {
    case cancel
    case confirmSelection
    case stepSelection(delta: Int)
    case activateNumber(Int)
    case selectLetter(String)
}

/// Maps key codes, modifiers, and optional characters to a `RingKeyboardCommand`.
public enum RingKeyboardParser {
    private static let numberByKeyCode: [UInt16: Int] = [
        // Top-row digits 1–9
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        // Numeric keypad digits 1–9
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9
    ]

    private static let letterByKeyCode: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H",
        34: "I", 38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P",
        12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X",
        16: "Y", 6: "Z"
    ]

    /// Parses a keyDown event for an open radial ring.
    /// - Parameters:
    ///   - allowNavigationCommands: `true` in `.shortcutPinned` mode; `false` in `.holdModifier` mode (where only `Esc` cancels).
    public static func parse(
        keyCode: UInt16,
        modifiers: ShortcutModifiers,
        characters: String?,
        isAutoRepeat: Bool,
        allowNavigationCommands: Bool
    ) -> (command: RingKeyboardCommand?, shouldConsume: Bool) {
        // Escape always cancels the overlay in both hold and pinned modes.
        if keyCode == 53 {
            return (isAutoRepeat ? nil : .cancel, true)
        }

        guard allowNavigationCommands else {
            return (nil, false)
        }

        // Ignore commands carrying Command / Option / Control so system shortcuts remain untouched.
        let blockingModifiers: ShortcutModifiers = [.command, .option, .control]
        guard modifiers.intersection(blockingModifiers).isEmpty else {
            return (nil, false)
        }

        switch keyCode {
        case 36, 76: // Return / Keypad Enter
            return (isAutoRepeat ? nil : .confirmSelection, true)
        case 124, 125: // Right / Down
            return (.stepSelection(delta: 1), true)
        case 123, 126: // Left / Up
            return (.stepSelection(delta: -1), true)
        case 48: // Tab / Shift-Tab
            return (.stepSelection(delta: modifiers.contains(.shift) ? -1 : 1), true)
        default:
            break
        }

        if !modifiers.contains(.shift), let number = numberByKeyCode[keyCode] {
            return (isAutoRepeat ? nil : .activateNumber(number), true)
        }

        if let letter = resolveASCIILetter(characters: characters, keyCode: keyCode) {
            return (isAutoRepeat ? nil : .selectLetter(letter), true)
        }

        return (nil, false)
    }

    private static func resolveASCIILetter(characters: String?, keyCode: UInt16) -> String? {
        if let characters,
           let scalar = characters.unicodeScalars.first,
           characters.unicodeScalars.count == 1,
           scalar.isASCII,
           CharacterSet.letters.contains(scalar) {
            return String(scalar).uppercased()
        }
        return letterByKeyCode[keyCode]
    }
}

// MARK: - Trigger State Machine

/// Normalized input event fed into `GlobalTriggerEngine`.
public enum TriggerInputEvent: Equatable, Sendable {
    case flagsChanged(modifiers: ShortcutModifiers)
    case keyDown(keyCode: UInt16, modifiers: ShortcutModifiers, characters: String?, isAutoRepeat: Bool)
    case mouseDown
}

/// Output actions emitted by `GlobalTriggerEngine` for the service to execute on `@MainActor`.
public enum TriggerAction: Equatable, Sendable {
    case startHoldTimer(durationMilliseconds: Int)
    case cancelHoldTimer
    case summonHold
    case releaseHold
    case toggleShortcutPressed
    case ringKeyboardCommand(RingKeyboardCommand)
}

/// Result of processing a single `TriggerInputEvent`.
public struct TriggerEvaluation: Equatable, Sendable {
    public var actions: [TriggerAction]
    public var shouldConsumeEvent: Bool

    public init(actions: [TriggerAction] = [], shouldConsumeEvent: Bool = false) {
        self.actions = actions
        self.shouldConsumeEvent = shouldConsumeEvent
    }
}

/// Pure, deterministic state machine governing hold-modifier summoning, shortcut interception,
/// cancellation on intervening keys/clicks, and open-ring keyboard commands.
public struct GlobalTriggerEngine: Equatable, Sendable {
    public enum HoldPhase: Equatable, Sendable {
        case idle
        case arming
        case disqualified
        case triggered
    }

    public var holdModifier: HoldModifierKey
    public var holdThresholdMilliseconds: Int
    public var toggleShortcut: KeyShortcut
    public var isSuspended: Bool = false

    public private(set) var isRingOpen: Bool = false
    public private(set) var activeInvocationMode: InvocationMode?
    public private(set) var holdPhase: HoldPhase = .idle
    public private(set) var lastObservedModifiers: ShortcutModifiers = []

    public init(preferences: AppPreferences = AppPreferences()) {
        self.holdModifier = preferences.holdModifier
        self.holdThresholdMilliseconds = preferences.holdThresholdMilliseconds
        self.toggleShortcut = preferences.toggleShortcut
    }

    public mutating func applyPreferences(_ preferences: AppPreferences) -> [TriggerAction] {
        let modifierChanged = holdModifier != preferences.holdModifier
        holdModifier = preferences.holdModifier
        holdThresholdMilliseconds = preferences.holdThresholdMilliseconds
        toggleShortcut = preferences.toggleShortcut

        if modifierChanged || holdModifier == .disabled {
            return resetHoldArmingIfNeeded()
        }
        return []
    }

    public mutating func setSuspended(_ suspended: Bool) -> [TriggerAction] {
        isSuspended = suspended
        if suspended {
            return resetHoldArmingIfNeeded()
        }
        return []
    }

    public mutating func updateRingState(isOpen: Bool, mode: InvocationMode?) {
        isRingOpen = isOpen
        activeInvocationMode = isOpen ? mode : nil

        if !isOpen && holdPhase == .triggered {
            if let targetFlag = holdModifier.shortcutModifierFlag,
               lastObservedModifiers.contains(targetFlag) {
                // Keep disqualified until the user physically releases the modifier key.
                holdPhase = .disqualified
            } else {
                holdPhase = .idle
            }
        }
    }

    public mutating func handle(_ event: TriggerInputEvent) -> TriggerEvaluation {
        guard !isSuspended else {
            if case .flagsChanged(let modifiers) = event {
                lastObservedModifiers = modifiers
            }
            return TriggerEvaluation()
        }

        switch event {
        case .flagsChanged(let modifiers):
            return handleFlagsChanged(modifiers)
        case .keyDown(let keyCode, let modifiers, let characters, let isAutoRepeat):
            return handleKeyDown(
                keyCode: keyCode,
                modifiers: modifiers,
                characters: characters,
                isAutoRepeat: isAutoRepeat
            )
        case .mouseDown:
            return handleMouseDown()
        }
    }

    public mutating func holdTimerFired() -> [TriggerAction] {
        guard !isSuspended, !isRingOpen, holdPhase == .arming else {
            return []
        }
        holdPhase = .triggered
        return [.summonHold]
    }

    // MARK: - Event Handlers

    private mutating func handleFlagsChanged(_ modifiers: ShortcutModifiers) -> TriggerEvaluation {
        lastObservedModifiers = modifiers

        guard let targetFlag = holdModifier.shortcutModifierFlag else {
            let cancelActions = resetHoldArmingIfNeeded()
            return TriggerEvaluation(actions: cancelActions, shouldConsumeEvent: false)
        }

        switch holdPhase {
        case .idle:
            if !isRingOpen && modifiers == targetFlag {
                holdPhase = .arming
                return TriggerEvaluation(
                    actions: [.startHoldTimer(durationMilliseconds: holdThresholdMilliseconds)],
                    shouldConsumeEvent: false
                )
            }
            if modifiers.contains(targetFlag) {
                // Target modifier was pressed alongside other modifiers; require clean solo press next time.
                holdPhase = .disqualified
            }
            return TriggerEvaluation()

        case .arming:
            if modifiers == targetFlag {
                return TriggerEvaluation()
            }
            if modifiers.contains(targetFlag) {
                // Another modifier was pressed during the hold window (e.g. Option + Command).
                holdPhase = .disqualified
            } else {
                // Released before threshold elapsed.
                holdPhase = .idle
            }
            return TriggerEvaluation(actions: [.cancelHoldTimer], shouldConsumeEvent: false)

        case .disqualified:
            if !modifiers.contains(targetFlag) {
                holdPhase = .idle
            }
            return TriggerEvaluation()

        case .triggered:
            if !modifiers.contains(targetFlag) {
                holdPhase = .idle
                if isRingOpen && activeInvocationMode == .holdModifier {
                    return TriggerEvaluation(actions: [.releaseHold], shouldConsumeEvent: false)
                }
            }
            return TriggerEvaluation()
        }
    }

    private mutating func handleKeyDown(
        keyCode: UInt16,
        modifiers: ShortcutModifiers,
        characters: String?,
        isAutoRepeat: Bool
    ) -> TriggerEvaluation {
        var actions: [TriggerAction] = []

        // Any key pressed during the hold threshold immediately cancels the hold timer.
        if holdPhase == .arming {
            holdPhase = .disqualified
            actions.append(.cancelHoldTimer)
        }

        // Check global toggle shortcut (default ⌥Space).
        if toggleShortcut.isEnabled,
           keyCode == toggleShortcut.keyCode,
           modifiers == toggleShortcut.modifiers {
            if !isAutoRepeat {
                actions.append(.toggleShortcutPressed)
            }
            return TriggerEvaluation(actions: actions, shouldConsumeEvent: true)
        }

        // Route open-ring keyboard commands (Esc in any mode; navigation/confirm/digits/letters in pinned mode).
        if isRingOpen {
            let allowNavigation = (activeInvocationMode == .shortcutPinned)
            let parsed = RingKeyboardParser.parse(
                keyCode: keyCode,
                modifiers: modifiers,
                characters: characters,
                isAutoRepeat: isAutoRepeat,
                allowNavigationCommands: allowNavigation
            )
            if let command = parsed.command {
                if command == .cancel && holdPhase == .triggered {
                    holdPhase = .disqualified
                }
                actions.append(.ringKeyboardCommand(command))
            }
            return TriggerEvaluation(actions: actions, shouldConsumeEvent: parsed.shouldConsume)
        }

        return TriggerEvaluation(actions: actions, shouldConsumeEvent: false)
    }

    private mutating func handleMouseDown() -> TriggerEvaluation {
        if holdPhase == .arming {
            holdPhase = .disqualified
            return TriggerEvaluation(actions: [.cancelHoldTimer], shouldConsumeEvent: false)
        }
        return TriggerEvaluation()
    }

    private mutating func resetHoldArmingIfNeeded() -> [TriggerAction] {
        let wasArming = (holdPhase == .arming)
        holdPhase = .idle
        return wasArming ? [.cancelHoldTimer] : []
    }
}

extension HoldModifierKey {
    /// Corresponding `ShortcutModifiers` bit for a single-key hold gesture, or `nil` when disabled.
    public var shortcutModifierFlag: ShortcutModifiers? {
        switch self {
        case .option:
            return .option
        case .command:
            return .command
        case .control:
            return .control
        case .disabled:
            return nil
        }
    }
}

extension ShortcutModifiers {
    /// Extracts device-independent modifier bits from a `CGEventFlags` mask.
    public init(cgEventFlags flags: CGEventFlags) {
        var result: ShortcutModifiers = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        self = result
    }

    /// Extracts device-independent modifier bits from an `NSEvent.ModifierFlags` mask.
    public init(nsEventFlags flags: NSEvent.ModifierFlags) {
        let independent = flags.intersection(.deviceIndependentFlagsMask)
        var result: ShortcutModifiers = []
        if independent.contains(.command) { result.insert(.command) }
        if independent.contains(.option) { result.insert(.option) }
        if independent.contains(.control) { result.insert(.control) }
        if independent.contains(.shift) { result.insert(.shift) }
        self = result
    }
}

// MARK: - Main-Actor CGEventTap Service

/// Main-actor-isolated global keyboard & hold-modifier listener backed by `CGEventTap` (`DESIGN.md` §2.1, §4.1).
///
/// The tap's `CFRunLoopSource` is attached exclusively to `CFRunLoopGetMain()`, so both the tap callback and
/// hold-threshold timers run synchronously on the main thread with zero cross-thread state mutation.
@MainActor
@Observable
public final class GlobalTriggerService {
    public private(set) var isAccessibilityTrusted: Bool
    public private(set) var isListening: Bool = false

    @ObservationIgnored public var onSummonHold: (() -> Void)?
    @ObservationIgnored public var onReleaseHold: (() -> Void)?
    @ObservationIgnored public var onToggleShortcut: (() -> Void)?
    @ObservationIgnored public var onKeyboardCommand: ((RingKeyboardCommand) -> Void)?

    @ObservationIgnored private var engine: GlobalTriggerEngine
    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var holdTimerTask: Task<Void, Never>?
    @ObservationIgnored private var permissionPollTask: Task<Void, Never>?

    public init(preferences: AppPreferences = AppPreferences()) {
        self.engine = GlobalTriggerEngine(preferences: preferences)
        self.isAccessibilityTrusted = AXIsProcessTrusted()
    }

    /// Updates trigger preferences (hold modifier, hold threshold, toggle shortcut) live.
    public func updatePreferences(_ preferences: AppPreferences) {
        let actions = engine.applyPreferences(preferences)
        dispatch(actions)
    }

    /// Temporarily pauses global trigger handling (e.g. while recording a new shortcut in Settings).
    public func setSuspended(_ suspended: Bool) {
        let actions = engine.setSuspended(suspended)
        dispatch(actions)
    }

    /// Synchronizes current overlay visibility so hold-release and open-ring keys route accurately.
    public func updateRingState(isOpen: Bool, mode: InvocationMode?) {
        engine.updateRingState(isOpen: isOpen, mode: mode)
    }

    /// Checks Accessibility authorization and starts the `CGEventTap` on the main run loop.
    /// - Returns: `true` if the event tap is active.
    @discardableResult
    public func start() -> Bool {
        refreshAccessibilityTrust()
        if isListening, eventTap != nil {
            return true
        }

        guard isAccessibilityTrusted else {
            isListening = false
            startPermissionPollingIfNeeded()
            return false
        }

        let eventMask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            isListening = false
            startPermissionPollingIfNeeded()
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            isListening = false
            return false
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        isListening = true
        stopPermissionPolling()
        return true
    }

    /// Stops and invalidates the `CGEventTap` and cancels pending hold timers.
    public func stop() {
        cancelHoldTimer()
        stopPermissionPolling()

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isListening = false
    }

    /// Refreshes Accessibility trust status without prompting the user.
    @discardableResult
    public func refreshAccessibilityTrust() -> Bool {
        let trusted = AXIsProcessTrusted()
        isAccessibilityTrusted = trusted
        return trusted
    }

    /// Prompts macOS to display the Accessibility authorization dialog and opens System Settings when needed.
    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        isAccessibilityTrusted = trusted
        if trusted {
            start()
        } else {
            startPermissionPollingIfNeeded()
        }
        return trusted
    }

    // MARK: - CGEventTap Bridge

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let serviceAddress = UInt(bitPattern: userInfo)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated {
                guard let pointer = UnsafeRawPointer(bitPattern: serviceAddress) else { return }
                let service = Unmanaged<GlobalTriggerService>.fromOpaque(pointer).takeUnretainedValue()
                service.reenableEventTap()
            }
            return Unmanaged.passUnretained(event)
        }

        guard let input = GlobalTriggerService.makeTriggerInput(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }

        // Safe because the tap's CFRunLoopSource is added exclusively to CFRunLoopGetMain().
        let shouldConsume = MainActor.assumeIsolated {
            guard let pointer = UnsafeRawPointer(bitPattern: serviceAddress) else { return false }
            let service = Unmanaged<GlobalTriggerService>.fromOpaque(pointer).takeUnretainedValue()
            return service.processInput(input)
        }
        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }

    private func reenableEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func processInput(_ input: TriggerInputEvent) -> Bool {
        let evaluation = engine.handle(input)
        dispatch(evaluation.actions)
        return evaluation.shouldConsumeEvent
    }

    private nonisolated static func makeTriggerInput(type: CGEventType, event: CGEvent) -> TriggerInputEvent? {
        switch type {
        case .flagsChanged:
            return .flagsChanged(modifiers: ShortcutModifiers(cgEventFlags: event.flags))
        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = ShortcutModifiers(cgEventFlags: event.flags)
            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let characters = extractCharacters(from: event)
            return .keyDown(
                keyCode: keyCode,
                modifiers: modifiers,
                characters: characters,
                isAutoRepeat: isAutoRepeat
            )
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .mouseDown
        default:
            return nil
        }
    }

    private func dispatch(_ actions: [TriggerAction]) {
        for action in actions {
            switch action {
            case .startHoldTimer(let durationMilliseconds):
                scheduleHoldTimer(milliseconds: durationMilliseconds)
            case .cancelHoldTimer:
                cancelHoldTimer()
            case .summonHold:
                onSummonHold?()
            case .releaseHold:
                onReleaseHold?()
            case .toggleShortcutPressed:
                onToggleShortcut?()
            case .ringKeyboardCommand(let command):
                onKeyboardCommand?(command)
            }
        }
    }

    private func scheduleHoldTimer(milliseconds: Int) {
        cancelHoldTimer()
        let delay = max(10, milliseconds)
        holdTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.holdTimerTask = nil
            let actions = self.engine.holdTimerFired()
            self.dispatch(actions)
        }
    }

    private func cancelHoldTimer() {
        holdTimerTask?.cancel()
        holdTimerTask = nil
    }

    /// Periodically re-checks Accessibility permission so global triggers come online automatically once granted.
    private func startPermissionPollingIfNeeded() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { break }
                if self.refreshAccessibilityTrust() {
                    self.permissionPollTask = nil
                    _ = self.start()
                    break
                }
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    private nonisolated static func extractCharacters(from event: CGEvent) -> String? {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(
            maxStringLength: buffer.count,
            actualStringLength: &length,
            unicodeString: &buffer
        )
        guard length > 0 else { return nil }
        return String(utf16CodeUnits: buffer, count: min(length, buffer.count))
    }
}
