// State + policy: ranked lists, enforcement on connect/disconnect, privacy switches,
// live battery, volume, input level and camera-in-use.
import AVFoundation
import Combine
import CoreAudio
import Foundation

func log(_ s: String) {
    print("\(Date()) \(s)")
    fflush(stdout)
}

let debugMeter = CommandLine.arguments.contains("--debug-meter")

struct Row: Identifiable, Equatable {
    let uid: String
    let name: String
    let dev: Dev?
    let blocked: Bool
    let isCurrent: Bool
    var id: String { uid }
}

final class Store {
    private let d = UserDefaults.standard
    func rank(_ k: Kind) -> [String] { d.stringArray(forKey: "rank.\(k.rawValue)") ?? [] }
    func setRank(_ k: Kind, _ r: [String]) { d.set(r, forKey: "rank.\(k.rawValue)") }
    func blocked(_ k: Kind) -> Set<String> { Set(d.stringArray(forKey: "blocked.\(k.rawValue)") ?? []) }
    func setBlocked(_ k: Kind, _ s: Set<String>) { d.set(Array(s).sorted(), forKey: "blocked.\(k.rawValue)") }
    var names: [String: String] {
        get { d.dictionary(forKey: "names") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "names") }
    }
    func flag(_ key: String, default v: Bool) -> Bool { d.object(forKey: key) as? Bool ?? v }
    func setFlag(_ key: String, _ v: Bool) { d.set(v, forKey: key) }
    /// Devices we hardware-muted for privacy ("input|uid"), so turning it off unmutes only those.
    var muted: Set<String> {
        get { Set(d.stringArray(forKey: "privacy.muted") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "privacy.muted") }
    }
    /// Volumes we zeroed for privacy (devices without a mute control), to restore later.
    var savedVolumes: [String: Float] {
        get { d.dictionary(forKey: "privacy.savedVolumes") as? [String: Float] ?? [:] }
        set { d.set(newValue, forKey: "privacy.savedVolumes") }
    }
}

enum MeterState: Equatable { case live, bluetooth, denied, muted, unavailable }

final class Model: ObservableObject {
    private let store = Store()
    @Published private(set) var rows: [Kind: [Row]] = [:]
    @Published private(set) var current: [Kind: Dev] = [:]
    @Published private(set) var volumes: [Kind: Float] = [:]
    @Published private(set) var batteries: [String: Battery] = [:]
    @Published private(set) var level: Float = 0
    @Published private(set) var peak: Float = 0
    @Published private(set) var meter: MeterState = .unavailable
    @Published private(set) var camerasInUse: Set<String> = []
    /// Devices a privacy switch could not silence (no mute and no volume control).
    @Published private(set) var unprotected: [Kind: [String]] = [:]

    @Published var enabled: Bool {
        didSet {
            store.setFlag("enabled", enabled)
            if enabled { Kind.allCases.forEach { enforce($0, reason: "enabled") } }
        }
    }
    @Published var micsOff: Bool {
        didSet {
            store.setFlag("privacy.micsOff", micsOff)
            applyPrivacy(.input, micsOff)
            if visible { startMeter() }
        }
    }
    @Published var soundOff: Bool {
        didSet {
            store.setFlag("privacy.soundOff", soundOff)
            applyPrivacy(.output, soundOff)
        }
    }

    /// True while the popover is open: drives the meter, battery and volume polling.
    var visible = false {
        didSet {
            guard visible != oldValue else { return }
            visible ? startLive() : stopLive()
        }
    }

    private var lastListChange = Date.distantPast
    private var engine: AVAudioEngine?
    private var poll: Timer?
    private var batteryTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var inUseKVO: [NSKeyValueObservation] = []

    init() {
        enabled = store.flag("enabled", default: true)
        micsOff = store.flag("privacy.micsOff", default: false)
        soundOff = store.flag("privacy.soundOff", default: false)
        listen()
        Kind.allCases.forEach { enforce($0, reason: "launch") }
        // didSet does not run in init: re-apply persisted privacy state
        // and undo anything left over from a run that ended with a switch on
        for (k, on) in [(Kind.input, micsOff), (Kind.output, soundOff)] {
            let leftover = (store.muted.union(store.savedVolumes.keys)).contains { $0.hasPrefix("\(k.rawValue)|") }
            if on || leftover { applyPrivacy(k, on) }
        }
        watchCameras()
    }

    // MARK: ranking

    private func available(_ k: Kind) -> [Dev] { k == .camera ? cameraDevices() : devices(k) }

    private func currentUID(_ k: Kind, _ avail: [Dev]) -> String? {
        if k == .camera { return currentCameraUID() }
        let id = currentDefault(k)
        return avail.first { $0.id == id }?.uid
    }

    /// Record names, append newly seen devices to the bottom (seed on first run), publish rows.
    @discardableResult
    func sync(_ k: Kind) -> [Dev] {
        let avail = available(k)
        var r = store.rank(k).filter { !isPrivateAggregate($0) }
        var n = store.names.filter { !isPrivateAggregate($0.key) }
        for dv in avail { n[dv.uid] = dv.name }
        store.names = n
        let unknown = avail.filter { !r.contains($0.uid) }
        if r.isEmpty {
            r = seedOrder(k, unknown).map(\.uid)
            if k == .input { store.setBlocked(k, Set(avail.filter(\.isBluetooth).map(\.uid))) }
        } else {
            r += unknown.map(\.uid)
        }
        store.setRank(k, r)

        let cur = currentUID(k, avail)
        let blocked = store.blocked(k)
        rows[k] = r.map { uid in
            let dev = avail.first { $0.uid == uid }
            return Row(uid: uid, name: dev?.name ?? n[uid] ?? uid, dev: dev,
                       blocked: blocked.contains(uid), isCurrent: dev != nil && dev?.uid == cur)
        }
        current[k] = avail.first { $0.uid == cur }
        if k != .camera, let c = current[k], let v = volume(c.id, k) { volumes[k] = v } else { volumes[k] = nil }
        return avail
    }

    private func seedOrder(_ k: Kind, _ devs: [Dev]) -> [Dev] {
        let cur = currentUID(k, devs)
        func score(_ d: Dev) -> Int {
            switch k {
            case .input:
                if d.name.contains("RØDE") || d.transport == kAudioDeviceTransportTypeUSB { return 0 }
                if d.transport == kAudioDeviceTransportTypeBuiltIn { return 1 }
                return d.isBluetooth ? 1000 : 100
            case .output:
                return d.uid == cur ? -1 : 100
            case .camera:
                // external webcam, then built-in; iPhone Continuity Camera last (it grabs focus on its own)
                switch d.transport {
                case kAudioDeviceTransportTypeUSB: return 0
                case kAudioDeviceTransportTypeBuiltIn: return 1
                default: return 100
                }
            }
        }
        return devs.enumerated()
            .sorted { (score($0.element), $0.offset) < (score($1.element), $1.offset) }
            .map(\.element)
    }

    private func select(_ k: Kind, _ d: Dev) {
        if k == .camera { setCamera(d.uid) } else { setDefault(k, d.id) }
    }

    func enforce(_ k: Kind, reason: String) {
        let avail = sync(k)
        guard enabled else { return }
        let blocked = store.blocked(k)
        let cur = currentUID(k, avail)
        for uid in store.rank(k) where !blocked.contains(uid) {
            guard let d = avail.first(where: { $0.uid == uid }) else { continue }
            if cur != d.uid {
                select(k, d)
                log("\(k.rawValue) -> \(d.name) (\(reason))")
                sync(k)
            }
            return
        }
    }

    private func listen() {
        var a = addr(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(sys, &a, .main) { [weak self] _, _ in
            guard let self else { return }
            self.lastListChange = Date()
            Kind.audio.forEach { self.sync($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                Kind.audio.forEach { self.enforce($0, reason: "device change") }
                // a newly connected device must not slip past an active privacy switch
                if self.micsOff { self.applyPrivacy(.input, true) }
                if self.soundOff { self.applyPrivacy(.output, true) }
                if self.visible { self.refreshBatteries() }
            }
        }
        for k in Kind.audio {
            var b = addr(k.defaultSel)
            AudioObjectAddPropertyListenerBlock(sys, &b, .main) { [weak self] _, _ in
                guard let self else { return }
                self.sync(k)
                // macOS auto-switches right after a device appears; a change outside that window is the user's.
                if Date().timeIntervalSince(self.lastListChange) < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.enforce(k, reason: "auto switch") }
                }
                if k == .input && self.visible { self.startMeter() }
            }
        }
        let nc = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.enforce(.camera, reason: "camera change")
                self.watchCameras()
            })
        }
    }

    // MARK: privacy

    /// Mute (or zero) every device of a kind; undo restores what we changed.
    private func applyPrivacy(_ k: Kind, _ on: Bool) {
        var saved = store.savedVolumes
        var muted = store.muted
        var failed: [String] = []
        for d in devices(k) {
            let key = "\(k.rawValue)|\(d.uid)"
            if on {
                if setMute(d.id, k, true) { muted.insert(key); continue }
                if let v = volume(d.id, k) {
                    if saved[key] == nil { saved[key] = v }
                    AudioRank.setVolume(d.id, k, 0)
                } else {
                    failed.append(d.name)
                }
            } else {
                if muted.remove(key) != nil { setMute(d.id, k, false) }
                if let v = saved.removeValue(forKey: key) { AudioRank.setVolume(d.id, k, v) }
            }
        }
        store.muted = muted
        store.savedVolumes = saved
        unprotected[k] = on ? failed : []
        log(on ? "privacy \(k.rawValue) on; unprotected: \(failed)" : "privacy \(k.rawValue) off")
        sync(k)
    }

    // MARK: camera in use

    private func watchCameras() {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .continuityCamera]
        if #available(macOS 14.0, *) { types.append(.external) } else { types.append(.externalUnknown) }
        inUseKVO = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
            .devices.map { d in
                d.observe(\.isInUseByAnotherApplication, options: [.initial, .new]) { [weak self] dev, _ in
                    let uid = dev.uniqueID
                    let inUse = dev.isInUseByAnotherApplication
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if inUse { self.camerasInUse.insert(uid) } else { self.camerasInUse.remove(uid) }
                    }
                }
            }
    }

    // MARK: actions

    func use(_ k: Kind, _ uid: String) {
        guard let d = available(k).first(where: { $0.uid == uid }) else { return }
        select(k, d)
        log("\(k.rawValue) -> \(d.name) (manual)")
        sync(k)
    }

    func move(_ k: Kind, from: IndexSet, to: Int) {
        var r = store.rank(k)
        r.move(fromOffsets: from, toOffset: to)
        store.setRank(k, r)
        enforce(k, reason: "reordered")
    }

    func move(_ k: Kind, _ uid: String, by delta: Int) {
        var r = store.rank(k)
        guard let i = r.firstIndex(of: uid) else { return }
        let j = max(0, min(r.count - 1, delta == .min ? 0 : delta == .max ? r.count - 1 : i + delta))
        r.insert(r.remove(at: i), at: j)
        store.setRank(k, r)
        enforce(k, reason: "reordered")
    }

    func toggleBlock(_ k: Kind, _ uid: String) {
        var b = store.blocked(k)
        if b.contains(uid) { b.remove(uid) } else { b.insert(uid) }
        store.setBlocked(k, b)
        enforce(k, reason: "block toggled")
    }

    func forget(_ k: Kind, _ uid: String) {
        store.setRank(k, store.rank(k).filter { $0 != uid })
        var b = store.blocked(k)
        b.remove(uid)
        store.setBlocked(k, b)
        sync(k)
    }

    func setVolume(_ k: Kind, _ v: Float) {
        guard let c = current[k] else { return }
        AudioRank.setVolume(c.id, k, v)
        volumes[k] = v
    }

    func battery(for d: Dev?) -> Battery? {
        guard let a = d?.bluetoothAddress else { return nil }
        return batteries[a]
    }

    // MARK: live (popover open)

    private func startLive() {
        Kind.allCases.forEach { sync($0) }
        refreshBatteries()
        startMeter()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            for k in Kind.audio {
                if let c = self.current[k], let v = volume(c.id, k), abs(v - (self.volumes[k] ?? -1)) > 0.001 {
                    self.volumes[k] = v
                }
            }
        }
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshBatteries() }
    }

    private func stopLive() {
        poll?.invalidate()
        batteryTimer?.invalidate()
        stopMeter()
    }

    private func refreshBatteries() {
        DispatchQueue.global(qos: .utility).async {
            let b = readBatteries()
            DispatchQueue.main.async { self.batteries = b }
        }
    }

    func startMeter() {
        stopMeter()
        if micsOff { meter = .muted; return }
        guard let d = current[.input] else { meter = .unavailable; return }
        // Opening a Bluetooth mic switches the headset to its call profile; never do that just to draw a meter.
        if d.isBluetooth { meter = .bluetooth; return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { if self.visible { ok ? self.startMeter() : (self.meter = .denied) } }
            }
            return
        default: meter = .denied; return
        }
        let e = AVAudioEngine() // a fresh engine binds to the current default input
        let node = e.inputNode
        let fmt = node.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { meter = .unavailable; return }
        node.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            let db = 20 * log10(max(rms, 1e-7))
            let v = max(0, min(1, (db + 60) / 60)) // -60 dBFS ... 0 dBFS
            DispatchQueue.main.async {
                guard let self else { return }
                if debugMeter, Int(Date().timeIntervalSince1970 * 10) % 10 == 0 { log(String(format: "meter %.1f dBFS", db)) }
                self.level = max(v, self.level - 0.04)
                self.peak = v >= self.peak ? v : max(v, self.peak - 0.01)
            }
        }
        do {
            try e.start()
            engine = e
            meter = .live
        } catch {
            node.removeTap(onBus: 0)
            meter = .unavailable
        }
    }

    private func stopMeter() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        level = 0
        peak = 0
    }
}
