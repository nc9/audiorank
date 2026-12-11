// AudioRank: menu bar app that keeps ranked preference lists for mics and audio outputs.
// When devices connect/disconnect (or macOS auto-switches right after one does), the default
// becomes the highest-ranked available device. Manual switches at other times are respected.
import AppKit
import CoreAudio

enum Kind: String, CaseIterable {
    case output, input
    var scope: AudioObjectPropertyScope { self == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput }
    var defaultSel: AudioObjectPropertySelector {
        self == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    var title: String { self == .input ? "Microphones" : "Audio outputs" }
}

struct Dev { let id: AudioDeviceID; let uid: String; let name: String }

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
              let name = str(id, kAudioObjectPropertyName) else { return nil }
        return Dev(id: id, uid: uid, name: name)
    }
}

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

func log(_ s: String) {
    print("\(Date()) \(s)")
    fflush(stdout)
}

final class Store {
    private let d = UserDefaults.standard
    func rank(_ k: Kind) -> [String] { d.stringArray(forKey: "rank.\(k.rawValue)") ?? [] }
    func setRank(_ k: Kind, _ r: [String]) { d.set(r, forKey: "rank.\(k.rawValue)") }
    func blocked(_ k: Kind) -> Set<String> { Set(d.stringArray(forKey: "blocked.\(k.rawValue)") ?? []) }
    func setBlocked(_ k: Kind, _ s: Set<String>) { d.set(Array(s), forKey: "blocked.\(k.rawValue)") }
    var names: [String: String] {
        get { d.dictionary(forKey: "names") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "names") }
    }
    var enabled: Bool {
        get { d.object(forKey: "enabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "enabled") }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    var item: NSStatusItem!
    var lastListChange = Date.distantPast

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "hifispeaker.2", accessibilityDescription: "AudioRank")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "AudioRank"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        updateIcon()
        listen()
        Kind.allCases.forEach { enforce($0, reason: "launch") }
        // `--open-menu`: pop the menu on launch (used to take the README screenshot)
        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.item.button?.performClick(nil) }
        }
    }

    // MARK: ranking

    /// Record names, append newly seen devices to the bottom of the list (seed on first run).
    @discardableResult
    func sync(_ k: Kind) -> [Dev] {
        let avail = devices(k)
        var r = store.rank(k)
        var n = store.names
        for dv in avail { n[dv.uid] = dv.name }
        store.names = n
        let unknown = avail.filter { !r.contains($0.uid) }
        if r.isEmpty {
            r = seedOrder(k, unknown).map(\.uid)
            if k == .input {
                store.setBlocked(k, Set(avail.filter { $0.name.contains("AirPods") }.map(\.uid)))
            }
        } else {
            r += unknown.map(\.uid)
        }
        store.setRank(k, r)
        return avail
    }

    func seedOrder(_ k: Kind, _ devs: [Dev]) -> [Dev] {
        let pref = k == .input ? ["RØDE", "MacBook"] : []
        let cur = currentDefault(k)
        func score(_ d: Dev) -> Int {
            if let i = pref.firstIndex(where: { d.name.contains($0) }) { return i }
            if k == .output && d.id == cur { return -1 }
            if k == .input && d.name.contains("AirPods") { return 1000 }
            return 100
        }
        return devs.enumerated()
            .sorted { (score($0.element), $0.offset) < (score($1.element), $1.offset) }
            .map(\.element)
    }

    func enforce(_ k: Kind, reason: String) {
        let avail = sync(k)
        guard store.enabled else { return }
        let blocked = store.blocked(k)
        for uid in store.rank(k) where !blocked.contains(uid) {
            guard let d = avail.first(where: { $0.uid == uid }) else { continue }
            if currentDefault(k) != d.id {
                setDefault(k, d.id)
                log("\(k.rawValue) -> \(d.name) (\(reason))")
            }
            return
        }
    }

    func listen() {
        var a = addr(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(sys, &a, .main) { [weak self] _, _ in
            guard let self else { return }
            self.lastListChange = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                Kind.allCases.forEach { self.enforce($0, reason: "device change") }
            }
        }
        for k in Kind.allCases {
            var b = addr(k.defaultSel)
            AudioObjectAddPropertyListenerBlock(sys, &b, .main) { [weak self] _, _ in
                guard let self else { return }
                // macOS auto-switches right after a device appears; a change outside that window is the user's.
                if Date().timeIntervalSince(self.lastListChange) < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.enforce(k, reason: "auto switch") }
                }
            }
        }
    }

    func updateIcon() { item.button?.appearsDisabled = !store.enabled }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for k in Kind.allCases {
            let avail = sync(k)
            let cur = currentDefault(k)
            let blocked = store.blocked(k)
            let names = store.names
            menu.addItem(header(k.title))
            for (i, uid) in store.rank(k).enumerated() {
                let live = avail.first { $0.uid == uid }
                let name = live?.name ?? names[uid] ?? uid
                var suffix = ""
                if live == nil { suffix += "  · not connected" }
                if blocked.contains(uid) { suffix += "  · never auto" }
                let it = NSMenuItem(title: "\(i + 1). \(name)\(suffix)", action: nil, keyEquivalent: "")
                if live == nil || blocked.contains(uid) {
                    it.attributedTitle = NSAttributedString(
                        string: it.title,
                        attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: 0)])
                }
                it.state = live?.id == cur ? .on : .off
                it.submenu = deviceMenu(k, uid: uid, live: live != nil, blocked: blocked.contains(uid), index: i)
                menu.addItem(it)
            }
            menu.addItem(.separator())
        }
        let auto = NSMenuItem(title: "Auto-switch by rank", action: #selector(toggleEnabled), keyEquivalent: "")
        auto.target = self
        auto.state = store.enabled ? .on : .off
        menu.addItem(auto)
        menu.addItem(action("Sound Settings…", #selector(openSound)))
        menu.addItem(.separator())
        menu.addItem(action("Quit AudioRank", #selector(quit), key: "q"))
    }

    func header(_ t: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: t) }
        let h = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        h.isEnabled = false
        return h
    }

    func action(_ t: String, _ sel: Selector, key: String = "", payload: Any? = nil, enabled: Bool = true) -> NSMenuItem {
        let it = NSMenuItem(title: t, action: sel, keyEquivalent: key)
        it.target = self
        it.representedObject = payload
        it.isEnabled = enabled
        return it
    }

    func deviceMenu(_ k: Kind, uid: String, live: Bool, blocked: Bool, index: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let p = [k.rawValue, uid]
        let count = store.rank(k).count
        m.addItem(action("Use now", #selector(useNow(_:)), payload: p, enabled: live))
        m.addItem(.separator())
        m.addItem(action("Move to top", #selector(moveTop(_:)), payload: p, enabled: index > 0))
        m.addItem(action("Move up", #selector(moveUp(_:)), payload: p, enabled: index > 0))
        m.addItem(action("Move down", #selector(moveDown(_:)), payload: p, enabled: index < count - 1))
        m.addItem(action("Move to bottom", #selector(moveBottom(_:)), payload: p, enabled: index < count - 1))
        m.addItem(.separator())
        let never = action("Never auto-select", #selector(toggleBlock(_:)), payload: p)
        never.state = blocked ? .on : .off
        m.addItem(never)
        m.addItem(action("Forget", #selector(forget(_:)), payload: p, enabled: !live))
        return m
    }

    func payload(_ s: NSMenuItem) -> (Kind, String)? {
        guard let p = s.representedObject as? [String], p.count == 2, let k = Kind(rawValue: p[0]) else { return nil }
        return (k, p[1])
    }

    func reorder(_ s: NSMenuItem, _ f: (inout [String], Int) -> Void) {
        guard let (k, uid) = payload(s) else { return }
        var r = store.rank(k)
        guard let i = r.firstIndex(of: uid) else { return }
        f(&r, i)
        store.setRank(k, r)
        enforce(k, reason: "reordered")
    }

    @objc func useNow(_ s: NSMenuItem) {
        guard let (k, uid) = payload(s), let d = devices(k).first(where: { $0.uid == uid }) else { return }
        setDefault(k, d.id)
        log("\(k.rawValue) -> \(d.name) (manual)")
    }
    @objc func moveTop(_ s: NSMenuItem) { reorder(s) { r, i in r.insert(r.remove(at: i), at: 0) } }
    @objc func moveBottom(_ s: NSMenuItem) { reorder(s) { r, i in r.append(r.remove(at: i)) } }
    @objc func moveUp(_ s: NSMenuItem) { reorder(s) { r, i in if i > 0 { r.swapAt(i, i - 1) } } }
    @objc func moveDown(_ s: NSMenuItem) { reorder(s) { r, i in if i < r.count - 1 { r.swapAt(i, i + 1) } } }

    @objc func toggleBlock(_ s: NSMenuItem) {
        guard let (k, uid) = payload(s) else { return }
        var b = store.blocked(k)
        if b.contains(uid) { b.remove(uid) } else { b.insert(uid) }
        store.setBlocked(k, b)
        enforce(k, reason: "block toggled")
    }

    @objc func forget(_ s: NSMenuItem) {
        guard let (k, uid) = payload(s) else { return }
        store.setRank(k, store.rank(k).filter { $0 != uid })
        var b = store.blocked(k)
        b.remove(uid)
        store.setBlocked(k, b)
    }

    @objc func toggleEnabled() {
        store.enabled.toggle()
        updateIcon()
        if store.enabled { Kind.allCases.forEach { enforce($0, reason: "enabled") } }
    }

    @objc func openSound() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
    }

    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
