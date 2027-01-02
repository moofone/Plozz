#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Picks a topic, person or studio with the search keyboard above it: most popular first,
/// narrowing with every letter, and the closest-sounding when nothing starts that way.
struct SearchNamePicker: View {
    let picker: MediaSearchNamePicker
    /// The value in use, marked in the list.
    let current: MediaSearchChoice?
    let names: (MediaSearchNamePicker) async -> MediaSearchNameList
    let choose: (MediaSearchChoice) -> Void
    @Environment(\.locale) private var locale
    @State private var found: MediaSearchNameList?

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 22), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(heading)
                    .font(.system(size: 26, weight: .semibold))
                    .plozzForeground(.secondary)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Self.columns, spacing: 22) {
                    ForEach(found?.choices ?? [], id: \.self) { choice in
                        Button { choose(choice) } label: {
                            SearchNameLabel(
                                name: SearchChoiceTitle.plain(choice, locale: locale), typed: picker.text, isCurrent: choice == current
                            )
                        }
                        .buttonStyle(SearchPillStyle(height: 74, fillsWidth: true))
                        .focusEffectDisabled()
                        .accessibilityAddTraits(choice == current ? .isSelected : [])
                        .accessibilityIdentifier("search-name-choice")
                    }
                }
                .focusSection()
            }
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.top, PlozzTheme.Spacing.medium)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
        .task(id: picker) {
            // What the app carries answers at once; TMDb is asked when typing pauses.
            var picker = picker
            // The title in use needs no lookup to be shown.
            if found == nil, let title = picker.comparing { found = .init(choices: [.similar(title)]) }
            let bundled = await names(picker)
            guard !Task.isCancelled else { return }
            // No titles are bundled, and "No matches" would flash before TMDb answers.
            if picker.kind != .title || !bundled.choices.isEmpty { found = bundled }
            guard picker.text.trimmingCharacters(in: .whitespaces).count >= 2, picker.kind != .studio else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            picker.includesOnline = true
            let all = await names(picker)
            if !Task.isCancelled { found = all }
        }
    }

    private var heading: LocalizedStringKey {
        guard let found, !picker.text.trimmingCharacters(in: .whitespaces).isEmpty else {
            // Namesakes of the title being swapped come before anything popular.
            return picker.kind == .title ? "Suggestions" : "Most Popular"
        }
        if found.choices.isEmpty { return "No matches." }
        return found.isGuess ? "Nothing starts with that. Closest:" : "Matches, most popular first"
    }
}

/// The typed letters stand out in each name.
private struct SearchNameLabel: View {
    let name: String
    let typed: String
    let isCurrent: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 14) {
            if isCurrent { Image(systemName: "checkmark").font(.system(size: 21, weight: .bold)).accessibilityHidden(true) }
            Text(highlighted)
        }
    }

    private var highlighted: AttributedString {
        var text = AttributedString(name)
        let typed = typed.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return text }
        var start = name.startIndex
        while let match = name.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive], range: start..<name.endIndex) {
            let startsWord = match.lowerBound == name.startIndex || !name[name.index(before: match.lowerBound)].isLetter
            if startsWord, let range = Range(match, in: text) {
                text[range].foregroundColor = isFocused ? Color(red: 0, green: 0x79 / 255, blue: 0xa8 / 255)
                    : Color(red: 0x7f / 255, green: 0xd4 / 255, blue: 0xf5 / 255)
                break
            }
            start = match.upperBound
        }
        return text
    }
}
#endif
