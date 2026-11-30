import CoreGraphics
import Foundation

/// Centralized localization lookup supporting both SPM test execution and assembled `.app` bundles.
public enum L10n {
    private static let resourceBundleName = "OrbitHub_OrbitHub.bundle"

    public static var bundle: Bundle {
        if let resourceURL = Bundle.main.resourceURL?.appendingPathComponent(resourceBundleName),
           let appResourceBundle = Bundle(url: resourceURL) {
            return appResourceBundle
        }
        let siblingURL = Bundle.main.bundleURL.appendingPathComponent(resourceBundleName)
        if let siblingBundle = Bundle(url: siblingURL) {
            return siblingBundle
        }
        return Bundle.module
    }

    /// Resolves a localized string key from `Localizable.strings`, optionally pinned to a specific locale (`"en"`, `"zh-Hans"`).
    public static func tr(_ key: String, localeIdentifier: String? = nil, _ arguments: CVarArg...) -> String {
        let targetBundle: Bundle
        if let localeIdentifier,
           let lprojPath = bundle.path(forResource: localeIdentifier, ofType: "lproj"),
           let localizedBundle = Bundle(path: lprojPath) {
            targetBundle = localizedBundle
        } else {
            targetBundle = bundle
        }

        let format = targetBundle.localizedString(forKey: key, value: key, table: "Localizable")
        guard !arguments.isEmpty else {
            return format
        }
        return String(format: format, locale: Locale(identifier: localeIdentifier ?? Locale.current.identifier), arguments: arguments)
    }
}

/// Modifier key used for the hold-and-release radial summon gesture.
public enum HoldModifierKey: String, Codable, CaseIterable, Sendable {
    case option
    case command
    case control
    case disabled

    public var localizedTitle: String {
        switch self {
        case .option:
            return L10n.tr("modifier.option")
        case .command:
            return L10n.tr("modifier.command")
        case .control:
            return L10n.tr("modifier.control")
        case .disabled:
            return L10n.tr("modifier.disabled")
        }
    }
}

/// Modifier bitmask for custom global toggle shortcuts.
public struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option  = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift   = ShortcutModifiers(rawValue: 1 << 3)

    private static let namedTokens: [(ShortcutModifiers, String)] = [
        (.control, "control"),
        (.option, "option"),
        (.shift, "shift"),
        (.command, "command")
    ]

    public var symbolPrefix: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

extension ShortcutModifiers: Codable {
    public init(from decoder: Decoder) throws {
        if let singleContainer = try? decoder.singleValueContainer(),
           let names = try? singleContainer.decode([String].self) {
            var combined: ShortcutModifiers = []
            for name in names {
                switch name.lowercased() {
                case "command", "cmd": combined.insert(.command)
                case "option", "alt": combined.insert(.option)
                case "control", "ctrl": combined.insert(.control)
                case "shift": combined.insert(.shift)
                default: break
                }
            }
            self = combined
            return
        }
        let singleContainer = try decoder.singleValueContainer()
        let raw = try singleContainer.decode(UInt.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let tokens = Self.namedTokens.compactMap { contains($0.0) ? $0.1 : nil }
        try container.encode(tokens)
    }
}

/// Global keyboard shortcut configuration for pinned toggle mode (defaults to `⌥Space`).
public struct KeyShortcut: Codable, Hashable, Sendable {
    /// Carbon/HIToolbox virtual key code for Space (`kVK_Space = 0x31`).
    public static let spaceVirtualKeyCode: UInt16 = 49

    public static let defaultOptionSpace = KeyShortcut(
        keyCode: spaceVirtualKeyCode,
        modifiers: [.option],
        isEnabled: true
    )

    public var keyCode: UInt16
    public var modifiers: ShortcutModifiers
    public var isEnabled: Bool

    public init(keyCode: UInt16, modifiers: ShortcutModifiers, isEnabled: Bool = true) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isEnabled = isEnabled
    }

    public var displayString: String {
        "\(modifiers.symbolPrefix)\(Self.keyLabel(for: keyCode))"
    }

    private static func keyLabel(for keyCode: UInt16) -> String {
        switch keyCode {
        case 49: return "Space"
        case 36: return "↩"
        case 48: return "⇥"
        case 51: return "⌫"
        case 53: return "⎋"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 25: return "9"
        case 26: return "7"
        case 28: return "8"
        case 29: return "0"
        case 31: return "O"
        case 32: return "U"
        case 34: return "I"
        case 35: return "P"
        case 37: return "L"
        case 38: return "J"
        case 40: return "K"
        case 45: return "N"
        case 46: return "M"
        default: return "Key(\(keyCode))"
        }
    }
}

/// Four sector-card surface material styles defined in DESIGN.md §2.2.3.
public enum SurfaceMaterial: String, Codable, CaseIterable, Sendable {
    case translucentGlass
    case liquidGlass
    case pureLight
    case deepCharcoal

    public var isSupportedOnCurrentOS: Bool {
        switch self {
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                return true
            }
            return false
        case .translucentGlass, .pureLight, .deepCharcoal:
            return true
        }
    }

    /// Resolves to `.translucentGlass` when `.liquidGlass` is loaded on macOS versions earlier than 26.0.
    public var effectiveMaterial: SurfaceMaterial {
        isSupportedOnCurrentOS ? self : .translucentGlass
    }

    public var localizedTitle: String {
        switch self {
        case .translucentGlass:
            return L10n.tr("material.translucentGlass")
        case .liquidGlass:
            return L10n.tr("material.liquidGlass")
        case .pureLight:
            return L10n.tr("material.pureLight")
        case .deepCharcoal:
            return L10n.tr("material.deepCharcoal")
        }
    }
}

/// Sector card size presets with corresponding radial geometry scale factors.
public enum CardSizePreset: String, Codable, CaseIterable, Sendable {
    case small
    case medium
    case large
    case extraLarge

    public var scaleFactor: CGFloat {
        switch self {
        case .small:
            return 0.85
        case .medium:
            return 1.00
        case .large:
            return 1.15
        case .extraLarge:
            return 1.30
        }
    }

    public var localizedTitle: String {
        switch self {
        case .small:
            return L10n.tr("size.small")
        case .medium:
            return L10n.tr("size.medium")
        case .large:
            return L10n.tr("size.large")
        case .extraLarge:
            return L10n.tr("size.extraLarge")
        }
    }
}

/// Global user preferences covering trigger thresholds, surface materials, geometry options, and haptics.
public struct AppPreferences: Codable, Equatable, Sendable {
    public static let holdThresholdRange: ClosedRange<Int> = 100...300
    public static let holdThresholdStep: Int = 20
    public static let animationSpeedRange: ClosedRange<Double> = 0.5...2.0

    public var holdModifier: HoldModifierKey
    public var holdThresholdMilliseconds: Int {
        didSet {
            let clamped = Self.clampHoldThreshold(holdThresholdMilliseconds)
            if holdThresholdMilliseconds != clamped {
                holdThresholdMilliseconds = clamped
            }
        }
    }
    public var toggleShortcut: KeyShortcut
    public var surfaceMaterial: SurfaceMaterial
    public var cardSize: CardSizePreset
    public var anchorRingAtScreenCenter: Bool
    public var keepIconsAndLettersUpright: Bool
    public var showRunningAppIndicator: Bool
    public var animationSpeedMultiplier: Double {
        didSet {
            let clamped = Self.clampAnimationSpeed(animationSpeedMultiplier)
            if animationSpeedMultiplier != clamped {
                animationSpeedMultiplier = clamped
            }
        }
    }
    public var enableHapticFeedback: Bool
    public var hasCompletedOnboarding: Bool

    public init(
        holdModifier: HoldModifierKey = .option,
        holdThresholdMilliseconds: Int = 180,
        toggleShortcut: KeyShortcut = .defaultOptionSpace,
        surfaceMaterial: SurfaceMaterial = .translucentGlass,
        cardSize: CardSizePreset = .medium,
        anchorRingAtScreenCenter: Bool = false,
        keepIconsAndLettersUpright: Bool = false,
        showRunningAppIndicator: Bool = true,
        animationSpeedMultiplier: Double = 1.0,
        enableHapticFeedback: Bool = true,
        hasCompletedOnboarding: Bool = false
    ) {
        self.holdModifier = holdModifier
        self.holdThresholdMilliseconds = Self.clampHoldThreshold(holdThresholdMilliseconds)
        self.toggleShortcut = toggleShortcut
        self.surfaceMaterial = surfaceMaterial
        self.cardSize = cardSize
        self.anchorRingAtScreenCenter = anchorRingAtScreenCenter
        self.keepIconsAndLettersUpright = keepIconsAndLettersUpright
        self.showRunningAppIndicator = showRunningAppIndicator
        self.animationSpeedMultiplier = Self.clampAnimationSpeed(animationSpeedMultiplier)
        self.enableHapticFeedback = enableHapticFeedback
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    private enum CodingKeys: String, CodingKey {
        case holdModifier
        case holdThresholdMilliseconds
        case toggleShortcut
        case surfaceMaterial
        case cardSize
        case anchorRingAtScreenCenter
        case keepIconsAndLettersUpright
        case showRunningAppIndicator
        case animationSpeedMultiplier
        case enableHapticFeedback
        case hasCompletedOnboarding
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            holdModifier: try container.decodeIfPresent(HoldModifierKey.self, forKey: .holdModifier) ?? .option,
            holdThresholdMilliseconds: try container.decodeIfPresent(Int.self, forKey: .holdThresholdMilliseconds) ?? 180,
            toggleShortcut: try container.decodeIfPresent(KeyShortcut.self, forKey: .toggleShortcut) ?? .defaultOptionSpace,
            surfaceMaterial: try container.decodeIfPresent(SurfaceMaterial.self, forKey: .surfaceMaterial) ?? .translucentGlass,
            cardSize: try container.decodeIfPresent(CardSizePreset.self, forKey: .cardSize) ?? .medium,
            anchorRingAtScreenCenter: try container.decodeIfPresent(Bool.self, forKey: .anchorRingAtScreenCenter) ?? false,
            keepIconsAndLettersUpright: try container.decodeIfPresent(Bool.self, forKey: .keepIconsAndLettersUpright) ?? false,
            showRunningAppIndicator: try container.decodeIfPresent(Bool.self, forKey: .showRunningAppIndicator) ?? true,
            animationSpeedMultiplier: try container.decodeIfPresent(Double.self, forKey: .animationSpeedMultiplier) ?? 1.0,
            enableHapticFeedback: try container.decodeIfPresent(Bool.self, forKey: .enableHapticFeedback) ?? true,
            hasCompletedOnboarding: try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        )
    }

    private static func clampHoldThreshold(_ value: Int) -> Int {
        min(max(value, holdThresholdRange.lowerBound), holdThresholdRange.upperBound)
    }

    private static func clampAnimationSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, animationSpeedRange.lowerBound), animationSpeedRange.upperBound)
    }
}
