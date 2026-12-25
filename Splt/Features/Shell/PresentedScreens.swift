import ContactsUI
import UIKit

/// What is showing over the app's own screens. SwiftUI drops or delays an alert or sheet that is raised
/// while another is up or still closing, so a screen that has one to show next asks here first.
@MainActor
enum PresentedScreens {
    /// True with no sheet, cover, alert or menu up. A search field in use doesn't count.
    static var isClear: Bool {
        !stack.contains { !($0 is UISearchController) }
    }

    /// Returns once the alert or question just answered has left the screen. Two seconds at most, so what
    /// comes next is never lost.
    static func waitForAlertToClose() async {
        // the button's action can run before the alert has started to close
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<40 where stack.contains(where: { $0 is UIAlertController }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Returns once the contact picker has left the screen after a pick. Two seconds at most, as above.
    static func waitForContactPickerToClose() async {
        for _ in 0..<40 where stack.contains(where: { $0 is CNContactPickerViewController }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Returns once nothing is on its way onto the screen. Two seconds at most.
    static func waitUntilOpened() async {
        // what a cover shows appears just before the cover starts to open
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<40 where stack.contains(where: \.isBeingPresented) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Everything presented over the app's window, the first one up first. The lock has a window of its own.
    private static var stack: [UIViewController] {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        var found: [UIViewController] = []
        var next = windows.first { $0.windowLevel == .normal && !$0.isHidden }?.rootViewController?.presentedViewController
        while let shown = next {
            found.append(shown)
            next = shown.presentedViewController
        }
        return found
    }
}
