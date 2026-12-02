import AppKit
import CoreGraphics
import Foundation
import Observation
import os

/// Typed errors emitted when launching or activating a slot target fails.
public enum LaunchExecutionError: LocalizedError, Equatable, Sendable {
    case applicationNotFound(String)
    case fileSystemPathNotFound(String)
    case invalidURL(String)
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case .applicationNotFound(let identifier):
            return L10n.tr("error.launch.app_not_found", identifier)
        case .fileSystemPathNotFound(let path):
            return L10n.tr("error.launch.path_not_found", path)
        case .invalidURL(let rawURL):
            return L10n.tr("error.launch.invalid_url", rawURL)
        case .openFailed(let target):
            return L10n.tr("error.launch.open_failed", target)
        }
    }
}

/// Outcome of launching or focusing a slot target.
public enum LaunchOutcome: Equatable, Sendable {
    case launchedApplication
    case activatedExistingApplication(reopenedMainWindow: Bool)
    case openedFileSystemItem
    case openedURL
}

/// Outcome of quitting a running application dragged into the center vortex.
public enum QuitExecutionResult: Equatable, Sendable {
    case notRunning
    case terminatedGracefully
    case forceTerminated
}

/// Abstract handle over `NSRunningApplication` enabling side-effect-free unit testing.
@MainActor
public protocol RunningApplicationControlling: AnyObject {
    var processIdentifier: pid_t { get }
    var bundleIdentifier: String? { get }
    var bundleURL: URL? { get }
    var isHidden: Bool { get }
    var isTerminated: Bool { get }

    func unhide()
    @discardableResult
    func activateApplication() -> Bool
    @discardableResult
    func terminate() -> Bool
    @discardableResult
    func forceTerminate() -> Bool
}

@MainActor
final class SystemRunningApplicationHandle: RunningApplicationControlling {
    let underlying: NSRunningApplication

    init(_ underlying: NSRunningApplication) {
        self.underlying = underlying
    }

    var processIdentifier: pid_t { underlying.processIdentifier }
    var bundleIdentifier: String? { underlying.bundleIdentifier }
    var bundleURL: URL? { underlying.bundleURL }
    var isHidden: Bool { underlying.isHidden }
    var isTerminated: Bool { underlying.isTerminated }

    func unhide() {
        underlying.unhide()
    }

    @discardableResult
    func activateApplication() -> Bool {
        NSApp?.yieldActivation(to: underlying)
        return underlying.activate()
    }

    @discardableResult
    func terminate() -> Bool {
        underlying.terminate()
    }

    @discardableResult
    func forceTerminate() -> Bool {
        underlying.forceTerminate()
    }
}

/// System workspace abstraction used by `LaunchExecutor` for launching, window checks, and process lifecycle.
@MainActor
public protocol LaunchWorkspaceManaging: AnyObject {
    func runningApplications() -> [any RunningApplicationControlling]
    func resolveApplicationURL(path: String, bundleIdentifier: String?) -> URL?
    func openApplication(at url: URL) async throws
    func openFileSystemItem(at url: URL, isDirectory: Bool) throws
    func openURL(_ url: URL) throws
    func pathExists(_ path: String) -> (exists: Bool, isDirectory: Bool)
    func hasVisibleStandardWindow(forPID pid: pid_t) -> Bool
}

/// Production `LaunchWorkspaceManaging` backed by `NSWorkspace` and `CGWindowListCopyWindowInfo`.
@MainActor
public final class SystemLaunchWorkspace: LaunchWorkspaceManaging {
    public init() {}

    public func runningApplications() -> [any RunningApplicationControlling] {
        NSWorkspace.shared.runningApplications.map(SystemRunningApplicationHandle.init)
    }

    public func resolveApplicationURL(path: String, bundleIdentifier: String?) -> URL? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let bundleIdentifier,
           let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return resolved
        }
        return nil
    }

    public func openApplication(at url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } catch {
            throw LaunchExecutionError.openFailed(url.path)
        }
    }

    public func openFileSystemItem(at url: URL, isDirectory: Bool) throws {
        guard NSWorkspace.shared.open(url) else {
            throw LaunchExecutionError.openFailed(url.path)
        }
    }

    public func openURL(_ url: URL) throws {
        guard NSWorkspace.shared.open(url) else {
            throw LaunchExecutionError.openFailed(url.absoluteString)
        }
    }

    public func pathExists(_ path: String) -> (exists: Bool, isDirectory: Bool) {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return (exists, isDir.boolValue)
    }

    public func hasVisibleStandardWindow(forPID pid: pid_t) -> Bool {
        guard let windowInfoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        for entry in windowInfoList {
            guard let ownerPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == pid else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }

            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict),
               bounds.width >= 48,
               bounds.height >= 48 {
                return true
            }
        }
        return false
    }
}

/// Executes slot targets, tracks running application state, reopens windowless apps, and handles graceful/force quit.
@MainActor
@Observable
public final class LaunchExecutor {
    public private(set) var runningBundleIdentifiers: Set<String> = []
    public private(set) var runningApplicationPaths: Set<String> = []

    @ObservationIgnored private let workspace: any LaunchWorkspaceManaging
    @ObservationIgnored private let notificationTasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

    public init(
        workspace: (any LaunchWorkspaceManaging)? = nil,
        observeWorkspaceNotifications: Bool = true
    ) {
        self.workspace = workspace ?? SystemLaunchWorkspace()
        refreshRunningApplications()

        if observeWorkspaceNotifications {
            startWorkspaceObservation()
        }
    }

    deinit {
        let tasks = notificationTasks.withLock { stored in
            defer { stored.removeAll() }
            return stored
        }
        for task in tasks {
            task.cancel()
        }
    }

    /// Stops background workspace notification streams explicitly when tearing down a custom instance.
    public func stopObserving() {
        let tasks = notificationTasks.withLock { stored in
            defer { stored.removeAll() }
            return stored
        }
        for task in tasks {
            task.cancel()
        }
    }

    /// Refreshes the in-memory set of currently running application bundle IDs and bundle paths.
    public func refreshRunningApplications() {
        var bundleIDs = Set<String>()
        var paths = Set<String>()

        for app in workspace.runningApplications() where !app.isTerminated {
            if let id = app.bundleIdentifier?.lowercased(), !id.isEmpty {
                bundleIDs.insert(id)
            }
            if let url = app.bundleURL {
                paths.insert(url.canonicalFilePath)
            }
        }

        runningBundleIdentifiers = bundleIDs
        runningApplicationPaths = paths
    }

    /// Returns `true` when `slot` targets a `.app` that is currently running.
    public func isRunning(_ slot: LaunchSlot) -> Bool {
        guard case .application(let path, let bundleIdentifier) = slot.target else {
            return false
        }
        if let bundleIdentifier,
           runningBundleIdentifiers.contains(bundleIdentifier.lowercased()) {
            return true
        }
        return runningApplicationPaths.contains(URL(fileURLWithPath: path).canonicalFilePath)
    }

    /// Launches or activates `slot` according to DESIGN.md §2.3 rules.
    @discardableResult
    public func execute(_ slot: LaunchSlot) async throws -> LaunchOutcome {
        switch slot.target {
        case .application(let path, let bundleIdentifier):
            return try await executeApplication(path: path, bundleIdentifier: bundleIdentifier, displayName: slot.displayName)
        case .fileSystem(let path, _):
            return try executeFileSystemItem(path: path)
        case .url(let urlString):
            return try executeCustomURL(urlString: urlString)
        }
    }

    /// Requests graceful quit for a running application slot, escalating to `forceTerminate()` after `timeout` (default 2.0s).
    public func quitRunningApplication(
        for slot: LaunchSlot,
        timeout: TimeInterval = 2.0,
        pollInterval: TimeInterval = 0.05
    ) async -> QuitExecutionResult {
        guard case .application(let path, let bundleIdentifier) = slot.target,
              let runningApp = findRunningApplication(path: path, bundleIdentifier: bundleIdentifier) else {
            refreshRunningApplications()
            return .notRunning
        }

        _ = runningApp.terminate()

        let deadline = ContinuousClock.now + .milliseconds(Int((max(0, timeout) * 1000).rounded()))
        let sleepStep = Duration.milliseconds(max(5, Int((pollInterval * 1000).rounded())))

        while !runningApp.isTerminated && ContinuousClock.now < deadline {
            try? await Task.sleep(for: sleepStep)
        }

        if runningApp.isTerminated {
            refreshRunningApplications()
            return .terminatedGracefully
        }

        _ = runningApp.forceTerminate()
        refreshRunningApplications()
        return .forceTerminated
    }

    // MARK: - Target Execution Details

    private func executeApplication(
        path: String,
        bundleIdentifier: String?,
        displayName: String
    ) async throws -> LaunchOutcome {
        if let runningApp = findRunningApplication(path: path, bundleIdentifier: bundleIdentifier) {
            if runningApp.isHidden {
                runningApp.unhide()
            }
            _ = runningApp.activateApplication()

            if !workspace.hasVisibleStandardWindow(forPID: runningApp.processIdentifier) {
                let reopenURL = runningApp.bundleURL
                    ?? workspace.resolveApplicationURL(path: path, bundleIdentifier: bundleIdentifier)
                if let reopenURL {
                    try await workspace.openApplication(at: reopenURL)
                    refreshRunningApplications()
                    return .activatedExistingApplication(reopenedMainWindow: true)
                }
            }

            refreshRunningApplications()
            return .activatedExistingApplication(reopenedMainWindow: false)
        }

        guard let appURL = workspace.resolveApplicationURL(path: path, bundleIdentifier: bundleIdentifier) else {
            throw LaunchExecutionError.applicationNotFound(displayName.isEmpty ? path : displayName)
        }

        try await workspace.openApplication(at: appURL)
        refreshRunningApplications()
        return .launchedApplication
    }

    private func executeFileSystemItem(path: String) throws -> LaunchOutcome {
        let status = workspace.pathExists(path)
        guard status.exists else {
            throw LaunchExecutionError.fileSystemPathNotFound(path)
        }
        let itemURL = URL(fileURLWithPath: path, isDirectory: status.isDirectory)
        try workspace.openFileSystemItem(at: itemURL, isDirectory: status.isDirectory)
        return .openedFileSystemItem
    }

    private func executeCustomURL(urlString: String) throws -> LaunchOutcome {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme,
              !scheme.isEmpty else {
            throw LaunchExecutionError.invalidURL(urlString)
        }
        try workspace.openURL(parsed)
        return .openedURL
    }

    private func findRunningApplication(
        path: String,
        bundleIdentifier: String?
    ) -> (any RunningApplicationControlling)? {
        let normalizedID = bundleIdentifier?.lowercased()
        let targetPath = URL(fileURLWithPath: path).canonicalFilePath

        return workspace.runningApplications().first { candidate in
            guard !candidate.isTerminated else { return false }
            if let normalizedID,
               let candidateID = candidate.bundleIdentifier?.lowercased(),
               candidateID == normalizedID {
                return true
            }
            if let candidateURL = candidate.bundleURL,
               candidateURL.canonicalFilePath == targetPath {
                return true
            }
            return false
        }
    }

    private func startWorkspaceObservation() {
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        let tasks = names.map { name in
            Task { @MainActor [weak self] in
                let center = NSWorkspace.shared.notificationCenter
                // Bridge through AsyncStream<Void> so Notification (non-Sendable on macOS 15 SDK)
                // never crosses the nonisolated AsyncSequence boundary into @MainActor under Swift 6.0.
                let stream = AsyncStream<Void> { continuation in
                    nonisolated(unsafe) let token = center.addObserver(
                        forName: name,
                        object: nil,
                        queue: nil
                    ) { _ in
                        continuation.yield(())
                    }
                    continuation.onTermination = { _ in
                        center.removeObserver(token)
                    }
                }

                for await _ in stream {
                    guard let self, !Task.isCancelled else { break }
                    self.refreshRunningApplications()
                }
            }
        }
        notificationTasks.withLock { $0.append(contentsOf: tasks) }
    }
}
