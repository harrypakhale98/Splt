import SwiftUI
import Testing
import UIKit
@testable import Splt

@Suite("Ink")
struct UIInkTests {
    private func luminance(_ color: Color, _ style: UIUserInterfaceStyle) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return ContrastInk.luminance(.init(red: Double(red), green: Double(green), blue: Double(blue)))
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func textRolesAreLegibleOnPaperAndSheet(style: UIUserInterfaceStyle) {
        for background in [Ink.paper, Ink.sheet] {
            for foreground in [Ink.text, Ink.secondary, Ink.owed, Ink.owe] {
                let lighter = max(luminance(foreground, style), luminance(background, style))
                let darker = min(luminance(foreground, style), luminance(background, style))
                let ratio = (lighter + 0.05) / (darker + 0.05)
                #expect(ratio >= 4.5)
            }
        }
    }

    /// A footer that names no color gets the system's grey, which is only 3.3 to 1 on paper in light mode.
    @Test func everySectionFooterNamesItsColor() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try ["Splt", "SpltShare"].flatMap { folder in
            try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" }
        }
        // the footer's own lines, up to the brace at the same indent
        let footer = try Regex(#"(?m)^( *)\} footer: \{\n((?:.*\n)*?)\1\}"#, as: (Substring, Substring, Substring).self)
        // `note` and `footnote` are screens' own helpers, which set Ink.secondary themselves
        let colored = ["Ink.secondary", ".sectionFooterStyle()", " note(", " footnote("]
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let footers = source.matches(of: footer)
            let written = source.matches(of: /\bfooter: ?\{|\(footer:|, footer:/).count
            #expect(footers.count == written, "\(file.lastPathComponent) has a footer this test can't read")
            for match in footers {
                #expect(
                    colored.contains { match.output.2.contains($0) },
                    "\(file.lastPathComponent): \(match.output.2.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            }
        }
    }

    @Test func directionFollowsTheSign() {
        #expect(Ink.direction(of: 1) == Ink.owed)
        #expect(Ink.direction(of: -1) == Ink.owe)
        #expect(Ink.direction(of: 0) == Ink.text)
    }
}
