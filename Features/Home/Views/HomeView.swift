import SwiftUI

private enum HomeDestination: Hashable {
    case settings, moodle, classSchedule, library, academicCalendar, attendance
    case eventRegistration, gradeHistory, graduationThreshold, mail, enrollmentCertificate, scholarships, postalQuery, libraryEquipment
    case leaveApplication, lunchPicker, campusMap, scheduleExchange, libraryCatalog, parking, coursePlanner

    init(_ destination: CampusDestination) {
        switch destination {
        case .classSchedule: self = .classSchedule
        case .academicCalendar: self = .academicCalendar
        case .attendance: self = .attendance
        case .library: self = .library
        case .mail: self = .mail
        case .moodle: self = .moodle
        case .parking: self = .parking
        }
    }
}

private struct HomeRoute: Hashable {
    let destination: HomeDestination
    var requestID: UUID?
}

private struct HomeFeature: Identifiable {
    let title: String
    let icon: String
    let destination: HomeDestination

    var id: HomeDestination { destination }

    /// 格子放不下的完整名稱，供 VoiceOver 朗讀。
    var fullName: String {
        switch destination {
        case .classSchedule: "我的課表"
        case .academicCalendar: "學年度行事曆"
        case .gradeHistory: "成績查詢"
        case .parking: "停車位申請"
        case .mail: "校園信箱"
        case .postalQuery: "郵件包裹查詢"
        case .lunchPicker: "午餐吃什麼"
        default: title
        }
    }
}

private enum HomeFeatures {
    static let common = [
        HomeFeature(title: "M 園區", icon: "graduationcap.fill", destination: .moodle),
        HomeFeature(title: "課表", icon: "tablecells.fill", destination: .classSchedule),
        HomeFeature(title: "行事曆", icon: "calendar", destination: .academicCalendar),
        HomeFeature(title: "成績", icon: "chart.bar.fill", destination: .gradeHistory)
    ]

    static let groups: [(title: String, color: Color, features: [HomeFeature])] = [
        ("課業", .indigo, [
            HomeFeature(title: "畢業門檻", icon: "checkmark.seal.fill", destination: .graduationThreshold),
            HomeFeature(title: "選課試排", icon: "list.bullet.rectangle.fill", destination: .coursePlanner),
            HomeFeature(title: "課表好友", icon: "person.2.fill", destination: .scheduleExchange),
            HomeFeature(title: "在學證明", icon: "doc.text.fill", destination: .enrollmentCertificate)
        ]),
        ("申請", .green, [
            HomeFeature(title: "請假", icon: "calendar.badge.clock", destination: .leaveApplication),
            HomeFeature(title: "獎助學金", icon: "dollarsign.circle.fill", destination: .scholarships),
            HomeFeature(title: "活動報名", icon: "ticket.fill", destination: .eventRegistration),
            HomeFeature(title: "停車位", icon: "car.fill", destination: .parking)
        ]),
        ("校園生活", .orange, [
            HomeFeature(title: "信箱", icon: "envelope.fill", destination: .mail),
            HomeFeature(title: "館藏查詢", icon: "books.vertical.fill", destination: .libraryCatalog),
            HomeFeature(title: "設備租借", icon: "display", destination: .libraryEquipment),
            HomeFeature(title: "郵件包裹", icon: "shippingbox.fill", destination: .postalQuery),
            HomeFeature(title: "校園地圖", icon: "map.fill", destination: .campusMap),
            HomeFeature(title: "午餐", icon: "fork.knife", destination: .lunchPicker)
        ])
    ]
}

private struct HomePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: CampusRouter
    @ObservedObject private var plannerInbox = CoursePlannerInbox.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var scheduleViewModel = ClassScheduleViewModel()
    @State private var navigationPath = NavigationPath()
    @State private var refreshRequest = 0
    @AppStorage("home.isNameMasked") private var isNameMasked = false
    @State private var nameScrambleRequest: UUID?
    @State private var scrambledName: String?
    @State private var nameGlitchOffset: CGFloat = 0

    private static let scrambleCharacters = Array("０１２３４５６７８９ＡＢＣＤＥＦ＃＊＋／＝")

    private static let compoundSurnames = [
        "歐陽", "司馬", "上官", "諸葛", "司徒", "司空", "夏侯", "皇甫",
        "尉遲", "公孫", "慕容", "令狐", "宇文", "長孫", "獨孤", "東方", "南宮"
    ]

    private var homeDisplayName: String {
        guard isNameMasked else { return appState.currentUser?.name ?? "User" }
        let name = appState.currentUser?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return "同學" }
        let surname = Self.compoundSurnames.first {
            name.hasPrefix($0) && name.count > $0.count
        } ?? String(name.prefix(1))
        return "\(surname)同學"
    }

    // Today's courses state
    @State private var relevantSessions: [ScheduleSession] = []
    @State private var todayHasAnyClasses = false
    @State private var hasSchedule = false
    @State private var today = HomeView.now
    @State private var topSafeArea = CGFloat.infinity

    private static let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private static let surface = Color(.secondarySystemGroupedBackground)

    private static var now: Date {
        #if DEBUG
        if HomeUIFixture.requested { return HomeUIFixture.now }
        #endif
        return Date()
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 28) {
                        headerSection

                        VStack(spacing: 20) {
                            HStack(spacing: Theme.Spacing.small) {
                                primaryAction("快速點名", icon: "qrcode.viewfinder", route: HomeRoute(destination: .attendance), isProminent: true)
                                primaryAction("圖書館通行碼", icon: "barcode", route: HomeRoute(destination: .library), isProminent: false)
                            }
                            .fixedSize(horizontal: false, vertical: true)

                            featureGrid(HomeFeatures.common, color: .accentColor)
                        }

                        section("今日課程") { scheduleCard }

                        HomeUpcomingSection(refreshRequest: refreshRequest)

                        ForEach(HomeFeatures.groups, id: \.title) { group in
                            section(group.title) { featureGrid(group.features, color: group.color) }
                        }
                    }
                    .padding(.horizontal, 20)
                    // 狀態列在側邊的裝置（iPhone Duo）上方沒有安全區域，補足距離以避開螢幕邊緣與圓角。
                    .padding(.top, max(Theme.Spacing.xsmall, 28 - topSafeArea))
                    .padding(.bottom, Theme.Spacing.large)
                }
                #if DEBUG
                .defaultScrollAnchor(HomeUIFixture.startsAtBottom ? .bottom : nil)
                #endif
                .refreshable {
                    refreshRequest += 1
                    #if DEBUG
                    if HomeUIFixture.requested { return }
                    #endif
                    await scheduleViewModel.refreshAndWait()
                    loadTodayCourses()
                }
                // 導覽列隱藏時，避免捲動內容與狀態列重疊。
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.clear.frame(height: 0).background(Theme.Colors.groupedBackground)
                }
                .background(Theme.Colors.groupedBackground)

                if scheduleViewModel.showWebView {
                    let generation = scheduleViewModel.loadGeneration
                    ClassScheduleWebView { result in
                        scheduleViewModel.handleWebResult(result, generation: generation)
                    }
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topSafeArea = $0 }
            .navigationBarHidden(true)
            .navigationDestination(for: HomeRoute.self) { route in
                destinationView(for: route.destination)
                    .id(route)
            }
            .task(id: nameScrambleRequest) { [request = nameScrambleRequest] in
                await animateNameScramble(request: request)
            }
            .onDisappear {
                stopNameScramble()
            }
            .onChange(of: appState.currentUser) { _, _ in
                stopNameScramble()
            }
            .onChange(of: reduceMotion) { _, enabled in
                if enabled { stopNameScramble() }
            }
        }
        .task(id: router.pendingRequest?.id) {
            guard let request = router.pendingRequest else { return }
            // Replace the route without rebuilding the stack that owns its path.
            navigationPath = NavigationPath([
                HomeRoute(destination: HomeDestination(request.destination), requestID: request.id)
            ])
            router.pendingRequest = nil
        }
        .task(id: plannerInbox.pending?.id) {
            // 試排分享連結：打開選課試排，由該畫面取走連結並詢問取代或合併。
            guard let delivery = plannerInbox.pending else { return }
            navigationPath = NavigationPath([HomeRoute(destination: .coursePlanner, requestID: delivery.id)])
        }
        .onAppear {
            loadTodayCourses()
            #if DEBUG
            if HomeUIFixture.requested { return }
            #endif
            if scheduleViewModel.loadState == .idle {
                scheduleViewModel.loadSchedule()
            } else {
                scheduleViewModel.updateForNewTermIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .classScheduleDidUpdate)) { _ in
            loadTodayCourses()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            loadTodayCourses()
            #if DEBUG
            if HomeUIFixture.requested { return }
            #endif
            scheduleViewModel.updateForNewTermIfNeeded()
        }
        .task {
            #if DEBUG
            if HomeUIFixture.requested { return }
            #endif
            await appState.refreshProfileIfNeeded()
        }
        .task {
            // 停留在首頁時，讓「上課中／下一堂」在整分跟著時間更新。
            while !Task.isCancelled {
                let seconds = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                do { try await Task.sleep(for: .seconds(60 - seconds)) } catch { return }
                loadTodayCourses()
            }
        }
    }

    @ViewBuilder
    private func destinationView(for destination: HomeDestination) -> some View {
        switch destination {
        case .settings: SettingsView()
        case .moodle: MoodleView()
        case .classSchedule: ClassScheduleView()
        case .scheduleExchange: ScheduleFriendsEntryView()
        case .library: LibraryCodeView()
        case .libraryEquipment: LibraryEquipmentView()
        case .libraryCatalog: LibraryCatalogView()
        case .academicCalendar: AcademicCalendarView()
        case .attendance:
            MoodleAttendanceScannerView(onReturnHome: {
                navigationPath = NavigationPath()
            })
        case .eventRegistration: EventRegistrationView()
        case .gradeHistory: GradeHistoryView()
        case .graduationThreshold: GraduationThresholdView()
        case .mail: NativeMailView(account: appState.currentUser?.username ?? "", isAuthenticated: appState.isAuthenticated)
        case .enrollmentCertificate: EnrollmentCertificateView()
        case .scholarships: ScholarshipsEntryView()
        case .postalQuery: PostalQueryView()
        case .lunchPicker: LunchPickerView()
        case .campusMap: CampusMapView()
        case .leaveApplication: LeaveRecordsView()
        case .parking: ParkingView()
        case .coursePlanner: CoursePlannerView()
        }
    }

    // MARK: - Load Today's Courses

    private static let cacheKey = "classSchedule.v2.cachedData"

    private func loadTodayCourses() {
        today = Self.now
        let schedule = currentSchedule()
        hasSchedule = schedule != nil
        let sessions = schedule?.sessions(on: today) ?? []
        todayHasAnyClasses = !sessions.isEmpty
        // 連堂併成一列；中途換教室則分開，才不會顯示前一節的教室。
        let blocks = Dictionary(grouping: sessions, by: \.classroom).values
            .flatMap { $0.mergedConsecutiveCourses().map(\.session) }
            .sorted { $0.start < $1.start }
        relevantSessions = [
            blocks.first { $0.start <= today && today < $0.end },
            blocks.first { $0.start > today }
        ].compactMap { $0 }
    }

    private func currentSchedule() -> ClassSchedule? {
        #if DEBUG
        if HomeUIFixture.requested { return HomeUIFixture.schedule }
        #endif
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let cached = try? JSONDecoder().decode(ClassSchedule.self, from: data) else { return nil }
        return cached.withCustomCourses(from: UserDefaults(suiteName: "group.dev.chien.niuapp"), weekContaining: Date())
    }

    // MARK: - Header Section

    private func toggleNameMask() {
        isNameMasked.toggle()
        guard !reduceMotion else {
            stopNameScramble()
            return
        }
        scrambledName = scramble(homeDisplayName, revealedCount: 0)
        nameGlitchOffset = 0
        nameScrambleRequest = UUID()
    }

    @MainActor
    private func animateNameScramble(request: UUID?) async {
        guard let request, nameScrambleRequest == request else { return }
        let targetName = homeDisplayName
        do {
            for frame in 0..<12 {
                try Task.checkCancellation()
                guard nameScrambleRequest == request else { return }
                guard !reduceMotion, homeDisplayName == targetName else {
                    stopNameScramble()
                    return
                }
                let revealedCount = max(0, (frame - 3) * targetName.count / 8)
                scrambledName = scramble(targetName, revealedCount: revealedCount)
                nameGlitchOffset = frame < 8 ? CGFloat(frame % 3 - 1) : 0
                try await Task.sleep(for: .milliseconds(45))
            }
            if nameScrambleRequest == request { stopNameScramble() }
        } catch {
            // A cancelled transition must not clear a newer button press.
            if nameScrambleRequest == request { stopNameScramble() }
        }
    }

    private func stopNameScramble() {
        nameScrambleRequest = nil
        scrambledName = nil
        nameGlitchOffset = 0
    }

    private func scramble(_ name: String, revealedCount: Int) -> String {
        String(name.enumerated().map { index, character in
            index < revealedCount ? character : (Self.scrambleCharacters.randomElement() ?? "＃")
        })
    }

    private var animatedHomeName: some View {
        let font = Font.largeTitle.bold()
        // The resolved name reserves space and is the only name exposed to VoiceOver.
        return Text(homeDisplayName)
            .font(font)
            .foregroundStyle(scrambledName == nil ? Theme.Colors.label : Color.clear)
            .overlay(alignment: .leading) {
                if let scrambledName {
                    Text(scrambledName)
                        .font(font.monospaced())
                        .foregroundStyle(LinearGradient(
                            colors: colorScheme == .dark ? [.cyan, .mint] : [.blue, .teal],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .shadow(color: .cyan.opacity(0.3), radius: 2)
                        .offset(x: nameGlitchOffset)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(homeDisplayName)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = ScheduleClock.calendar
        formatter.timeZone = ScheduleClock.calendar.timeZone
        formatter.locale = Locale(identifier: "zh_TW")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = ScheduleClock.calendar
        formatter.timeZone = ScheduleClock.calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var affiliation: String {
        [appState.currentUser?.department.map(normalizedDepartment), appState.currentUser?.grade]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.dateFormatter.string(from: today))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: Theme.Spacing.xxsmall) {
                    animatedHomeName
                        .layoutPriority(1)

                    Button(action: toggleNameMask) {
                        Image(systemName: isNameMasked ? "eye.slash" : "eye")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HomePressStyle())
                    .accessibilityLabel(isNameMasked ? "顯示完整姓名" : "隱藏完整姓名")
                    .accessibilityValue(isNameMasked ? "姓名已打碼" : "姓名完整顯示")
                }

                // 系所年級可能稍後才取得，先保留一行，下方按鈕才不會位移。
                Text(affiliation.isEmpty ? " " : affiliation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .accessibilityHidden(affiliation.isEmpty)
            }

            Spacer()

            NavigationLink(value: HomeRoute(destination: .settings)) {
                Image(systemName: "gearshape")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Self.surface, in: Circle())
            }
            .buttonStyle(HomePressStyle())
            .accessibilityLabel("設定")
        }
    }

    // MARK: - Features

    private func primaryAction(_ title: String, icon: String, route: HomeRoute, isProminent: Bool) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .frame(width: 30, height: 30)
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(Theme.Spacing.medium)
            .background(isProminent ? Color.accentColor : Self.surface, in: Self.cardShape)
        }
        .buttonStyle(HomePressStyle())
        .accessibilityLabel(title)
    }

    private func featureGrid(_ features: [HomeFeature], color: Color) -> some View {
        let column = GridItem(.flexible(), spacing: Theme.Spacing.small, alignment: .top)
        return LazyVGrid(columns: Array(repeating: column, count: dynamicTypeSize.isAccessibilitySize ? 2 : 4), spacing: 18) {
            ForEach(features) { feature in
                NavigationLink(value: HomeRoute(destination: feature.destination)) {
                    VStack(spacing: 7) {
                        Image(systemName: feature.icon)
                            .font(.system(size: 23, weight: .medium))
                            .foregroundStyle(color)
                            .frame(maxWidth: .infinity)
                            .frame(height: 60)
                            .background(Self.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        Text(feature.title)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(HomePressStyle())
                .accessibilityLabel(feature.fullName)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Text(title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    // MARK: - Today's Courses

    private var scheduleCard: some View {
        VStack(spacing: 0) {
            if relevantSessions.isEmpty {
                HStack(spacing: Theme.Spacing.xsmall) {
                    if !hasSchedule && scheduleViewModel.showWebView { ProgressView() }
                    Text(emptyScheduleText)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Theme.Spacing.medium)
                .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                ForEach(Array(relevantSessions.enumerated()), id: \.offset) { index, session in
                    if index > 0 { Divider().padding(.leading, Theme.Spacing.medium) }
                    courseRow(session)
                }
            }
        }
        .background(Self.surface, in: Self.cardShape)
    }

    private var emptyScheduleText: String {
        guard hasSchedule else { return scheduleViewModel.showWebView ? "載入課表中…" : "尚未取得課表" }
        return todayHasAnyClasses ? "今天的課程都結束了" : "今天沒有課"
    }

    private func courseRow(_ session: ScheduleSession) -> some View {
        let isCurrent = session.start <= today
        let status = isCurrent ? "上課中" : "下一堂"
        let classroom = session.classroom
        let start = Self.timeFormatter.string(from: session.start)
        let end = Self.timeFormatter.string(from: session.end)

        return NavigationLink(value: HomeRoute(destination: .classSchedule)) {
            HStack(spacing: Theme.Spacing.small) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(start).foregroundStyle(.primary)
                    Text(end).foregroundStyle(.secondary)
                }
                .font(.subheadline.monospacedDigit())
                .fixedSize()

                Capsule()
                    .fill(isCurrent ? Color.accentColor : Color(.systemGray4))
                    .frame(width: 4)
                    .frame(minHeight: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.courseName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    if !classroom.isEmpty {
                        Text(classroom)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if dynamicTypeSize.isAccessibilitySize { statusLabel(status, isCurrent: isCurrent) }
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: Theme.Spacing.xsmall)

                if !dynamicTypeSize.isAccessibilitySize { statusLabel(status, isCurrent: isCurrent) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.Spacing.medium)
            .padding(.vertical, Theme.Spacing.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomePressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([status, session.courseName, classroom, "\(start) 至 \(end)"]
            .filter { !$0.isEmpty }.joined(separator: "，"))
    }

    private func statusLabel(_ status: String, isCurrent: Bool) -> some View {
        Text(status)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            .fixedSize()
    }
}

// MARK: - Helper Functions

private func normalizedDepartment(from raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "" }
    let prefixes = ["系所年級：", "系所年級:", "系所：", "系所:"]
    for prefix in prefixes where trimmed.hasPrefix(prefix) {
        let value = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "" : value
    }
    return trimmed
}

#Preview {
    HomeView()
        .environmentObject(AppState())
        .environmentObject(CampusRouter.shared)
}
