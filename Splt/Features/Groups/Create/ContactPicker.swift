import Contacts
import ContactsUI
import SwiftUI

extension View {
    /// The system contact picker, for one contact at a time. It closes after a pick and after Cancel,
    /// ready to be opened again.
    ///
    /// Pass `waitsForClose` when a pick closes this screen and opens another. Done while the picker is still
    /// closing, the new screen can lose its title. A list takes the pick at once, so a quick Create has it.
    func contactPicker(
        isPresented: Binding<Bool>, waitsForClose: Bool = false, onPick: @escaping (MemberDraft) -> Void
    ) -> some View {
        background {
            ContactPicker(isPresented: isPresented, waitsForClose: waitsForClose, onPick: onPick)
                .accessibilityHidden(true)
        }
    }
}

/// After a contact is added to a list that can take more.
enum ContactAdded {
    /// The id of the "Add from Contacts" row, which stays on screen for the next one.
    static let rowID = "add-from-contacts"

    @MainActor
    static func confirm(_ name: String) {
        Haptics.play(.tick)
        Task {
            // after the picker has gone, or VoiceOver reading the screen it returns to talks over this
            try? await Task.sleep(for: .milliseconds(700))
            var words = AttributedString(localized: "\(name) added", comment: "VoiceOver, after a contact is added to a group. The placeholder is the person's name.")
            words.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(words).post()
        }
    }
}

extension View {
    /// Scrolls only as far as needed to keep Add from Contacts on screen when `count` goes up, since each
    /// person added pushes it down. Goes on the Form whose row has `ContactAdded.rowID`.
    func keepsContactsRowInView(count: Int) -> some View {
        ScrollViewReader { proxy in
            onChange(of: count) {
                // after the new row is laid out
                Task { @MainActor in
                    Motion.perform { proxy.scrollTo(ContactAdded.rowID) }
                }
            }
        }
    }
}

/// Presents the system contact picker from an empty controller. It needs no Contacts permission because
/// the person chooses what to share.
///
/// It isn't in a SwiftUI sheet because the picker dismisses itself: there, that took the sheet it was
/// opened from, such as New Friend, down with it.
struct ContactPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var waitsForClose = false
    let onPick: (MemberDraft) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(waitsForClose: waitsForClose, onPick: onPick, onClose: { isPresented = false })
    }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onClose = { isPresented = false }
        guard isPresented, host.presentedViewController == nil else { return }
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        host.present(picker, animated: true)
        // a swipe down closes it too
        picker.presentationController?.delegate = context.coordinator
    }

    /// Takes one contact only. The system picker has a search field for one, and none for several: it
    /// decides by whether the delegate has `contactPicker(_:didSelect:)` for an array, so never add that.
    final class Coordinator: NSObject, CNContactPickerDelegate, UIAdaptivePresentationControllerDelegate {
        let waitsForClose: Bool
        var onPick: (MemberDraft) -> Void
        var onClose: () -> Void

        init(waitsForClose: Bool = false, onPick: @escaping (MemberDraft) -> Void, onClose: @escaping () -> Void) {
            self.waitsForClose = waitsForClose
            self.onPick = onPick
            self.onClose = onClose
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            onClose()
            guard let draft = Self.draft(for: contact) else { return }
            guard waitsForClose else { return onPick(draft) }
            // two seconds at most, so a pick is never lost
            Task {
                for _ in 0..<40 where picker.presentingViewController != nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                onPick(draft)
            }
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            onClose()
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            onClose()
        }

        /// Nil for a contact with no name.
        private static func draft(for contact: CNContact) -> MemberDraft? {
            let name = CNContactFormatter.string(from: contact, style: .fullName)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            return MemberDraft(name: name, contactHint: hint(for: contact))
        }

        /// Where to reach them: a mobile or iPhone number, then any number, then an email address.
        private static func hint(for contact: CNContact) -> String? {
            let numbers = contact.phoneNumbers.filter { !$0.value.stringValue.isEmpty }
            let mobile = numbers.first { [CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone].contains($0.label) }
            return (mobile ?? numbers.first)?.value.stringValue
                ?? contact.emailAddresses.lazy.map { $0.value as String }.first { !$0.isEmpty }
        }
    }
}
