import Foundation
import NaturalLanguage

/// Decides whether a word in a note is a person, and which known person it means.
struct NameResolver: Sendable {
    /// People already in the group, as displayed.
    let candidates: [String]
    /// Folded names that the language tagger found in the note itself.
    let taggedNames: Set<String>

    init(candidates: [String], text: String = "") {
        self.candidates = candidates
        self.taggedNames = Self.personalNames(in: text)
    }

    private static let stopWords: Set<String> = [
        "i", "me", "my", "myself", "and", "or", "the", "a", "an", "with", "for", "on", "at", "to", "of", "in", "by", "from",
        "also", "both", "each", "all", "everyone", "everybody", "someone", "somebody", "friends",
        "friend", "family", "team", "group", "people", "guys", "others", "other", "paid", "pays",
        "owes", "owe", "split", "equally", "evenly", "less", "more", "extra", "total", "tip", "tax",
        "dinner", "lunch", "breakfast", "today", "tomorrow", "yesterday", "tonight"
    ]

    /// Words for people that never name one: "20 less for him".
    private static let pronouns: Set<String> = [
        "he", "him", "his", "himself", "she", "her", "hers", "herself", "they", "them", "their", "theirs", "themselves",
        "it", "its", "itself", "you", "your", "yours", "yourself", "we", "us", "our", "ours", "ourselves"
    ]

    static func isStopWord(_ word: String) -> Bool {
        stopWords.contains(word.folded) || isPronoun(word)
    }

    /// True for "him" or "they": somebody the note does not name.
    static func isPronoun(_ word: String) -> Bool {
        pronouns.contains(word.folded)
    }

    /// True for "me", "I", "myself": the person typing, who is never listed as another participant.
    static func refersToWriter(_ word: String) -> Bool {
        ["me", "i", "myself", "mine"].contains(word.folded)
    }

    /// The group member this text names, when exactly one member matches by full name or first name.
    func matchingCandidate(for typed: String) -> String? {
        let words = typed.foldedWords
        guard !words.isEmpty else { return nil }
        let joined = words.joined(separator: " ")
        let exact = candidates.filter { $0.foldedWords.joined(separator: " ") == joined }
        if exact.count == 1 { return exact[0] }
        // "juergen" is how Jürgen is typed without an umlaut
        let spelledOut = candidates.filter { Self.umlautsSpelledOut($0).joined(separator: " ") == joined }
        if exact.isEmpty, spelledOut.count == 1 { return spelledOut[0] }
        guard words.count == 1 else { return nil }
        let byFirstName = candidates.filter { $0.foldedWords.first == words[0] }
        if byFirstName.isEmpty {
            let spelledFirst = candidates.filter { Self.umlautsSpelledOut($0).first == words[0] }
            return spelledFirst.count == 1 ? spelledFirst[0] : nil
        }
        return byFirstName.count == 1 ? byFirstName[0] : nil
    }

    /// True when the word is the first name of more than one member, as "Sam" is with Sam Lee and Sam Patel.
    func fitsSeveral(_ word: String) -> Bool {
        let words = word.foldedWords
        guard words.count == 1, matchingCandidate(for: word) == nil else { return false }
        return candidates.filter { $0.foldedWords.first == words[0] }.count > 1
    }

    /// A name's words with "ü" as "ue", the way they are typed on a keyboard without umlauts.
    static func umlautsSpelledOut(_ name: String) -> [String] {
        name.lowercased()
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ß", with: "ss")
            .foldedWords
    }

    /// Whether a typed word may be a person's name: a group member, a name the tagger found,
    /// or a capitalised word that is not an everyday expense word.
    func plausibleName(_ token: String) -> String? {
        let trimmed = token.trimmingCharacters(in: .punctuationCharacters)
        guard trimmed.count >= 2, trimmed.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "\u{2019}" || $0 == "-" }) else {
            return nil
        }
        if let candidate = matchingCandidate(for: trimmed) { return candidate }
        guard !Self.isStopWord(trimmed), !KeywordCategoryTable.standard.recognises(word: trimmed) else { return nil }
        // "sam" with two Sams in the group is someone, just not someone the note pins down
        if fitsSeveral(trimmed) { return trimmed.sentenceCased }
        let startsUppercase = trimmed.first?.isUppercase == true
        if startsUppercase || taggedNames.contains(trimmed.folded) {
            return trimmed.sentenceCased
        }
        return nil
    }

    /// A two word name: a group member written in full, or two capitalised words that are both plausible names.
    /// When the second word alone is already a member, the first is not part of the name: "Camping Sam".
    func fullName(_ first: String, _ second: String) -> String? {
        if let candidate = matchingCandidate(for: "\(first) \(second)") { return candidate }
        guard first.first?.isUppercase == true, second.first?.isUppercase == true,
              matchingCandidate(for: first) == nil, matchingCandidate(for: second) == nil,
              plausibleName(first) != nil, plausibleName(second) != nil else { return nil }
        return "\(first.sentenceCased) \(second.sentenceCased)"
    }

    /// Whether a word reads as a name right now, used to avoid gluing a third word onto a full name.
    func looksLikeName(_ word: String) -> Bool {
        plausibleName(word) != nil && !["and", "plus", "n"].contains(word.lowercased())
    }

    /// Accepts a name from a model or another source: a member, or a new name that is written in `text`.
    func validatedName(_ typed: String, writtenIn text: String) -> String? {
        let name = typed.tidied
        guard !name.isEmpty, !Self.refersToWriter(name), !Self.isStopWord(name) else { return nil }
        let written = Set(text.foldedWords)
        if let candidate = matchingCandidate(for: name) {
            // A member counts when the note writes their whole name, or writes words that fit only them.
            // "Sam" alone, with two Sams in the group, stays "Sam", so the form asks which one.
            if candidate.foldedWords.allSatisfy(written.contains) { return candidate }
            let writtenPart = name.split(separator: " ").map(String.init).filter { written.contains($0.folded) }
            guard !writtenPart.isEmpty else { return nil }
            let phrase = writtenPart.joined(separator: " ")
            if let only = matchingCandidate(for: phrase) { return only }
            return fitsSeveral(phrase) ? phrase.sentenceCased : nil
        }
        guard name.foldedWords.allSatisfy(written.contains) else { return nil }
        // "pizza" is what was bought, and "Dinner Sam" is the member Sam with a stray word
        let words = name.split(separator: " ").map(String.init)
        guard !words.contains(where: { Self.isStopWord($0) || KeywordCategoryTable.standard.recognises(word: $0) }),
              words.count == 1 || !words.contains(where: { matchingCandidate(for: $0) != nil }) else { return nil }
        guard name.allSatisfy({ $0.isLetter || $0 == " " || $0 == "'" || $0 == "\u{2019}" || $0 == "-" }) else { return nil }
        return name.split(separator: " ").map { String($0).sentenceCased }.joined(separator: " ")
    }

    private static func personalNames(in text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names = Set<String>()
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if tag == .personalName {
                names.insert(String(text[range]).folded)
            }
            return true
        }
        return names
    }
}
