import SwiftUI

/// Maps a single-finger drag to the PC's normalized touch gestures.
///
/// - A touch that moves less than 8 points is sent as `tap` when lifted.
/// - Once the threshold is crossed, `down` is sent at the original location,
///   then the newest point is sent as coalesced `move`s, and lifting sends a
///   final `move` followed by `up`.
/// - Points are mapped into the displayed video rectangle (aspect-fit), not the
///   whole screen, so touches on the black letterbox bars never reach the PC.
struct GestureCaptureView: View {
    let videoSize: CGSize?
    let input: InputQueue
    let isEnabled: Bool

    @State private var isTouching = false
    @State private var isDragging = false
    @State private var startPoint = CGPoint.zero

    private let dragThreshold: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            handleChanged(value, viewSize: proxy.size)
                        }
                        .onEnded { value in
                            handleEnded(value, viewSize: proxy.size)
                        }
                )
        }
        .allowsHitTesting(isEnabled)
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                resetState()
            }
        }
    }

    private func handleChanged(_ value: DragGesture.Value, viewSize: CGSize) {
        guard isEnabled else { return }

        if !isTouching {
            guard let normalizedStart = normalize(
                value.startLocation,
                viewSize: viewSize,
                clamp: false
            ) else { return }
            startPoint = normalizedStart
            isTouching = true
            isDragging = false
        }

        if !isDragging {
            let dx = value.translation.width
            let dy = value.translation.height
            if dx * dx + dy * dy > dragThreshold * dragThreshold {
                isDragging = true
                input.beginDrag(x: Double(startPoint.x), y: Double(startPoint.y))
                if let point = normalize(value.location, viewSize: viewSize, clamp: true) {
                    input.dragMove(x: Double(point.x), y: Double(point.y))
                }
            }
        } else if let point = normalize(value.location, viewSize: viewSize, clamp: true) {
            input.dragMove(x: Double(point.x), y: Double(point.y))
        }
    }

    private func handleEnded(_ value: DragGesture.Value, viewSize: CGSize) {
        if isEnabled, isTouching {
            let finalPoint = normalize(value.location, viewSize: viewSize, clamp: true) ?? startPoint
            if isDragging {
                input.endDrag(x: Double(finalPoint.x), y: Double(finalPoint.y))
            } else {
                input.tap(x: Double(finalPoint.x), y: Double(finalPoint.y))
            }
        }
        resetState()
    }

    private func resetState() {
        isTouching = false
        isDragging = false
        startPoint = .zero
    }

    /// Returns 0...1 coordinates inside the aspect-fit video rectangle.
    /// When `clamp` is false, points on the letterbox bars return nil so a
    /// gesture cannot start there. Once a drag starts, clamping lets the finger
    /// continue past the video edge to reach the PC screen's outermost pixels.
    private func normalize(
        _ point: CGPoint,
        viewSize: CGSize,
        clamp: Bool
    ) -> CGPoint? {
        guard let videoSize = videoSize,
              videoSize.width > 0, videoSize.height > 0,
              viewSize.width > 0, viewSize.height > 0
        else { return nil }

        // AVSampleBufferDisplayLayer.videoGravity == .resizeAspect.
        let scale = min(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let contentWidth = videoSize.width * scale
        let contentHeight = videoSize.height * scale
        let contentRect = CGRect(
            x: (viewSize.width - contentWidth) / 2,
            y: (viewSize.height - contentHeight) / 2,
            width: contentWidth,
            height: contentHeight
        )
        guard contentRect.width > 0, contentRect.height > 0 else { return nil }

        let nx = (point.x - contentRect.minX) / contentRect.width
        let ny = (point.y - contentRect.minY) / contentRect.height
        if !clamp, nx < 0 || nx > 1 || ny < 0 || ny > 1 {
            return nil
        }
        return CGPoint(
            x: min(1, max(0, nx)),
            y: min(1, max(0, ny))
        )
    }
}
