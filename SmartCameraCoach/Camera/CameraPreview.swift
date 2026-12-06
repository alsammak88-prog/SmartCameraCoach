import AVFoundation
import SwiftUI
import UIKit

/// Full-screen live preview backed by `AVCaptureVideoPreviewLayer`.
/// A tap reports the screen point and the matching camera point (0 to 1).
/// A vertical drag reports how far the finger moved down since it began.
struct CameraPreview: UIViewRepresentable {
    enum DragPhase { case began, changed, ended }

    let session: AVCaptureSession
    var onTap: ((CGPoint, CGPoint) -> Void)?
    var onVerticalDrag: ((DragPhase, CGFloat) -> Void)?
    var onLongPress: ((CGPoint, CGPoint) -> Void)?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        let tap = UITapGestureRecognizer(target: view, action: #selector(PreviewView.handleTap(_:)))
        let long = UILongPressGestureRecognizer(target: view, action: #selector(PreviewView.handleLongPress(_:)))
        long.minimumPressDuration = 0.6
        tap.require(toFail: long)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(long)
        let pan = UIPanGestureRecognizer(target: view, action: #selector(PreviewView.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = view
        view.addGestureRecognizer(pan)
        view.onTap = onTap
        view.onVerticalDrag = onVerticalDrag
        view.onLongPress = onLongPress
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.onTap = onTap
        uiView.onVerticalDrag = onVerticalDrag
        uiView.onLongPress = onLongPress
    }

    final class PreviewView: UIView, UIGestureRecognizerDelegate {
        var onTap: ((CGPoint, CGPoint) -> Void)?
        var onVerticalDrag: ((DragPhase, CGFloat) -> Void)?
        var onLongPress: ((CGPoint, CGPoint) -> Void)?

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            // layerClass guarantees the type.
            layer as! AVCaptureVideoPreviewLayer
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            let point = recognizer.location(in: self)
            let devicePoint = videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onTap?(point, devicePoint)
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            let point = recognizer.location(in: self)
            let devicePoint = videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onLongPress?(point, devicePoint)
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                // Count the distance from where the drag was recognised, so it does not jump.
                recognizer.setTranslation(.zero, in: self)
                onVerticalDrag?(.began, 0)
            case .changed:
                onVerticalDrag?(.changed, recognizer.translation(in: self).y)
            case .ended, .cancelled, .failed:
                onVerticalDrag?(.ended, recognizer.translation(in: self).y)
            default:
                break
            }
        }

        /// Only mostly vertical drags count.
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return super.gestureRecognizerShouldBegin(gestureRecognizer)
            }
            let velocity = pan.velocity(in: self)
            return abs(velocity.y) > abs(velocity.x)
        }
    }
}
