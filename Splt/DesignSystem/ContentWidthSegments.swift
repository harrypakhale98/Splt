import SwiftUI
import UIKit

/// A segmented picker whose segments are as wide as their words need. SwiftUI's own gives every segment the
/// same width, which cuts a long word short beside short ones.
struct ContentWidthSegments<Value: Hashable>: UIViewRepresentable {
    let options: [Value]
    let title: (Value) -> String
    @Binding var selection: Value

    init(_ options: [Value], selection: Binding<Value>, title: @escaping (Value) -> String) {
        self.options = options
        self.title = title
        _selection = selection
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: options.map(title))
        control.apportionsSegmentWidthsByContent = true
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.onPick = { index in
            guard options.indices.contains(index), options[index] != selection else { return }
            selection = options[index]
        }
        let index = options.firstIndex(of: selection) ?? UISegmentedControl.noSegment
        if control.selectedSegmentIndex != index { control.selectedSegmentIndex = index }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        let natural = uiView.intrinsicContentSize
        guard let width = proposal.width, width.isFinite, width > 0 else { return natural }
        return CGSize(width: width, height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var onPick: (Int) -> Void = { _ in }

        @objc func changed(_ control: UISegmentedControl) {
            onPick(control.selectedSegmentIndex)
        }
    }
}
