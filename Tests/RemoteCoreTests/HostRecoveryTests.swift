import Testing
@testable import RemoteCore

@Test func waitingHostStartsOnceTailscaleIsThere() {
    #expect(HostRecovery.action(phase: .waiting, tailscaleAddress: nil) == .none)
    #expect(HostRecovery.action(phase: .waiting, tailscaleAddress: "100.64.0.1") == .start)
}

@Test func listeningHostIsLeftAloneWhileItsAddressExists() {
    #expect(HostRecovery.action(phase: .idle(listenAddress: "100.64.0.1"), tailscaleAddress: "100.64.0.1") == .none)
}

@Test func listeningHostRestartsWhenItsAddressIsGone() {
    // Tailscale ausgeschaltet: neu beginnen, der Neustart landet dann im Wartezustand.
    #expect(HostRecovery.action(phase: .idle(listenAddress: "100.64.0.1"), tailscaleAddress: nil) == .restart)
    // Tailscale hat diesem Mac eine andere Adresse gegeben.
    #expect(HostRecovery.action(phase: .idle(listenAddress: "100.64.0.1"), tailscaleAddress: "100.64.0.9") == .restart)
}

@Test func connectedViewerIsNeverInterrupted() {
    #expect(HostRecovery.action(phase: .busy, tailscaleAddress: nil) == .none)
    #expect(HostRecovery.action(phase: .busy, tailscaleAddress: "100.64.0.9") == .none)
}
