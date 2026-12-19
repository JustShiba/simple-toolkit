import Foundation
import Testing
@testable import SimpleToolkit

@Test func releaseComparison() throws {
    let v = GitHubRelease(tag_name: "v1.10.0", draft: false, prerelease: false)
    #expect(try v.newerThan("1.9.9") == "1.10.0")
    #expect(try v.newerThan("1.10") == nil)
    #expect(try v.newerThan("2.0.0") == nil)
    for invalid in ["", "dev", "1.7.1-beta", "1..2", "v2.-1.2", "v1.8.0/other", "v2.0.0.1"] {
        #expect(GitHubRelease.components(invalid) == nil)
    }
    for release in [GitHubRelease(tag_name: "2.0.0", draft: true, prerelease: false),
                    GitHubRelease(tag_name: "2.0.0", draft: false, prerelease: true)] {
        #expect(throws: URLError.self) { try release.newerThan("1.7.1") }
    }
}

@Test @MainActor func optInCheckAndDailyLimit() async throws {
    let domain = UUID().uuidString
    let d = UserDefaults(suiteName: domain)!
    defer { d.removePersistentDomain(forName: domain) }
    let updates = UpdateChecker(defaults: d, version: "1.7.1") {
        GitHubRelease(tag_name: "v1.8.0", draft: false, prerelease: false)
    }
    updates.schedule()
    #expect(!updates.automatic && updates.status == .idle)
    #expect(d.object(forKey: "updates.attempt") == nil)
    updates.automatic = true
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while updates.status == .checking && ContinuousClock.now < deadline { await Task.yield() }
    #expect(updates.status == .available("1.8.0"))
    let next = UpdateChecker(defaults: d, version: "1.8.0") { throw URLError(.notConnectedToInternet) }
    next.schedule()
    #expect(next.status == .idle)
    next.automatic = false
    next.check()
    while next.status == .checking && ContinuousClock.now < deadline { await Task.yield() }
    #expect(next.status == .failed)
    updates.stop()
    next.stop()
}
