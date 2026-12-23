import SpltCore
import SwiftUI

/// What has happened in the group, newest first, working as the Activity tab does.
/// Pushed with `Route.groupActivity`.
struct GroupActivityView: View {
    let groupID: GroupID

    @Environment(\.dataServices) private var services

    var body: some View {
        Group {
            if let services {
                GroupActivityContent(groupID: groupID, services: services)
            } else {
                EmptyStateView.dataUnavailable
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GroupActivityContent: View {
    let groupID: GroupID

    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var model: ActivityModel

    init(groupID: GroupID, services: DataServices) {
        self.groupID = groupID
        _model = State(initialValue: ActivityModel(services: services, onlyGroup: groupID))
    }

    var body: some View {
        List {
            ActivityFeed(model: model, showsGroupNames: false) { open($0) }
        }
        .listStyle(.plain)
        .paperBackground()
        .overlay {
            if model.entries.isEmpty, model.didLoad {
                EmptyStateView(
                    title: "No Activity Yet",
                    systemImage: "list.bullet.rectangle",
                    description: "Expenses, payments and changes in this group show up here."
                )
            }
        }
        .alert("Couldn't Finish", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// A row about the group itself goes back to it, since it is the screen underneath.
    private func open(_ route: Route) {
        if route == .group(groupID.rawValue) {
            dismiss()
        } else {
            router.push(route)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

#if DEBUG
#Preview {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.kind == .trip }) ?? nil
    NavigationStack {
        if let trip { GroupActivityView(groupID: trip.id) }
    }
    .environment(Router())
    .environment(\.dataServices, services)
}
#endif
