import CoreGraphics
import Foundation
import Observation
import os

/// Concrete UI languages bundled with OrbitHub.
public enum ResolvedAppLanguage: String, CaseIterable, Equatable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    public var localeIdentifier: String { rawValue }
    public var locale: Locale { Locale(identifier: rawValue) }

    /// Native display name shown inside the language selector so users can always recognize their language.
    public var nativeDisplayName: String {
        switch self {
        case .simplifiedChinese:
            return L10n.tr("general.language.zh_hans", localeIdentifier: "zh-Hans")
        case .english:
            return L10n.tr("general.language.en", localeIdentifier: "en")
        }
    }
}

/// User-selectable interface language preference.
///
/// `.system` resolves to Simplified Chinese only when the macOS primary system language is Simplified Chinese;
/// every other system language resolves to English.
public enum AppLanguage: String, Codable, CaseIterable, Equatable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    public func resolved(
        preferredLanguages: [String] = L10n.systemPreferredLanguages()
    ) -> ResolvedAppLanguage {
        switch self {
        case .simplifiedChinese:
            return .simplifiedChinese
        case .english:
            return .english
        case .system:
            return Self.resolvedSystemLanguage(from: preferredLanguages)
        }
    }

    public static func resolvedSystemLanguage(from preferredLanguages: [String]) -> ResolvedAppLanguage {
        guard let primary = preferredLanguages.first else {
            return .english
        }
        return isSimplifiedChinese(languageTag: primary) ? .simplifiedChinese : .english
    }

    /// Returns `true` strictly for Simplified Chinese BCP-47 / Apple language tags (`zh-Hans*`, `zh-CN`, `zh-SG`).
    public static func isSimplifiedChinese(languageTag: String) -> Bool {
        let normalized = languageTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        let parts = normalized.split(separator: "-")
        guard parts.first == "zh" else { return false }
        if parts.contains("hans") {
            return true
        }
        if parts.contains("hant") {
            return false
        }
        return parts.contains("cn") || parts.contains("sg")
    }
}

/// Centralized localization lookup supporting SPM tests, `swift run`, assembled `.app` bundles, and live language switching.
public enum L10n {
    private struct LanguageState: Sendable {
        var preference: AppLanguage
        var resolved: ResolvedAppLanguage
    }

    private static let resourceBundleName = "OrbitHub_OrbitHub.bundle"

    public static let bundle: Bundle = {
        if let resourceURL = Bundle.main.resourceURL?.appendingPathComponent(resourceBundleName),
           let appResourceBundle = Bundle(url: resourceURL) {
            return appResourceBundle
        }
        let siblingURL = Bundle.main.bundleURL.appendingPathComponent(resourceBundleName)
        if let siblingBundle = Bundle(url: siblingURL) {
            return siblingBundle
        }
        return Bundle.module
    }()

    private static let stringTables: [String: [String: String]] = {
        var tables: [String: [String: String]] = [:]
        for language in ResolvedAppLanguage.allCases {
            let id = language.localeIdentifier
            if let table = loadStringTable(for: id) {
                tables[id] = table
            }
        }
        return tables
    }()

    private static let languageLock = OSAllocatedUnfairLock<LanguageState>(
        initialState: LanguageState(preference: .system, resolved: AppLanguage.system.resolved())
    )

    /// Reads the macOS global preferred languages (unaffected by this app's own `AppleLanguages` override).
    public static func systemPreferredLanguages() -> [String] {
        if let globalDomain = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain),
           let languages = globalDomain["AppleLanguages"] as? [String],
           !languages.isEmpty {
            return languages
        }
        return Locale.preferredLanguages
    }

    public static var currentLanguage: AppLanguage {
        languageLock.withLock { $0.preference }
    }

    public static var resolvedLanguage: ResolvedAppLanguage {
        languageLock.withLock { $0.resolved }
    }

    public static func setCurrentLanguage(_ language: AppLanguage) {
        let resolved = language.resolved()
        languageLock.withLock { state in
            state.preference = language
            state.resolved = resolved
        }
    }

    /// Resolves a localized string key from `Localizable.strings`, optionally pinned to a specific locale (`"en"`, `"zh-Hans"`).
    public static func tr(_ key: String, localeIdentifier: String? = nil, _ arguments: CVarArg...) -> String {
        let effectiveLocale = localeIdentifier ?? resolvedLanguage.localeIdentifier
        let format: String
        if let table = stringTables[effectiveLocale] ?? loadStringTable(for: effectiveLocale),
           let localized = table[key] {
            format = localized
        } else {
            let targetBundle = resolveLocalizedBundle(for: effectiveLocale)
            format = targetBundle.localizedString(forKey: key, value: key, table: "Localizable")
        }
        guard !arguments.isEmpty else {
            return format
        }
        return String(format: format, locale: Locale(identifier: effectiveLocale), arguments: arguments)
    }

    private static func loadStringTable(for localeIdentifier: String) -> [String: String]? {
        let directory = "\(localeIdentifier).lproj"
        let candidates: [String?] = [
            bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: directory),
            Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: directory),
            bundle.resourceURL?.appendingPathComponent(directory).appendingPathComponent("Localizable.strings").path,
            bundle.bundleURL.appendingPathComponent(directory).appendingPathComponent("Localizable.strings").path
        ]
        for case let path? in candidates {
            if let table = NSDictionary(contentsOfFile: path) as? [String: String], !table.isEmpty {
                return table
            }
        }
        return nil
    }

    private static func resolveLocalizedBundle(for localeIdentifier: String) -> Bundle {
        let directory = "\(localeIdentifier).lproj"
        if let stringsPath = bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: directory),
           let localized = Bundle(path: (stringsPath as NSString).deletingLastPathComponent) {
            return localized
        }
        if let lprojPath = bundle.path(forResource: localeIdentifier, ofType: "lproj"),
           let localized = Bundle(path: lprojPath) {
            return localized
        }
        if let mainLprojPath = Bundle.main.path(forResource: localeIdentifier, ofType: "lproj"),
           let localized = Bundle(path: mainLprojPath) {
            return localized
        }
        return bundle
    }
}

/// Main-actor observable bridge that notifies SwiftUI views and AppKit windows immediately when the language changes.
@MainActor
@Observable
public final class AppLocalization {
    public static let shared = AppLocalization()

    public private(set) var preference: AppLanguage
    public private(set) var resolved: ResolvedAppLanguage
    /// Incremented whenever the active language changes so SwiftUI scenes re-evaluate localized strings immediately.
    public private(set) var revision: UInt64 = 0

    public init(initialPreference: AppLanguage = L10n.currentLanguage) {
        self.preference = initialPreference
        self.resolved = initialPreference.resolved()
    }

    /// Applies `language` to `L10n` and updates observable state; optionally syncs app-domain `AppleLanguages`.
    public func apply(
        _ language: AppLanguage,
        persistAppleLanguages: Bool = false,
        userDefaults: UserDefaults = .standard
    ) {
        let nextResolved = language.resolved()
        let changed = preference != language || resolved != nextResolved || L10n.currentLanguage != language

        L10n.setCurrentLanguage(language)
        preference = language
        resolved = nextResolved

        if persistAppleLanguages {
            Self.syncAppleLanguagesDefault(for: language, userDefaults: userDefaults)
        }

        if changed {
            revision &+= 1
        }
    }

    /// Syncs the app-domain `AppleLanguages` override so native AppKit panels match on subsequent launches.
    public static func syncAppleLanguagesDefault(
        for language: AppLanguage,
        userDefaults: UserDefaults = .standard
    ) {
        switch language {
        case .system:
            userDefaults.removeObject(forKey: "AppleLanguages")
        case .simplifiedChinese:
            userDefaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .english:
            userDefaults.set(["en"], forKey: "AppleLanguages")
        }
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

    /// Printable label for a virtual key code (ANSI layout), used in menus and the shortcut recorder.
    public static func keyLabel(for keyCode: UInt16) -> String {
        keyLabels[keyCode] ?? "Key(\(keyCode))"
    }

    /// ANSI virtual key codes for letters A–Z, shared with `RingKeyboardParser`.
    static let letterLabels: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K",
        37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U",
        9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z"
    ]

    private static let functionKeyLabels: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"
    ]

    /// Function keys F1–F20, which may be used as a toggle shortcut without a modifier.
    public static let functionKeyCodes: Set<UInt16> = Set(functionKeyLabels.keys)

    private static let keyLabels: [UInt16: String] = {
        var labels: [UInt16: String] = [
            // Digits
            29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
            // Punctuation
            10: "§", 24: "=", 27: "-", 30: "]", 33: "[", 39: "'", 41: ";", 42: "\\", 43: ",", 44: "/",
            47: ".", 50: "`",
            // Keypad
            65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "⌧", 75: "Keypad /", 76: "⌤", 78: "Keypad -",
            81: "Keypad =", 82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4",
            87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
            // Control keys
            49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 117: "⌦", 114: "Help",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        labels.merge(letterLabels) { current, _ in current }
        labels.merge(functionKeyLabels) { current, _ in current }
        return labels
    }()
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
    public var appLanguage: AppLanguage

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
        hasCompletedOnboarding: Bool = false,
        appLanguage: AppLanguage = .system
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
        self.appLanguage = appLanguage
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
        case appLanguage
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
            hasCompletedOnboarding: try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false,
            appLanguage: try container.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        )
    }

    private static func clampHoldThreshold(_ value: Int) -> Int {
        min(max(value, holdThresholdRange.lowerBound), holdThresholdRange.upperBound)
    }

    static func clampAnimationSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, animationSpeedRange.lowerBound), animationSpeedRange.upperBound)
    }
}
