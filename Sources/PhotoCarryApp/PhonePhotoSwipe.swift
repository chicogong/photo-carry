#if os(iOS)
import SwiftUI
#if canImport(PhotoCore)
import PhotoCore
#endif

/// Keep finger movement local to the preview. The library changes only after a completed gesture.
struct PhonePhotoSwipe<Content: View>: View {
    let item: Asset
    let previous: Asset?
    let next: Asset?
    let canGoBack: Bool
    let canGoForward: Bool
    let catalog: Catalog
    let previewPixels: Int
    let canReview: Bool
    let zoom: CGFloat
    let pinching: Bool
    let advance: (Int) -> Void
    let mark: (ReviewAction) -> Void
    let panBy: (CGSize) -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Direction { case undecided, page, review, pan }
    private struct Swipe {
        var owner: String?
        var direction = Direction.undecided
        var distance = CGSize.zero
    }
    @ViewState private var swipe = Swipe()
    @GestureState private var touching = false
    private let markDistance: CGFloat = 68

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let pages = [previous, item, next].compactMap { $0 }
            ZStack {
                Color.black
                ForEach(pages) { page in
                    let current = page.id == item.id
                    let slot: CGFloat = current ? 0 : page.id == previous?.id ? -1 : 1
                    ZStack {
                        if current {
                            content()
                                .offset(swipe.owner == item.id && swipe.direction == .pan ? swipe.distance : .zero)
                        } else {
                            PhoneNeighbor(item: page, catalog: catalog, previewPixels: previewPixels)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .offset(x: slot * size.width + horizontalOffset(size.width), y: current ? verticalOffset : 0)
                    .accessibilityHidden(!current)
                    .allowsHitTesting(current)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: item.id)
            .animation(!reduceMotion && swipe.owner == nil ? .smooth(duration: 0.16) : nil, value: swipe.owner)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .top) {
                if swipe.owner == item.id, swipe.direction == .review, abs(verticalOffset) > 10 {
                    let up = verticalOffset < 0
                    let restore = up && item.review == "pending"
                    let title = up ? (restore ? "恢复标记" : "待删除") : "保留"
                    let armed = abs(swipe.distance.height) >= markDistance
                    let instruction = up && !restore ? "松手加入待删除" : "松手" + title
                    Label(armed ? instruction : title,
                          systemImage: up ? (restore ? "arrow.uturn.backward" : "tray") : "checkmark")
                        .font(.headline).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(up && !restore ? Color(red: 0.65, green: 0.19, blue: 0.13) : Color(red: 0.10, green: 0.40, blue: 0.24), in: Capsule())
                        .opacity(armed ? 1 : 0.75).padding(.top, 16)
                        .accessibilityHidden(true)
                }
            }
            .clipped().contentShape(Rectangle())
            .simultaneousGesture(drag(in: size))
            .onChange(of: touching) { _, active in
                if !active && swipe.owner != nil { swipe = Swipe() }
            }
        }
    }

    private var verticalOffset: CGFloat {
        guard swipe.owner == item.id else { return 0 }
        return swipe.direction == .review ? max(-140, min(140, swipe.distance.height)) : 0
    }

    private func horizontalOffset(_ width: CGFloat) -> CGFloat {
        guard swipe.owner == item.id else { return 0 }
        let x = swipe.distance.width
        guard swipe.direction == .page else { return 0 }
        if (x > 0 && !canGoBack) || (x < 0 && !canGoForward) { return x * 0.20 }
        return max(-width, min(width, x))
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($touching) { _, active, _ in active = true }
            .onChanged { value in
                guard !pinching else { swipe = Swipe(); return }
                // Leave the player's transport and timeline to AVKit.
                if item.isVideo && (value.startLocation.y < 65 || value.startLocation.y > size.height - 85) { return }
                var state = swipe
                if state.owner == nil { state.owner = item.id }
                guard state.owner == item.id else { return }
                let delta = value.translation
                if state.direction == .undecided {
                    if zoom > 1 { state.direction = .pan }
                    else if abs(delta.width) > abs(delta.height) * 1.2 { state.direction = .page }
                    else if canReview && abs(delta.height) > abs(delta.width) * 1.2 { state.direction = .review }
                }
                state.distance = delta
                swipe = state
            }
            .onEnded { value in
                defer { swipe = Swipe() }
                guard swipe.owner == item.id, !pinching else { return }
                switch swipe.direction {
                case .pan:
                    if zoom > 1 { panBy(value.translation) }
                case .page:
                    let x = value.translation.width
                    let projected = value.predictedEndTranslation.width
                    let flick = abs(x) >= 22 && x * projected > 0 && abs(projected) > size.width * 0.38
                    guard zoom == 1, abs(x) >= min(64, size.width * 0.18) || flick else { return }
                    let step = x < 0 ? 1 : -1
                    if step > 0 ? canGoForward : canGoBack { advance(step) }
                case .review:
                    let y = value.translation.height
                    guard zoom == 1, canReview, abs(y) >= markDistance else { return }
                    let action: ReviewAction = y > 0 ? .keep : item.review == "pending" ? .restore : .pending
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { mark(action) }
                case .undecided: break
                }
            }
    }
}

private struct PhoneNeighbor: View {
    let item: Asset
    let catalog: Catalog
    let previewPixels: Int
    @ViewState private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let image = Thumbnails.shared.cached(item, in: catalog, pixels: previewPixels)
                ?? thumbnail ?? Thumbnails.shared.cached(item, in: catalog) {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
        }
        .task(id: item) {
            // A cloud neighbour may use an existing thumbnail, but opening it is the user's choice.
            guard !item.missing, !catalog.source.isCloud,
                  Thumbnails.shared.cached(item, in: catalog, pixels: previewPixels) == nil else { return }
            let image = await Thumbnails.shared.image(item, in: catalog)
            if !Task.isCancelled { thumbnail = image }
        }
    }
}
#endif
