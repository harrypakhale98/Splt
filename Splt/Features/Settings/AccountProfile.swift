import Foundation
import Observation
import UIKit

/// Who you are in Splt: the name others see and the payment details you add to reminders.
/// Everything is kept on this device, in `UserDefaults`.
@MainActor
@Observable
final class AccountProfile {
    static let shared = AccountProfile()

    static let nameKey = "profile.displayName"
    /// Your person's name as this device last knew it. A difference from it tells a rename made here
    /// from a rename made on another device.
    private static let appliedNameKey = "profile.appliedName"
    private static let handlePrefix = "profile.handle."

    /// What people can use to pay you. Only these methods have a handle worth sharing.
    static let handleMethods: [SettleMethod] = [.venmo, .cashApp, .paypal, .zelle, .revolut, .upi]

    var displayName: String
    private(set) var handles: [SettleMethod: String]

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, deviceName: String = UIDevice.current.name) {
        self.defaults = defaults
        let saved = defaults.string(forKey: Self.nameKey)
        displayName = saved ?? Self.suggestedName(fromDeviceName: deviceName) ?? ""
        var stored: [SettleMethod: String] = [:]
        for method in Self.handleMethods {
            if let value = defaults.string(forKey: Self.handlePrefix + method.rawValue), !value.isEmpty {
                stored[method] = value
            }
        }
        handles = stored
    }

    /// "Sam's iPhone" becomes "Sam". A plain "iPhone", which is what the system reports without
    /// permission to share the name, gives nothing.
    nonisolated static func suggestedName(fromDeviceName deviceName: String) -> String? {
        for marker in ["'s ", "\u{2019}s "] {
            guard let range = deviceName.range(of: marker) else { continue }
            let owner = deviceName[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let device = deviceName[range.upperBound...].lowercased()
            let looksLikeDevice = ["iphone", "ipad", "ipod"].contains { device.hasPrefix($0) }
            if looksLikeDevice, !owner.isEmpty, !owner.contains(where: \.isNumber) { return owner }
        }
        return nil
    }

    /// The name shown and shared. Falls back to "You" until one is set.
    var effectiveName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "You") : trimmed
    }

    var hasName: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True once a name was saved on this device, typed or accepted in the welcome tour. A name only
    /// suggested from the device's name doesn't count.
    var hasChosenName: Bool {
        !(defaults.string(forKey: Self.nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The welcome tour is over. The name on its name page is saved and given to your profile, as are the
    /// handles. A tour cut short by a pasted invite never showed that page, and then nothing is saved:
    /// the name there is only a guess from the device, and saving it would make it count as chosen.
    func endTour(savingName: Bool, people: (any PersonRepository)?) {
        guard savingName else { return }
        save()
        if let people { try? applyName(to: people) }
    }

    /// Someone joining from an invite made for them, who never chose a name, takes the one the group
    /// already knows them by. A name they chose stays. Call it only once they have joined as that person.
    func takeInvitedName(_ name: String, people: any PersonRepository) throws {
        let tidy = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tidy.isEmpty, !hasChosenName else { return }
        displayName = tidy
        save()
        try applyName(to: people)
    }

    func handle(for method: SettleMethod) -> String {
        handles[method] ?? ""
    }

    func setHandle(_ text: String, for method: SettleMethod) {
        let tidy = text.trimmingCharacters(in: .whitespacesAndNewlines)
        handles[method] = tidy.isEmpty ? nil : tidy
    }

    /// Writes the name and handles to the device.
    func save() {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        displayName = trimmed
        defaults.set(trimmed, forKey: Self.nameKey)
        defaults.set(trimmed, forKey: AddFriendModel.inviteNameKey)
        for method in Self.handleMethods {
            let key = Self.handlePrefix + method.rawValue
            if let value = handles[method] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// Makes the person that stands for you carry this name, so it is what friends and groups show.
    /// Does nothing until a name is set.
    func applyName(to people: any PersonRepository) throws {
        guard hasName else { return }
        let name = effectiveName
        var me = try people.ensureMe(name: name)
        let applied = defaults.string(forKey: Self.appliedNameKey)
        if me.name != name, name != applied {
            me.name = name
            try people.update(me)
        }
        // the same name as last time, on a person with another name: that rename came from another device
        if me.name == name { defaults.set(name, forKey: Self.appliedNameKey) }
    }

    /// Takes over a name that another device gave your person, so it is what this device shows and edits.
    func adoptName(from people: any PersonRepository) {
        guard let me = try? people.me(), me.name != String(localized: "You"),
              me.name != defaults.string(forKey: Self.appliedNameKey) else { return }
        defaults.set(me.name, forKey: Self.appliedNameKey)
        displayName = me.name
        defaults.set(me.name, forKey: Self.nameKey)
        defaults.set(me.name, forKey: AddFriendModel.inviteNameKey)
    }

    /// For launch. The name is stored per device, so applying it every launch would undo a rename made on
    /// another device. Once a profile exists, only saving in the editor changes its name, unless it still
    /// has the stand-in "You": that person was made before a name was given, such as by creating a group
    /// right after a welcome tour that couldn't save its name, and the name chosen here belongs on it.
    func applyNameIfNoProfile(to people: any PersonRepository) throws {
        if let me = try people.me(), me.name != String(localized: "You") { return }
        try applyName(to: people)
    }

    // MARK: Messages

    /// "You can pay me with Venmo @sam and Cash App $sam." Nil when no handle is set.
    var paymentLine: String? {
        let parts = Self.handleMethods.compactMap { method -> String? in
            guard let value = handles[method] else { return nil }
            return "\(method.title) \(Self.displayForm(of: value, method: method))"
        }
        guard !parts.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: parts)
        return String(localized: "You can pay me with \(list).")
    }

    /// The handle the way people write it: `@sam` for Venmo, `$sam` for Cash App.
    nonisolated static func displayForm(of handle: String, method: SettleMethod) -> String {
        let bare = handle.trimmingCharacters(in: CharacterSet(charactersIn: "@$ "))
        switch method {
        case .venmo: return "@" + bare
        case .cashApp: return "$" + bare
        case .paypal: return "paypal.me/" + bare
        case .revolut: return "revolut.me/" + bare
        default: return handle
        }
    }
}

extension SettleMethod {
    /// The label for the field where you enter your own handle.
    var handleTitle: String {
        self == .upi ? String(localized: "UPI ID") : title
    }

    var handlePrompt: String {
        switch self {
        case .venmo: String(localized: "@username")
        case .cashApp: String(localized: "$cashtag")
        case .paypal, .revolut: String(localized: "username")
        case .zelle: String(localized: "Email or phone")
        case .upi: String(localized: "name@bank")
        default: ""
        }
    }
}
