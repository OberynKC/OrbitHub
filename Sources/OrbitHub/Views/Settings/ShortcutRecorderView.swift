import AppKit
import Observation
import SwiftUI

// MARK: - Recording Rules

/// Why a pressed combination cannot become the global toggle shortcut.
public enum ShortcutRecordingRejection: Equatable, Sendable {
    /// Plain keys (other than F1–F20) would fire while typing; at least ⌘, ⌥ or ⌃ is required.
    case requiresModifier
    /// The combination is a standard macOS shortcut (Spotlight, app switcher, Quit, screenshots, …).
    case reservedBySystem

    public var localizedMessage: String {
        switch self {
        case .requiresModifier:
            return L10n.tr("recorder.rejected.requires_modifier")
        case .reservedBySystem:
            return L10n.tr("recorder.rejected.reserved")
        }
    }
}

/// Result of one key press while the recorder is listening.
public enum ShortcutRecordingOutcome: Equatable, Sendable {
    case accepted(KeyShortcut)
    /// `Esc` without modifiers: stop recording and keep the previous shortcut.
    case cancelled
    /// `Delete` / `Forward Delete` without modifiers: turn the toggle shortcut off.
    case cleared
    /// The combination is refused; recording continues.
    case rejected(ShortcutRecordingRejection)
}

/// Pure rules deciding which key combinations may become the global toggle shortcut (`DESIGN.md` §2.1).
public enum ShortcutRecordingValidator {
    private struct Combination: Hashable {
        let keyCode: UInt16
        let modifiers: ShortcutModifiers

        init(_ keyCode: UInt16, _ modifiers: ShortcutModifiers) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }

    private static let systemReserved: Set<Combination> = [
        Combination(49, [.command]),            // ⌘Space: Spotlight
        Combination(49, [.control]),            // ⌃Space: previous input source
        Combination(49, [.command, .option]),   // ⌥⌘Space: Finder search window
        Combination(48, [.command]),            // ⌘Tab: app switcher
        Combination(48, [.command, .shift]),    // ⇧⌘Tab: app switcher (reverse)
        Combination(50, [.command]),            // ⌘`: cycle windows
        Combination(12, [.command]),            // ⌘Q: Quit
        Combination(13, [.command]),            // ⌘W: Close window
        Combination(4, [.command]),             // ⌘H: Hide
        Combination(46, [.command]),            // ⌘M: Minimize
        Combination(12, [.control, .command]),  // ⌃⌘Q: Lock Screen
        Combination(53, [.command, .option]),   // ⌥⌘Esc: Force Quit
        Combination(20, [.command, .shift]),    // ⇧⌘3: screenshot
        Combination(21, [.command, .shift]),    // ⇧⌘4: screenshot selection
        Combination(23, [.command, .shift])     // ⇧⌘5: screenshot toolbar
    ]

    public static func evaluate(keyCode: UInt16, modifiers: ShortcutModifiers) -> ShortcutRecordingOutcome {
        if modifiers.isEmpty {
            if keyCode == 53 {
                return .cancelled
            }
            if keyCode == 51 || keyCode == 117 {
                return .cleared
            }
        }

        let hasPrimaryModifier = !modifiers.intersection([.command, .option, .control]).isEmpty
        if !hasPrimaryModifier && !KeyShortcut.functionKeyCodes.contains(keyCode) {
            return .rejected(.requiresModifier)
        }
        if systemReserved.contains(Combination(keyCode, modifiers)) {
            return .rejected(.reservedBySystem)
        }
        return .accepted(KeyShortcut(keyCode: keyCode, modifiers: modifiers, isEnabled: true))
    }
}

// MARK: - Recorder Model

/// Listens for the next key combination through a local `NSEvent` monitor.
///
/// While recording, the owner should suspend `GlobalTriggerService`; otherwise its event tap would swallow the
/// current toggle shortcut (and summon the ring) before the Settings window ever sees the key press.
@MainActor
@Observable
final class ShortcutRecorderModel {
    private(set) var isRecording = false
    /// Modifiers currently held down, shown live while recording.
    private(set) var pendingModifiers: ShortcutModifiers = []
    private(set) var rejection: ShortcutRecordingRejection?

    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private var resignKeyObserver: NSObjectProtocol?
    @ObservationIgnored private var stoppedByClickAt: TimeInterval = -1
    @ObservationIgnored private var onOutcome: ((ShortcutRecordingOutcome) -> Void)?
    @ObservationIgnored private var onRecordingChanged: ((Bool) -> Void)?

    /// Starts recording, or stops it when already recording.
    func toggle(
        onOutcome: @escaping (ShortcutRecordingOutcome) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void
    ) {
        if isRecording {
            stop()
            return
        }
        // The mouse-down that ended a recording session is followed by this button's own action on mouse-up;
        // that click must not immediately start a new session.
        if ProcessInfo.processInfo.systemUptime - stoppedByClickAt < 0.4 {
            return
        }
        start(onOutcome: onOutcome, onRecordingChanged: onRecordingChanged)
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        pendingModifiers = []

        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }

        let recordingCallback = onRecordingChanged
        onOutcome = nil
        onRecordingChanged = nil
        recordingCallback?(false)
    }

    private func start(
        onOutcome: @escaping (ShortcutRecordingOutcome) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void
    ) {
        self.onOutcome = onOutcome
        self.onRecordingChanged = onRecordingChanged
        rejection = nil
        pendingModifiers = []
        isRecording = true
        onRecordingChanged(true)

        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }

        // Stop as soon as the Settings window stops being key (closed, another window clicked, app deactivated),
        // so global triggers never stay suspended behind the user's back.
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: NSApp.keyWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .flagsChanged:
            pendingModifiers = ShortcutModifiers(nsEventFlags: event.modifierFlags)
            return nil

        case .leftMouseDown, .rightMouseDown:
            stoppedByClickAt = ProcessInfo.processInfo.systemUptime
            stop()
            return event

        case .keyDown:
            guard !event.isARepeat else { return nil }
            let outcome = ShortcutRecordingValidator.evaluate(
                keyCode: event.keyCode,
                modifiers: ShortcutModifiers(nsEventFlags: event.modifierFlags)
            )
            if case .rejected(let reason) = outcome {
                rejection = reason
                return nil
            }
            let callback = onOutcome
            rejection = nil
            stop()
            callback?(outcome)
            return nil

        default:
            return event
        }
    }
}

// MARK: - Recorder View

/// Click-to-record field for the global toggle shortcut (default `⌥Space`).
///
/// Press a combination with ⌘, ⌥ or ⌃ (F1–F20 may be used alone); `Esc` keeps the current shortcut and
/// `Delete` turns the shortcut off.
struct ShortcutRecorderView: View {
    let shortcut: KeyShortcut
    let onChange: (KeyShortcut) -> Void
    /// Reports recording start / stop so global triggers can be suspended meanwhile.
    let onRecordingChanged: (Bool) -> Void

    // Stored as `State` directly: the `@State` attribute is a macro whose plugin ships only with Xcode.
    private let recorderState = State(initialValue: ShortcutRecorderModel())

    private var recorder: ShortcutRecorderModel { recorderState.wrappedValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: toggleRecording) {
                    Text(fieldLabel)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(fieldForeground)
                        .lineLimit(1)
                        .frame(minWidth: 150)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(RecorderFieldButtonStyle(isRecording: recorder.isRecording))
                .help(L10n.tr("recorder.help"))
                .accessibilityLabel(L10n.tr("recorder.accessibility_label"))
                .accessibilityValue(fieldLabel)

                if shortcut.isEnabled && !recorder.isRecording {
                    Button {
                        var disabled = shortcut
                        disabled.isEnabled = false
                        onChange(disabled)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("recorder.clear"))
                }

                if shortcut != KeyShortcut.defaultOptionSpace && !recorder.isRecording {
                    Button(L10n.tr("recorder.restore_default")) {
                        onChange(.defaultOptionSpace)
                    }
                    .controlSize(.small)
                }
            }

            Text(hintText)
                .font(.caption)
                .foregroundStyle(recorder.rejection == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear {
            recorder.stop()
        }
    }

    private var fieldLabel: String {
        if recorder.isRecording {
            let prefix = recorder.pendingModifiers.symbolPrefix
            return prefix.isEmpty ? L10n.tr("recorder.prompt") : prefix + "…"
        }
        return shortcut.isEnabled ? shortcut.displayString : L10n.tr("recorder.not_set")
    }

    private var fieldForeground: Color {
        if recorder.isRecording {
            return .accentColor
        }
        return shortcut.isEnabled ? .primary : .secondary
    }

    private var hintText: String {
        if let rejection = recorder.rejection {
            return rejection.localizedMessage
        }
        return recorder.isRecording ? L10n.tr("recorder.recording_hint") : L10n.tr("recorder.idle_hint")
    }

    private func toggleRecording() {
        let currentShortcut = shortcut
        let changeHandler = onChange
        recorder.toggle(
            onOutcome: { outcome in
                switch outcome {
                case .accepted(let recorded):
                    changeHandler(recorded)
                case .cleared:
                    var disabled = currentShortcut
                    disabled.isEnabled = false
                    changeHandler(disabled)
                case .cancelled, .rejected:
                    break
                }
            },
            onRecordingChanged: onRecordingChanged
        )
    }
}

/// Rounded field look for the recorder button, with an accent outline while recording.
private struct RecorderFieldButtonStyle: ButtonStyle {
    let isRecording: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isRecording ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isRecording ? 2 : 1
                    )
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
