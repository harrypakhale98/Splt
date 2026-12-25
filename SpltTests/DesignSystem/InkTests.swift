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
        let colored = ["Ink.secondary", ".paperFooter()", " note(", " footnote("]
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

    /// In landscape a list keeps its headers clear of the camera and the corners. Paper only that wide stood as a
    /// box against the bar, on every page scrolled down in landscape.
    @MainActor @Test func aHeadersPaperReachesTheEdgesOfItsList() async throws {
        let list = List {
            Section {
                Text("Row")
            } header: {
                SectionHeader("Heading").paperHeader()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.red)
        let host = UIHostingController(rootView: list)
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 62, bottom: 0, right: 62)

        // a page narrower than the window, so paper that runs out of the list would show beside it
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        window.overrideUserInterfaceStyle = .light
        let root = UIViewController()
        root.view.backgroundColor = .blue
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        root.addChild(host)
        root.view.addSubview(host.view)
        host.view.frame = CGRect(x: 20, y: 0, width: 360, height: 300)
        host.didMove(toParent: root)
        window.layoutIfNeeded()

        let paper = try #require(rgb(UIColor(Ink.paper).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))))
        var picture = pixels(of: window)
        for _ in 0..<50 where !(0..<300).contains(where: { near(picture(200, $0), paper) }) {
            try await Task.sleep(for: .milliseconds(20))
            picture = pixels(of: window)
        }
        let y = try #require((0..<300).first { near(picture(200, $0), paper) }, "no header was drawn") + 2
        #expect(near(picture(24, y), paper), "the paper stops short of the left edge")
        #expect(near(picture(376, y), paper), "the paper stops short of the right edge")
        #expect(near(picture(16, y), [0, 0, 255]), "the paper runs out of the list on the left")
        #expect(near(picture(384, y), [0, 0, 255]), "the paper runs out of the list on the right")
    }

    private func rgb(_ color: UIColor) -> [Int]? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }

    private func near(_ one: [Int], _ other: [Int]) -> Bool {
        zip(one, other).allSatisfy { abs($0 - $1) <= 3 }
    }

    /// Reads the color of any point of a window.
    @MainActor
    private func pixels(of window: UIWindow) -> (Int, Int) -> [Int] {
        let width = Int(window.bounds.width), height = Int(window.bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            if let picture = image.cgImage { context?.draw(picture, in: window.bounds) }
        }
        return { x, y in (0..<3).map { Int(bytes[(y * width + x) * 4 + $0]) } }
    }

    @Test func directionFollowsTheSign() {
        #expect(Ink.direction(of: 1) == Ink.owed)
        #expect(Ink.direction(of: -1) == Ink.owe)
        #expect(Ink.direction(of: 0) == Ink.text)
    }
}
