import SwiftUI
import UIKit
import AVKit
import MediaPlayer

/// Shows the player's video view. The same view moves between full screen and the mini player.
struct VLCVideoView: UIViewRepresentable {
    let player: LocalPlayer

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.clipsToBounds = true
        container.isUserInteractionEnabled = false
        adopt(into: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        adopt(into: container)
    }

    private func adopt(into container: UIView) {
        let v = player.videoView
        guard v.superview !== container else { return }
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.topAnchor.constraint(equalTo: container.topAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

// MARK: - Gestures

/// Touch handling over the video, done in UIKit so taps, double taps and swipes don't fight.
struct PlayerGestures: UIViewRepresentable {
    var onTap: () -> Void
    var onDoubleTap: (_ rightSide: Bool) -> Void
    var onTwoFingerTap: () -> Void
    var onHorizontalSwipe: (_ forward: Bool) -> Void
    var onVolumeBegan: () -> Void
    var onVolumeChanged: (_ delta: CGFloat) -> Void
    var onVolumeEnded: () -> Void
    var onSwipeDown: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let c = context.coordinator

        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.singleTap(_:)))
        single.require(toFail: double)
        let two = UITapGestureRecognizer(target: c, action: #selector(Coordinator.twoFingerTap(_:)))
        two.numberOfTouchesRequired = 2
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1

        [double, single, two, pan].forEach(v.addGestureRecognizer)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject {
        var parent: PlayerGestures
        private enum Mode { case none, seek, volume, dismiss }
        private var mode = Mode.none
        private var lastY: CGFloat = 0

        init(_ parent: PlayerGestures) { self.parent = parent }

        @objc func singleTap(_ g: UITapGestureRecognizer) { parent.onTap() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            parent.onDoubleTap(g.location(in: v).x > v.bounds.width / 2)
        }

        @objc func twoFingerTap(_ g: UITapGestureRecognizer) { parent.onTwoFingerTap() }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            let t = g.translation(in: v)
            switch g.state {
            case .began:
                let vel = g.velocity(in: v)
                let rightSide = g.location(in: v).x > v.bounds.width / 2
                if abs(vel.x) > abs(vel.y) {
                    mode = .seek
                } else if rightSide {
                    mode = .volume
                    lastY = 0
                    parent.onVolumeBegan()
                } else {
                    mode = .dismiss
                }
            case .changed:
                if mode == .volume {
                    // Full screen height swipe = full volume range.
                    let delta = -(t.y - lastY) / max(v.bounds.height * 0.8, 1)
                    lastY = t.y
                    parent.onVolumeChanged(delta)
                }
            case .ended, .cancelled:
                switch mode {
                case .seek:
                    if t.x > 50 { parent.onHorizontalSwipe(true) }
                    else if t.x < -50 { parent.onHorizontalSwipe(false) }
                case .volume:
                    parent.onVolumeEnded()
                case .dismiss:
                    if t.y > 80 { parent.onSwipeDown() }
                case .none:
                    break
                }
                mode = .none
            default:
                break
            }
        }
    }
}

// MARK: - System volume

/// Changes the phone's real volume. iOS only allows this through MPVolumeView's slider,
/// and having that view on screen also hides the system volume pop-up.
@MainActor
final class SystemVolume {
    static let shared = SystemVolume()
    let view: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        return v
    }()

    var current: Float { AVAudioSession.sharedInstance().outputVolume }

    func set(_ value: Float) {
        let v = max(0, min(1, value))
        view.subviews.compactMap { $0 as? UISlider }.first?.value = v
    }
}

/// Puts the hidden MPVolumeView in the window.
struct VolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let c = UIView(frame: .zero)
        c.isUserInteractionEnabled = false
        c.addSubview(SystemVolume.shared.view)
        return c
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if SystemVolume.shared.view.superview !== uiView { uiView.addSubview(SystemVolume.shared.view) }
    }
}

// MARK: - Orientation

enum Orientation {
    static func set(landscape: Bool) {
        let target: UIInterfaceOrientation = landscape ? .landscapeRight : .portrait
        if #available(iOS 16.0, *) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)) { _ in }
            scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(target.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}

// MARK: - AirPlay

/// Apple's own player, whose AirPlay button sends real video to the TV (MP4/MOV only).
enum AirPlayPresenter {
    static let supportedExtensions: Set<String> = ["mp4", "m4v", "mov"]

    static func present(_ url: URL, startAt: Double) {
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        if startAt > 1 { player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600)) }

        let vc = AVPlayerViewController()
        vc.player = player
        vc.modalPresentationStyle = .fullScreen
        topViewController()?.present(vc, animated: true) { player.play() }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
