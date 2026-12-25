import SwiftUI
import AVFoundation
import UIKit
import QuartzCore

/// Hosts the single AVSampleBufferDisplayLayer owned by H264VideoPipeline.
/// The layer is never recreated on SwiftUI updates; only its bounds change.
final class VideoSurfaceController: UIViewController {
    let displayLayer: AVSampleBufferDisplayLayer

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isOpaque = true
        view.clipsToBounds = true

        displayLayer.videoGravity = .resizeAspect
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        displayLayer.frame = view.bounds
        view.layer.addSublayer(displayLayer)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = view.bounds
        CATransaction.commit()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

struct VideoSurfaceView: UIViewControllerRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIViewController(context: Context) -> VideoSurfaceController {
        VideoSurfaceController(displayLayer: displayLayer)
    }

    func updateUIViewController(_ uiViewController: VideoSurfaceController, context: Context) {
        // Intentionally empty: the pipeline owns the layer's contents.
    }
}
