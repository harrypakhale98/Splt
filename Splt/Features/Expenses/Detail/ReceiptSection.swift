import SwiftUI
import UIKit

struct ReceiptSection: View {
    let model: ExpenseDetailModel
    private let store = PhotoStore.receipts
    @State private var showsFullScreen = false
    /// Whether the photo file is here, checked once per file rather than on every redraw.
    @State private var isOnDevice: Bool

    init(model: ExpenseDetailModel) {
        self.model = model
        // checked up front, so a photo that hasn't arrived never flashes an empty thumbnail first
        _isOnDevice = State(initialValue: model.receiptFileName.map { PhotoStore.receipts.exists($0) } ?? true)
    }

    var body: some View {
        if let fileName = model.receiptFileName {
            Section {
                RaisedRows {
                    Group {
                        if isOnDevice {
                            Button {
                                showsFullScreen = true
                            } label: {
                                HStack(spacing: 12) {
                                    ReceiptThumbnail(fileName: fileName, store: store, side: 88)
                                    Text("View Receipt")
                                    Spacer()
                                }
                            }
                            .accessibilityHint("Opens the receipt photo full screen")
                            .fullScreenCover(isPresented: $showsFullScreen) {
                                FullScreenReceiptView(fileName: fileName, store: store)
                            }
                            .closingSheetsOnLink { showsFullScreen = false }
                        } else {
                            // another phone took it; sync brings it, so this is a wait, not an error
                            Label("The receipt photo hasn't arrived on this iPhone yet.", systemImage: "icloud.and.arrow.down")
                                .labelStyle(.cardRow)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                    .task(id: fileName) {
                        // the photo can arrive by sync while the expense is open, so look again until it does
                        while !Task.isCancelled {
                            isOnDevice = store.exists(fileName)
                            if isOnDevice { break }
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
                }
            } header: {
                SectionHeader("Receipt").paperHeader()
            }
        }
    }
}

/// Keeps a zoomed receipt on screen.
enum ReceiptZoom {
    /// The offset, moved back so the photo's edges never come inside the area it fills. Along a side where
    /// the zoomed photo is still smaller than the area, it stays centered.
    static func held(_ offset: CGSize, scale: CGFloat, photo: CGSize, in area: CGSize) -> CGSize {
        guard photo.width > 0, photo.height > 0 else { return .zero }
        let fit = min(area.width / photo.width, area.height / photo.height)
        let most = CGSize(
            width: max((photo.width * fit * scale - area.width) / 2, 0),
            height: max((photo.height * fit * scale - area.height) / 2, 0)
        )
        return CGSize(
            width: min(max(offset.width, -most.width), most.width),
            height: min(max(offset.height, -most.height), most.height)
        )
    }
}

struct FullScreenReceiptView: View {
    let fileName: String
    let store: PhotoStore

    @Environment(\.dismiss) private var dismiss
    /// The photo, decoded once when the viewer opens rather than on every pinch.
    @State private var image: UIImage?
    @State private var didLoad = false
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    /// The space the photo is fitted into, so a drag can stop at the photo's edges.
    @State private var area: CGSize = .zero

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(magnify)
                        .simultaneousGesture(pan)
                        .onTapGesture(count: 2, perform: reset)
                        .accessibilityLabel("Receipt photo")
                        .accessibilityHint("Double tap to reset the zoom")
                        .accessibilityAddTraits(.isImage)
                } else if didLoad {
                    EmptyStateView(
                        title: "Receipt Unavailable",
                        systemImage: "doc.text.image",
                        description: "The receipt photo couldn't be opened. Close it and try again."
                    )
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                // turning the phone changes where the photo's edges are
                area = size
                offset = held(offset)
                baseOffset = offset
            }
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
            let store = store, fileName = fileName
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = store.image(named: fileName), let image = UIImage(data: data) else { return nil }
                return image.preparingForDisplay() ?? image
            }.value
            didLoad = true
        }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(baseScale * value.magnification, 1), 6)
                offset = held(offset)
            }
            .onEnded { _ in
                baseScale = scale
                baseOffset = offset
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1 else { return }
                offset = held(CGSize(
                    width: baseOffset.width + value.translation.width, height: baseOffset.height + value.translation.height
                ))
            }
            .onEnded { _ in baseOffset = offset }
    }

    private func held(_ offset: CGSize) -> CGSize {
        ReceiptZoom.held(offset, scale: scale, photo: image?.size ?? .zero, in: area)
    }

    private func reset() {
        Motion.perform(Motion.snappy) { scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero }
    }
}
