import AppKit
import Foundation

/// Resolves, scales (@2x Retina-ready), and caches icons for applications, files/folders, and URLs/schemes.
@MainActor
public final class IconResolver {
    public static let shared = IconResolver()

    private let cache = NSCache<NSString, NSImage>()
    private let backingScaleFactor: CGFloat

    public init(countLimit: Int = 128, backingScaleFactor: CGFloat = 2.0) {
        self.backingScaleFactor = max(1.0, backingScaleFactor)
        cache.countLimit = countLimit
    }

    /// Resolves a crisp `NSImage` for the given slot at `pointSize` points, serving from memory cache when available.
    public func icon(for slot: LaunchSlot, pointSize: CGFloat = 64.0) -> NSImage {
        let clampedSize = max(16.0, pointSize)
        let key = makeCacheKey(for: slot, pointSize: clampedSize)
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let resolved = resolveUncachedImage(for: slot, pointSize: clampedSize)
        cache.setObject(resolved, forKey: key)
        return resolved
    }

    /// Removes cached entries matching a specific slot ID (call after editing target or icon override).
    public func invalidateCache(for slotID: UUID) {
        // NSCache does not enumerate keys directly; clearing lightweight icon cache guarantees immediate consistency.
        cache.removeAllObjects()
    }

    public func clearCache() {
        cache.removeAllObjects()
    }

    // MARK: - Multi-Source Resolution

    private func resolveUncachedImage(for slot: LaunchSlot, pointSize: CGFloat) -> NSImage {
        switch slot.iconOverride {
        case .sfSymbol(let symbolName):
            if let symbolImage = makeSFSymbolImage(
                named: symbolName,
                pointSize: pointSize,
                accessibilityDescription: slot.displayName
            ) {
                return symbolImage
            }
        case .customImage(let imagePath):
            if FileManager.default.fileExists(atPath: imagePath),
               let custom = NSImage(contentsOfFile: imagePath) {
                return rasterize(custom, pointSize: pointSize)
            }
        case .automatic:
            break
        }

        return resolveAutomaticTargetImage(for: slot.target, displayName: slot.displayName, pointSize: pointSize)
    }

    private func resolveAutomaticTargetImage(
        for target: LaunchTarget,
        displayName: String,
        pointSize: CGFloat
    ) -> NSImage {
        let fm = FileManager.default
        let workspace = NSWorkspace.shared

        switch target {
        case .application(let path, let bundleIdentifier):
            if fm.fileExists(atPath: path) {
                // Resolve symlinks (e.g. /Applications/Safari.app) so Finder's alias badge is not drawn on the icon.
                let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                return rasterize(workspace.icon(forFile: resolvedPath), pointSize: pointSize)
            }
            if let bundleIdentifier,
               let locatedURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                return rasterize(workspace.icon(forFile: locatedURL.path), pointSize: pointSize)
            }
            return makeSFSymbolImage(named: "app.dashed", pointSize: pointSize, accessibilityDescription: displayName)
                ?? fallbackPlaceholder(pointSize: pointSize)

        case .fileSystem(let path, let isDirectory):
            if fm.fileExists(atPath: path) {
                return rasterize(workspace.icon(forFile: path), pointSize: pointSize)
            }
            let fallbackSymbol = isDirectory ? "folder.fill" : "doc.fill"
            return makeSFSymbolImage(named: fallbackSymbol, pointSize: pointSize, accessibilityDescription: displayName)
                ?? fallbackPlaceholder(pointSize: pointSize)

        case .url(let urlString):
            if let parsedURL = URL(string: urlString),
               let scheme = parsedURL.scheme?.lowercased(),
               !scheme.isEmpty {
                let isWebScheme = (scheme == "http" || scheme == "https")
                if !isWebScheme, let appURL = workspace.urlForApplication(toOpen: parsedURL) {
                    return rasterize(workspace.icon(forFile: appURL.path), pointSize: pointSize)
                }
                let symbol = isWebScheme ? "globe" : "link"
                return makeSFSymbolImage(named: symbol, pointSize: pointSize, accessibilityDescription: displayName)
                    ?? fallbackPlaceholder(pointSize: pointSize)
            }
            return makeSFSymbolImage(named: "link", pointSize: pointSize, accessibilityDescription: displayName)
                ?? fallbackPlaceholder(pointSize: pointSize)
        }
    }

    // MARK: - Rendering Helpers

    private func makeSFSymbolImage(
        named symbolName: String,
        pointSize: CGFloat,
        accessibilityDescription: String
    ) -> NSImage? {
        guard let baseSymbol = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: accessibilityDescription
        ) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize * 0.62, weight: .medium)
        let configured = baseSymbol.withSymbolConfiguration(config) ?? baseSymbol
        let rendered = rasterize(configured, pointSize: pointSize, preserveAspectFit: true)
        // Template images take the surrounding foreground color, keeping symbols legible on every card material.
        rendered.isTemplate = true
        return rendered
    }

    private func rasterize(
        _ source: NSImage,
        pointSize: CGFloat,
        preserveAspectFit: Bool = true
    ) -> NSImage {
        let pixelDimension = max(1, Int((pointSize * backingScaleFactor).rounded()))
        guard let bitmapRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelDimension,
            pixelsHigh: pixelDimension,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let copy = (source.copy() as? NSImage) ?? source
            copy.size = NSSize(width: pointSize, height: pointSize)
            return copy
        }

        bitmapRep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: bitmapRep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high

            let canvasRect = NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
            let drawRect: NSRect
            if preserveAspectFit, source.size.width > 0, source.size.height > 0 {
                let scale = min(pointSize / source.size.width, pointSize / source.size.height)
                let drawWidth = source.size.width * scale
                let drawHeight = source.size.height * scale
                drawRect = NSRect(
                    x: (pointSize - drawWidth) * 0.5,
                    y: (pointSize - drawHeight) * 0.5,
                    width: drawWidth,
                    height: drawHeight
                )
            } else {
                drawRect = canvasRect
            }

            source.draw(
                in: drawRect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        let output = NSImage(size: NSSize(width: pointSize, height: pointSize))
        output.addRepresentation(bitmapRep)
        return output
    }

    private func fallbackPlaceholder(pointSize: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: pointSize, height: pointSize))
    }

    private func makeCacheKey(for slot: LaunchSlot, pointSize: CGFloat) -> NSString {
        let targetSignature: String
        switch slot.target {
        case .application(let path, let bundleIdentifier):
            targetSignature = "app:\(path)|\(bundleIdentifier ?? "")"
        case .fileSystem(let path, let isDirectory):
            targetSignature = "fs:\(path)|\(isDirectory)"
        case .url(let urlString):
            targetSignature = "url:\(urlString)"
        }

        let overrideSignature: String
        switch slot.iconOverride {
        case .automatic:
            overrideSignature = "auto"
        case .sfSymbol(let name):
            overrideSignature = "sf:\(name)"
        case .customImage(let path):
            overrideSignature = "img:\(path)"
        }

        return "\(slot.id.uuidString)|\(targetSignature)|\(overrideSignature)|\(Int(pointSize.rounded()))" as NSString
    }
}
