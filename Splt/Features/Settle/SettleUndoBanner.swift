import SwiftUI

extension View {
    /// Shows the undo banner above the tab bar and makes the center available to settle sheets.
    /// Apply to the app's TabView.
    func settleUndoBanner() -> some View {
        modifier(SettleUndoBannerModifier())
    }
}

private struct SettleUndoBannerModifier: ViewModifier {
    @State private var center = SettleUndoCenter()
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        placed(content)
            // a payment can't be taken back from here after leaving Splt, which matters with VoiceOver on,
            // where the banner waits for the next settle instead of going after a few seconds
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { center.dismiss() }
            }
    }

    @ViewBuilder
    private func placed(_ content: Content) -> some View {
        if #available(iOS 26.1, *) {
            // The system places the accessory just above the tab bar, whatever its size or state,
            // and gives it the bar's glass.
            content
                .environment(\.settleUndo, center)
                .tabViewBottomAccessory(isEnabled: center.banner != nil) {
                    if let banner = center.banner {
                        SettleUndoBanner(banner: banner, center: center, isAccessory: true)
                    }
                }
        } else {
            content
                .environment(\.settleUndo, center)
                .overlay(alignment: .bottom) {
                    if let banner = center.banner {
                        SettleUndoBanner(banner: banner, center: center, isAccessory: false)
                            .padding(.horizontal, Depth.paperMargin)
                            // iOS 26.0 has no way to sit above the tab bar, so clear its usual height.
                            .padding(.bottom, 96)
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .motionTransition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .motion(Motion.settle, value: center.banner)
        }
    }
}

/// What Settle Up did, with Undo while the payment can be taken back.
struct SettleUndoBanner: View {
    let banner: SettleUndoCenter.Banner
    let center: SettleUndoCenter
    /// Inside the tab bar's accessory, which brings its own glass and has room for one line.
    var isAccessory = false

    @Environment(\.dataServices) private var services

    var body: some View {
        UndoBanner(message: banner.message, isAccessory: isAccessory, undo: undo)
            .motion(Motion.smooth, value: banner)
    }

    private var undo: (() -> Void)? {
        guard banner.offersUndo, let services else { return nil }
        return { center.undo(using: services.payments) }
    }
}
