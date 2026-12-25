import SwiftUI
import UIKit

/// A group's cover photo, whole, on black. Close closes it.
struct CoverPhotoViewer: View {
    /// Nil once the photo has been removed from the group. One already on screen stays until the viewer closes.
    let fileName: String?
    var store: PhotoStore = .covers

    @Environment(\.dismiss) private var dismiss
    /// The photo, decoded once when the viewer opens.
    @State private var image: UIImage?
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel("Cover Photo")
                        .accessibilityAddTraits(.isImage)
                } else if didLoad {
                    EmptyStateView(
                        title: "Photo Unavailable",
                        systemImage: "photo",
                        description: "The cover photo couldn't be opened. Close it and try again."
                    )
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.photoBackdrop)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .task(id: fileName) {
            guard let fileName else {
                didLoad = true
                return
            }
            let store = store
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = store.image(named: fileName), let image = UIImage(data: data) else { return nil }
                return image.preparingForDisplay() ?? image
            }.value
            didLoad = true
        }
    }
}
