// Cameras. macOS has no global default camera; the closest is the user-preferred camera
// (macOS 13+), which FaceTime, Photo Booth and apps that follow systemPreferredCamera respect.
import AVFoundation

func cameraDevices() -> [Dev] {
    var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .continuityCamera]
    if #available(macOS 14.0, *) { types.append(.external) } else { types.append(.externalUnknown) }
    return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        .devices
        .filter { $0.isConnected && !$0.isSuspended }
        .map { Dev(id: 0, uid: $0.uniqueID, name: $0.localizedName, transport: cameraTransport($0)) }
}

/// Reuse CoreAudio transport codes so the shared label/symbol helpers work for cameras too.
private func cameraTransport(_ d: AVCaptureDevice) -> UInt32 {
    if d.deviceType == .continuityCamera { return kAudioDeviceTransportTypeContinuityCaptureWireless }
    if d.deviceType == .builtInWideAngleCamera { return kAudioDeviceTransportTypeBuiltIn }
    return kAudioDeviceTransportTypeUSB
}

func currentCameraUID() -> String? { AVCaptureDevice.systemPreferredCamera?.uniqueID }

func setCamera(_ uid: String) {
    guard let d = AVCaptureDevice(uniqueID: uid) else { return }
    AVCaptureDevice.userPreferredCamera = d
}
