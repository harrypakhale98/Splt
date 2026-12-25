import SwiftUI

/// The one currency list: search by name or code, tap to choose, and it closes. While the search is empty,
/// the one chosen now is at the top with its tick, and an expense's group currency comes right after it.
struct CurrencyPicker: View {
    @Binding var selection: String
    let title: LocalizedStringKey
    let groupCurrencyCode: String?
    /// What was chosen when the list opened. A new choice doesn't move the rows while the list closes.
    @State private var chosen: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var query = ""

    init(selection: Binding<String>, title: LocalizedStringKey = "Currency", groupCurrencyCode: String? = nil) {
        _selection = selection
        self.title = title
        self.groupCurrencyCode = groupCurrencyCode
        _chosen = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        let options = CurrencyCatalog.cachedOptions(locale: locale)
        let matches = CurrencyCatalog.filter(options, query: query)
        let sections = CurrencySections(options: matches, chosen: chosen, group: groupCurrencyCode, isSearching: !query.isEmpty)

        List {
            if let chosen = sections.chosen {
                // the tick says what it is
                Section {
                    RaisedRows { row(chosen) }
                }
            }
            if let group = sections.group {
                Section {
                    RaisedRows { row(group) }
                } header: {
                    SectionHeader("Group currency").paperHeader()
                }
            }
            if sections.chosen == nil, sections.group == nil {
                Section {
                    RaisedRows { ForEach(sections.rest) { row($0) } }
                }
            } else {
                Section {
                    RaisedRows { ForEach(sections.rest) { row($0) } }
                } header: {
                    SectionHeader("All currencies").paperHeader()
                }
            }
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .paperBackground()
        .overlay {
            if matches.isEmpty {
                EmptyStateView.search(query: query)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search currencies")
    }

    private func row(_ option: CurrencyOption) -> some View {
        Button {
            if option.code != selection { Haptics.play(.tick) }
            selection = option.code
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(option.name)
                        .foregroundStyle(Ink.text)
                    Text(option.code)
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
                if option.code == selection {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Ink.text)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(option.code == selection ? .isSelected : [])
    }
}

/// How the currency list is laid out: the chosen one, the group's when it is another one, then the rest.
/// Each currency is listed once.
struct CurrencySections: Equatable {
    /// Nil while searching, and when the group's currency is the one chosen: that row has the tick then.
    var chosen: CurrencyOption?
    var group: CurrencyOption?
    var rest: [CurrencyOption]

    init(options: [CurrencyOption], chosen: String, group: String?, isSearching: Bool) {
        guard !isSearching else {
            rest = options
            return
        }
        self.group = options.first { $0.code == group }
        if chosen != group { self.chosen = options.first { $0.code == chosen } }
        let top = [self.chosen, self.group].compactMap { $0?.code }
        rest = options.filter { !top.contains($0.code) }
    }
}

#Preview {
    NavigationStack {
        CurrencyPicker(selection: .constant("EUR"), groupCurrencyCode: "USD")
    }
}
