import Foundation
import SpltCore
import SwiftUI

enum LaunchServices {
    /// The data the app runs on. Debug builds accept `-uitesting` to start on an empty in-memory store for
    /// UI tests, `-sampledata` to start on the sample trip, and `-nostore` to act as if the store failed to open.
    @MainActor
    static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> DataServices? {
        #if DEBUG
        if arguments.contains("-sampledata") {
            // the widgets show the sample trip too, for screenshots
            let services = SampleData.previewServices()
            if arguments.contains("-samplenewer") { addSampleFromNewerVersion(to: services) }
            if arguments.contains("-sampletosplit") { addSamplePaymentToSplit() }
            BalanceWidgetPublisher.start(services: services)
            return services
        }
        if arguments.contains("-nostore") {
            return nil
        }
        if arguments.contains("-uitesting") {
            // a fresh start, as the store and the inbox are: the count of expenses typed by hand would
            // otherwise build up run after run, until To Split offers setup over every empty screen
            UserDefaults.standard.removeObject(forKey: PaymentInbox.manualAddsKey)
            UserDefaults.standard.removeObject(forKey: PaymentInbox.offerDismissedKey)
            return try? DataServices.inMemory()
        }
        #endif
        let services = IntentServices.shared.live()
        if let services {
            // housekeeping waits until the first screen is up and settled, so launch never waits on it
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                removeLeftovers(services)
            }
        }
        return services
    }

    #if DEBUG
    /// `-sampledata -samplenewer` adds an expense to the sample trip as a newer version of Splt might save
    /// it, with a split this version can't read, to see what the group screen and exports say about it.
    @MainActor
    private static func addSampleFromNewerVersion(to services: DataServices) {
        guard let trip = (try? services.groups.groups(includeArchived: false))?.first(where: { $0.name == "Lisbon Trip" }) else { return }
        let record = ExpenseRecord(
            groupID: trip.id.rawValue, title: "From a newer Splt", totalMinorUnits: 500, currencyCode: trip.currencyCode,
            date: Date(), splitData: Data(#"{"futureSplit":{}}"#.utf8)
        )
        services.environment.context.insert(record)
        try? services.environment.context.save()
    }

    /// `-sampledata -sampletosplit` starts To Split on one card payment waiting, made just now, to see its
    /// rows and the Undo line a swipe leaves. It goes in the sample's own inbox for this launch, never the real one.
    @MainActor
    private static func addSamplePaymentToSplit() {
        let now = Date()
        PaymentInbox.launchFile.update { state in
            _ = state.capture(merchant: "Blue Bottle", amount: Money(minorUnits: 640, currencyCode: "EUR"), date: now, source: .wallet, now: now)
        }
    }
    #endif

    /// Files that outlived what they belong to: photos of deleted groups, and exports and backups already sent.
    /// Then, once, photos from before 1.1 are queued for sync.
    @MainActor
    private static func removeLeftovers(_ services: DataServices) {
        try? PhotoStore.receipts.removeUnreferenced(in: services.environment.context)
        try? PhotoStore.covers.removeUnreferencedCovers(in: services.environment.context)
        let leftovers = [GroupExportFile.defaultDirectory, BackupFileJob.defaultDirectory]
        Task.detached(priority: .utility) {
            for folder in leftovers { try? FileManager.default.removeItem(at: folder) }
        }
        // after the leftovers are gone, so only photos something still shows are sent
        PhotoBackfill.runOnce(tracker: services.environment.tracker)
    }
}

enum LaunchAppearance {
    /// Debug builds accept `-darkmode` to pin the dark appearance, for screenshots on a simulator that ignores the system setting.
    static func scheme(arguments: [String] = ProcessInfo.processInfo.arguments) -> ColorScheme? {
        #if DEBUG
        return arguments.contains("-darkmode") ? .dark : nil
        #else
        return nil
        #endif
    }
}
