import SpltCore
import SwiftUI

/// Reads a backup file, shows what it holds and what restoring it would do, and restores on confirm.
@MainActor
@Observable
final class RestoreBackupModel {
    enum Step: Equatable {
        case reading
        case failed(String)
        case ready(BackupRestorer.Plan)
        case restoring
        case done(BackupRestorer.Summary)
    }

    private(set) var step: Step = .reading
    @ObservationIgnored private var document: BackupDocument?
    private let restorer: BackupRestorer
    /// Waited for between showing "Restoring…" and starting the work, in place of a short pause. For tests.
    private let showProgress: (@MainActor () async -> Void)?

    init(services: DataServices, showProgress: (@MainActor () async -> Void)? = nil) {
        restorer = BackupRestorer(environment: services.environment)
        self.showProgress = showProgress
    }

    func load(_ url: URL) async {
        step = .reading
        do {
            let document = try await Task.detached(priority: .userInitiated) { try BackupDocument.read(url) }.value
            Self.removeInboxCopy(url)
            self.document = document
            step = .ready(try restorer.plan(for: document))
        } catch {
            Self.removeInboxCopy(url)
            step = .failed(((error as? BackupError) ?? .unreadable).message)
        }
    }

    /// Restores what was read. The restore itself is one piece of work on the main actor, where the
    /// store and its change tracker live, and it ends in one save, so nothing else can save half of it.
    /// It holds the screen up while it runs. So "Restoring…" is put on screen first: without the wait,
    /// the work would start before the screen had drawn it, and the plan would sit there as if stuck.
    func restore() async {
        guard let document, case .ready = step else { return }
        step = .restoring
        if let showProgress {
            await showProgress()
        } else {
            // long enough for the screen to draw once
            try? await Task.sleep(for: .milliseconds(100))
        }
        // another file opened meanwhile has the screen now, and this one is not restored behind it
        guard step == .restoring else { return }
        do {
            step = .done(try restorer.restore(document))
            self.document = nil
        } catch {
            step = .failed(((error as? BackupError) ?? .saveFailed).message)
        }
    }

    /// A file opened from another app is copied into Documents/Inbox. Once read it is not needed there.
    private static func removeInboxCopy(_ url: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory).standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(inbox + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// The restore flow in its own sheet.
struct RestoreBackupSheet: View {
    let file: OpenedBackup

    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let services {
                    RestoreBackupContent(file: file, services: services)
                } else {
                    EmptyStateView.dataUnavailable
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close", role: .close) { dismiss() }
                            }
                        }
                }
            }
            .navigationTitle("Restore Backup")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationBackground(Ink.paper)
    }
}

private struct RestoreBackupContent: View {
    let file: OpenedBackup

    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var model: RestoreBackupModel
    @State private var restoreCount = 0
    @State private var confirmsEarlyRestore = false
    private let sync = SyncRuntime.shared

    init(file: OpenedBackup, services: DataServices) {
        self.file = file
        _model = State(initialValue: RestoreBackupModel(services: services))
    }

    var body: some View {
        content
            .paperBackground()
            .task(id: file.id) { await model.load(file.url) }
            .haptic(.success, trigger: restoreCount)
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .reading:
            ProgressView { Text("Reading backup…").foregroundStyle(Ink.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar { cancel }
        case .restoring:
            // no Cancel and no swipe down: a restore is one save, and it can't be stopped part way
            ProgressView { Text("Restoring…").foregroundStyle(Ink.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .interactiveDismissDisabled()
        case .failed(let message):
            EmptyStateView(
                title: "Can't Restore This File",
                systemImage: "doc.questionmark",
                description: "\(message)"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
        case .ready(let plan):
            planList(plan)
        case .done(let summary):
            doneList(summary)
        }
    }

    private var cancel: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) { dismiss() }
        }
    }

    private func planList(_ plan: BackupRestorer.Plan) -> some View {
        List {
            if sync.isFetchingForTheFirstTime {
                // offline or in trouble, nothing is on its way, so there is nothing to wait here for
                let notChecked = OfflineNote.groupsNotChecked(for: sync.status)
                Section {
                    RaisedRows {
                        if let notChecked {
                            Label {
                                Text(notChecked)
                            } icon: {
                                Image(systemName: "icloud.slash").foregroundStyle(Ink.tertiary)
                            }
                            .labelStyle(.cardRow)
                        } else {
                            Label {
                                Text("iCloud is still bringing your groups to this iPhone. Restoring before it's done can add a second copy of a group that is on its way, so wait here until this goes away.")
                            } icon: {
                                ProgressView()
                            }
                            .labelStyle(.cardRow)
                        }
                    }
                    .font(.subheadline)
                } header: {
                    SectionHeader(notChecked == nil ? "Waiting for iCloud" : "iCloud Sync").paperHeader()
                }
                .paperSection()
            }

            Section {
                RaisedRows {
                    LabeledContent("Made", value: ListDates.dayAndTime(plan.createdAt))
                    count("Groups", plan.groups)
                    count("Expenses", plan.expenses)
                    count("Payments", plan.payments)
                    count("Photos", plan.photos)
                }
            } header: {
                SectionHeader("In the backup").paperHeader()
            }
            .paperSection()

            Section {
                RaisedRows {
                    if plan.groupsToRestore > 0 {
                        Text("^[\(plan.groupsToRestore) group](inflect: true) will be added as your own, in your iCloud. People already on this iPhone stay the same. Anyone else is added by name, and picks their name when they join.")
                    }
                    if !plan.groupsAlreadyHere.isEmpty {
                        Text("Already here and will be skipped: \(plan.groupsAlreadyHere.formatted(.list(type: .and)))")
                    }
                    Text("Nothing already on this iPhone is changed or removed.")
                }
                .font(.subheadline)
            } header: {
                SectionHeader("What happens").paperHeader()
            }
            .paperSection()
        }
        .listStyle(.plain)
        .toolbar {
            cancel
            ToolbarItem(placement: .confirmationAction) {
                Button("Restore") {
                    if sync.isFetchingForTheFirstTime {
                        confirmsEarlyRestore = true
                    } else {
                        restore()
                    }
                }
                .disabled(!plan.canRestore)
                // on the button, so the question points at what asked it
                .confirmationDialog(
                    "Restore Before iCloud Is Done?", isPresented: $confirmsEarlyRestore, titleVisibility: .visible
                ) {
                    Button("Restore Anyway") { restore() }
                    Button("Wait", role: .cancel) {}
                } message: {
                    Text("Groups still on their way from iCloud may end up here twice.")
                }
            }
        }
    }

    private func restore() {
        Task {
            await model.restore()
            if case .done = model.step { restoreCount += 1 }
        }
    }

    private func doneList(_ summary: BackupRestorer.Summary) -> some View {
        List {
            Section {
                RaisedRows {
                    count("Groups Added", summary.groupsRestored)
                    count("Expenses", summary.expenses)
                    count("Payments", summary.payments)
                    count("People Added", summary.people)
                    count("Photos", summary.photos)
                }
            } header: {
                SectionHeader("Restored").paperHeader()
            } footer: {
                if summary.groupsAlreadyHere > 0 {
                    Text("\(summary.groupsAlreadyHere) groups were already here.")
                        .paperFooter()
                }
            }
            .paperSection()
        }
        .listStyle(.plain)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    if let group = summary.firstGroup {
                        router.openedBackup = nil
                        router.open(.group(group.rawValue))
                    } else {
                        dismiss()
                    }
                }
            }
        }
    }

    private func count(_ title: LocalizedStringKey, _ value: Int) -> some View {
        LabeledContent(title) {
            Text(value, format: .number).monospacedDigit()
        }
    }
}
