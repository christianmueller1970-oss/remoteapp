import Foundation
import notify
import IOKit.ps
import IOKit.pwr_mgt
import RemoteCore

/// Hält den Mac wach, solange `KeepAwake` das verlangt, und weckt den Bildschirm für einen Viewer.
///
/// Die Zusage ans System verhindert nur den Ruhezustand durch Untätigkeit: Der Bildschirm darf ausgehen,
/// und Deckel zu oder «Ruhezustand» im Apfel-Menü wirken weiterhin. Endet die App, verfällt die Zusage von selbst.
@MainActor
final class PowerKeeper {
    var enabled: Bool {
        didSet { update() }
    }
    var host: KeepAwake.HostPhase = .off {
        didSet { update() }
    }

    private var assertion: IOPMAssertionID?
    private var displayWake = IOPMAssertionID(kIOPMNullAssertionID)
    private var powerSourceToken: Int32 = -1

    init(enabled: Bool) {
        self.enabled = enabled
        // Netzteil an- oder abgesteckt: neu entscheiden.
        notify_register_dispatch(kIOPSNotifyPowerSource, &powerSourceToken, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// Hält die App den Mac gerade wach?
    var isHolding: Bool { assertion != nil }

    private func update() {
        let wanted = KeepAwake.shouldHold(enabled: enabled, host: host, onACPower: Self.isOnACPower())
        if wanted, assertion == nil {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let reason = "RemoteApp host is reachable" as CFString
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &id)
            if result == kIOReturnSuccess { assertion = id }
        } else if !wanted, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }

    /// Schaltet einen dunklen Bildschirm ein, als hätte jemand am Mac eine Taste gedrückt.
    func wakeDisplay() {
        IOPMAssertionDeclareUserActivity("RemoteApp viewer connected" as CFString, kIOPMUserActiveLocal, &displayWake)
    }

    /// Macs ohne Akku melden immer das Netzteil.
    private static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return true }
        return source as String == kIOPMACPowerKey
    }
}
