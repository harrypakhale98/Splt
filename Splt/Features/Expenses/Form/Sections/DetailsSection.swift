import SwiftUI
import UIKit

/// The extras of an expense in one card at the top of More: its currency, a note and the receipt.
struct DetailsSection: View {
    @Bindable var model: ExpenseFormModel

    var body: some View {
        Section {
            RaisedRows {
                NavigationLink {
                    ExpenseCurrencyPicker(
                        selection: Binding(get: { model.currencyCode }, set: { model.changeCurrency(to: $0) }),
                        groupCurrencyCode: model.groupCurrencyCode
                    )
                    .navigationTitle("Currency")
                } label: {
                    LabeledContent("Currency", value: model.currencyCode)
                }
                .accessibilityIdentifier("more-currency")

                TextField("Notes", text: $model.note, prompt: Text("Add a note"), axis: .vertical)
                    .lineLimit(1...6)

                if model.canAttachReceipt {
                    if !model.receipt.isEmpty {
                        ReceiptAttachmentRow(model: model)
                    } else {
                        ReceiptActions(model: model)
                            .labelStyle(.titleAndIcon)
                    }
                    if model.isScanning {
                        HStack {
                            ProgressView()
                            Text("Reading the receipt")
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        } header: {
            SectionHeader("Details")
        }
        .raisedSection()
    }
}

private struct ReceiptAttachmentRow: View {
    let model: ExpenseFormModel

    var body: some View {
        HStack {
            ReceiptThumbnail(
                fileName: model.receipt.storedFileName, pendingImage: model.receipt.pendingImage,
                store: model.dependencies.receipts
            )
            Text("Receipt attached")
            Spacer()
            Button("Remove", role: .destructive, action: model.clearReceipt)
                .buttonStyle(.borderless)
        }
    }
}
