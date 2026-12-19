#if os(iOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// A page the Smart Guides sheet can open on, or push.
enum LiveTVMobileSmartGuidesRoute: Hashable {
    /// The Smart Guide editor: a saved one's identifier, or nil for a new one.
    case editor(String?)
    /// Edit Smart Guides: reorder, delete, open one.
    case editList
    /// Edit Smart Guides already in edit mode (the options' Move): the drag handles are showing.
    case moveList
    /// Set Up My Channels.
    case lineup
}

/// What the Smart Guides sheet does to the guide. `LiveTVPrototypeView` owns the guide and supplies these; the sheet only reads and
/// edits the shared model (`LiveTVPrototypeModel`, `LiveTVLineupState`).
struct LiveTVMobileSmartGuideActions {
    /// The rows (the same `LiveTVFilterList.entries` the tvOS filter list draws), narrowed to `query`.
    var entries: (_ query: String) -> [LiveTVGlassQuickMenuEntry]
    /// My Channels, a Smart Guide or a provider group was chosen: the host applies it and closes the sheet.
    var select: (LiveTVFilterListRow) -> Void
    /// Save from the editor: a new Smart Guide (`editing` nil) or the edit of one. True when it was saved.
    var save: (_ tagIDs: [String], _ name: String?, _ editing: String?) -> Bool
    var delete: (String) -> Void
    /// Apply on Set Up My Channels: saves the lineup and reloads the guide when it changed.
    var applyLineup: () -> Void
}

/// The Smart Guide picker on iPhone and iPad (the tvOS filter list, L1–L6, and its OPTIONS and MOVE): My Channels, the saved Smart
/// Guides with their channel counts and a tick on the one in effect, New Smart Guide, then Edit Smart Guides.
/// Find a Smart Guide narrows the rows. A row's context menu (and swipe actions) offer what the tvOS hold menu offers. A Kids profile
/// has its one list. With Provider Groups (Settings) the provider's groups take the Smart Guides' place.
struct LiveTVMobileSmartGuidesSheet: View {
    let model: LiveTVPrototypeModel
    let lineup: LiveTVLineupState
    let allowsManaging: Bool
    let actions: LiveTVMobileSmartGuideActions

    @State private var path: [LiveTVMobileSmartGuidesRoute]
    @State private var query = ""
    @State private var deleting: LiveTVFavoriteFilter?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    init(
        model: LiveTVPrototypeModel, lineup: LiveTVLineupState, allowsManaging: Bool, start: LiveTVMobileSmartGuidesRoute?,
        actions: LiveTVMobileSmartGuideActions
    ) {
        self.model = model
        self.lineup = lineup
        self.allowsManaging = allowsManaging
        self.actions = actions
        _path = State(initialValue: start.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationDestination(for: LiveTVMobileSmartGuidesRoute.self, destination: destination)
                .background { AppBackground(palette: palette) }
        }
        // Leaving Set Up My Channels without Apply (back, or closing the sheet) drops the draft, as the tvOS Back does.
        .onChange(of: path) { _, path in
            if !path.contains(.lineup) { lineup.discard() }
        }
        .onDisappear { lineup.discard() }
    }

    private var list: some View {
        let entries = actions.entries(query).filter { $0.kind != .searchField }
        // New Smart Guide is never narrowed away: without it the rows are the provider's groups (Settings → Filter channels by).
        let usesSmartGuides = entries.contains { $0.kind == .newFilter }
        return List {
            Section {
                ForEach(entries) { entry in row(entry) }
            }
            // Set Up My Channels is not a row (as on tvOS): it is in My Channels' menu and in Settings > Live TV.
            if allowsManaging, query.isEmpty, usesSmartGuides, !model.favoriteFilterList.isEmpty {
                Section {
                    NavigationLink(value: LiveTVMobileSmartGuidesRoute.editList) {
                        Label("Edit Smart Guides", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("live-tv-smart-guides-edit")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(usesSmartGuides || !allowsManaging ? LocalizedStringKey("Find a Smart Guide") : "Find a Group"))
        .navigationTitle(Text(allowsManaging ? LocalizedStringKey("Smart Guides") : "Kids' Channels"))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("live-tv-close-sheet")
            }
        }
        .confirmationDialog(
            Text(deleteQuestion), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { filter in
            Button("Delete", role: .destructive) { actions.delete(filter.id) }
            Button("Cancel", role: .cancel) {}
        }
        .accessibilityIdentifier("live-tv-smart-guides")
    }

    private var deleteQuestion: String {
        guard let deleting else { return "" }
        return LiveTVGlassFilterHoldMenu.confirmation(name: model.favoriteFilterName(deleting), locale: .current).title ?? ""
    }

    @ViewBuilder
    private func row(_ entry: LiveTVGlassQuickMenuEntry) -> some View {
        let row = LiveTVFilterListRow(entryID: entry.id)
        Button {
            guard let row else { return }
            switch row {
            case .newFilter: path.append(.editor(nil))
            case .setUpMyChannels: path.append(.lineup)
            case .myChannels, .filter, .providerGroup: actions.select(row)
            case .search: break
            }
        } label: {
            LiveTVMobileSmartGuideRowLabel(entry: entry)
        }
        .tint(.primary)
        .accessibilityIdentifier("live-tv-smart-guide-\(entry.id)")
        .accessibilityAddTraits(entry.isSelected ? .isSelected : [])
        .contextMenu {
            if let row { options(row) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if case let .filter(id)? = row {
                // Explicit tints: the app accent is white in dark mode, which would hide the white labels.
                Button("Delete", systemImage: "trash", role: .destructive) {
                    deleting = model.favoriteFilterList.first { $0.id == id }
                }
                .tint(.red)
                Button("Edit", systemImage: "pencil") { path.append(.editor(id)) }
                    .tint(.blue)
            }
        }
    }

    /// The tvOS hold options (O1): Edit, Move and Delete for a Smart Guide; Set Up My Channels for My Channels.
    @ViewBuilder
    private func options(_ row: LiveTVFilterListRow) -> some View {
        ForEach(LiveTVFilterOptions.options(for: row, allowsManaging: allowsManaging), id: \.rawValue) { option in
            Button(role: option == .delete ? .destructive : nil) {
                switch (option, row) {
                case let (.edit, .filter(id)): path.append(.editor(id))
                case (.move, .filter): path.append(.moveList)
                case let (.delete, .filter(id)): deleting = model.favoriteFilterList.first { $0.id == id }
                case (.setUp, _): path.append(.lineup)
                default: break
                }
            } label: {
                Label {
                    Text(option.title)
                } icon: {
                    Image(systemName: option.icon)
                }
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: LiveTVMobileSmartGuidesRoute) -> some View {
        switch route {
        case let .editor(id):
            LiveTVMobileSmartGuideEditor(
                model: model, editingID: id,
                onSave: { actions.save($0, $1, id) },
                onDelete: id.map { id in { actions.delete(id) } })
        case .editList:
            LiveTVMobileEditSmartGuides(model: model, onDelete: actions.delete)
        case .moveList:
            LiveTVMobileEditSmartGuides(model: model, startsEditing: true, onDelete: actions.delete)
        case .lineup:
            LiveTVMobileLineupForm(lineup: lineup, onApply: actions.applyLineup)
        }
    }
}

/// A row of the picker: the glyph for New Smart Guide, the name, its channel count and the tick on the one in effect.
private struct LiveTVMobileSmartGuideRowLabel: View {
    let entry: LiveTVGlassQuickMenuEntry

    var body: some View {
        HStack(spacing: 12) {
            if entry.kind == .newFilter {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.tint)
                    .imageScale(.large)
            }
            Text(verbatim: entry.title)
                .font(entry.kind == .newFilter ? .body : .body.weight(entry.isSelected ? .semibold : .regular))
                .foregroundStyle(entry.kind == .newFilter ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let count = entry.countText(isFocused: true) {
                Text(verbatim: count)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .opacity(entry.isSelected ? 1 : 0)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

/// The Smart Guide editor (the tvOS tag picker): the name, what the guide will hold ("1,204 channels", "Already a Smart Guide", "Pick
/// tags — channels must have them all"), Search tags, then Suggested and the tag sections, each tag with its channel count. Save is on
/// only when the draft can be saved; "…" holds Save as Default and Restore Default; a saved Smart Guide can be deleted. Nothing changes
/// until Save; going back drops the draft.
struct LiveTVMobileSmartGuideEditor: View {
    let model: LiveTVPrototypeModel
    let onSave: (_ tagIDs: [String], _ name: String?) -> Bool
    let onDelete: (() -> Void)?

    @State private var draft: LiveTVGlassTagPickerDraft
    @State private var saveFailed = false
    @State private var query = ""
    @State private var confirmsDelete = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    init(
        model: LiveTVPrototypeModel, editingID: String?, onSave: @escaping ([String], String?) -> Bool, onDelete: (() -> Void)?
    ) {
        self.model = model
        self.onSave = onSave
        self.onDelete = onDelete
        _draft = State(initialValue: LiveTVGlassTagPickerDraft(
            editing: model.favoriteFilterList.first { $0.id == editingID }, defaultTagIDs: model.favoriteFilterDefaultTagIDs))
    }

    var body: some View {
        let check = model.checkFavoriteFilter(tagIDs: draft.tagIDs, name: draft.name, editing: draft.editingID)
        let note = draft.note(
            check: check, matchingCount: draft.tagIDs.isEmpty ? 0 : model.matchingChannelCount(tagIDs: draft.tagIDs),
            saveFailed: saveFailed)
        let canSave = LiveTVGlassTagPickerDraft.canSave(check)
        let sections = model.filterTagSections(query: query, selectedTagIDs: draft.tagIDs)
        Form {
            Section {
                TextField(
                    text: Binding(get: { draft.name }, set: { draft.name = $0; saveFailed = false }),
                    prompt: Text(verbatim: draft.tagIDs.isEmpty ? LiveTVDisplayText.resolve("Name", locale: locale)
                        : LiveTVFilterTagCatalog.name(for: draft.tagIDs))
                ) {
                    Text("Name")
                }
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .accessibilityIdentifier("live-tv-smart-guide-name")
            } footer: {
                Text(note.resource(locale: locale))
                    .monospacedDigit()
                    .foregroundStyle(note == .duplicate || note == .saveFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .accessibilityIdentifier("live-tv-smart-guide-note")
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.tags, id: \.tag.id) { choice in
                        tagRow(choice)
                    }
                } header: {
                    Text(verbatim: section.title)
                }
            }
            if sections.isEmpty, !query.isEmpty {
                Text(verbatim: LiveTVDisplayText.resolve("No tags match “\(query)”", locale: locale))
                    .foregroundStyle(.secondary)
            }
            if onDelete != nil {
                Section {
                    Button("Delete", role: .destructive) { confirmsDelete = true }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("live-tv-smart-guide-delete")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppBackground(palette: palette) }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search tags"))
        .navigationTitle(Text(draft.title))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard canSave else { return }
                    if onSave(draft.tagIDs, draft.name) { dismiss() } else { saveFailed = true }
                }
                .disabled(!canSave)
                .accessibilityIdentifier("live-tv-smart-guide-save")
            }
        }
        .confirmationDialog(
            Text(deleteQuestion), isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                onDelete?()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var deleteQuestion: String {
        guard let id = draft.editingID, let filter = model.favoriteFilterList.first(where: { $0.id == id }) else { return "" }
        return LiveTVGlassFilterHoldMenu.confirmation(name: model.favoriteFilterName(filter), locale: locale).title ?? ""
    }

    private func tagRow(_ choice: LiveTVFilterTagChoice) -> some View {
        let isPicked = draft.isPicked(choice.tag.id)
        return Button {
            saveFailed = false
            draft.toggle(choice.tag.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .imageScale(.large)
                    .accessibilityHidden(true)
                Text(verbatim: choice.tag.title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(verbatim: LiveTVGlassFormatting.shortCount(choice.count))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-smart-guide-tag-\(choice.tag.id)")
    }

    /// "…": Save as Default and Restore Default, each with what it would do under it, off when it would do nothing.
    private var moreMenu: some View {
        Menu {
            ForEach(LiveTVGlassTagMoreMenu.rows(draft: draft, model: model, locale: locale)) { row in
                Button {
                    switch row.kind {
                    case .saveDefault: _ = model.saveFavoriteFilterDefault(tagIDs: draft.tagIDs)
                    case .restoreDefault: draft.replaceTags(model.favoriteFilterDefaultTagIDs)
                    }
                    saveFailed = false
                } label: {
                    Text(row.title)
                    Text(verbatim: row.subtitle)
                }
                .disabled(!row.isEnabled)
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("live-tv-smart-guide-more")
    }
}

/// Edit Smart Guides (the tvOS Smart Guides page): New Smart Guide, then the saved ones with their counts. Tap opens one in the editor;
/// Edit reorders (the tvOS MOVE) and deletes them.
struct LiveTVMobileEditSmartGuides: View {
    let model: LiveTVPrototypeModel
    let onDelete: (String) -> Void
    @State private var editMode: EditMode
    @Environment(\.themePalette) private var palette

    /// `startsEditing` opens the list in edit mode (the options' Move), so the rows can be dragged at once.
    init(model: LiveTVPrototypeModel, startsEditing: Bool = false, onDelete: @escaping (String) -> Void) {
        self.model = model
        self.onDelete = onDelete
        _editMode = State(initialValue: startsEditing ? .active : .inactive)
    }

    var body: some View {
        List {
            Section {
                NavigationLink(value: LiveTVMobileSmartGuidesRoute.editor(nil)) {
                    Label("New Smart Guide", systemImage: "plus")
                }
                .accessibilityIdentifier("live-tv-smart-guides-new")
            }
            Section {
                ForEach(model.favoriteFilterList) { filter in
                    NavigationLink(value: LiveTVMobileSmartGuidesRoute.editor(filter.id)) {
                        HStack {
                            Text(verbatim: model.favoriteFilterName(filter)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: LiveTVGlassFormatting.shortCount(model.favoriteFilterCount(filter)))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("live-tv-smart-guides-row-\(filter.id)")
                }
                .onMove { source, destination in
                    for move in LiveTVFilterMove.steps(from: source, to: destination, order: model.favoriteFilterList.map(\.id)) {
                        _ = model.moveFavoriteFilter(id: move.filterID, move.direction)
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { model.favoriteFilterList[$0].id }
                    ids.forEach(onDelete)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppBackground(palette: palette) }
        .navigationTitle(Text("Edit Smart Guides"))
        .toolbarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .environment(\.editMode, $editMode)
        .accessibilityIdentifier("live-tv-edit-smart-guides")
    }
}
#endif
