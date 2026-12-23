import Contacts
import ContactsUI
import MessageUI
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Contact picker and sending invites")
struct ContactPickerTests {
    private func contact(_ given: String, _ family: String = "", phone: String? = nil, email: String? = nil) -> CNContact {
        let contact = CNMutableContact()
        contact.givenName = given
        contact.familyName = family
        if let phone { contact.phoneNumbers = [CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: phone))] }
        if let email { contact.emailAddresses = [CNLabeledValue(label: nil, value: email as NSString)] }
        return contact
    }

    @Test func onePickClosesThePickerAndHandsOverOnePerson() {
        var picked: [MemberDraft] = []
        var closes = 0
        let coordinator = ContactPicker.Coordinator(onPick: { picked.append($0) }, onClose: { closes += 1 })
        coordinator.contactPicker(CNContactPickerViewController(), didSelect: contact("Kate", "Bell", phone: "+44 7700 900123"))
        #expect(picked.map(\.name) == ["Kate Bell"])
        #expect(picked.first?.contactHint == "+44 7700 900123")
        #expect(closes == 1)
    }

    @Test func cancelAndANamelessContactCloseItWithNobody() {
        var picked = 0
        var closes = 0
        let coordinator = ContactPicker.Coordinator(onPick: { _ in picked += 1 }, onClose: { closes += 1 })
        coordinator.contactPickerDidCancel(CNContactPickerViewController())
        coordinator.contactPicker(CNContactPickerViewController(), didSelect: contact("", phone: "+44 7700 900123"))
        #expect(picked == 0)
        #expect(closes == 2)
    }

    /// The system picker has a search field only when its delegate can't take several contacts at once.
    @Test func itNeverTakesSeveralContactsSoItKeepsItsSearchField() {
        let coordinator = ContactPicker.Coordinator(onPick: { _ in }, onClose: {})
        let several = NSSelectorFromString("contactPicker:didSelectContacts:")
        #expect(!coordinator.responds(to: several))
        #expect(coordinator.responds(to: NSSelectorFromString("contactPicker:didSelectContact:")))
    }

    // MARK: How to reach them

    private func hint(_ numbers: [(String?, String)], emails: [String] = []) -> String? {
        let contact = CNMutableContact()
        contact.givenName = "Kate"
        contact.phoneNumbers = numbers.map { CNLabeledValue(label: $0.0, value: CNPhoneNumber(stringValue: $0.1)) }
        contact.emailAddresses = emails.map { CNLabeledValue(label: nil, value: $0 as NSString) }
        var picked: MemberDraft?
        let coordinator = ContactPicker.Coordinator(onPick: { picked = $0 }, onClose: {})
        coordinator.contactPicker(CNContactPickerViewController(), didSelect: contact)
        return picked?.contactHint
    }

    @Test func aMobileNumberComesFirstThenAnyNumberThenAnEmail() {
        let emails = ["kate@example.com"]
        #expect(hint([(CNLabelHome, "555-0101"), (CNLabelPhoneNumberMobile, "555-0102")], emails: emails) == "555-0102")
        #expect(hint([(CNLabelWork, "555-0101"), (CNLabelPhoneNumberiPhone, "555-0103")], emails: emails) == "555-0103")
        #expect(hint([(CNLabelWork, "555-0101"), (nil, "555-0104")], emails: emails) == "555-0101")
        #expect(hint([], emails: emails) == "kate@example.com")
        #expect(hint([]) == nil)
    }

    @Test func numbersAreReadAsContactsStoresThem() {
        // Contacts puts a no-break space after the area code
        #expect(ContactNumber.dialable("(555)\u{00A0}564-8583") == "5555648583")
        // pasted from a web page, with invisible direction marks
        #expect(ContactNumber.dialable("\u{202A}+44 7700 900123\u{202C}") == "+447700900123")
        #expect(ContactNumber.dialable("+1 (555) 564-8583,,12") == "+15555648583")
        #expect(ContactNumber.dialable("555 564 8583 ext. 12") == "5555648583")
        #expect(ContactNumber.dialable("(+44) 7700 900123") == "+447700900123")
        #expect(ContactNumber.main("#31#+447700900123") == "#31#+447700900123")
        #expect(ContactNumber.dialable("kate@example.com") == nil)
        #expect(ContactNumber.dialable("kate1234567") == nil)
        #expect(ContactNumber.dialable("911") == nil)
        #expect(InvitePersonModel.Recipient(contactHint: "(555)\u{00A0}564-8583;12") == .phone("(555)\u{00A0}564-8583"))
    }

    @Test func payingSomeoneWithANumberNeverOpensAStrangersPage() throws {
        let amount = usdAmount(1250)
        #expect(SettleMethod.appleCash.paymentURL(amount: amount, note: "", recipient: "(555)\u{00A0}564-8583")?.absoluteString == "sms:5555648583")
        // a number reads like a username to these, and that page would be someone else's
        for number in ["555-564-8583", "555-564-8583x12", "555-010"] {
            #expect(SettleMethod.paypal.paymentURL(amount: amount, note: "", recipient: number)?.host() == "www.paypal.com")
            #expect(SettleMethod.revolut.paymentURL(amount: amount, note: "", recipient: number)?.absoluteString == "https://revolut.me")
        }
        let venmo = try #require(SettleMethod.venmo.paymentURL(amount: amount, note: "", recipient: "(555)\u{00A0}564-8583"))
        #expect(venmo.query()?.contains("recipients=5555648583") == true)
    }

    // MARK: Sending the invite

    @Test func onlyASentInviteClosesTheSheet() {
        #expect(InviteComposer.wasSent(MessageComposeResult.sent))
        #expect(!InviteComposer.wasSent(MessageComposeResult.cancelled))
        #expect(!InviteComposer.wasSent(MessageComposeResult.failed))
        #expect(InviteComposer.wasSent(MFMailComposeResult.sent))
        #expect(!InviteComposer.wasSent(MFMailComposeResult.saved))
        #expect(!InviteComposer.wasSent(MFMailComposeResult.cancelled))
        #expect(!InviteComposer.wasSent(MFMailComposeResult.failed))
    }
}
