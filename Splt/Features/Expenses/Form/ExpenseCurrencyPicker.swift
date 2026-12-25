import SwiftUI

/// Chooses the currency of one expense, with the group's currency at the top beside the one chosen.
struct ExpenseCurrencyPicker: View {
    @Binding var selection: String
    let groupCurrencyCode: String

    var body: some View {
        CurrencyPicker(selection: $selection, groupCurrencyCode: groupCurrencyCode)
    }
}
