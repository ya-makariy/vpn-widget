import Foundation
import Testing
@testable import VPNWidgetCore

@Suite struct PollEngineTests {
    @Test func pollsStateCheckTrafficAndUptime() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        let since = rig.now.now.addingTimeInterval(-600)
        await rig.controller.setExtended("a", ExtendedStatus(lastChange: since, interfaceName: "utun7"))
        await rig.controller.setStats("a", Traffic(bytesIn: 10, bytesOut: 20))
        await rig.interfaces.setLink("a", LinkInfo(interfaceName: "utun5"))
        await rig.interfaces.setTakesOverDNS("a", true)

        let s = await rig.engine.poll()
        let p = try #require(s.profiles.first)
        #expect(p.state == .connected)
        #expect(p.checked)
        #expect(p.result == Rig.ok)
        #expect(p.traffic == Traffic(bytesIn: 10, bytesOut: 20))
        #expect(p.connectedSince == since)
        #expect(p.interfaceName == "utun5")
        #expect(p.takesOverDNS)
        #expect(!p.isPrimaryInterface)
        #expect(s.level == .ok)
    }

    @Test func downProfilesAreNotChecked() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .disconnected])
        let s = await rig.engine.poll()
        #expect(s.profiles[0].state == .disconnected)
        #expect(!s.profiles[0].checked)
        #expect(await rig.checker.calls == 0)
    }

    @Test func noCheckURLMeansNoCheckButTraffic() async throws {
        let a = VPNProfile.test("a", check: nil)
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        await rig.controller.setStats("a", Traffic(bytesIn: 1, bytesOut: 2))
        let s = await rig.engine.poll()
        #expect(!s.profiles[0].checked)
        #expect(s.profiles[0].traffic == Traffic(bytesIn: 1, bytesOut: 2))
        #expect(await rig.checker.calls == 0)
        #expect(s.level == .ok)
    }

    @Test func removedProfileIsNotFound() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        await rig.directory.set([])
        let s = await rig.engine.poll()
        #expect(s.profiles[0].state == .notFound)
    }

    @Test func directoryErrorKeepsLastListing() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        _ = await rig.engine.poll()
        await rig.directory.fail(ActionError("boom"))
        let s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connected)
    }

    @Test func newTunnelFailingItsCheckIsConnectingUntilSettled() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        await rig.checker.set(a.checkURL!.host!, Rig.down)
        await rig.controller.setExtended("a", ExtendedStatus(lastChange: rig.now.now.addingTimeInterval(-5)))

        var s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connecting)
        #expect(!s.profiles[0].checked)
        #expect(s.level == .progress)

        // Still failing after the settle time: the failure counts, and the
        // grace has long passed because failures during settling counted.
        rig.now.advance(40)
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connected)
        #expect(s.profiles[0].checked)
        #expect(s.profiles[0].result.failed)
        #expect(s.level == .problem)
    }

    @Test func settledTunnelFailureIsDoubtfulThenCounts() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        await rig.controller.setExtended("a", ExtendedStatus(lastChange: rig.now.now.addingTimeInterval(-3600)))
        _ = await rig.engine.poll()
        await rig.checker.set(a.checkURL!.host!, Rig.down)

        var s = await rig.engine.poll()
        #expect(s.profiles[0].result.doubtful)
        #expect(s.doubtful)
        #expect(s.level == .ok)

        rig.now.advance(11)
        s = await rig.engine.poll()
        #expect(s.profiles[0].result.failed)
        #expect(s.level == .problem)

        // Down and up again: the failure count starts over.
        await rig.controller.set("a", .disconnected)
        _ = await rig.engine.poll()
        await rig.controller.set("a", .connected)
        s = await rig.engine.poll()
        #expect(s.profiles[0].result.doubtful)
    }

    @Test func uptimeFallsBackToFirstSeen() async throws {
        let a = VPNProfile.test("a", check: nil)
        let rig = Rig(profiles: [a], statuses: ["a": .connected])
        let first = rig.now.now
        var s = await rig.engine.poll()
        #expect(s.profiles[0].connectedSince == first)
        rig.now.advance(100)
        s = await rig.engine.poll()
        #expect(s.profiles[0].connectedSince == first)
    }

    @Test func transitionSinceIsKeptAcrossPolls() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connecting])
        let t0 = rig.now.now
        _ = await rig.engine.poll()
        rig.now.advance(7)
        let s = await rig.engine.poll()
        #expect(s.profiles[0].transitionSince == t0)
    }

    @Test func actionsGoThroughHooksAndErrorsShow() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .disconnected]) { $0.repollAfter = [] }
        await rig.engine.perform(.connect, on: "a")
        #expect(await rig.controller.started == ["a"])

        await rig.controller.failStart(ActionError("refused by the system"))
        await rig.controller.set("a", .disconnected)
        await rig.engine.perform(.connect, on: "a")
        let s = await rig.engine.poll()
        #expect(s.profiles[0].lastActionError == "connect failed: refused by the system")

        await rig.controller.failStart(nil)
        await rig.engine.perform(.connect, on: "a")
        #expect(await rig.engine.poll().profiles[0].lastActionError == nil)
    }

    @Test func reconnectStopsThenStarts() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected]) { $0.repollAfter = []; $0.reconnectWait = .seconds(1) }
        await rig.engine.perform(.reconnect, on: "a")
        #expect(await rig.controller.stopped == ["a"])
        #expect(await rig.controller.started == ["a"])
    }

    @Test func connectAllSkipsConnectedAndAutoConnectHonoursFlag() async throws {
        var a = VPNProfile.test("a")
        var b = VPNProfile.test("b")
        let c = VPNProfile.test("c")
        a.autoConnect = true
        b.autoConnect = true
        let rig = Rig(profiles: [a, b, c], statuses: ["a": .disconnected, "b": .connected, "c": .disconnected]) { $0.repollAfter = [] }
        await rig.engine.autoConnect()
        #expect(await rig.controller.started == ["a"])

        await rig.controller.set("a", .disconnected)
        _ = await rig.engine.poll()
        await rig.engine.connectAll()
        #expect(Set(await rig.controller.started) == ["a", "c"])
    }

    @Test func runPublishesNotifiesAndRechecksQuickly() async throws {
        let a = VPNProfile.test("a")
        let rig = Rig(profiles: [a], statuses: ["a": .connected]) {
            $0.pollInterval = .seconds(10)
            $0.recheckInterval = .milliseconds(20)
            $0.repollAfter = []
        }
        await rig.controller.setExtended("a", ExtendedStatus(lastChange: rig.now.now.addingTimeInterval(-3600)))
        let stream = await rig.engine.snapshots()
        let runner = Task { await rig.engine.run() }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.profiles[0].result.ok == true)
        #expect(await rig.notifier.notices.isEmpty)

        // A failure starts the fast recheck cadence: more polls arrive without a poke.
        await rig.checker.set(a.checkURL!.host!, Rig.down)
        await rig.engine.poke()
        let second = await iterator.next()
        #expect(second?.profiles[0].result.doubtful == true)
        let third = await iterator.next()
        #expect(third != nil)

        // Past the grace, the failure counts and is announced once.
        rig.now.advance(11)
        var announced = false
        for _ in 0..<10 {
            if let s = await iterator.next(), s.profiles[0].result.failed { announced = true; break }
        }
        #expect(announced)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.notifier.notices == [Notice(summary: "A: connected, service not answering", body: "DNS ok · timeout")])
        runner.cancel()
    }

    @Test func handoffShowsConnectingUntilTheClientConnectsOrTimesOut() async throws {
        let a = VPNProfile.test("a", kind: .forticlient)
        let rig = Rig(profiles: [a], statuses: ["a": .disconnected], hooks: HandoffHooks()) { $0.repollAfter = []; $0.handoffTimeout = 60 }
        await rig.engine.perform(.connect, on: "a")
        var s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connecting)
        #expect(s.profiles[0].clientHint == "Click Connect in the client")
        #expect(s.profiles[0].transitionSince == rig.now.now)

        // The client fails briefly, as FortiClient does: still waiting.
        await rig.controller.set("a", .connecting)
        _ = await rig.engine.poll()
        await rig.controller.set("a", .disconnected)
        rig.now.advance(30)
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connecting)

        // Connected: the hand-off is over.
        await rig.controller.set("a", .connected)
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .connected)
        #expect(s.profiles[0].clientHint == nil)
        await rig.controller.set("a", .disconnected)
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .disconnected)

        // Nobody signs in: after the timeout it is disconnected again.
        await rig.engine.perform(.connect, on: "a")
        rig.now.advance(61)
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .disconnected)

        // Disconnect clears a pending hand-off.
        await rig.engine.perform(.connect, on: "a")
        await rig.engine.perform(.disconnect, on: "a")
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .disconnected)
    }

    @Test func dismissedFailureReadsAsDisconnectedUntilItFailsAnew() async throws {
        var a = VPNProfile.test("tunnel:a", kind: .openconnect)
        a.tunnel = TunnelConfig(name: "a", kind: .openconnect, host: "vpn.example", port: 443)
        let rig = Rig(profiles: [a], statuses: ["tunnel:a": .failed]) { $0.repollAfter = [] }
        let failedAt = rig.now.now
        await rig.controller.setExtended("tunnel:a", ExtendedStatus(lastChange: failedAt, message: "Authentication failed"))
        var s = await rig.engine.poll()
        #expect(s.profiles[0].state == .failed)
        #expect(s.level == .problem)

        await rig.engine.dismissFailure(of: "tunnel:a")
        s = await rig.engine.poll()
        #expect(s.profiles[0].state == .disconnected)
        #expect(s.profiles[0].failure == nil)
        #expect(s.level == .off)

        // Connect All treats it as any disconnected profile.
        await rig.engine.connectAll()
        #expect(await rig.controller.started == ["tunnel:a"])

        // The same failure is back after a start, and a new one shows as well.
        await rig.controller.set("tunnel:a", .failed)
        #expect(await rig.engine.poll().profiles[0].state == .failed)
        await rig.engine.dismissFailure(of: "tunnel:a")
        #expect(await rig.engine.poll().profiles[0].state == .disconnected)
        await rig.controller.setExtended("tunnel:a", ExtendedStatus(lastChange: failedAt.addingTimeInterval(60), message: "Authentication failed"))
        #expect(await rig.engine.poll().profiles[0].state == .failed)
    }

    @Test func dismissingClearsTheActionErrorAndNotifiesAboutNothing() async throws {
        var a = VPNProfile.test("tunnel:a", kind: .openconnect)
        a.tunnel = TunnelConfig(name: "a", kind: .openconnect, host: "vpn.example", port: 443)
        let b = VPNProfile.test("b", check: nil)
        let rig = Rig(profiles: [a, b], statuses: ["tunnel:a": .failed, "b": .disconnected]) {
            $0.pollInterval = .seconds(10)
            $0.repollAfter = []
        }
        await rig.controller.setExtended("tunnel:a", ExtendedStatus(lastChange: rig.now.now, message: "Authentication failed"))
        await rig.controller.failStart(ActionError("refused by the system"))
        await rig.engine.perform(.connect, on: "b")
        let stream = await rig.engine.snapshots()
        let runner = Task { await rig.engine.run() }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.profiles[0].state == .failed)
        #expect(first?.profiles[1].lastActionError != nil)

        await rig.engine.dismissFailure(of: "tunnel:a")
        await rig.engine.dismissFailure(of: "b")
        var settled: Snapshot?
        for _ in 0..<10 {
            if let s = await iterator.next(), s.profiles[0].state == .disconnected, s.profiles[1].lastActionError == nil { settled = s; break }
        }
        #expect(settled != nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.notifier.notices.isEmpty)
        runner.cancel()
    }

    @Test func setProfilesReplacesTheList() async throws {
        let a = VPNProfile.test("a")
        let b = VPNProfile.test("b")
        let rig = Rig(profiles: [a], statuses: ["a": .disconnected, "b": .disconnected])
        await rig.directory.set([a, b].map { DiscoveredService(id: $0.id, name: $0.displayName, enabled: true, providerBundleID: nil) })
        await rig.engine.setProfiles([b, a])
        let s = await rig.engine.poll()
        #expect(s.profiles.map(\.id) == ["b", "a"])
    }
}
