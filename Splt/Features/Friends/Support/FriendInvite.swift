import Foundation

/// An invitation to become friends: the name of who is asking, and nothing else. It travels as a
/// `splt://invite` link, which is also what the QR code holds.
struct FriendInvite: Hashable, Sendable {
    static let maximumNameLength = 100

    var name: String
    /// Only from a link made by an older version, which also carried the sender's id on their phone.
    /// It only recognises someone already here, or you. New links never carry it.
    var personID: UUID?

    init(name: String, personID: UUID? = nil) {
        self.name = name.tidied
        self.personID = personID
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == DeepLink.scheme,
              url.host(percentEncoded: false)?.lowercased() == "invite",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let name = (items.first { $0.name == "name" }?.value ?? "").tidied
        guard !name.isEmpty else { return nil }
        self.name = String(name.prefix(Self.maximumNameLength))
        self.personID = items.first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
    }

    /// The first invite in pasted text, which is often the whole message with the link in the middle.
    /// The link has no spaces in it, so it is always one whole word: the text is read word by word,
    /// never as a whole, or a copy from the link to the end of the message would put the rest in the name.
    init?(text: String) {
        for word in text.split(whereSeparator: \.isWhitespace) {
            // as it is first, since a name can end in a full stop or a bracket, as "Sam Jr." does; then
            // without the punctuation a sentence can put around a link
            let candidates = [String(word), word.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"'.,;"))]
            for candidate in candidates {
                if let url = URL(string: candidate), let invite = FriendInvite(url: url) {
                    self = invite
                    return
                }
            }
        }
        return nil
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = DeepLink.scheme
        components.host = "invite"
        // the name only: an id from the sender's phone tells the link's readers nothing they need
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url ?? URL(string: "\(DeepLink.scheme)://invite")!
    }

    /// The text that goes with the link when it is shared, with the App Store link last for a friend
    /// who doesn't have Splt yet, as reminders end.
    var shareMessage: String {
        AppStoreLink.signed(String(localized: "Let's split costs on Splt. It's free, with no ads. Add me: \(url.absoluteString)"))
    }
}
