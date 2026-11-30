import SwiftUI

/// The export in the settings list: one Export row whose menu picks the format. Each format that is
/// being prepared, is ready to share or failed gets a row of its own under it.
struct GroupExportRow: View {
    /// The group's name, the subject when the file goes by mail.
    let groupName: String
    let state: (GroupExportKind) -> GroupExportState
    let prepare: (GroupExportKind) -> Void

    var body: some View {
        Menu {
            ForEach(GroupExportKind.allCases) { kind in
                Button(menuTitle(kind), systemImage: menuImage(kind)) { prepare(kind) }
            }
        } label: {
            HStack {
                // an icon like the share and archive rows, so the labels line up down the card
                Label("Export", systemImage: "arrow.up.doc")
                    .foregroundStyle(Ink.text)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote)
                    .foregroundStyle(Ink.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        ForEach(GroupExportKind.allCases.filter { state($0) != .idle }) { kind in
            status(kind)
        }
    }

    @ViewBuilder
    private func status(_ kind: GroupExportKind) -> some View {
        switch state(kind) {
        case .idle:
            EmptyView()
        case .preparing:
            Label {
                Text("Preparing \(shortName(kind))")
                    .foregroundStyle(Ink.secondary)
            } icon: {
                ProgressView()
            }
            .accessibilityElement(children: .combine)
        case .ready(let url):
            ShareLink(item: url, subject: Text(groupName)) {
                Label("Share \(shortName(kind))", systemImage: "square.and.arrow.up")
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Ink.owe)
                Button("Try Again", systemImage: "arrow.clockwise") { prepare(kind) }
            }
        }
    }

    private func menuTitle(_ kind: GroupExportKind) -> LocalizedStringKey {
        switch kind {
        case .csv: "Spreadsheet (CSV)"
        case .pdf: "PDF"
        case .json: "JSON"
        }
    }

    private func menuImage(_ kind: GroupExportKind) -> String {
        switch kind {
        case .csv: "tablecells"
        case .pdf: "doc.richtext"
        case .json: "curlybraces"
        }
    }

    private func shortName(_ kind: GroupExportKind) -> String {
        switch kind {
        case .csv: String(localized: "CSV")
        case .pdf: String(localized: "PDF")
        case .json: String(localized: "JSON")
        }
    }
}

#Preview {
    List {
        GroupExportRow(
            groupName: "Lisbon Trip",
            state: { kind in
                switch kind {
                case .csv: .idle
                case .pdf: .preparing
                case .json: .failed("Couldn't prepare the export. Try again.")
                }
            },
            prepare: { _ in }
        )
    }
}
