#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// A sentence being dictated or typed for the viewer's AI service.
struct SearchAsk {
    let host: String
    var text = ""
    /// Set once sent.
    var sentence: String?
    /// Set while the screen shows what came of it.
    var answer: MediaSearchFollowUpNote?
}

/// First in the row, with the halo beside its name.
struct SearchAskButton: View {
    let mood: MediaSearchAskMood
    let focus: FocusState<SearchFilterFocus?>.Binding
    let open: () -> Void

    var body: some View {
        Button(action: open) { Text("Ask AI").fixedSize() }
            .buttonStyle(SearchPillStyle(halo: mood))
            .focusEffectDisabled()
            .focused(focus, equals: .ask)
            .accessibilityIdentifier("search-ask")
    }
}

/// Lies over the dimmed results: asks for the sentence, waits, then shows the answer.
struct SearchAskStage: View {
    let ask: SearchAsk
    /// Takes focus from the keyboard for the answer.
    let handoff: SearchFocusHandoff
    let submit: () -> Void
    /// Cancels a sentence still waiting, or closes its answer.
    let dismiss: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.themePalette) private var palette

    private var isThinking: Bool { ask.sentence != nil && ask.answer == nil }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 44, style: .continuous)
        VStack(spacing: 0) {
            Color.clear
                .frame(width: 260, height: 260)
                .overlay {
                    // Its margin, which holds the glow, reaches past the space it takes.
                    PlozzHalo(mood: mood, isInk: palette.isLight)
                        .frame(width: 432, height: 432)
                }
            title
                .font(.system(size: 50, weight: .bold))
                .padding(.top, 32)
            detail
                .font(.system(size: 26))
                .plozzForeground(.secondary)
                .frame(maxWidth: 1450)
                .padding(.top, 18)
            // The keyboard has no key that sends. One button, so focus stays while it waits.
            if ask.answer == nil, isThinking || !ask.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: isThinking ? dismiss : submit) { isThinking ? Text("Cancel") : Text("Ask") }
                    .buttonStyle(SearchPillStyle())
                    .focusEffectDisabled()
                    .padding(.top, 14)
                    .accessibilityIdentifier("search-ask-send")
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 140)
        .frame(maxWidth: .infinity)
        .frame(height: 660, alignment: .top)
        .overlay { if let answer = ask.answer { close(answer) } }
        .background {
            if reduceTransparency {
                shape.fill(palette.cardSurface)
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(palette.isLight ? 0 : 0.6))
                SearchGlass.Sheet()
            }
            SearchFocusRegion(handoff: handoff)
        }
        .clipShape(shape)
        .focusSection()
    }

    /// The whole answer is one button, so a press closes it. One that closes by itself
    /// takes any press; a failure waits for Back or Select.
    private func close(_ answer: MediaSearchFollowUpNote) -> some View {
        let closesItself = answer.screenTime != nil
        return Button(action: dismiss) { Color.black.opacity(0.001) }
            .buttonStyle(SearchBareStyle())
            .focusEffectDisabled()
            .onMoveCommand(perform: closesItself ? { _ in dismiss() } : nil)
            .onPlayPauseCommand(perform: closesItself ? dismiss : nil)
            .accessibilityLabel(title)
            .accessibilityValue(detail)
            .accessibilityIdentifier("search-ask-answer")
    }

    private var mood: PlozzHalo.Mood {
        switch ask.answer?.screen {
        case .applied: .done
        case .cannot: .cant
        case .offline: .off
        // tvOS doesn't say when dictation starts, so it looks ready until the words are sent.
        case nil: isThinking ? .think : .ready
        }
    }

    private var title: Text {
        switch ask.answer?.screen {
        case .applied: Text("Applied", comment: "A spoken search change was made.")
        case .cannot: Text("Can’t do that")
        case .offline: Text("AI offline", comment: "The viewer's AI service can't be reached.")
        case nil: isThinking ? Text("Thinking…") : Text("What should change?")
        }
    }

    private var detail: Text {
        switch ask.answer?.screen {
        case .applied, .cannot: ask.answer.map { SearchAskNoteLine.text($0, locale: locale) } ?? Text(verbatim: "")
        case .offline: Text("You can still change filters. Back returns to them.")
        case nil:
            isThinking
                ? Text("Asking \(ask.host). Back cancels.", comment: "Waiting for the viewer's AI service, named by its host.")
                : Text("Dictate with the remote, or type. Your words go to your AI at \(ask.host).", comment: "The placeholder is the host of the viewer's AI service.")
        }
    }
}

/// Draws the label and nothing of its own, whatever has focus.
struct SearchBareStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// What changed or couldn't be done, with a way back.
struct SearchAskNoteLine: View {
    let note: MediaSearchFollowUpNote
    let undo: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: note.isWarning ? "info.circle" : "checkmark")
                .foregroundStyle(note.isWarning ? warning : Color(red: 0x5f / 255, green: 0xe0 / 255, blue: 0xc0 / 255))
                .accessibilityHidden(true)
            Self.text(note, locale: locale)
                .foregroundStyle(note.isWarning ? warning : palette.primaryText)
                .lineLimit(2)
                .accessibilityIdentifier("search-ask-note")
            if note.offersUndo {
                Button("Undo", action: undo)
                    .buttonStyle(SearchPillStyle(height: 50))
                    .focusEffectDisabled()
                    .accessibilityIdentifier("search-ask-undo")
            }
        }
        .font(.system(size: 25))
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private var warning: Color {
        palette.isLight ? .orange : Color(red: 1, green: 0xc6 / 255, blue: 0x8a / 255)
    }

    /// The changes, then what else there is to say.
    static func text(_ note: MediaSearchFollowUpNote, locale: Locale) -> Text {
        var changes: Text?
        for change in note.changes {
            let next = describe(change, locale: locale)
            changes = changes.map { Text("\($0) · \(next)", comment: "Two changes made to a search.") } ?? next
        }
        switch (changes, note.message) {
        case let (changes?, message?): return Text("\(changes). \(Text(message))", comment: "What changed in a search, then what couldn't be done.")
        case let (changes?, nil): return changes
        case let (nil, message?): return Text(message)
        case (nil, nil): return Text(verbatim: "")
        }
    }

    private static func describe(_ change: MediaSearchFollowUpNote.Change, locale: Locale) -> Text {
        func title(_ choice: MediaSearchChoice) -> Text { SearchChoiceTitle.text(choice, locale: locale) }
        switch change {
        case let .added(choice): return Text("Added \(title(choice))", comment: "A search filter was added.")
        case let .removed(choice): return Text("Removed \(title(choice))", comment: "A search filter was removed.")
        case let .replaced(old, new): return Text("\(title(old)) → \(title(new))", comment: "A search filter changed from one value to another.")
        }
    }
}

/// A changed filter lights up, then settles.
struct SearchLitRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    var body: some View {
        if !reduceMotion {
            let color = isSettled ? Color(red: 0xb0 / 255, green: 0xe0 / 255, blue: 0xd0 / 255)
                : Color(red: 0xd9 / 255, green: 0xb3 / 255, blue: 0xf0 / 255)
            Capsule(style: .continuous)
                .stroke(color, lineWidth: 3)
                .shadow(color: color.opacity(0.75), radius: 22)
                .shadow(color: color.opacity(0.5), radius: 8)
                .padding(-1.5)
                .opacity(isSettled ? 0 : 1)
                .animation(.easeOut(duration: 2.6), value: isSettled)
                .onAppear { isSettled = true }
        }
    }
}
#endif
