// Thin CoreAudio helpers: device lists, defaults, transport, volume.
import AudioToolbox
import CoreAudio
import Foundation

enum Kind: String, CaseIterable, Identifiable {
    case output, input, camera
    static let audio: [Kind] = [.output, .input]
    var id: String { rawValue }
    var scope: AudioObjectPropertyScope {
        switch self {
        case .input: kAudioObjectPropertyScopeInput
        case .output: kAudioObjectPropertyScopeOutput
        case .camera: kAudioObjectPropertyScopeGlobal
        }
    }
    var defaultSel: AudioObjectPropertySelector {
        self == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    var title: String {
        switch self {
        case .input: "Microphone"
        case .output: "Output"
        case .camera: "Camera"
        }
    }
}

struct Dev: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: UInt32

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    /// Bluetooth devices expose their MAC as the UID prefix ("EC-73-…:output").
    var bluetoothAddress: String? {
        isBluetooth ? uid.split(separator: ":").first.map { $0.uppercased() } : nil
    }
}

let sys = AudioObjectID(kAudioObjectSystemObject)

func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func str(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
    var a = addr(s)
    var cf: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &cf) == noErr, let v = cf?.takeRetainedValue() else { return nil }
    return v as String
}

func u32(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
    var a = addr(s)
    var v: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v)
    return v
}

func hasStreams(_ id: AudioDeviceID, _ k: Kind) -> Bool {
    var a = addr(kAudioDevicePropertyStreams, k.scope)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr && size > 0
}

func devices(_ k: Kind) -> [Dev] {
    var a = addr(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids)
    return ids.compactMap { id in
        guard hasStreams(id, k), u32(id, kAudioDevicePropertyIsHidden) == 0,
              let uid = str(id, kAudioDevicePropertyDeviceUID),
              let name = str(id, kAudioObjectPropertyName),
              !isPrivateAggregate(uid) else { return nil }
        return Dev(id: id, uid: uid, name: name, transport: u32(id, kAudioDevicePropertyTransportType))
    }
}

/// AVAudioEngine and other clients create these on the fly; they are never user devices.
func isPrivateAggregate(_ uid: String) -> Bool { uid.hasPrefix("CADefaultDeviceAggregate") }

func currentDefault(_ k: Kind) -> AudioDeviceID {
    var a = addr(k.defaultSel)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &id)
    return id
}

func setDefault(_ k: Kind, _ id: AudioDeviceID) {
    var v = id
    let size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var a = addr(k.defaultSel)
    AudioObjectSetPropertyData(sys, &a, 0, nil, size, &v)
    if k == .output {
        var b = addr(kAudioHardwarePropertyDefaultSystemOutputDevice)
        AudioObjectSetPropertyData(sys, &b, 0, nil, size, &v)
    }
}

/// Main volume (output) or input gain, 0...1; nil when the device has no settable control.
func volume(_ id: AudioDeviceID, _ k: Kind) -> Float? {
    var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, k.scope)
    guard AudioObjectHasProperty(id, &a) else { return nil }
    var settable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue else { return nil }
    var v = Float32(0)
    var size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
    return v
}

func setVolume(_ id: AudioDeviceID, _ k: Kind, _ v: Float) {
    var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, k.scope)
    var x = Float32(max(0, min(1, v)))
    AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x)
}

/// Hardware mute on the main element, else on every channel. Returns false when the device has no mute control.
@discardableResult
func setMute(_ id: AudioDeviceID, _ k: Kind, _ on: Bool) -> Bool {
    var any = false
    for el in [kAudioObjectPropertyElementMain] + (1...8).map(UInt32.init) {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: k.scope, mElement: el)
        guard AudioObjectHasProperty(id, &a) else { continue }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue else { continue }
        var v: UInt32 = on ? 1 : 0
        if AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr { any = true }
        if el == kAudioObjectPropertyElementMain && any { break }
    }
    return any
}

func transportLabel(_ t: UInt32) -> String {
    switch t {
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
    case kAudioDeviceTransportTypeUSB: "USB"
    case kAudioDeviceTransportTypeBuiltIn: "Built-in"
    case kAudioDeviceTransportTypeDisplayPort: "DisplayPort"
    case kAudioDeviceTransportTypeHDMI: "HDMI"
    case kAudioDeviceTransportTypeVirtual: "Virtual"
    case kAudioDeviceTransportTypeAggregate: "Aggregate"
    case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: "iPhone"
    case kAudioDeviceTransportTypeAirPlay: "AirPlay"
    default: ""
    }
}

func symbol(for d: Dev?, _ k: Kind) -> String {
    guard let d else { return k == .input ? "mic" : k == .camera ? "web.camera" : "speaker.wave.2" }
    let n = d.name.lowercased()
    if k == .camera {
        switch d.transport {
        case kAudioDeviceTransportTypeContinuityCaptureWireless: return "iphone"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        default: return "web.camera"
        }
    }
    if n.contains("airpods max") { return "airpodsmax" }
    if n.contains("airpods pro") { return "airpodspro" }
    if n.contains("airpods") { return "airpods" }
    if n.contains("webcam") || n.contains("camera") { return "web.camera" }
    switch d.transport {
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
    case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
    case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: return "display"
    case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return "iphone"
    case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
    case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
    default: return k == .input ? "mic" : "hifispeaker"
    }
}
