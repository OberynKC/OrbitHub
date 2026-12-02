import Foundation

/// Categories of targets that can be mounted in an OrbitHub radial slot.
public enum LaunchTargetKind: String, Codable, CaseIterable, Sendable {
    case application
    case fileSystem
    case url

    public var localizedTitle: String {
        switch self {
        case .application:
            return L10n.tr("target.kind.application")
        case .fileSystem:
            return L10n.tr("target.kind.fileSystem")
        case .url:
            return L10n.tr("target.kind.url")
        }
    }
}

/// Unified launch target payload supporting macOS apps, local folders/files, and URLs/deep links.
public enum LaunchTarget: Hashable, Sendable {
    case application(path: String, bundleIdentifier: String? = nil)
    case fileSystem(path: String, isDirectory: Bool)
    case url(urlString: String)

    public var kind: LaunchTargetKind {
        switch self {
        case .application:
            return .application
        case .fileSystem:
            return .fileSystem
        case .url:
            return .url
        }
    }

    /// Fallback string used when deriving a shortcut initial if the display name contains only symbols.
    public var fallbackLabel: String {
        switch self {
        case .application(let path, let bundleIdentifier):
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            if !stem.isEmpty {
                return stem
            }
            return bundleIdentifier?.components(separatedBy: ".").last ?? ""
        case .fileSystem(let path, _):
            return URL(fileURLWithPath: path).lastPathComponent
        case .url(let urlString):
            if let parsed = URL(string: urlString) {
                if let host = parsed.host, !host.isEmpty {
                    return host
                }
                if let scheme = parsed.scheme, !scheme.isEmpty {
                    return scheme
                }
            }
            return urlString
        }
    }
}

extension LaunchTarget: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case path
        case bundleIdentifier
        case isDirectory
        case urlString
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(LaunchTargetKind.self, forKey: .type)
        switch kind {
        case .application:
            let path = try container.decode(String.self, forKey: .path)
            let bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
            self = .application(path: path, bundleIdentifier: bundleIdentifier)
        case .fileSystem:
            let path = try container.decode(String.self, forKey: .path)
            let explicitIsDir = try container.decodeIfPresent(Bool.self, forKey: .isDirectory)
            if let explicitIsDir {
                self = .fileSystem(path: path, isDirectory: explicitIsDir)
            } else {
                var isDirObjC: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirObjC)
                self = .fileSystem(path: path, isDirectory: exists && isDirObjC.boolValue)
            }
        case .url:
            let urlString = try container.decode(String.self, forKey: .urlString)
            self = .url(urlString: urlString)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .application(let path, let bundleIdentifier):
            try container.encode(path, forKey: .path)
            try container.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        case .fileSystem(let path, let isDirectory):
            try container.encode(path, forKey: .path)
            try container.encode(isDirectory, forKey: .isDirectory)
        case .url(let urlString):
            try container.encode(urlString, forKey: .urlString)
        }
    }
}

/// Optional user override for a slot's displayed icon.
public enum SlotIconOverride: Hashable, Sendable {
    case automatic
    case sfSymbol(name: String)
    case customImage(path: String)
}

extension SlotIconOverride: Codable {
    private enum Mode: String, Codable {
        case automatic
        case sfSymbol
        case customImage
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .automatic
        switch mode {
        case .automatic:
            self = .automatic
        case .sfSymbol:
            let name = try container.decode(String.self, forKey: .value)
            self = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .automatic
                : .sfSymbol(name: name)
        case .customImage:
            let path = try container.decode(String.self, forKey: .value)
            self = path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .automatic
                : .customImage(path: path)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .automatic:
            try container.encode(Mode.automatic, forKey: .mode)
        case .sfSymbol(let name):
            try container.encode(Mode.sfSymbol, forKey: .mode)
            try container.encode(name, forKey: .value)
        case .customImage(let path):
            try container.encode(Mode.customImage, forKey: .mode)
            try container.encode(path, forKey: .value)
        }
    }
}

/// Extracts uppercase single-character shortcut badges, including Chinese Pinyin initials.
public enum ShortcutLetterResolver {
    /// Normalizes a manually configured shortcut character to a single uppercase ASCII alphanumeric token.
    public static func normalizeCustomLetter(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let derived = deriveInitial(from: trimmed, fallbackText: nil)
        return derived == "•" ? nil : derived
    }

    /// Derives a single uppercase ASCII letter or digit from a localized title (converting CJK/accented scripts to Latin).
    public static func deriveInitial(from primaryText: String, fallbackText: String? = nil) -> String {
        if let resolved = extractASCIIInitial(from: primaryText) {
            return resolved
        }
        if let fallbackText, let resolvedFallback = extractASCIIInitial(from: fallbackText) {
            return resolvedFallback
        }
        return "•"
    }

    private static func extractASCIIInitial(from text: String) -> String? {
        guard let firstMeaningfulIndex = text.firstIndex(where: { $0.isLetter || $0.isNumber }) else {
            return nil
        }

        let firstChar = text[firstMeaningfulIndex]
        if let asciiScalar = firstChar.unicodeScalars.first,
           firstChar.unicodeScalars.count == 1,
           asciiScalar.isASCII,
           CharacterSet.alphanumerics.contains(asciiScalar) {
            return String(firstChar).uppercased()
        }

        // Preserve full trailing word context so ICU resolves polyphonic Chinese characters accurately.
        let remainingSubstring = String(text[firstMeaningfulIndex...])
        let latinized = remainingSubstring
            .applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) ?? remainingSubstring

        for scalar in latinized.unicodeScalars where scalar.isASCII {
            if CharacterSet.alphanumerics.contains(scalar) {
                return String(scalar).uppercased()
            }
        }
        return nil
    }
}

/// Represents a single fixed-angle slot (1...12) in OrbitHub's radial launcher ring.
public struct LaunchSlot: Identifiable, Codable, Hashable, Sendable {
    public static let minSlotCount = 1
    public static let maxSlotCount = 12

    public var id: UUID
    public var displayName: String
    public var target: LaunchTarget
    public var customShortcutLetter: String? {
        didSet {
            let normalized = ShortcutLetterResolver.normalizeCustomLetter(customShortcutLetter)
            if customShortcutLetter != normalized {
                customShortcutLetter = normalized
            }
        }
    }
    public var iconOverride: SlotIconOverride

    public init(
        id: UUID = UUID(),
        displayName: String,
        target: LaunchTarget,
        customShortcutLetter: String? = nil,
        iconOverride: SlotIconOverride = .automatic
    ) {
        self.id = id
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.target = target
        self.customShortcutLetter = ShortcutLetterResolver.normalizeCustomLetter(customShortcutLetter)
        self.iconOverride = iconOverride
    }

    /// Single uppercase badge shown inside the sector card alongside its icon.
    public var effectiveShortcutLetter: String {
        if let customShortcutLetter, !customShortcutLetter.isEmpty {
            return customShortcutLetter
        }
        return ShortcutLetterResolver.deriveInitial(
            from: displayName,
            fallbackText: target.fallbackLabel
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case target
        case customShortcutLetter
        case iconOverride
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let target = try container.decode(LaunchTarget.self, forKey: .target)
        let rawDisplayName = try container.decodeIfPresent(String.self, forKey: .displayName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (rawDisplayName?.isEmpty == false) ? rawDisplayName! : target.fallbackLabel
        let customLetter = try container.decodeIfPresent(String.self, forKey: .customShortcutLetter)
        let iconOverride = try container.decodeIfPresent(SlotIconOverride.self, forKey: .iconOverride) ?? .automatic

        self.init(
            id: id,
            displayName: displayName,
            target: target,
            customShortcutLetter: customLetter,
            iconOverride: iconOverride
        )
    }
}

extension URL {
    /// Symlink-resolved, standardized, lowercased file path used for deduplicating bundles and file targets.
    var canonicalFilePath: String {
        resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }
}
