import SwiftUI
import UIKit
import AVKit

/// Hosts VLC's video output.
struct VLCVideoView: UIViewRepresentable {
    let player: LocalPlayer

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        player.attach(v)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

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
