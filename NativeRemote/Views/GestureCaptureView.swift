import SwiftUI
import UIKit
import QuartzCore

/// UIKit touch surface for the three gesture modes. UIKit touches are used
/// instead of composed SwiftUI gestures because long-press-then-drag,
/// double-tap recognition and relative trackpad motion need one deterministic
/// state machine.
struct GestureCaptureView: UIViewRepresentable {
    let videoSize: CGSize?
    let input: InputQueue
    let mode: GestureMode
    let isEnabled: Bool
    /// First cursor value learned from `/api/status`; applied once as the
    /// starting point for trackpad mode. nil means we have not polled yet.
    let initialCursor: CGPoint?
    let zoomScale: CGFloat
    let panOffset: CGSize
    let onViewportChange: (CGSize) -> Void
    let onZoomChange: (CGFloat) -> Void
    let onPanBy: (CGSize) -> Void

    func makeUIView(context: Context) -> RemoteGestureView {
        let view = RemoteGestureView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = false
        view.inputQueue = input
        view.videoSize = videoSize
        view.zoomScale = zoomScale
        view.panOffset = panOffset
        view.onViewportChange = onViewportChange
        view.onZoomChange = onZoomChange
        view.onPanBy = onPanBy
        view.mode = mode
        view.installZoomRecognizersIfNeeded()
        view.adoptInitialCursorIfNeeded(initialCursor)
        view.setInteractionEnabled(isEnabled)
        return view
    }

    func updateUIView(_ uiView: RemoteGestureView, context: Context) {
        uiView.inputQueue = input
        uiView.videoSize = videoSize
        uiView.zoomScale = zoomScale
        uiView.panOffset = panOffset
        uiView.onViewportChange = onViewportChange
        uiView.onZoomChange = onZoomChange
        uiView.onPanBy = onPanBy
        uiView.adoptInitialCursorIfNeeded(initialCursor)
        if uiView.mode != mode {
            uiView.mode = mode
        }
        uiView.setInteractionEnabled(isEnabled)
    }
}

final class RemoteGestureView: UIView, UIGestureRecognizerDelegate {
    var inputQueue: InputQueue?
    var videoSize: CGSize?
    var zoomScale: CGFloat = 1
    var panOffset: CGSize = .zero
    var onViewportChange: ((CGSize) -> Void)?
    var onZoomChange: ((CGFloat) -> Void)?
    var onPanBy: ((CGSize) -> Void)?

    var mode: GestureMode = .scroll {
        didSet {
            if oldValue != mode {
                cancelActiveGesture(sendRelease: true)
            }
        }
    }

    private var interactionEnabled = true
    private var activeTouch: UITouch?
    private var gestureID: UInt64 = 0
    private var longPressTimer: Timer?

    private var startLocation: CGPoint = .zero
    private var lastMoveLocation: CGPoint = .zero
    private var startNormalized: CGPoint?
    private var lastNormalized: CGPoint?
    private var gestureStartedAt: CFTimeInterval = 0
    private var longPressFired = false
    private var isDragging = false
    private var isScrolling = false
    private var scrollAccumulator: CGFloat = 0
    private var trackpadMoved = false

    private var trackpadCursor = CGPoint(x: 0.5, y: 0.5)
    private var hasAdoptedInitialCursor = false

    private var didInstallZoomRecognizers = false
    private var pinchRecognizer: UIPinchGestureRecognizer?
    private var twoFingerPanRecognizer: UIPanGestureRecognizer?
    private var pinchStartZoom: CGFloat = 1
    private var isPinchingActive = false
    private var isTwoFingerPanningActive = false
    private var twoFingerGestureActive = false
    private var lastReportedViewportSize: CGSize = .zero

    private var lastTapTime: CFTimeInterval = 0
    private var lastTapPoint: CGPoint = .zero

    private let tapMovementThreshold: CGFloat = 8
    private let longPressDuration: TimeInterval = 0.52
    private let doubleTapInterval: CFTimeInterval = 0.34
    private let doubleTapDistance: CGFloat = 0.04
    private let trackpadMoveThreshold: CGFloat = 6
    private let trackpadDragThreshold: CGFloat = 2
    private let scrollStepPoints: CGFloat = 16
    private let trackpadSensitivity: CGFloat = 1.15

    func setInteractionEnabled(_ enabled: Bool) {
        guard enabled != interactionEnabled else { return }
        interactionEnabled = enabled
        isUserInteractionEnabled = enabled
        if !enabled {
            cancelActiveGesture(sendRelease: true)
        }
    }

    func installZoomRecognizersIfNeeded() {
        guard !didInstallZoomRecognizers else { return }
        didInstallZoomRecognizers = true

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        pinch.cancelsTouchesInView = false
        addGestureRecognizer(pinch)
        pinchRecognizer = pinch

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)
        twoFingerPanRecognizer = pan
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isPinchingActive = true
            pinchStartZoom = zoomScale
            updateTwoFingerGestureFlag()
        case .changed:
            let nextZoom = min(3, max(1, pinchStartZoom * recognizer.scale))
            onZoomChange?(nextZoom)
        case .ended, .cancelled, .failed:
            isPinchingActive = false
            updateTwoFingerGestureFlag()
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isTwoFingerPanningActive = true
            updateTwoFingerGestureFlag()
        case .changed:
            let translation = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            if zoomScale > 1.0, translation != .zero {
                onPanBy?(CGSize(width: translation.x, height: translation.y))
            }
        case .ended, .cancelled, .failed:
            isTwoFingerPanningActive = false
            updateTwoFingerGestureFlag()
        default:
            break
        }
    }

    private func updateTwoFingerGestureFlag() {
        let active = isPinchingActive || isTwoFingerPanningActive
        if active && !twoFingerGestureActive {
            cancelActiveGesture(sendRelease: true)
        }
        twoFingerGestureActive = active
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != lastReportedViewportSize else { return }
        lastReportedViewportSize = size
        DispatchQueue.main.async { [weak self] in
            self?.onViewportChange?(size)
        }
    }

    func adoptInitialCursorIfNeeded(_ cursor: CGPoint?) {
        guard !hasAdoptedInitialCursor, let cursor = cursor else { return }
        // Do not change the cursor while a finger is down. The next SwiftUI
        // update (or next status poll) will call us again and adopt it then.
        guard activeTouch == nil else { return }
        hasAdoptedInitialCursor = true
        trackpadCursor = CGPoint(
            x: min(1, max(0, cursor.x)),
            y: min(1, max(0, cursor.y))
        )
    }

    // MARK: - UIKit touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard interactionEnabled, !twoFingerGestureActive else { return }
        if let allTouches = event?.allTouches, allTouches.count >= 2 {
            // Two fingers belong to pinch/two-finger pan; never let the first
            // finger turn into a remote tap/drag when the second finger lands.
            if activeTouch != nil {
                cancelActiveGesture(sendRelease: true)
            }
            return
        }
        guard activeTouch == nil, let touch = touches.first else { return }
        guard videoSize != nil, bounds.width > 0, bounds.height > 0 else { return }

        let location = touch.location(in: self)
        var normalizedStart: CGPoint?
        if mode != .trackpad {
            // Direct modes may only start on the actual video content, not on
            // letterbox bars. Trackpad mode is relative and allows any start.
            guard let point = normalizedPoint(location, clamp: false) else { return }
            normalizedStart = point
        }

        activeTouch = touch
        gestureID &+= 1
        startLocation = location
        lastMoveLocation = location
        startNormalized = normalizedStart
        lastNormalized = normalizedStart
        gestureStartedAt = CACurrentMediaTime()
        longPressFired = false
        isDragging = false
        isScrolling = false
        scrollAccumulator = 0
        trackpadMoved = false

        if mode == .scroll || mode == .trackpad {
            scheduleLongPressTimer(id: gestureID)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: self)
        let previous = lastMoveLocation
        lastMoveLocation = location

        switch mode {
        case .scroll:
            handleScrollMove(location: location, previous: previous)
        case .drag:
            handleDragMove(location: location)
        case .trackpad:
            handleTrackpadMove(location: location, previous: previous)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: self)
        handleTouchUp(at: location, now: CACurrentMediaTime())
        finishGesture()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        cancelActiveGesture(sendRelease: true)
    }

    // MARK: - Per-mode movement

    private func handleScrollMove(location: CGPoint, previous: CGPoint) {
        if isDragging {
            if let point = normalizedPoint(location, clamp: true) {
                lastNormalized = point
                inputQueue?.dragMove(x: Double(point.x), y: Double(point.y))
            }
            return
        }

        let movedBeyondTap = movedBeyond(tapMovementThreshold, from: startLocation, to: location)
        if longPressFired {
            // A long press armed drag; the first meaningful movement starts it.
            if movedBeyondTap, let start = startNormalized {
                isDragging = true
                lastNormalized = start
                inputQueue?.beginDrag(x: Double(start.x), y: Double(start.y))
                if let point = normalizedPoint(location, clamp: true) {
                    lastNormalized = point
                    inputQueue?.dragMove(x: Double(point.x), y: Double(point.y))
                }
            }
            return
        }

        guard movedBeyondTap else { return }
        if !isScrolling {
            isScrolling = true
            cancelLongPressTimer()
        }

        // Finger down (positive dy) means content down => wheel up => positive
        // delta. This mirrors web/app.js one-finger scrolling.
        let deltaY = location.y - previous.y
        scrollAccumulator -= deltaY
        let steps = Int(scrollAccumulator / scrollStepPoints)
        guard steps != 0 else { return }
        scrollAccumulator -= CGFloat(steps) * scrollStepPoints
        let delta = min(30, max(-30, -steps))
        guard delta != 0, let point = normalizedPoint(location, clamp: true) else { return }
        lastNormalized = point
        inputQueue?.scroll(x: Double(point.x), y: Double(point.y), delta: delta)
    }

    private func handleDragMove(location: CGPoint) {
        if !isDragging,
           movedBeyond(tapMovementThreshold, from: startLocation, to: location),
           let start = startNormalized {
            isDragging = true
            lastNormalized = start
            inputQueue?.beginDrag(x: Double(start.x), y: Double(start.y))
        }
        guard isDragging, let point = normalizedPoint(location, clamp: true) else { return }
        lastNormalized = point
        inputQueue?.dragMove(x: Double(point.x), y: Double(point.y))
    }

    private func handleTrackpadMove(location: CGPoint, previous: CGPoint) {
        let dx = location.x - previous.x
        let dy = location.y - previous.y

        if longPressFired {
            if !isDragging {
                guard movedBeyond(trackpadDragThreshold, from: startLocation, to: location) else { return }
                isDragging = true
                inputQueue?.beginDrag(
                    x: Double(trackpadCursor.x),
                    y: Double(trackpadCursor.y)
                )
            }
            updateTrackpadCursor(dx: dx, dy: dy)
            inputQueue?.dragMove(x: Double(trackpadCursor.x), y: Double(trackpadCursor.y))
            return
        }

        if !trackpadMoved {
            guard movedBeyond(trackpadMoveThreshold, from: startLocation, to: location) else { return }
            trackpadMoved = true
            cancelLongPressTimer()
            // Apply the whole displacement since touch-down once the small
            // jitter threshold is crossed, so sliding feels one-to-one and
            // never jumps to an absolute finger position.
            updateTrackpadCursor(
                dx: location.x - startLocation.x,
                dy: location.y - startLocation.y
            )
            inputQueue?.hoverMove(x: Double(trackpadCursor.x), y: Double(trackpadCursor.y))
            return
        }
        updateTrackpadCursor(dx: dx, dy: dy)
        inputQueue?.hoverMove(x: Double(trackpadCursor.x), y: Double(trackpadCursor.y))
    }

    private func updateTrackpadCursor(dx: CGFloat, dy: CGFloat) {
        guard let contentRect = aspectFitRect() else { return }
        let width = max(120, contentRect.width)
        let height = max(120, contentRect.height)
        let nextX = trackpadCursor.x + dx * trackpadSensitivity / width
        let nextY = trackpadCursor.y + dy * trackpadSensitivity / height
        trackpadCursor = CGPoint(
            x: min(1, max(0, nextX)),
            y: min(1, max(0, nextY))
        )
    }

    // MARK: - Release/tap handling

    private func handleTouchUp(at location: CGPoint, now: CFTimeInterval) {
        switch mode {
        case .scroll:
            if isDragging {
                if let point = normalizedPoint(location, clamp: true) ?? lastNormalized {
                    lastNormalized = point
                    trackpadCursor = point
                    inputQueue?.endDrag(x: Double(point.x), y: Double(point.y))
                }
                lastTapTime = 0
            } else if longPressFired {
                if let point = normalizedPoint(location, clamp: true) ?? startNormalized {
                    trackpadCursor = point
                    inputQueue?.rightClick(x: Double(point.x), y: Double(point.y))
                }
                lastTapTime = 0
            } else if isScrolling {
                if let point = normalizedPoint(location, clamp: true) {
                    trackpadCursor = point
                }
                lastTapTime = 0
            } else if let start = startNormalized {
                let point = normalizedPoint(location, clamp: true) ?? start
                trackpadCursor = point
                registerTap(at: point, now: now, requireNearPrevious: true)
            }

        case .drag:
            if isDragging {
                if let point = normalizedPoint(location, clamp: true) ?? lastNormalized {
                    lastNormalized = point
                    trackpadCursor = point
                    inputQueue?.endDrag(x: Double(point.x), y: Double(point.y))
                }
                lastTapTime = 0
            } else if let start = startNormalized {
                let point = normalizedPoint(location, clamp: true) ?? start
                trackpadCursor = point
                registerTap(at: point, now: now, requireNearPrevious: true)
            }

        case .trackpad:
            if isDragging {
                inputQueue?.endDrag(
                    x: Double(trackpadCursor.x),
                    y: Double(trackpadCursor.y)
                )
                lastTapTime = 0
            } else if longPressFired || trackpadMoved {
                // Long press without movement, or a relative-move gesture, is
                // not a click in trackpad mode.
                lastTapTime = 0
            } else {
                registerTap(
                    at: trackpadCursor,
                    now: now,
                    requireNearPrevious: false
                )
            }
        }
    }

    /// The first quick tap is sent immediately (same low-latency behavior as
    /// the web client). A second quick tap replaces nothing: it sends the
    /// server's dedicated `double` action at the new point.
    private func registerTap(
        at point: CGPoint,
        now: CFTimeInterval,
        requireNearPrevious: Bool
    ) {
        let withinTime = lastTapTime > 0 && now - lastTapTime <= doubleTapInterval
        let dx = point.x - lastTapPoint.x
        let dy = point.y - lastTapPoint.y
        let nearPrevious = !requireNearPrevious || (doubleTapDistance * doubleTapDistance > 0
            && dx * dx + dy * dy <= doubleTapDistance * doubleTapDistance)

        if withinTime && nearPrevious {
            inputQueue?.doubleClick(x: Double(point.x), y: Double(point.y))
            lastTapTime = 0
        } else {
            inputQueue?.tap(x: Double(point.x), y: Double(point.y))
            lastTapTime = now
            lastTapPoint = point
        }
    }

    // MARK: - Long press

    private func scheduleLongPressTimer(id: UInt64) {
        cancelLongPressTimer()
        let timer = Timer(timeInterval: longPressDuration, repeats: false) { [weak self] _ in
            self?.longPressTimerFired(id: id)
        }
        // .common includes UITrackingRunLoopMode, so the timer still fires
        // while UIKit is tracking a finger.
        RunLoop.main.add(timer, forMode: .common)
        longPressTimer = timer
    }

    private func cancelLongPressTimer() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func longPressTimerFired(id: UInt64) {
        guard id == gestureID, activeTouch != nil else { return }
        longPressTimer = nil
        longPressFired = true
    }

    // MARK: - Cleanup

    private func cancelActiveGesture(sendRelease: Bool) {
        if isDragging, sendRelease {
            if let point = mode == .trackpad ? trackpadCursor : (lastNormalized ?? startNormalized) {
                inputQueue?.endDrag(x: Double(point.x), y: Double(point.y))
            }
        }
        finishGesture()
    }

    private func finishGesture() {
        cancelLongPressTimer()
        gestureID &+= 1
        activeTouch = nil
        startNormalized = nil
        lastNormalized = nil
        longPressFired = false
        isDragging = false
        isScrolling = false
        scrollAccumulator = 0
        trackpadMoved = false
    }

    // MARK: - Geometry

    private func movedBeyond(_ threshold: CGFloat, from: CGPoint, to: CGPoint) -> Bool {
        let dx = to.x - from.x
        let dy = to.y - from.y
        return dx * dx + dy * dy > threshold * threshold
    }

    private func aspectFitRect() -> CGRect? {
        guard let videoSize = videoSize,
              videoSize.width > 0, videoSize.height > 0,
              bounds.width > 0, bounds.height > 0
        else { return nil }

        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let width = videoSize.width * scale
        let height = videoSize.height * scale
        return CGRect(
            x: (bounds.width - width) / 2,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// Video content rect after local zoom + pan. In direct touch modes this
    /// is what maps finger positions back to the original PC screen 0...1.
    private func displayedContentRect() -> CGRect? {
        guard let base = aspectFitRect() else { return nil }
        let width = base.width * zoomScale
        let height = base.height * zoomScale
        return CGRect(
            x: (bounds.width - width) / 2 + panOffset.width,
            y: (bounds.height - height) / 2 + panOffset.height,
            width: width,
            height: height
        )
    }

    private func normalizedPoint(_ point: CGPoint, clamp: Bool) -> CGPoint? {
        guard let rect = displayedContentRect(), rect.width > 0, rect.height > 0 else { return nil }
        let nx = (point.x - rect.minX) / rect.width
        let ny = (point.y - rect.minY) / rect.height
        if !clamp, nx < 0 || nx > 1 || ny < 0 || ny > 1 {
            return nil
        }
        return CGPoint(
            x: min(1, max(0, nx)),
            y: min(1, max(0, ny))
        )
    }
}
