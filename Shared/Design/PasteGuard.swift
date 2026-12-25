import UIKit

/// Cuts a very long text as it is pasted into any text field, in the app and in the share sheet.
///
/// UIKit lays a pasted text out before the app hears of it, and on iOS 26.0 a paragraph past the limit in
/// `drawn` ends the app right there when it is Arabic or mixes writing directions. Cutting the
/// text once the field reports it is too late, so this cuts it on the way in.
@MainActor
final class PasteGuard: NSObject, UITextPasteDelegate {
    static let shared = PasteGuard()

    /// UTF-16 units a field of one line holds after a paste: more than any bank text or receipt email that is read.
    static let oneLine = 4_000

    /// The most of a text that is drawn, in UTF-16 units. Text layout refuses a paragraph of more than 10,240.
    nonisolated static let drawn = 10_000

    func install() {
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(editingBegan), name: name, object: nil)
        }
    }

    @objc private func editingBegan(_ notification: Notification) {
        guard let field = notification.object as? any UITextPasteConfigurationSupporting, field.pasteDelegate == nil else { return }
        field.pasteDelegate = self
    }

    func textPasteConfigurationSupporting(
        _ field: any UITextPasteConfigurationSupporting, combineItemAttributedStrings itemStrings: [NSAttributedString],
        for textRange: UITextRange
    ) -> NSAttributedString {
        // joined without anything between, as UIKit does it
        let pasted = NSMutableAttributedString()
        itemStrings.forEach(pasted.append)
        guard let input = field as? any UITextInput else { return pasted }
        let held = input.offset(from: input.beginningOfDocument, to: input.endOfDocument)
        let replaced = [textRange, input.selectedTextRange].compactMap { $0 }.map { input.offset(from: $0.start, to: $0.end) }.max() ?? 0
        let limit = field is UITextField ? Self.oneLine : Self.drawn
        let kept = pasted.string.cut(toUnits: max(limit - held + replaced, 0))
        return pasted.attributedSubstring(from: NSRange(location: 0, length: kept.utf16.count))
    }
}

extension String {
    /// The start of the text in at most `units` UTF-16 units, without splitting a character.
    func cut(toUnits units: Int) -> String {
        guard utf8.count > units, utf16.count > units else { return self }
        let text = self as NSString
        let end = text.rangeOfComposedCharacterSequence(at: units).location
        return text.substring(to: end)
    }
}
