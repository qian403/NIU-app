#!/usr/bin/env python3
"""Run production Home/Grade SwiftUI screens with isolated synthetic dependencies.

Usage: python3 scripts/check-home-navigation.py --device <booted simulator UDID>
Navigation commands are injected into a temporary copy of HomeView. The actual
stack, destination factory, feature list, grade UI and loading lifecycle are compiled.
Every entry of HomeFeatures is opened once and must reach its own screen.
No real school requests, camera session, credentials or app data are used.
"""
import argparse
import json
import plistlib
from pathlib import Path
import re
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--device", required=True)
parser.add_argument("--manual-first-entry", action="store_true",
                    help="Wait for a real tap on the grade card before running the remaining checks")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
bundle = "dev.chien.niuapp.home-navigation-checks"
home = (root / "Features/Home/Views/HomeView.swift").read_text().split("#Preview")[0]

# Destination -> the screen that must open, by home group. Dropping a feature from the
# app has to be an edit here, not a side effect of a layout change.
GROUPS = {
    "常用": {"moodle": "Moodle", "classSchedule": "ClassSchedule", "academicCalendar": "AcademicCalendar",
             "gradeHistory": "GradeHistory"},
    "課業": {"graduationThreshold": "GraduationThreshold", "coursePlanner": "CoursePlanner",
             "scheduleExchange": "ScheduleFriendsEntry", "enrollmentCertificate": "EnrollmentCertificate"},
    "申請": {"leaveApplication": "LeaveRecords", "scholarships": "ScholarshipsEntry",
             "eventRegistration": "EventRegistration", "parking": "Parking"},
    "校園生活": {"mail": "NativeMail", "libraryCatalog": "LibraryCatalog", "libraryEquipment": "LibraryEquipment",
                 "postalQuery": "PostalQuery", "campusMap": "CampusMap", "lunchPicker": "LunchPicker"},
}
SCREENS = {destination: screen for group in GROUPS.values() for destination, screen in group.items()}
# Reached from the two large buttons and the gear instead of the feature list.
OUTSIDE_LIST = {"attendance", "library", "settings"}

enum_source = home[home.index("private enum HomeDestination"):home.index("    init(_ destination: CampusDestination)")]
destinations = [name.strip() for line in re.findall(r"^    case (.+)$", enum_source, re.M) for name in line.split(",")]
features_start = home.index("private enum HomeFeatures")
features_end = home.index("\n}", features_start)
features = home[features_start:features_end]
entries = re.findall(r'HomeFeature\(title: "([^"]+)", icon: "([^"]+)", destination: \.(\w+)\)', features)
assert len(entries) == features.count("destination:"), "A HomeFeature is not in the one-line form this check reads"
listed = [destination for _, _, destination in entries]
assert sorted(listed) == sorted(set(destinations) - OUTSIDE_LIST), "Every destination needs exactly one home entry"
assert sorted(listed) == sorted(SCREENS), "A home feature appeared or disappeared"
assert len({title for title, _, _ in entries}) == len(entries), "Home feature titles must be distinct"
for title, screens in GROUPS.items():
    marker = "static let common = [" if title == "常用" else f'("{title}", '
    group = features[features.index(marker):].split("]", 1)[0]
    assert set(re.findall(r"destination: \.(\w+)\)", group)) == set(screens), f"Home group {title} changed"
assert ("請假", "leaveApplication") in {(title, destination) for title, _, destination in entries}
assert "featureGrid(HomeFeatures.common" in home and "ForEach(HomeFeatures.groups" in home \
    and "featureGrid(group.features" in home and "HomeRoute(destination: feature.destination)" in home, "A listed feature is not shown"
outside = home[:features_start] + home[features_end:]
for destination in OUTSIDE_LIST:
    assert f"HomeRoute(destination: .{destination})" in outside, f"{destination} lost its home button"
hook = r'''
        .onReceive(Fixture.commands) { command in
            switch command {
FEATURE_COMMANDS            case "back": if !navigationPath.isEmpty { navigationPath.removeLast() }
            case "home": navigationPath = NavigationPath()
            default: break
            }
        }
'''.replace("FEATURE_COMMANDS", "".join(
    f'            case "{name}": navigationPath.append(HomeRoute(destination: .{name}))\n' for name in listed))
assert home.count("        .onAppear {") == 1
home = home.replace("        .onAppear {", hook + "        .onAppear {", 1)
grade = (root / "Features/GradeHistory/Views/GradeHistoryView.swift").read_text()
grade = grade[:grade.index("private struct GradeHistoryCourseDTO")]
model = (root / "Features/GradeHistory/ViewModels/GradeHistoryViewModel.swift").read_text()
assert model.count("        self.cacheDefaults = cacheDefaults") == 1
model = model.replace("        self.cacheDefaults = cacheDefaults",
                      "        defer { Fixture.gradeModels.append(self) }\n        self.cacheDefaults = cacheDefaults", 1)
source = r'''
import SwiftUI
import Combine
import UIKit

@MainActor enum Fixture {
    static let commands = PassthroughSubject<String, Never>()
    static let details = PassthroughSubject<Void, Never>()
    static var gradeModels: [GradeHistoryViewModel] = []
    static var screenAppearances: [String: Int] = [:]
    static var visibleIDs: [String: Set<UUID>] = [:]
    static var visible: Set<String> { Set(visibleIDs.filter { !$0.value.isEmpty }.keys) }
    static var returnHome: (() -> Void)?
    static var finishGrades = true
    static var stage = "cold launch"
    static var driverStarted = false
    static func appeared(_ name: String, id: UUID) {
        screenAppearances[name, default: 0] += 1
        visibleIDs[name, default: []].insert(id)
    }
    static func disappeared(_ name: String, id: UUID) {
        visibleIDs[name]?.remove(id)
    }
}
struct FixtureUser: Equatable {
    let username = "synthetic-student"
    let name = "Synthetic Student"
    let department: String? = "Synthetic Department"
    let grade: String? = "3"
}
@MainActor final class AppState: ObservableObject {
    var currentUser: FixtureUser? = FixtureUser()
    var isAuthenticated = true
    func refreshProfileIfNeeded() async {}
}
@MainActor final class ClassScheduleViewModel: ObservableObject {
    enum State { case idle, loaded }
    var loadState = State.loaded
    var showWebView = false
    var loadGeneration = 0
    func loadSchedule() {}
    func updateForNewTermIfNeeded() {}
    func handleWebResult(_ result: Bool, generation: Int) {}
    func refreshAndWait() async {}
}
@MainActor final class CoursePlannerInbox: ObservableObject {
    static let shared = CoursePlannerInbox()
    struct Delivery: Identifiable, Equatable { let id = UUID() }
    @Published var pending: Delivery?
}
struct HomeUpcomingSection: View {
    let refreshRequest: Int
    var body: some View { Text("Synthetic upcoming") }
}
// No HomeUIFixture double: this builds without DEBUG, so an unguarded use in HomeView fails to compile.
struct ClassScheduleWebView: View {
    let onResult: (Bool) -> Void
    var body: some View { Color.clear }
}
extension Notification.Name {
    static let classScheduleDidUpdate = Notification.Name("fixtureScheduleUpdate")
}
@MainActor final class SSOSessionService {
    static let shared = SSOSessionService()
    var lastFailureMessage: String?
    func requestRefresh(force: Bool) async -> Bool { fatalError("Live SSO is forbidden") }
}
struct GradeHistoryWebView: View {
    let mode: GradeQueryMode
    let onResult: (GradeHistoryWebResult) -> Void
    var body: some View {
        Color.clear.task {
            guard Fixture.finishGrades else { return }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            onResult(.historySuccess(GradeHistoryViewModel.sampleData))
        }
    }
}
struct FixtureScreen: View {
    let name: String
    @State private var showDetail = false
    @State private var identity = UUID()
    @State private var detailIdentity = UUID()
    var body: some View {
        VStack {
            Text(name)
            NavigationLink("Nested detail", destination: Text("View destination"))
        }
        .navigationTitle(name)
        .onAppear { Fixture.appeared(name, id: identity) }
        .onDisappear { Fixture.disappeared(name, id: identity) }
        .onReceive(Fixture.details) { showDetail = true }
        .navigationDestination(isPresented: $showDetail) {
            Text("Nested detail").onAppear { Fixture.appeared("detail", id: detailIdentity) }
                .onDisappear { Fixture.disappeared("detail", id: detailIdentity) }
        }
    }
}
struct MoodleAttendanceScannerView: View {
    let onReturnHome: () -> Void
    @State private var showResult = false
    @State private var identity = UUID()
    @State private var resultIdentity = UUID()
    var body: some View {
        Text("Synthetic scanner")
            .onAppear { Fixture.appeared("attendance", id: identity) }
            .onDisappear { Fixture.disappeared("attendance", id: identity) }
            .onReceive(Fixture.details) { showResult = true }
            .navigationDestination(isPresented: $showResult) {
                Text("Synthetic attendance result")
                    .onAppear { Fixture.appeared("result", id: resultIdentity); Fixture.returnHome = onReturnHome }
                    .onDisappear { Fixture.disappeared("result", id: resultIdentity); Fixture.returnHome = nil }
            }
    }
}
'''
for name in ["Settings", "Moodle", "ClassSchedule", "LibraryCode", "LibraryEquipment", "AcademicCalendar",
             "EventRegistration", "GraduationThreshold", "EnrollmentCertificate", "PostalQuery", "LeaveRecords",
             "Parking", "ScheduleFriendsEntry", "LibraryCatalog", "ScholarshipsEntry", "LunchPicker", "CampusMap",
             "CoursePlanner"]:
    source += f'struct {name}View: View {{ var body: some View {{ FixtureScreen(name: "{name}") }} }}\n'
source += r'''
struct NativeMailView: View {
    let account: String
    let isAuthenticated: Bool
    var body: some View { FixtureScreen(name: "NativeMail") }
}
let featureScreens: [(command: String, screen: String)] = [FEATURE_SCREENS]
struct CheckFailure: Error { let reason: String }
@main struct ChecksApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(AppState())
                .environmentObject(CampusRouter.shared)
                .task {
                    guard !Fixture.driverStarted else { return }
                    Fixture.driverStarted = true
                    // The fixture driver must survive the Home screen's navigation cancellation.
                    Task { await runChecks() }
                }
        }
    }
    @MainActor func require(_ condition: Bool, _ reason: String) throws {
        if !condition { throw CheckFailure(reason: reason) }
    }
    @MainActor func waitFor(timeout: Duration = .seconds(6), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                throw CheckFailure(reason: "Timed out at \(Fixture.stage); models=\(Fixture.gradeModels.count), visible=\(Fixture.visible), appearances=\(Fixture.screenAppearances), depths=\(navigationControllers().map { $0.viewControllers.count })")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(450))
    }
    @MainActor func navigationControllers() -> [UINavigationController] {
        func descendants(_ controller: UIViewController) -> [UINavigationController] {
            ((controller as? UINavigationController).map { [$0] } ?? []) + controller.children.flatMap(descendants)
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).compactMap(\.rootViewController).flatMap(descendants)
    }
    @MainActor func runChecks() async {
        var result: [String: String]
        do {
            try await Task.sleep(for: .seconds(1))
            try require(Fixture.gradeModels.isEmpty, "Home created grade state before opening its destination")
            for feature in featureScreens {
                Fixture.stage = "open \(feature.command)"
                Fixture.commands.send(feature.command)
                try await waitFor { Fixture.visible == [feature.screen] }
                try require(navigationControllers().count == 1 && navigationControllers()[0].viewControllers.count == 2,
                            "\(feature.command) must be one push from Home on the Home stack")
                Fixture.stage = "back from \(feature.command)"
                Fixture.commands.send("back")
                try await waitFor { navigationControllers().first?.viewControllers.count == 1 && Fixture.visible.isEmpty }
            }
            // A shared plan link opens the planner without a tap on Home.
            Fixture.stage = "planner link"
            CoursePlannerInbox.shared.pending = CoursePlannerInbox.Delivery()
            try await waitFor { Fixture.visible == ["CoursePlanner"] }
            try require(navigationControllers().first?.viewControllers.count == 2, "A plan link must replace the Home path")
            CoursePlannerInbox.shared.pending = nil
            Fixture.commands.send("home")
            try await waitFor { navigationControllers().first?.viewControllers.count == 1 && Fixture.visible.isEmpty }
            Fixture.stage = "first grade open"
            let manualEntry = ProcessInfo.processInfo.arguments.contains("--manual-first-entry")
            if !manualEntry { Fixture.commands.send("gradeHistory") }
            try await waitFor(timeout: manualEntry ? .seconds(40) : .seconds(6)) {
                Fixture.gradeModels.first?.loadState == .loaded
            }
            try require(Fixture.gradeModels.count == 1, "The first grade open should construct exactly one model")
            let navigation = navigationControllers()
            try require(navigation.count == 1 && navigation[0].viewControllers.count == 2,
                        "Grades must use the Home stack and retain its back navigation")
            try require(navigation[0].topViewController?.navigationItem.title == "成績查詢",
                        "The first grade destination did not reach the visible navigation column")
            Fixture.stage = "return home"
            Fixture.commands.send("home")
            try await waitFor { navigationControllers().first?.viewControllers.count == 1 }
            Fixture.stage = "second grade open"
            Fixture.commands.send("gradeHistory")
            try await waitFor { Fixture.gradeModels.count == 2 && Fixture.gradeModels.last?.loadState == .loaded }
            try require(navigationControllers().count == 1, "Reopening grades created a nested stack")

            let oldModel = Fixture.gradeModels.last!
            Fixture.finishGrades = false
            oldModel.refresh()
            let oldRequest = oldModel.webViewID
            Fixture.stage = "cancel pending grades"
            Fixture.commands.send("home")
            try await waitFor { !oldModel.isRefreshing }
            oldModel.handleWebResult(.failure("stale fixture"), requestID: oldRequest)
            try require(oldModel.lastRefreshError == nil && oldModel.loadState == .loaded,
                        "Leaving grades allowed its old result to change state")
            Fixture.finishGrades = true
            Fixture.stage = "third grade open"
            Fixture.commands.send("gradeHistory")
            try await waitFor { Fixture.gradeModels.count == 3 && Fixture.gradeModels.last?.loadState == .loaded }

            // A shortcut replaces grades; repeating it must remove subordinate details.
            Fixture.stage = "library shortcut"
            CampusRouter.shared.open(.library)
            try await waitFor { Fixture.visible.contains("LibraryCode") }
            Fixture.stage = "nested library detail"
            Fixture.details.send()
            try await waitFor { Fixture.visible.contains("detail") }
            let libraryCount = Fixture.screenAppearances["LibraryCode", default: 0]
            Fixture.stage = "repeat library shortcut"
            CampusRouter.shared.open(.library)
            try await waitFor { Fixture.screenAppearances["LibraryCode", default: 0] > libraryCount
                && Fixture.visible.contains("LibraryCode") && !Fixture.visible.contains("detail") }
            try require(navigationControllers().first?.viewControllers.count == 2,
                        "A repeated shortcut left an old nested destination")
            Fixture.stage = "attendance shortcut"
            CampusRouter.shared.open(.attendance)
            try await waitFor { Fixture.visible.contains("attendance") }
            Fixture.stage = "attendance result"
            Fixture.details.send()
            try await waitFor { Fixture.returnHome != nil && Fixture.visible.contains("result") }
            Fixture.stage = "attendance to home"
            Fixture.returnHome?()
            try await waitFor { navigationControllers().first?.viewControllers.count == 1
                && !Fixture.visible.contains("result") }
            Fixture.stage = "grades after attendance"
            Fixture.commands.send("gradeHistory")
            try await waitFor { Fixture.gradeModels.count == 4 && Fixture.gradeModels.last?.loadState == .loaded }
            result = ["status": "passed", "checks":
                "every home feature opens its own screen one push from Home and returns, plan link, cold first grade open, native back stack, reopen, loading cancellation, stale result, shortcut replacement, repeated shortcut from detail, attendance result to Home, grade reentry"]
        } catch {
            result = ["status": "failed", "reason": String(describing: error)]
        }
        do {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("result.json")
            try JSONSerialization.data(withJSONObject: result).write(to: url, options: .atomic)
        } catch { print("Unable to write navigation fixture result") }
    }
}
'''
# Grades use the production screen and are covered by the lifecycle steps below the loop.
source = source.replace("FEATURE_SCREENS", ", ".join(
    f'("{name}", "{SCREENS[name]}")' for name in listed if name != "gradeHistory"))


def run(*command, **kwargs):
    return subprocess.run(command, check=True, **kwargs)


with tempfile.TemporaryDirectory(prefix="niu-home-navigation-") as directory:
    folder = Path(directory)
    app = folder / "HomeNavigationChecks.app"
    app.mkdir()
    files = []
    for name, contents in [("HomeView.swift", home), ("GradeHistoryView.swift", grade),
                           ("GradeHistoryViewModel.swift", model), ("Checks.swift", source)]:
        path = folder / name
        path.write_text(contents)
        files.append(path)
    files += [root / "NIU-LiveActivities/CampusNavigation.swift",
              root / "NIU-LiveActivities/ClassScheduleModels.swift",
              root / "NIU-LiveActivities/CustomCourseModels.swift",
              root / "Features/GradeHistory/Models/GradeHistoryModels.swift",
              root / "Shared/Theme/Theme.swift", root / "Shared/Components/NIUComponents.swift",
              root / "Shared/Extensions/View+Extensions.swift"]
    plist = dict(CFBundleIdentifier=bundle, CFBundleName="HomeNavigationChecks",
                 CFBundleExecutable="HomeNavigationChecks", CFBundlePackageType="APPL",
                 CFBundleVersion="1", CFBundleShortVersionString="1.0", MinimumOSVersion="26.0",
                 LSRequiresIPhoneOS=True, UIDeviceFamily=[1, 2], UILaunchScreen={})
    (app / "Info.plist").write_bytes(plistlib.dumps(plist))
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip()
    run("xcrun", "swiftc", "-swift-version", "5", "-sdk", sdk,
        "-target", "arm64-apple-ios26.0-simulator", "-parse-as-library",
        "-module-cache-path", str(folder / "ModuleCache"), *map(str, files),
        "-o", str(app / "HomeNavigationChecks"))
    run("codesign", "--force", "--sign", "-", str(app), stdout=subprocess.DEVNULL)
    run("xcrun", "simctl", "install", args.device, str(app))
    container = Path(subprocess.check_output([
        "xcrun", "simctl", "get_app_container", args.device, bundle, "data"], text=True).strip())
    output = container / "Documents/result.json"
    output.unlink(missing_ok=True)
    launch = ["xcrun", "simctl", "launch", args.device, bundle]
    if args.manual_first_entry:
        launch.append("--manual-first-entry")
    run(*launch)
    try:
        deadline = time.monotonic() + (150 if args.manual_first_entry else 110)
        while not output.exists() and time.monotonic() < deadline:
            time.sleep(0.25)
        if not output.exists():
            raise RuntimeError("No simulator result before the test deadline")
        result = json.loads(output.read_text())
        if result["status"] != "passed":
            raise RuntimeError(result)
        print("PASS: " + result["checks"])
    finally:
        subprocess.run(["xcrun", "simctl", "terminate", args.device, bundle],
                       check=False, capture_output=True)
