import AVFoundation

/// The light beside the camera. It works while ARKit runs.
@MainActor
enum Torch {
    static var isOn: Bool { camera?.torchMode == .on }

    private static var camera: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    /// Returns a message for the user when it could not be turned on.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        guard let camera, camera.hasTorch else { return on ? "This iPhone has no light to turn on." : nil }
        do {
            try camera.lockForConfiguration()
            defer { camera.unlockForConfiguration() }
            // Half power is bright enough for the camera and keeps the phone cooler.
            if on && camera.isTorchAvailable { try camera.setTorchModeOn(level: 0.5) }
            else if camera.isTorchModeSupported(.off) { camera.torchMode = .off }
            return on && !isOn ? "The torch is not available right now. Add room lighting instead." : nil
        } catch {
            return on ? "The torch is not available: \(error.localizedDescription)" : nil
        }
    }
}
