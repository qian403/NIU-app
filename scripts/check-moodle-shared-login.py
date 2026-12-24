#!/usr/bin/env python3
"""Run the production Moodle login coalescing against an offline login double."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
service = (ROOT / "Features/Moodle/Services/MoodleService.swift").read_text()
authenticate = service[service.index("    func authenticate(username"):service.index("    private func performLogin(")]
logout = service[service.index("    func logout() {"):].split("\n    }\n", 1)[0] + "\n    }\n"

CHECKS = r'''
import Foundation
extension Notification.Name { static let moodleSessionDidChange = Notification.Name("changed") }
struct Capability { func reset() {} }
enum MoodleAnnouncementReadStore { static func clear() {} }
@MainActor final class Service {
    var authenticationGeneration = 0
    var pendingLogin: (username: String, password: String, generation: Int, task: Task<Void, Error>)?
    let calendarCapability = Capability()
    var published: [String] = []
    var attempts = 0
    var fails = false
    func clearSession(clearPersisted: Bool) { published = [] }
    func performLogin(username: String, password: String, generation: Int) async throws {
        attempts += 1
        try await Task.sleep(for: .milliseconds(80))
        if fails { throw URLError(.timedOut) }
        guard generation == authenticationGeneration else { throw CancellationError() }
        published.append(username)
    }
''' + authenticate + logout + r'''
}
@main struct Checks {
    @MainActor static func outcome(_ task: Task<Void, Error>) async -> String {
        do { try await task.value; return "ok" } catch is CancellationError { return "cancelled" } catch { return "failed" }
    }
    @MainActor static func main() async throws {
        func start(_ s: Service, _ user: String = "a", _ password: String = "p") -> Task<Void, Error> {
            Task { try await s.authenticate(username: user, password: password) }
        }
        func pause() async { try? await Task.sleep(for: .milliseconds(20)) }

        let s = Service()
        let home = start(s), reminders = start(s)
        let both = await [outcome(home), outcome(reminders)]
        precondition(both == ["ok", "ok"] && s.attempts == 1 && s.published == ["a"], "\(both)")
        precondition(s.pendingLogin == nil && s.authenticationGeneration == 1)

        let leaving = start(s), staying = start(s)
        await pause(); leaving.cancel()
        let left = await [outcome(leaving), outcome(staying)]
        precondition(left == ["cancelled", "ok"] && s.attempts == 2, "\(left)")

        let old = start(s); await pause()
        let new = start(s, "b")
        let switched = await [outcome(old), outcome(new)]
        precondition(switched == ["cancelled", "ok"] && s.published.last == "b" && s.pendingLogin == nil, "\(switched)")

        let ending = start(s); await pause()
        s.logout()
        let again = start(s)
        let relogin = await [outcome(ending), outcome(again)]
        precondition(relogin == ["cancelled", "ok"] && s.published == ["a"], "\(relogin)")

        s.fails = true
        let failed = await outcome(start(s))
        s.fails = false
        let retried = await outcome(start(s))
        precondition(failed == "failed" && retried == "ok")
        print("PASS: same-account logins share one attempt; caller cancel, account switch, logout and retry stay isolated")
    }
}
'''
with tempfile.TemporaryDirectory() as directory:
    source = Path(directory) / "Checks.swift"
    source.write_text(CHECKS)
    binary = Path(directory) / "checks"
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=30)
