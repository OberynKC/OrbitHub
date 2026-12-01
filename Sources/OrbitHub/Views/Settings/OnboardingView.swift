import AppKit
import SwiftUI

// MARK: - Onboarding Window Controller

/// First-launch welcome window. Closing it in any way marks onboarding as completed.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let triggerService: GlobalTriggerService
    private let onClose: () -> Void

    init(
        editor: SlotEditorViewModel,
        triggerService: GlobalTriggerService,
        launchAtLogin: LaunchAtLoginService,
        onOpenSettings: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.triggerService = triggerService
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 540),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("onboarding.window_title")
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed

        super.init(window: window)

        let hostingView = NSHostingView(rootView: OnboardingView(
            editor: editor,
            triggerService: triggerService,
            launchAtLogin: launchAtLogin,
            onOpenSettings: { [weak self] in
                onOpenSettings()
                self?.close()
            },
            onFinish: { [weak self] in
                self?.close()
            }
        ))
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 580, height: 540))
        window.center()
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func refreshLocalization() {
        window?.title = L10n.tr("onboarding.window_title")
    }

    func present() {
        refreshLocalization()
        triggerService.refreshAccessibilityTrust()
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

// MARK: - Onboarding Content

private enum OnboardingStep: Int, CaseIterable {
    case welcome
    case permission
    case ready
}

/// Three short pages: what OrbitHub does, Accessibility authorization, and final options.
struct OnboardingView: View {
    let editor: SlotEditorViewModel
    let triggerService: GlobalTriggerService
    let launchAtLogin: LaunchAtLoginService
    let onOpenSettings: () -> Void
    let onFinish: () -> Void

    // Stored as `State` directly: the `@State` attribute is a macro whose plugin ships only with Xcode.
    private let stepState = State(initialValue: OnboardingStep.welcome)

    private var step: OnboardingStep { stepState.wrappedValue }

    var body: some View {
        let localization = AppLocalization.shared
        let _ = localization.revision

        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome:
                    welcomePage
                case .permission:
                    permissionPage
                case .ready:
                    readyPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 36)
            .padding(.top, 24)
            .transition(.opacity)

            Divider()

            footer
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 20)
        }
        .environment(\.locale, localization.resolved.locale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: step)
    }

    // MARK: Pages

    private var welcomePage: some View {
        VStack(spacing: 18) {
            OnboardingBadge(systemImage: "circle.hexagongrid.fill", tint: .accentColor)

            VStack(spacing: 6) {
                Text(L10n.tr("onboarding.welcome.title"))
                    .font(.title.weight(.semibold))
                Text(L10n.tr("onboarding.welcome.subtitle"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 14) {
                if let holdTitle {
                    OnboardingFeatureRow(
                        systemImage: "hand.point.up.left",
                        title: holdTitle,
                        detail: L10n.tr("onboarding.feature.hold.detail")
                    )
                }
                if let shortcutTitle {
                    OnboardingFeatureRow(
                        systemImage: "keyboard",
                        title: shortcutTitle,
                        detail: L10n.tr("onboarding.feature.shortcut.detail")
                    )
                }
                OnboardingFeatureRow(
                    systemImage: "scope",
                    title: L10n.tr("onboarding.feature.center.title"),
                    detail: L10n.tr("onboarding.feature.center.detail")
                )
            }
            .padding(.top, 4)
        }
    }

    private var permissionPage: some View {
        VStack(spacing: 18) {
            OnboardingBadge(systemImage: "lock.shield.fill", tint: .orange)

            VStack(spacing: 6) {
                Text(L10n.tr("onboarding.permission.title"))
                    .font(.title2.weight(.semibold))
                Text(L10n.tr("onboarding.permission.subtitle"))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            AccessibilityStatusRow(triggerService: triggerService)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("onboarding.permission.step1"))
                Text(L10n.tr("onboarding.permission.step2"))
                Text(L10n.tr("onboarding.permission.step3"))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var readyPage: some View {
        VStack(spacing: 18) {
            OnboardingBadge(systemImage: "checkmark.circle.fill", tint: .green)

            VStack(spacing: 6) {
                Text(L10n.tr("onboarding.ready.title"))
                    .font(.title2.weight(.semibold))
                Text(L10n.tr("onboarding.ready.subtitle_format", editor.slots.count))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                LaunchAtLoginToggle(service: launchAtLogin)
                Divider()
                HStack {
                    Text(L10n.tr("onboarding.ready.customize"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("menu.settings")) {
                        onOpenSettings()
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.self) { candidate in
                    Circle()
                        .fill(candidate == step ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.tr("onboarding.page_format", step.rawValue + 1, OnboardingStep.allCases.count))

            Spacer()

            if step != .welcome {
                Button(L10n.tr("onboarding.back")) {
                    move(by: -1)
                }
            }

            if step == .ready {
                Button(L10n.tr("onboarding.finish")) {
                    onFinish()
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button(nextTitle) {
                    move(by: 1)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Helpers

    private var nextTitle: String {
        if step == .permission && !triggerService.isAccessibilityTrusted {
            return L10n.tr("onboarding.later")
        }
        return L10n.tr("onboarding.next")
    }

    private var holdTitle: String? {
        let modifier = editor.preferences.holdModifier
        guard modifier != .disabled else { return nil }
        return L10n.tr("onboarding.feature.hold.title_format", modifier.localizedTitle)
    }

    private var shortcutTitle: String? {
        let shortcut = editor.preferences.toggleShortcut
        guard shortcut.isEnabled else { return nil }
        return L10n.tr("onboarding.feature.shortcut.title_format", shortcut.displayString)
    }

    private func move(by delta: Int) {
        guard let next = OnboardingStep(rawValue: step.rawValue + delta) else { return }
        stepState.wrappedValue = next
        if next == .permission {
            triggerService.refreshAccessibilityTrust()
        }
        if next == .ready {
            launchAtLogin.refresh()
        }
    }
}

// MARK: - Building Blocks

private struct OnboardingBadge: View {
    let systemImage: String
    let tint: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 34, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 72, height: 72)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(tint.opacity(0.14))
            )
            .accessibilityHidden(true)
    }
}

private struct OnboardingFeatureRow: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
