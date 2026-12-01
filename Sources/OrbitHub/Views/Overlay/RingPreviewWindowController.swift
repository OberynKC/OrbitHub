import AppKit
import SwiftUI

/// Transparent window that renders the radial ring over the desktop for checking geometry, materials, and effects.
/// Preview changes stay local to the window; nothing is launched, quit, or shared from here.
@MainActor
final class RingPreviewWindowController: NSWindowController, NSWindowDelegate {
    private let viewModel: RadialRingViewModel

    init(slotStore: SlotStore, launchExecutor: LaunchExecutor) {
        let model = RadialRingViewModel(
            slots: slotStore.slots,
            preferences: slotStore.preferences,
            launchExecutor: launchExecutor
        )
        viewModel = model

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 860),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("preview.title")
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 640)
        let hostingView = NSHostingView(rootView: RingPreviewView(
            viewModel: model,
            sourceSlots: slotStore.slots,
            initialPreferences: slotStore.preferences
        ))
        // The window keeps its own frame; SwiftUI content adapts to it instead of resizing the window.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 760, height: 860))
        window.center()

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func refreshLocalization() {
        window?.title = L10n.tr("preview.title")
    }

    func present() {
        refreshLocalization()
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        viewModel.replay()
    }
}

// MARK: - Preview Content

struct RingPreviewView: View {
    let viewModel: RadialRingViewModel
    let sourceSlots: [LaunchSlot]

    // Stored as `State` directly: the `@State` attribute is a macro whose plugin ships only with Xcode.
    private let preferencesState: State<AppPreferences>
    private let slotCountState: State<Int>
    private let ringAreaState = State(initialValue: CGSize.zero)

    init(viewModel: RadialRingViewModel, sourceSlots: [LaunchSlot], initialPreferences: AppPreferences) {
        self.viewModel = viewModel
        self.sourceSlots = sourceSlots
        preferencesState = State(initialValue: initialPreferences)
        slotCountState = State(initialValue: min(max(sourceSlots.count, LaunchSlot.minSlotCount), LaunchSlot.maxSlotCount))
    }

    private var preferences: AppPreferences { preferencesState.wrappedValue }
    private var preferencesBinding: Binding<AppPreferences> { preferencesState.projectedValue }
    private var slotCount: Int { slotCountState.wrappedValue }

    var body: some View {
        let localization = AppLocalization.shared
        let languageRevision = localization.revision

        VStack(spacing: 0) {
            GeometryReader { proxy in
                RadialRingView(viewModel: viewModel)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .onAppear { fitRing(in: proxy.size) }
                    .onChange(of: proxy.size) { _, newSize in fitRing(in: newSize) }
            }
            controlBar
                .id(languageRevision)
                .padding(12)
        }
        .environment(\.locale, localization.resolved.locale)
        .onChange(of: preferences) { _, newValue in
            viewModel.update(slots: previewSlots, preferences: newValue)
            fitRing(in: ringAreaState.wrappedValue)
        }
        .onChange(of: slotCount) { _, _ in
            viewModel.update(slots: previewSlots, preferences: preferences)
            fitRing(in: ringAreaState.wrappedValue)
            viewModel.replay()
        }
        .onChange(of: languageRevision) { _, _ in
            viewModel.update(slots: previewSlots, preferences: preferences)
        }
    }

    /// Scales the ring geometry (not the view) so the whole panel fits the area above the control bar.
    private func fitRing(in area: CGSize) {
        ringAreaState.wrappedValue = area
        guard area.width > 0, area.height > 0 else { return }
        let fullSide = RingLayout(slotCount: viewModel.slots.count, cardSize: preferences.cardSize).panelSide
        viewModel.setViewportScale(min(area.width, area.height) / fullSide)
    }

    /// The configured slots, trimmed or padded with sample web links to reach the chosen count.
    private var previewSlots: [LaunchSlot] {
        var result = Array(sourceSlots.prefix(slotCount))
        var sampleNumber = 1
        while result.count < slotCount {
            result.append(LaunchSlot(
                id: Self.sampleSlotID(sampleNumber),
                displayName: L10n.tr("preview.sample_slot_format", sampleNumber),
                target: .url(urlString: "https://example.com/\(sampleNumber)")
            ))
            sampleNumber += 1
        }
        return result
    }

    /// Stable IDs keep sample cards from re-animating when unrelated preview settings change.
    private static func sampleSlotID(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "0B17A0B0-0000-4000-8000-%012d", number)) ?? UUID()
    }

    private var controlBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Picker(L10n.tr("preview.material"), selection: preferencesBinding.surfaceMaterial) {
                    ForEach(SurfaceMaterial.allCases.filter(\.isSupportedOnCurrentOS), id: \.self) { material in
                        Text(material.localizedTitle).tag(material)
                    }
                }
                .frame(maxWidth: 260)

                Picker(L10n.tr("preview.size"), selection: preferencesBinding.cardSize) {
                    ForEach(CardSizePreset.allCases, id: \.self) { size in
                        Text(size.localizedTitle).tag(size)
                    }
                }
                .frame(maxWidth: 200)

                Stepper(
                    L10n.tr("preview.slot_count_format", slotCount),
                    value: slotCountState.projectedValue,
                    in: LaunchSlot.minSlotCount...LaunchSlot.maxSlotCount
                )
            }

            HStack(spacing: 14) {
                Toggle(L10n.tr("preview.upright"), isOn: preferencesBinding.keepIconsAndLettersUpright)
                Toggle(L10n.tr("preview.running_indicator"), isOn: preferencesBinding.showRunningAppIndicator)
                Toggle(L10n.tr("preview.haptics"), isOn: preferencesBinding.enableHapticFeedback)

                HStack(spacing: 6) {
                    Text(L10n.tr("preview.speed_format", preferences.animationSpeedMultiplier))
                        .monospacedDigit()
                        .frame(minWidth: 96, alignment: .leading)
                    Slider(value: preferencesBinding.animationSpeedMultiplier, in: AppPreferences.animationSpeedRange, step: 0.1)
                        .frame(width: 120)
                }

                Spacer(minLength: 0)

                Button(L10n.tr("preview.replay")) {
                    viewModel.replay()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }

            Text(L10n.tr("preview.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
