import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct PortManagerTests {
    private nonisolated static let listing = """
    p501
    cnode
    u501
    Ldavid
    f20
    n*:3000
    f21
    n[::1]:3000
    p502
    cPostgres\\x20App
    u501
    Ldavid
    f8
    n127.0.0.1:5432
    p1
    claunchd
    u0
    Lroot
    f9
    n*:22
    p503
    crapportd
    u501
    Ldavid
    f4
    n*:49152
    f5
    n10.0.0.2:5000->10.0.0.3:80
    """

    private func facts(gone: @escaping @Sendable () -> Bool = { false }) -> ProcessFacts {
        ProcessFacts(startedAt: { gone() ? nil : UInt64($0) * 10 },
                     path: { $0 == 503 ? "/usr/libexec/rapportd" : "/opt/bin/\($0)" })
    }

    private func model(_ lab: AppToolLab, gone: @escaping @Sendable () -> Bool = { false }) -> PortManagerModel {
        lab.respond = { _ in AppToolOutput(status: 0, output: Data(Self.listing.utf8)) }
        return PortManagerModel(services: lab.services, options: lab.options(.portManager), facts: facts(gone: gone), uid: 501, pause: { _ in await Task.yield() })
    }

    @Test func readsLsof() {
        let rows = PortList.parse(Self.listing)
        #expect(rows.map(\.port) == [22, 3000, 5432, 49152])
        #expect(rows[1].addresses == ["*:3000", "[::1]:3000"] && rows[1].isOnNetwork)
        #expect(rows[2].process == "Postgres App" && !rows[2].isOnNetwork)
        #expect(rows[1].browserURL?.absoluteString == "http://localhost:3000" && rows[1].copyText == "localhost:3000")
        #expect(PortList.parse("").isEmpty && PortList.parse("garbage\nn:::\np-1\nn*:80").isEmpty)
    }

    @Test func stopsOnlyYourOwn() async throws {
        let lab = try AppToolLab()
        let model = model(lab)
        await model.refresh()
        #expect(model.ports.filter(model.mayStop).map(\.port) == [3000, 5432])
        #expect(!model.visiblePorts.contains { $0.port == 49152 })
        // Nothing before the confirmation, and never for launchd.
        model.confirmStop()
        model.stop = .confirming(try #require(model.ports.first { $0.pid == 1 }))
        model.confirmStop()
        #expect(lab.events("signal").isEmpty)
        model.stop = .confirming(try #require(model.ports.first { $0.port == 3000 }))
        #expect(lab.events("signal").isEmpty)
        model.confirmStop()
        await waitUntil("still there") { if case .stillRunning = model.stop { true } else { false } }
        #expect(lab.events("signal") == ["501 15"])
        model.confirmStop(force: true)
        await waitUntil("forced") { if case .failed = model.stop { true } else { false } }
        #expect(lab.events("signal") == ["501 15", "501 9"])
    }

    @Test func aReusedPidIsNotStopped() async throws {
        let lab = try AppToolLab()
        let model = model(lab)
        await model.refresh()
        var row = try #require(model.ports.first { $0.port == 3000 })
        row.startedAt = 1
        model.stop = .confirming(row)
        model.confirmStop()
        #expect(model.stop == nil && lab.events("signal").isEmpty)
    }

    @Test func refreshingEndsWithItsCard() async throws {
        let lab = try AppToolLab()
        let model = PortManagerModel(services: lab.services, options: lab.options(.portManager), facts: facts(), uid: 501)
        let task = Task { await model.keepRefreshing() }
        await waitUntil("listed") { model.hasLoaded }
        task.cancel()
        await task.value
        #expect(lab.commands == [PortList.command])
    }

    @Test func itDraws() async throws {
        let lab = try AppToolLab()
        let model = model(lab)
        try renderToolView(PortManagerCard(model: model, isLive: false), name: "app-ports-loading")
        await model.refresh()
        try renderToolView(PortManagerCard(model: model, isLive: false), name: "app-ports")
        model.stop = .confirming(try #require(model.ports.first { $0.port == 3000 }))
        try renderToolView(PortManagerCard(model: model, isLive: false), name: "app-ports-confirm")
        model.stop = .stillRunning(try #require(model.ports.first { $0.port == 3000 }))
        try renderToolView(PortManagerCard(model: model, isLive: false), name: "app-ports-force")
        try renderSettings(AnyView(PortManagerSettings(model: model)), name: "ports")
    }
}
