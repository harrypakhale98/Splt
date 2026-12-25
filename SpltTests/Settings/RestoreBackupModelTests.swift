import Foundation
import SpltCore
import Testing
@testable import Splt

/// A restore is one piece of work on the main actor, and it holds the screen up while it runs. The
/// screen has to say "Restoring…" before that work starts, or the plan sits there as if stuck.
@MainActor
@Suite("Restore backup screen")
struct RestoreBackupModelTests {
    /// What the screen showed, and what the store held, at the moment the model waited for the screen.
    @MainActor
    private final class Probe {
        var model: RestoreBackupModel?
        var steps: [RestoreBackupModel.Step] = []
        var groupCounts: [Int] = []
        /// Run during the wait, after the reading above.
        var meanwhile: (@MainActor () async -> Void)?
    }

    /// A backup of one group with two expenses and no photos, as a file.
    private func backupFile() throws -> (url: URL, folder: URL) {
        let source = try Fixture()
        try source.addExpense("Dinner", cents: 3000)
        try source.addExpense("Taxi", cents: 1200)
        let contents = try BackupWriter(context: source.services.environment.context)
            .contents(now: source.clock.start, appVersion: "test")
        let folder = FileManager.default.temporaryDirectory.appending(path: "RestoreBackupModelTests-" + UUID().uuidString)
        let url = try BackupFileJob(contents: contents, includesPhotos: false, directory: folder).write().url
        return (url, folder)
    }

    private func groupCount(_ services: DataServices) -> Int {
        ((try? services.groups.groups(includeArchived: true)) ?? []).count
    }

    private func makeModel(on services: DataServices, probe: Probe) -> RestoreBackupModel {
        let model = RestoreBackupModel(services: services) {
            if let step = probe.model?.step { probe.steps.append(step) }
            probe.groupCounts.append(groupCount(services))
            await probe.meanwhile?()
        }
        probe.model = model
        return model
    }

    @Test func restoringIsShownBeforeTheWorkStarts() async throws {
        let file = try backupFile()
        defer { try? FileManager.default.removeItem(at: file.folder) }
        let target = try DataServices.inMemory()
        try target.people.ensureMe(name: "Me")
        let probe = Probe()
        let model = makeModel(on: target, probe: probe)
        defer { probe.model = nil }

        await model.load(file.url)
        guard case .ready(let plan) = model.step else {
            Issue.record("The backup was not read: \(model.step)")
            return
        }
        #expect(plan.groupsToRestore == 1)
        #expect(plan.expenses == 2)

        await model.restore()
        // the screen said so first, with nothing added yet
        #expect(probe.steps == [.restoring])
        #expect(probe.groupCounts == [0])
        guard case .done(let summary) = model.step else {
            Issue.record("The backup was not restored: \(model.step)")
            return
        }
        #expect(summary.groupsRestored == 1)
        #expect(summary.expenses == 2)
        #expect(groupCount(target) == 1)

        // a second tap finds nothing waiting, and does not wait or restore again
        await model.restore()
        #expect(probe.steps == [.restoring])
        #expect(groupCount(target) == 1)
    }

    @Test func aFileOpenedWhileTheScreenWaitsIsNotRestoredBehindIt() async throws {
        let file = try backupFile()
        defer { try? FileManager.default.removeItem(at: file.folder) }
        let target = try DataServices.inMemory()
        try target.people.ensureMe(name: "Me")
        let probe = Probe()
        let model = makeModel(on: target, probe: probe)
        defer { probe.model = nil }
        await model.load(file.url)
        probe.meanwhile = { await probe.model?.load(file.url) }

        await model.restore()
        // the file read meanwhile has the screen, and its plan is still to be confirmed
        guard case .ready = model.step else {
            Issue.record("The newly opened file was not shown: \(model.step)")
            return
        }
        #expect(groupCount(target) == 0)
    }
}
