import SwiftUI
import UIKit

extension Ink {
    /// Behind a photo shown whole: the receipt and cover viewers. Black, as the Photos app shows a picture.
    static let photoBackdrop = Color.black
}

extension View {
    /// Puts a screen on paper, including lists and forms that draw their own background.
    func paperBackground() -> some View {
        modifier(PaperBackground())
    }

    /// The one style for a section's label: small, secondary, in the case it was written in.
    /// Write the label in sentence case, such as "Paid by" or "Who owes whom".
    func sectionHeaderStyle() -> some View {
        font(.footnote)
            .foregroundStyle(Ink.secondary)
            .textCase(nil)
    }

    /// The backing for a section header in a plain List. Such a header stays at the top while its rows scroll
    /// under it, and on iOS 26 it has no background of its own, so the rows would show through the words. Put it
    /// on every header in a list with `.listStyle(.plain)`. Grouped lists don't pin theirs and don't need it.
    func plainListHeader() -> some View {
        modifier(PlainListHeader())
    }

    /// The one color for the note under a section. A Form's own footer grey is only 3.3:1 on paper
    /// in light mode, too faint for small text.
    func sectionFooterStyle() -> some View {
        foregroundStyle(Ink.secondary)
    }
}

private extension EnvironmentValues {
    /// The appearance of the page a list is on, whatever the bars above it switch to.
    @Entry var pageColorScheme: ColorScheme?
}

private struct PaperBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Ink.paper.ignoresSafeArea())
            .environment(\.pageColorScheme, colorScheme)
    }
}

private struct PlainListHeader: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageColorScheme) private var pageColorScheme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Depth.pageMargin + 4)
            .padding(.vertical, 6)
            .background(Ink.paper)
            // when something dark, such as Settle Up, scrolls under the bar, the system turns the bar and the
            // header pinned below it dark, which would put a black strip across a light page
            .environment(\.colorScheme, pageColorScheme ?? colorScheme)
            .listRowInsets(EdgeInsets())
    }
}

/// A section's label in the one shared style. Use it as a List or Form section header, or above a card.
struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title).sectionHeaderStyle()
    }
}

/// The foot of a list that keeps what needs nothing more from you out of the way, such as friends
/// and groups you settled up with a while ago: one line saying what is hidden and why, and a text
/// button across the row that shows it, or hides it again. Plain text, not a box, since the screen's
/// one primary action is elsewhere. Put it in a section of its own.
struct SettledFoldFooter: View {
    let hint: LocalizedStringKey
    let showTitle: LocalizedStringKey
    let hideTitle: LocalizedStringKey
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(spacing: 2) {
            if !isExpanded {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                Motion.perform { isExpanded.toggle() }
            } label: {
                Text(isExpanded ? hideTitle : showTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Ink.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

extension Typeface {
    /// Sets screen titles in the serif face. Call once at launch.
    @MainActor
    static func installNavigationTitles() {
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle)
        guard let serif = base.withDesign(.serif) else { return }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFont(descriptor: serif, size: 0)]
    }
}

/// The screen's one main action: full width, a slab of ink that sinks when pressed. A disabled
/// button lies flat on the page, so only what can be pressed looks raised.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: Depth.controlRadius, style: .continuous)
        let isRaised = isEnabled && contrast != .increased
        let isDark = colorScheme == .dark
        return configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Ink.paper)
            .multilineTextAlignment(.center)
            .buttonLabelPadding()
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                shape.fill(isEnabled ? Ink.text : Ink.tertiary)
                    .overlay {
                        if isRaised {
                            shape.strokeBorder(
                                Depth.topLight(strength: isDark ? 0.9 : (isPressed ? 0.08 : 0.16)),
                                lineWidth: 1
                            )
                        }
                    }
                    .shadow(
                        color: isRaised ? (isDark ? Color.black.opacity(0.5) : Depth.warmShadow.opacity(0.2)) : .clear,
                        radius: isPressed ? 1 : 4,
                        y: isPressed ? 1 : 3
                    )
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.985 : 1)
            .offset(y: isPressed && !reduceMotion ? 1 : 0)
            .opacity(isPressed && reduceMotion ? 0.7 : 1)
            .motion(Motion.quick, value: isPressed)
    }
}

/// A secondary action beside a primary one: a hairline outline, no fill.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(Ink.text)
            .multilineTextAlignment(.center)
            .buttonLabelPadding()
            .frame(maxWidth: .infinity, minHeight: 52)
            .overlay {
                RoundedRectangle(cornerRadius: Depth.controlRadius, style: .continuous).strokeBorder(Ink.hairline)
            }
            .contentShape(RoundedRectangle(cornerRadius: Depth.controlRadius, style: .continuous))
            .pressEffect(isPressed: configuration.isPressed)
    }
}

private extension View {
    /// Keeps a label off the button's edges wherever the button ends up: when a container shrinks
    /// it to fit, and when large text fills it.
    func buttonLabelPadding() -> some View {
        padding(.horizontal, 24)
            .padding(.vertical, 8)
    }

    func pressEffect(isPressed: Bool) -> some View {
        opacity(isPressed ? 0.7 : 1)
            .motion(Motion.quick, value: isPressed)
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 20) {
        Text("€1,650.07").font(Typeface.hero(size: 52))
        ShareStrip(colors: (0..<6).map { PersonPalette.color(at: $0 * 2) })
        Button("Settle Up") {}.buttonStyle(PrimaryButtonStyle())
        Button("Add Expense") {}.buttonStyle(QuietButtonStyle())
    }
    .padding()
    .background(Ink.paper)
}
