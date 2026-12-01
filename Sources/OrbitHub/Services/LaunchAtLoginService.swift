import Foundation
import Observation
import ServiceManagement

/// Normalized login-item state shown in Settings and onboarding.
public enum LaunchAtLoginStatus: Equatable, Sendable {
    /// OrbitHub is registered and macOS will open it at login.
    case enabled
    /// OrbitHub is not registered as a login item.
    case disabled
    /// Registration succeeded but the user still has to allow it in System Settings → General → Login Items.
    case requiresApproval
    /// The running binary is not inside an `.app` bundle (for example `swift run`), so `SMAppService` cannot manage it.
    case unavailable
}

/// Abstraction over `SMAppService.mainApp` so the service can be exercised without touching real login items.
@MainActor
public protocol LoginItemControlling: AnyObject {
    var currentStatus: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
    func openSystemLoginItemsSettings()
}

/// Production controller backed by `SMAppService.mainApp` (macOS 13+).
@MainActor
final class SystemLoginItemController: LoginItemControlling {
    private var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    var currentStatus: LaunchAtLoginStatus {
        guard isRunningFromAppBundle else { return .unavailable }
        return Self.status(for: SMAppService.mainApp.status)
    }

    /// Maps the system status onto the UI states.
    ///
    /// `SMAppService.mainApp` reports `.notFound` for an app bundle that has never registered itself, so a fresh
    /// installation must stay switchable: the first toggle press performs the registration. A damaged bundle that
    /// really cannot register surfaces `lastErrorMessage` from the failed `register()` call instead.
    static func status(for systemStatus: SMAppService.Status) -> LaunchAtLoginStatus {
        switch systemStatus {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// `SMAppService` wrapper for the "Open at login" switch (`DESIGN.md` §3.2).
@MainActor
@Observable
public final class LaunchAtLoginService {
    public private(set) var status: LaunchAtLoginStatus
    /// Localized description of the most recent registration failure, cleared on the next successful change.
    public private(set) var lastErrorMessage: String?

    @ObservationIgnored private let controller: any LoginItemControlling

    public init(controller: (any LoginItemControlling)? = nil) {
        let resolved = controller ?? SystemLoginItemController()
        self.controller = resolved
        self.status = resolved.currentStatus
    }

    /// `true` when OrbitHub is registered, including the state that still awaits user approval.
    public var isEnabled: Bool {
        status == .enabled || status == .requiresApproval
    }

    public var isAvailable: Bool {
        status != .unavailable
    }

    /// Re-reads the system state (the user may have changed it in System Settings meanwhile).
    public func refresh() {
        status = controller.currentStatus
    }

    /// Registers or unregisters OrbitHub as a login item; failures are kept in `lastErrorMessage`.
    public func setEnabled(_ enabled: Bool) {
        refresh()
        guard isAvailable else { return }
        guard enabled != isEnabled else { return }

        do {
            if enabled {
                try controller.register()
            } else {
                try controller.unregister()
            }
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = L10n.tr("error.login_item.update_failed", error.localizedDescription)
        }
        refresh()
    }

    public func openSystemLoginItemsSettings() {
        controller.openSystemLoginItemsSettings()
    }
}
