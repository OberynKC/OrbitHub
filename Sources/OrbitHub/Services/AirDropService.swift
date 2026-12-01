import AppKit
import Foundation

/// Outcome of attempting to share dropped files via macOS AirDrop.
public enum AirDropDeliveryResult: Equatable, Sendable {
    case started(fileCount: Int)
    case noValidFiles
    case serviceUnavailable
}

/// Abstraction over `NSSharingService(named: .sendViaAirDrop)` for side-effect-free unit testing.
@MainActor
public protocol AirDropSharingPerforming: AnyObject {
    func canPerformAirDrop(with urls: [URL]) -> Bool
    func performAirDrop(with urls: [URL])
}

@MainActor
final class SystemAirDropPerformer: AirDropSharingPerforming {
    private var service: NSSharingService? {
        NSSharingService(named: .sendViaAirDrop)
    }

    func canPerformAirDrop(with urls: [URL]) -> Bool {
        guard let service else { return false }
        return service.canPerform(withItems: urls)
    }

    func performAirDrop(with urls: [URL]) {
        guard let service, service.canPerform(withItems: urls) else { return }
        service.perform(withItems: urls)
    }
}

/// Extracts local file URLs from drag pasteboards and hands them off to macOS AirDrop (`DESIGN.md` §2.4).
@MainActor
public final class AirDropService {
    private let performer: any AirDropSharingPerforming
    private let fileExists: (String) -> Bool

    public init(
        performer: (any AirDropSharingPerforming)? = nil,
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.performer = performer ?? SystemAirDropPerformer()
        self.fileExists = fileExists
    }

    /// Reads unique existing local file URLs from a dragging pasteboard, preserving drag order.
    public func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        guard let rawObjects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return filterExistingFileURLs(rawObjects)
    }

    /// Deduplicates and validates local file URLs so only existing paths reach AirDrop.
    public func filterExistingFileURLs(_ urls: [URL]) -> [URL] {
        var seenPaths = Set<String>()
        var result: [URL] = []
        result.reserveCapacity(urls.count)

        for url in urls where url.isFileURL {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard !path.isEmpty, fileExists(path) else { continue }
            if seenPaths.insert(path).inserted {
                result.append(standardized)
            }
        }
        return result
    }

    /// Starts the system AirDrop sheet for valid dropped files.
    @discardableResult
    public func sendViaAirDrop(_ urls: [URL]) -> AirDropDeliveryResult {
        let validURLs = filterExistingFileURLs(urls)
        guard !validURLs.isEmpty else {
            return .noValidFiles
        }
        guard performer.canPerformAirDrop(with: validURLs) else {
            return .serviceUnavailable
        }
        performer.performAirDrop(with: validURLs)
        return .started(fileCount: validURLs.count)
    }
}
