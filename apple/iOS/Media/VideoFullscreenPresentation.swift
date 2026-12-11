import SwiftUI
import UIKit

/// Keep the detail view and its playback session mounted beneath a fullscreen video surface.
struct VideoFullscreenPresentation: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let canRotateToFullscreen: Bool
    let content: PultraVideoSurface
    let onDetach: () -> Void

    func makeUIViewController(context: Context) -> PresentationAnchor { PresentationAnchor() }

    func updateUIViewController(_ anchor: PresentationAnchor, context: Context) {
        anchor.update(self)
    }

    static func dismantleUIViewController(_ anchor: PresentationAnchor, coordinator: ()) {
        anchor.detach()
    }

    final class PresentationAnchor: UIViewController {
        private var presentation: VideoFullscreenPresentation?
        private var host: VideoHostingController?
        private var originalOrientation: UIInterfaceOrientation = .unknown
        private var lastOrientation: UIInterfaceOrientation = .unknown

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            lastOrientation = view.window?.windowScene?.videoOrientation ?? .unknown
            synchronize()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            observeRotation()
        }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.observeRotation() }
        }

        func update(_ presentation: VideoFullscreenPresentation) {
            self.presentation = presentation
            if let host { host.rootView = presentation.content }
            synchronize()
        }

        func detach() {
            if host != nil || presentation?.isPresented == true { presentation?.onDetach() }
            presentation = nil
            dismissVideo()
        }

        private func synchronize() {
            guard let presentation, let scene = viewIfLoaded?.window?.windowScene else { return }
            if presentation.isPresented {
                guard host == nil else { return }
                let video = VideoHostingController(rootView: presentation.content)
                video.modalPresentationStyle = .overFullScreen
                video.modalPresentationCapturesStatusBarAppearance = true
                video.view.backgroundColor = .black
                video.orientationChanged = { [weak self] in self?.observeRotation() }
                originalOrientation = scene.videoOrientation
                lastOrientation = originalOrientation
                host = video
                present(video, animated: false) { [weak self, weak video] in
                    guard let self, let video, self.host === video else { return }
                    video.setNeedsUpdateOfSupportedInterfaceOrientations()
                    if !scene.videoOrientation.isLandscape && video.view.window?.allowsVideoRotation == true {
                        // Windowed iPad scenes can keep their assigned geometry. The surface still fills the window.
                        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
                    }
                }
            } else {
                dismissVideo()
            }
        }

        private func dismissVideo() {
            guard let video = host else { return }
            let window = video.viewIfLoaded?.window ?? viewIfLoaded?.window
            let scene = window?.windowScene
            let orientation = originalOrientation
            host = nil
            video.orientationChanged = nil
            originalOrientation = .unknown
            video.dismiss(animated: false) { [weak self] in
                self?.setNeedsUpdateOfSupportedInterfaceOrientations()
                if let scene, let mask = orientation.mask, scene.videoOrientation != orientation,
                   window?.allowsVideoRotation == true {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
                }
            }
        }

        private func observeRotation() {
            guard let scene = viewIfLoaded?.window?.windowScene else { return }
            let orientation = scene.videoOrientation
            guard orientation != .unknown, orientation != lastOrientation else { return }
            let before = lastOrientation
            lastOrientation = orientation
            guard before != .unknown else { return }

            // Defer binding changes until UIKit has finished the current layout pass.
            Task { @MainActor [weak self] in
                guard let self, let presentation, orientation == lastOrientation else { return }
                if host == nil && !presentation.isPresented && presentation.canRotateToFullscreen &&
                    before.isPortrait && orientation.isLandscape {
                    presentation.isPresented = true
                } else if host != nil && presentation.isPresented && before.isLandscape && orientation.isPortrait {
                    originalOrientation = orientation
                    presentation.isPresented = false
                }
            }
        }
    }
}

private final class VideoHostingController: UIHostingController<PultraVideoSurface> {
    var orientationChanged: (() -> Void)?

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        orientationChanged?()
    }
}

private extension UIInterfaceOrientation {
    var mask: UIInterfaceOrientationMask? {
        switch self {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return nil
        }
    }
}

private extension UIWindowScene {
    var videoOrientation: UIInterfaceOrientation {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return effectiveGeometry.interfaceOrientation }
        #endif
        return interfaceOrientation
    }
}

private extension UIWindow {
    var allowsVideoRotation: Bool {
        guard traitCollection.userInterfaceIdiom == .pad else { return true }
        guard let screen = windowScene?.screen else { return false }
        // In Split View and Stage Manager the user controls the window's size and orientation.
        let frame = convert(bounds, to: screen.coordinateSpace)
        return abs(frame.width - screen.bounds.width) < 1 && abs(frame.height - screen.bounds.height) < 1
    }
}
