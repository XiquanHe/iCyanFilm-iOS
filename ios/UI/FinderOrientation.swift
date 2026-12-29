#if os(iOS)
import SwiftUI
import UIKit
import CoreMotion

/// Observe the sheet's real interface orientation. The system always owns
/// window rotation, including its status bar, safe areas and home indicator.
struct FinderOrientation: UIViewRepresentable {
    @Binding var turns: Int
    func makeUIView(context:Context) -> FinderWindow { FinderWindow() }
    func updateUIView(_ view:FinderWindow,context:Context) {
        view.changed = { value in if turns != value {turns = value} }
        view.refreshIfNeeded()
    }
    static func dismantleUIView(_ view:FinderWindow,coordinator:()) {view.stop()}
}

final class FinderWindow: UIView {
    private weak var scene: UIWindowScene?
    var changed: ((Int)->Void)?
    private let motion = CMMotionManager()
    private var grip = FinderGrip()
    private var reported: Int?
    private var lastInterface: UIInterfaceOrientation = .unknown

    override func layoutSubviews() {
        super.layoutSubviews()
        // A scene may rotate between landscape sides without changing size.
        refreshIfNeeded()
    }

    private func startTracking() {
        let device = UIDevice.current
        device.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(self,selector:#selector(deviceChanged),
                                               name:UIDevice.orientationDidChangeNotification,object:device)
        deviceChanged()
        guard motion.isAccelerometerAvailable else {return}
        // Direct, low-rate gravity samples continue when UI rotation is locked.
        // Keep neither motion history nor a sensor running outside live view.
        motion.accelerometerUpdateInterval = 0.12
        motion.startAccelerometerUpdates(to:.main) { [weak self] data,error in
            guard let self, self.scene != nil else {return}
            guard let g = data?.acceleration, error == nil else {
                self.motion.stopAccelerometerUpdates()
                self.deviceChanged()
                return
            }
            self.grip.sample(x:g.x,y:g.y,z:g.z)
            self.report()
        }
    }

    @objc private func deviceChanged() {
        if !motion.isAccelerometerActive {
            switch UIDevice.current.orientation {
            case .portrait: grip.held = 0
            case .landscapeLeft: grip.held = 1
            case .portraitUpsideDown: grip.held = 2
            case .landscapeRight: grip.held = -1
            default: break
            }
        }
        report()
    }

    private func report() {
        guard let scene else {return}
        lastInterface = scene.interfaceOrientation
        let interface: Int
        switch scene.interfaceOrientation {
        case .portrait: interface = 0
        case .landscapeRight: interface = 1
        case .portraitUpsideDown: interface = 2
        case .landscapeLeft: interface = -1
        default: return
        }
        let correction = grip.turns(relativeTo:interface)
        guard reported != correction else {return}
        reported = correction
        changed?(correction)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {stop()}
        else {refreshIfNeeded()}
    }

    func refreshIfNeeded() {
        guard let current = window?.windowScene,
              scene !== current || current.interfaceOrientation != lastInterface else {return}
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.window?.windowScene else {return}
            if self.scene !== current {
                self.stop()
                self.scene = current
                self.startTracking()
            }
            self.report()
        }
    }

    func stop() {
        guard scene != nil else {return}
        scene = nil
        motion.stopAccelerometerUpdates()
        let device = UIDevice.current
        NotificationCenter.default.removeObserver(self,name:UIDevice.orientationDidChangeNotification,object:device)
        device.endGeneratingDeviceOrientationNotifications()
        reported = nil
        grip = FinderGrip()
    }
}
#endif
