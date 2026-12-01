import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Slot Composer

/// Two-column slot composer (`DESIGN.md` §2.5): live ring preview on the left, reorderable slot list on the right.
/// Finder items can be dropped anywhere on the composer (appended) or between list rows (inserted there).
struct SlotComposerView: View {
    let editor: SlotEditorViewModel

    // Stored as `State` directly: the `@State` attribute is a macro whose plugin ships only with Xcode.
    private let isDropTargetedState = State(initialValue: false)

    var body: some View {
        HStack(spacing: 0) {
            RingPreviewPane(editor: editor)
                .frame(minWidth: 340, idealWidth: 400, maxWidth: 480)
                .padding(16)

            Divider()

            slotListColumn
                .frame(minWidth: 400, maxWidth: .infinity)
        }
        .onDrop(of: [.fileURL], isTargeted: isDropTargetedState.projectedValue) { providers in
            addDroppedItems(providers, at: nil)
            return true
        }
        .overlay {
            if isDropTargetedState.wrappedValue {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .sheet(item: sheetDraftBinding, onDismiss: {
            editor.cancelEditing()
        }) { _ in
            SlotEditorSheet(editor: editor)
        }
    }

    // MARK: List Column

    private var slotListColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            listHeader
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            List(selection: selectionBinding) {
                ForEach(Array(editor.slots.enumerated()), id: \.element.id) { index, slot in
                    SlotRowView(
                        index: index,
                        slot: slot,
                        isRunning: editor.previewModel.isRunning(slot)
                    )
                    .tag(slot.id)
                }
                .onMove { source, destination in
                    editor.moveSlots(fromOffsets: source, toOffset: destination)
                }
                .onInsert(of: [.fileURL]) { index, providers in
                    addDroppedItems(providers, at: index)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: UUID.self) { ids in
                contextMenuItems(for: ids)
            } primaryAction: { ids in
                if let id = ids.first {
                    editor.beginEditing(slotID: id)
                }
            }

            listFooter
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
    }

    private var listHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("composer.list.title"))
                    .font(.headline)
                Text(L10n.tr("composer.list.count_format", editor.slots.count, LaunchSlot.maxSlotCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            Button {
                editor.chooseItemsToAdd()
            } label: {
                Label(L10n.tr("composer.add_items"), systemImage: "plus")
            }
            .disabled(!editor.canAddSlot)
            .help(L10n.tr("composer.add_items.help"))

            Button {
                editor.beginNewURLSlot()
            } label: {
                Label(L10n.tr("composer.new_url"), systemImage: "link")
            }
            .disabled(!editor.canAddSlot)
        }
    }

    private var listFooter: some View {
        HStack(spacing: 8) {
            Text(editor.statusMessage ?? L10n.tr("composer.list.hint"))
                .font(.caption)
                .foregroundStyle(editor.statusMessage == nil ? Color.secondary : Color.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            if let selected = editor.selectedSlot {
                Button {
                    editor.moveSlot(id: selected.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(editor.slots.first?.id == selected.id)
                .help(L10n.tr("composer.move_up"))

                Button {
                    editor.moveSlot(id: selected.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(editor.slots.last?.id == selected.id)
                .help(L10n.tr("composer.move_down"))

                Button(L10n.tr("composer.edit")) {
                    editor.beginEditing(slotID: selected.id)
                }

                Button(L10n.tr("composer.remove")) {
                    editor.removeSlot(id: selected.id)
                }
                .disabled(!editor.canRemoveSlot)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private func contextMenuItems(for ids: Set<UUID>) -> some View {
        if let id = ids.first, ids.count == 1 {
            Button(L10n.tr("composer.edit")) {
                editor.beginEditing(slotID: id)
            }
            Button(L10n.tr("ring.menu.replace_target")) {
                editor.chooseReplacementTarget(forSlotID: id)
            }
            Divider()
            Button(L10n.tr("composer.move_up")) {
                editor.moveSlot(id: id, by: -1)
            }
            .disabled(editor.slots.first?.id == id)
            Button(L10n.tr("composer.move_down")) {
                editor.moveSlot(id: id, by: 1)
            }
            .disabled(editor.slots.last?.id == id)
            Divider()
            Button(L10n.tr("composer.remove")) {
                editor.removeSlot(id: id)
            }
            .disabled(!editor.canRemoveSlot)
        } else if ids.isEmpty {
            Button(L10n.tr("composer.add_items")) {
                editor.chooseItemsToAdd()
            }
            .disabled(!editor.canAddSlot)
            Button(L10n.tr("composer.new_url")) {
                editor.beginNewURLSlot()
            }
            .disabled(!editor.canAddSlot)
        }
    }

    // MARK: Bindings & Drops

    private var selectionBinding: Binding<UUID?> {
        Binding(
            get: { editor.selectedSlotID },
            set: { editor.selectedSlotID = $0 }
        )
    }

    private var sheetDraftBinding: Binding<SlotDraft?> {
        Binding(
            get: { editor.editingDraft },
            set: { editor.editingDraft = $0 }
        )
    }

    private func addDroppedItems(_ providers: [NSItemProvider], at index: Int?) {
        let model = editor
        Task { @MainActor in
            let urls = await FileURLProviderLoader.loadFileURLs(from: providers)
            guard !urls.isEmpty else { return }
            model.addSlots(fromFileURLs: urls, at: index)
        }
    }
}

// MARK: - Slot Row

/// One list row: slot number, icon, name, target, and shortcut letter.
struct SlotRowView: View {
    let index: Int
    let slot: LaunchSlot
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.secondary.opacity(0.16)))

            let icon = IconResolver.shared.icon(for: slot, pointSize: 28)
            Image(nsImage: icon)
                .renderingMode(icon.isTemplate ? .template : .original)
                .resizable()
                .interpolation(.high)
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(slot.displayName)
                        .lineLimit(1)
                    if isRunning {
                        Circle()
                            .fill(Color.green.opacity(0.85))
                            .frame(width: 6, height: 6)
                            .help(L10n.tr("composer.row.running"))
                    }
                }
                Text(targetDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Text(slot.effectiveShortcutLetter)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
                )
                .help(L10n.tr("composer.row.letter_help"))
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var targetDescription: String {
        switch slot.target {
        case .application(let path, _):
            return "\(slot.target.kind.localizedTitle)  \((path as NSString).abbreviatingWithTildeInPath)"
        case .fileSystem(let path, _):
            return "\(slot.target.kind.localizedTitle)  \((path as NSString).abbreviatingWithTildeInPath)"
        case .url(let urlString):
            return "\(slot.target.kind.localizedTitle)  \(urlString)"
        }
    }
}

// MARK: - Live Ring Preview

/// The real ring (current material, size, upright option, running dots).
/// Clicking a card selects its row; selecting a row highlights its card.
struct RingPreviewPane: View {
    let editor: SlotEditorViewModel

    var body: some View {
        GeometryReader { proxy in
            RadialRingView(viewModel: editor.previewModel, enablesSwiftUIFileDrop: false)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .onAppear {
                    editor.fitPreview(in: proxy.size)
                    editor.showPreviewRing()
                }
                .onChange(of: proxy.size) { _, newSize in
                    editor.fitPreview(in: newSize)
                }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.20),
                        Color.purple.opacity(0.10),
                        Color(nsColor: .controlBackgroundColor)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .accessibilityLabel(L10n.tr("composer.preview.accessibility_label"))
    }
}

// MARK: - Slot Editor Sheet

/// Edits one slot: target (app / folder or file / URL), display name, shortcut letter, and icon style.
struct SlotEditorSheet: View {
    let editor: SlotEditorViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let draft = editor.editingDraft ?? SlotDraft.newCustomURL()
        let issue = draft.validationIssue

        VStack(spacing: 0) {
            header(for: draft)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 6)

            Form {
                targetSection(for: draft)
                displaySection(for: draft)
                iconSection(for: draft)
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                if let issue {
                    Label(issue.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button(L10n.tr("common.cancel"), role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(draft.isNew ? L10n.tr("editor.add") : L10n.tr("editor.save")) {
                    if editor.commitEditing() {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(issue != nil)
            }
            .padding(16)
        }
        .frame(width: 560, height: 660)
        .alert(L10n.tr("settings.alert.title"), isPresented: alertBinding) {
            Button(L10n.tr("common.ok")) {
                editor.alertMessage = nil
            }
        } message: {
            Text(editor.alertMessage ?? "")
        }
    }

    // MARK: Sections

    private func header(for draft: SlotDraft) -> some View {
        let preview = draft.previewSlot
        let material = editor.preferences.surfaceMaterial.effectiveMaterial == .liquidGlass
            ? SurfaceMaterial.translucentGlass
            : editor.preferences.surfaceMaterial

        return HStack(spacing: 16) {
            SectorCardView(
                slot: preview,
                layout: RingLayout(slotCount: 1, cardScale: 0.5),
                material: material,
                isSelected: false,
                showsRunningIndicator: false,
                contentRotation: .zero
            )
            .frame(width: 76, height: 76)

            VStack(alignment: .leading, spacing: 4) {
                Text(draft.isNew ? L10n.tr("editor.title.new") : L10n.tr("editor.title.edit"))
                    .font(.title3.weight(.semibold))
                Text(preview.displayName.isEmpty ? L10n.tr("editor.untitled") : preview.displayName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func targetSection(for draft: SlotDraft) -> some View {
        Section(L10n.tr("editor.section.target")) {
            Picker(L10n.tr("editor.target_kind"), selection: draftBinding.kind) {
                ForEach(LaunchTargetKind.allCases, id: \.self) { kind in
                    Text(kind.localizedTitle).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            switch draft.kind {
            case .application:
                LabeledContent(L10n.tr("editor.application")) {
                    pathChooser(path: draft.applicationPath, placeholder: L10n.tr("editor.not_chosen"))
                }
            case .fileSystem:
                LabeledContent(L10n.tr("editor.location")) {
                    pathChooser(path: draft.fileSystemPath, placeholder: L10n.tr("editor.not_chosen"))
                }
            case .url:
                TextField(
                    L10n.tr("editor.url"),
                    text: draftBinding.urlString,
                    prompt: Text(L10n.tr("editor.url.placeholder"))
                )
                .textContentType(.URL)
                .autocorrectionDisabled()

                if let note = urlNote(for: draft.urlString) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func displaySection(for draft: SlotDraft) -> some View {
        Section(L10n.tr("editor.section.display")) {
            TextField(
                L10n.tr("editor.display_name"),
                text: draftBinding.displayName,
                prompt: Text(draft.suggestedDisplayName)
            )

            VStack(alignment: .leading, spacing: 4) {
                TextField(
                    L10n.tr("editor.shortcut_letter"),
                    text: letterBinding,
                    prompt: Text(automaticLetter(for: draft))
                )
                Text(L10n.tr("editor.shortcut_letter.help"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func iconSection(for draft: SlotDraft) -> some View {
        Section(L10n.tr("editor.section.icon")) {
            Picker(L10n.tr("editor.icon_style"), selection: draftBinding.iconMode) {
                ForEach(SlotDraft.IconMode.allCases, id: \.self) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch draft.iconMode {
            case .automatic:
                Text(automaticIconDescription(for: draft.kind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .sfSymbol:
                SymbolGridPicker(selection: draftBinding.symbolName)
                TextField(
                    L10n.tr("editor.symbol_name"),
                    text: draftBinding.symbolName,
                    prompt: Text("star.fill")
                )
                .autocorrectionDisabled()
            case .customImage:
                LabeledContent(L10n.tr("editor.image")) {
                    HStack(spacing: 8) {
                        Text(draft.customImagePath.isEmpty
                             ? L10n.tr("editor.not_chosen")
                             : (draft.customImagePath as NSString).lastPathComponent)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(L10n.tr("editor.choose_image")) {
                            editor.chooseCustomImageForDraft()
                        }
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func pathChooser(path: String, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(path.isEmpty ? placeholder : (path as NSString).abbreviatingWithTildeInPath)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            Button(L10n.tr("editor.choose")) {
                editor.chooseTargetForDraft()
            }
        }
    }

    /// Explains how the typed URL will be saved and which app will open it.
    private func urlNote(for rawValue: String) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let normalized = URLInputNormalizer.normalize(trimmed) else { return nil }
        var notes: [String] = []
        if normalized != trimmed {
            notes.append(L10n.tr("editor.url.saved_as_format", normalized))
        }
        if let url = URL(string: normalized), let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
            let appName = FileManager.default.displayName(atPath: appURL.path)
            let trimmedName = appName.lowercased().hasSuffix(".app") ? String(appName.dropLast(4)) : appName
            notes.append(L10n.tr("editor.url.opens_with_format", trimmedName))
        }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    private func automaticLetter(for draft: SlotDraft) -> String {
        var preview = draft.previewSlot
        preview.customShortcutLetter = nil
        return preview.effectiveShortcutLetter
    }

    private func automaticIconDescription(for kind: LaunchTargetKind) -> String {
        switch kind {
        case .application:
            return L10n.tr("editor.icon.automatic.application")
        case .fileSystem:
            return L10n.tr("editor.icon.automatic.file")
        case .url:
            return L10n.tr("editor.icon.automatic.url")
        }
    }

    private var draftBinding: Binding<SlotDraft> {
        Binding(
            get: { editor.editingDraft ?? SlotDraft.newCustomURL() },
            set: { newValue in
                // Text fields and pickers can emit delayed writes while the sheet is being dismissed. Once the
                // sheet item is nil, ignore them so they cannot resurrect the fallback draft as a blank new sheet.
                guard editor.editingDraft != nil else { return }
                editor.editingDraft = newValue
            }
        )
    }

    /// Keeps the shortcut letter to the last typed character, so typing a new letter replaces the old one.
    private var letterBinding: Binding<String> {
        Binding(
            get: { editor.editingDraft?.customLetter ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                editor.editingDraft?.customLetter = trimmed.isEmpty ? "" : String(trimmed.suffix(1)).uppercased()
            }
        )
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { editor.alertMessage != nil },
            set: { if !$0 { editor.alertMessage = nil } }
        )
    }
}

// MARK: - SF Symbol Picker

/// Grid of curated SF Symbols for slot icons.
struct SymbolGridPicker: View {
    let selection: Binding<String>

    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 6), count: 10)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(SFSymbolCatalog.availableNames, id: \.self) { name in
                    let isSelected = selection.wrappedValue == name
                    Button {
                        selection.wrappedValue = name
                    } label: {
                        Image(systemName: name)
                            .font(.system(size: 15))
                            .frame(width: 32, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(name)
                }
            }
            .padding(4)
        }
        .frame(height: 156)
    }
}

// MARK: - Drop Loading

/// Loads Finder file URLs from drag-and-drop item providers.
enum FileURLProviderLoader {
    @MainActor
    static func loadFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    continuation.resume(returning: url?.isFileURL == true ? url : nil)
                }
            }
            if let url {
                urls.append(url)
            }
        }
        return urls
    }
}
