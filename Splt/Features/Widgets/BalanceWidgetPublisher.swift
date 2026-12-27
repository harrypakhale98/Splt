import Foundation
import SpltCore
import UIKit
import WidgetKit

/// Keeps the Your Balance widget in step with the store. It saves a `BalanceWidgetSnapshot` after anything
/// saves to the store, sync included, when the app comes forward, when a friend is hidden or shown, when new
/// exchange rates load, and when the Face ID lock changes. It reloads the widget only when what it shows has changed.
@MainActor
final class BalanceWidgetPublisher {
    private static var running: BalanceWidgetPublisher?

    /// Starts with the app's data wherever the app opens it: the window, an intent or a sync wake-up.
    /// Starting again on the same data does nothing; on other data, such as a debug build's sample trip, it moves to that.
    static func start(services: DataServices) {
        guard running?.services !== services else { return }
        running = BalanceWidgetPublisher(services: services, defaults: PaymentInboxFile.sharedDefaults)
    }

    /// Saves now, for a change the store doesn't see, such as the Face ID lock.
    static func refresh() {
        running?.publish()
    }

    private let services: DataServices
    private let defaults: UserDefaults
    private let visibility: FriendVisibilityStore
    private var observer: ContainerChangeObserver?
    nonisolated(unsafe) private var tokens: [any NSObjectProtocol] = []
    private var pending: Task<Void, Never>?

    init(services: DataServices, defaults: UserDefaults, visibility: FriendVisibilityStore = FriendVisibilityStore()) {
        self.services = services
        self.defaults = defaults
        self.visibility = visibility
        observer = ContainerChangeObserver(container: services.container, watching: WatchedRecords.balances) { [weak self] in self?.schedule() }
        // the rates are heard only from the services this publishes for
        let changes: [(name: Notification.Name, object: AnyObject?)] = [
            (UIApplication.didBecomeActiveNotification, nil), (FriendVisibilityStore.didChange, nil),
            (RatesSnapshot.didChange, services.rates.snapshot)
        ]
        for change in changes {
            tokens.append(NotificationCenter.default.addObserver(forName: change.name, object: change.object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule() }
            })
        }
        publish()
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    /// Waits a moment, so the friends store has read the change and a burst of saves publishes once.
    /// In the background, after a silent push or a Siri add, iOS may suspend the app inside that moment,
    /// so there it publishes straight away.
    private func schedule() {
        pending?.cancel()
        guard UIApplication.shared.applicationState == .active else {
            publish()
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.publish()
        }
    }

    private func publish() {
        let store = services.friendsStore
        store.refresh()
        let snapshot = Self.snapshot(
            summaries: store.summaries, totals: store.totals, hidden: visibility.hiddenOrBlocked,
            hidesDetails: NotificationPrivacy.isHidingDetails(), unitValues: services.rates.snapshot.unitValues()
        )
        guard Self.saveIfChanged(snapshot, to: defaults) else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: SpltWidgetKind.balance)
    }

    /// Saves the snapshot only when it differs from what the widget already has, so a save that changes
    /// nothing it shows never makes the widget redraw. True when it saved.
    @discardableResult
    static func saveIfChanged(_ snapshot: BalanceWidgetSnapshot, to defaults: UserDefaults) -> Bool {
        guard snapshot != BalanceWidgetSnapshot.load(from: defaults) else { return false }
        snapshot.save(to: defaults)
        return true
    }

    /// The same totals as the Friends tab hero, and the friends with the most money between you,
    /// leaving out anyone hidden or blocked. With the lock on, nothing at all.
    static func snapshot(
        summaries: [FriendSummary], totals: BalanceTotals, hidden: Set<PersonID>, hidesDetails: Bool,
        unitValues: [String: Double] = [:]
    ) -> BalanceWidgetSnapshot {
        guard !hidesDetails else { return .hidden }
        let shown = summaries.filter { !$0.balance.isEmpty && !hidden.contains($0.id) }
        let weight = NetPosition.weigher(for: shown.flatMap(\.balance), unitValues: unitValues)
        let friends = shown
            .sorted { largest($0.balance, weight) > largest($1.balance, weight) }
            .prefix(BalanceWidgetSnapshot.mostFriends)
            .map { summary in
                BalanceWidgetSnapshot.Friend(
                    id: summary.id.rawValue, name: summary.person.name, balance: summary.balance,
                    initials: AvatarStyle.initials(for: summary.person.name), color: color(of: summary.id)
                )
            }
        // the strip under the Friends tab hero, person by person
        let strip = BalanceStrip(friends: summaries, unitValues: unitValues)
        return BalanceWidgetSnapshot(
            owedToYou: totals.owedToYou, youOwe: totals.youOwe, friends: friends,
            strip: strip.people.map(color), stripWeights: strip.weights, unitValues: unitValues
        )
    }

    /// A person's color as `AvatarView` and `ShareStrip` draw it, in both appearances.
    private static func color(of person: PersonID) -> BalanceWidgetSnapshot.PersonColor {
        let hue = PersonPalette.index(for: person)
        let light = PersonPalette.hexPair(at: hue, dark: false), dark = PersonPalette.hexPair(at: hue, dark: true)
        return .init(lightFill: light.fill, lightText: light.text, darkFill: dark.fill, darkText: dark.text)
    }

    private static func largest(_ balance: [Money], _ weight: (Money) -> Double) -> Double {
        balance.map(weight).max() ?? 0
    }
}
