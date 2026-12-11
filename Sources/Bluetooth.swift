// Battery levels for connected Bluetooth devices. IOBluetoothDevice's batteryPercent*
// properties are private (what Control Center reads); 0 means "not reported".
import Foundation
import IOBluetooth

struct Battery: Equatable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var single: Int?
    var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && single == nil }
}

/// Keyed by uppercased Bluetooth address ("EC-73-79-5A-F9-B7"). Takes ~0.5s: call off the main thread.
func readBatteries() -> [String: Battery] {
    var out: [String: Battery] = [:]
    for d in (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? [] where d.isConnected() {
        func pct(_ key: String) -> Int? {
            guard d.responds(to: Selector(key)), let n = d.value(forKey: key) as? NSNumber, n.intValue > 0 else { return nil }
            return n.intValue
        }
        let b = Battery(left: pct("batteryPercentLeft"), right: pct("batteryPercentRight"),
                        caseLevel: pct("batteryPercentCase"), single: pct("batteryPercentSingle"))
        if let a = d.addressString, !b.isEmpty { out[a.uppercased()] = b }
    }
    return out
}
