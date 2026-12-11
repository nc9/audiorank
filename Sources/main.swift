// AudioRank: menu bar app that keeps ranked preference lists for mics and audio outputs.
// When devices connect/disconnect (or macOS auto-switches right after one does), the default
// becomes the highest-ranked available device. Manual switches at other times are respected.
import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model = Model()
    var item: NSStatusItem!
    let popover = NSPopover()
    var subs = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.toolTip = "AudioRank"

        let host = NSHostingController(rootView: PopoverView(m: model, quit: { NSApp.terminate(nil) }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self

        Publishers.CombineLatest3(model.$current, model.$micsOff, model.$soundOff)
            .map { cur, micsOff, soundOff in
                micsOff ? "mic.slash.fill" : soundOff ? "speaker.slash.fill" : symbol(for: cur[.output], .output)
            }
            .removeDuplicates()
            .sink { [weak self] s in self?.setIcon(s) }
            .store(in: &subs)
        model.$enabled
            .sink { [weak self] on in self?.item.button?.appearsDisabled = !on }
            .store(in: &subs)

        // `--open-menu`: open the popover on launch (used to take the README screenshot)
        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.toggle() }
        }
    }

    private func setIcon(_ s: String) {
        let img = NSImage(systemSymbolName: s, accessibilityDescription: "AudioRank")
            ?? NSImage(systemSymbolName: "hifispeaker.2", accessibilityDescription: "AudioRank")
        img?.isTemplate = true
        item.button?.image = img
    }

    @objc func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.visible = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidClose(_ n: Notification) { model.visible = false }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
