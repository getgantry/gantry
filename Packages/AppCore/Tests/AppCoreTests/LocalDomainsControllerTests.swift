import Foundation
import Testing
@testable import AppCore

@MainActor
@Suite("Local domains controller", .timeLimit(.minutes(1)))
struct LocalDomainsControllerTests {
    func defaults() -> UserDefaults {
        let name = "LocalDomainsControllerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func waitFor(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func offByDefault() {
        let controller = LocalDomainsController(defaults: defaults(), store: InMemoryLocalCertificateStore())
        #expect(!controller.isEnabled)
        #expect(controller.httpPort == 80)
        #expect(controller.httpsPort == 443)
        #expect(!controller.isHTTPSEnabled)
        #expect(controller.httpState == .off)
        #expect(controller.url(forHost: "web.gantry.localhost") == nil)
    }

    @Test func startsAndStopsTheListener() async {
        let store = defaults()
        let controller = LocalDomainsController(defaults: store, store: InMemoryLocalCertificateStore())
        controller.httpPort = 0
        controller.isEnabled = true
        await waitFor { if case .running = controller.httpState { true } else { false } }
        guard case .running(let port) = controller.httpState else {
            Issue.record("listener did not start: \(controller.httpState)")
            return
        }
        #expect(port > 0)
        #expect(controller.url(forHost: "web.gantry.localhost")?.absoluteString == "http://web.gantry.localhost:\(port)")
        #expect(store.bool(forKey: LocalDomainsController.Keys.enabled))
        controller.isEnabled = false
        await waitFor { controller.httpState == .off }
        #expect(controller.httpState == .off)
        #expect(controller.url(forHost: "web.gantry.localhost") == nil)
    }

    @Test func portInUseIsReported() async throws {
        let first = try await LocalDomainProxy.start(port: 0) { _ in nil }
        defer { first.stop() }
        let controller = LocalDomainsController(defaults: defaults(), store: InMemoryLocalCertificateStore())
        controller.httpPort = first.port
        controller.isEnabled = true
        await waitFor { if case .failed = controller.httpState { true } else { false } }
        guard case .failed(let message) = controller.httpState else {
            Issue.record("expected a failure, got \(controller.httpState)")
            return
        }
        #expect(message.contains("\(first.port)"))
    }

    @Test func httpsNeedsTrust() async {
        let certificates = InMemoryLocalCertificateStore()
        let controller = LocalDomainsController(defaults: defaults(), store: certificates)
        controller.httpPort = 0
        controller.httpsPort = 0
        controller.isEnabled = true
        controller.isHTTPSEnabled = true
        await waitFor { controller.certificateExists }
        #expect(controller.certificateExists)
        #expect(!controller.certificateTrusted)
        #expect(controller.httpsState == .off)

        certificates.trustAnswer = false
        await controller.trustCertificate()
        #expect(!controller.certificateTrusted)
        #expect(controller.certificateError != nil)

        certificates.trustAnswer = true
        await controller.trustCertificate()
        #expect(controller.certificateTrusted)
        await waitFor { if case .running = controller.httpsState { true } else { false } }
        #expect(controller.url(forHost: "web.gantry.localhost")?.scheme == "https")

        await controller.removeCertificate()
        #expect(!controller.certificateExists)
        #expect(!controller.isHTTPSEnabled)
        await waitFor { controller.httpsState == .off }
        #expect(controller.url(forHost: "web.gantry.localhost")?.scheme == "http")
        controller.stopAll()
    }
}
