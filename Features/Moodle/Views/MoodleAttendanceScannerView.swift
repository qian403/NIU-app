@preconcurrency import AVFoundation
import Combine
import SwiftUI
import UIKit
import WebKit

struct MoodleAttendanceScannerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let onReturnHome: () -> Void
    @StateObject private var scanner = MoodleAttendanceScanner()
    @State private var attendanceURL: URL?
    @State private var isShowingAttendance = false
    @State private var validationMessage: String?
    @State private var validationTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var debugPreviewOutcome: MoodleAttendanceWebOutcome?
    @State private var expiredAttendanceURLs: Set<URL> = []
    @State private var isShowingLinkEntry = false
    @State private var pendingLinkURL: URL?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Keep the same preview connected while loading and showing status overlays.
            AttendanceCameraPreview(
                session: scanner.session,
                onFocus: scanner.focus,
                onPinch: scanner.updateZoom,
                onReady: scanner.setPreviewReady
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: .bottom)

            switch scanner.state {
            case .ready:
                scannerContent
            case .idle, .requestingPermission:
                loadingView
            case .denied:
                permissionDeniedView
            case .unavailable:
                unavailableView
            case .failed(let message):
                failureView(message: message)
            }
        }
        .navigationTitle("快速點名")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            isVisible = true
            scanner.onCode = handleScannedCode
            scanner.start()
        }
        .onDisappear {
            scanner.onCode = nil
            isVisible = false
            validationTask?.cancel()
            scanner.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            guard isVisible else { return }
            if phase == .active {
                scanner.start()
                scanner.resumeScanning()
            } else {
                scanner.stop()
            }
        }
        .navigationDestination(isPresented: $isShowingAttendance) {
            if let attendanceURL {
                MoodleAttendanceSubmissionView(
                    attendanceURL: attendanceURL,
                    previewOutcome: debugPreviewOutcome,
                    onQRCodeExpired: { expiredAttendanceURLs.insert(attendanceURL) },
                    onReturnHome: onReturnHome
                )
            }
        }
        .onChange(of: isShowingAttendance) { _, isPresented in
            guard !isPresented else { return }
            attendanceURL = nil
            debugPreviewOutcome = nil
        }
        .sheet(isPresented: $isShowingLinkEntry, onDismiss: handleLinkEntryDismissed) {
            AttendanceLinkEntrySheet(resolve: resolveSharedLink) { url in
                pendingLinkURL = url
                isShowingLinkEntry = false
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    scanner.pauseScanning()
                    isShowingLinkEntry = true
                } label: {
                    Label("輸入連結", systemImage: "link")
                }
                .accessibilityLabel("輸入點名連結")
            }

            #if DEBUG
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("模擬點名成功", systemImage: "checkmark.circle") {
                        showDebugResult(
                            kind: .recorded,
                            message: "您在此上課時段的出席已被記錄。"
                        )
                    }
                    Button("模擬已完成點名", systemImage: "checkmark.seal") {
                        showDebugResult(
                            kind: .alreadyRecorded,
                            message: "您的出缺席已經設置好了。"
                        )
                    }
                    Button("模擬 QR Code 過期", systemImage: "exclamationmark.triangle") {
                        showDebugResult(
                            kind: .expired,
                            message: "QR Code 已過期，請重新掃描。"
                        )
                    }
                } label: {
                    Image(systemName: "hammer")
                }
                .accessibilityLabel("測試點名結果")
            }
            #endif
        }
    }

    private var scannerContent: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.55), .clear, .black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)

            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    scannerControls
                }
            } else {
                scannerControls
            }

            if let validationMessage {
                Text(validationMessage)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.red.opacity(0.9), in: Capsule())
                    .padding(.horizontal, Theme.Spacing.large)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var scannerControls: some View {
        VStack(spacing: Theme.Spacing.medium) {
            instructionHeader
            Spacer(minLength: 0)
            scanFrame
            Spacer(minLength: 0)
            zoomControls
        }
        .padding(.horizontal, Theme.Spacing.large)
        .padding(.bottom, Theme.Spacing.large)
    }

    private var instructionHeader: some View {
        VStack(spacing: Theme.Spacing.small) {
            Text("對準老師顯示的 QR Code")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
            Text("掃描後會開啟 M 園區點名網址並完成網頁登入")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.78))

            preparationStatus
                .padding(.top, Theme.Spacing.xsmall)
        }
        .padding(.top, Theme.Spacing.large)
    }

    private var preparationStatus: some View {
        Label("將使用 M 園區網頁登入點名", systemImage: "safari.fill")
            .font(.headline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private var scanFrame: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: 3, dash: [20, 8]))
            // Camera targeting geometry stays bounded to the preview; it contains no text.
            .frame(maxWidth: 310, maxHeight: 310)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Image(systemName: "qrcode.viewfinder")
                    .font(.largeTitle.weight(.ultraLight))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .shadow(color: .black.opacity(0.45), radius: 12)
            .allowsHitTesting(false)
    }

    private var zoomControls: some View {
        VStack(spacing: Theme.Spacing.small) {
            HStack(spacing: Theme.Spacing.small) {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundStyle(.white.opacity(0.8))

                Slider(
                    value: Binding(
                        get: { scanner.zoomFactor },
                        set: { scanner.setZoom($0) }
                    ),
                    in: 1...max(scanner.maxZoomFactor, 1)
                )
                .tint(.white)
                .accessibilityLabel("相機縮放")

                Text(String(format: "%.1f×", scanner.zoomFactor))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 80 : 44))],
                      spacing: Theme.Spacing.small) {
                ForEach(scanner.zoomPresets, id: \.self) { factor in
                    Button {
                        scanner.setZoom(factor, animated: true)
                    } label: {
                        Text("\(Int(factor))×")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(
                                Circle().fill(
                                    abs(scanner.zoomFactor - factor) < 0.15
                                        ? Color.accentColor
                                        : Color.black.opacity(0.45)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }

                if scanner.isTorchAvailable {
                    Button(action: scanner.toggleTorch) {
                        Image(systemName: scanner.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(scanner.isTorchOn ? .yellow : .white)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(scanner.isTorchOn ? "關閉手電筒" : "開啟手電筒")
                }
            }
        }
        .padding(Theme.Spacing.medium)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var loadingView: some View {
        VStack(spacing: Theme.Spacing.medium) {
            ProgressView()
                .tint(.white)
            Text(scanner.state == .requestingPermission ? "正在取得相機權限…" : "正在啟動相機…")
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    private var permissionDeniedView: some View {
        scannerMessageView(
            icon: "camera.fill",
            title: "需要相機權限",
            message: "開啟相機權限後，才能掃描 Moodle 點名 QR Code。",
            actionTitle: "前往設定"
        ) {
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
    }

    private var unavailableView: some View {
        scannerMessageView(
            icon: "camera.metering.unknown",
            title: "找不到可用相機",
            message: "QR Code 掃描需要在有相機的 iPhone 或 iPad 上使用。"
        )
    }

    private func failureView(message: String) -> some View {
        scannerMessageView(
            icon: "exclamationmark.triangle",
            title: "相機啟動失敗",
            message: message,
            actionTitle: "重試",
            action: scanner.start
        )
    }

    private func scannerMessageView(
        icon: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: Theme.Spacing.medium) {
            Image(systemName: icon)
                .font(.largeTitle.weight(.light))
                .foregroundStyle(.white)
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.xlarge)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func handleScannedCode(_ rawValue: String) {
        guard let url = MoodleAttendanceQRCode.validatedURL(from: rawValue) else {
            showScanWarning("這不是有效的 M 園區點名 QR Code")
            return
        }
        guard !expiredAttendanceURLs.contains(url) else {
            showScanWarning("這個 QR Code 已過期，請掃描老師目前顯示的最新 QR Code")
            return
        }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        openAttendance(url)
    }

    private func openAttendance(_ url: URL) {
        debugPreviewOutcome = nil
        attendanceURL = url
        isShowingAttendance = true
    }

    private func resolveSharedLink(_ text: String) -> Result<URL, AttendanceLinkEntryError> {
        guard let url = MoodleAttendanceQRCode.validatedURL(fromSharedText: text) else {
            return .failure(.invalid)
        }
        guard !expiredAttendanceURLs.contains(url) else { return .failure(.expired) }
        return .success(url)
    }

    private func handleLinkEntryDismissed() {
        // Push only after the sheet is gone so the navigation transition is not dropped.
        if let url = pendingLinkURL {
            pendingLinkURL = nil
            openAttendance(url)
        } else if isVisible, scenePhase == .active {
            scanner.resumeScanning()
        }
    }

    private func showScanWarning(_ message: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        withAnimation { validationMessage = message }
        validationTask?.cancel()
        validationTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation { validationMessage = nil }
            scanner.resumeScanning()
        }
    }

    #if DEBUG
    private func showDebugResult(kind: MoodleAttendanceWebOutcome.Kind, message: String) {
        attendanceURL = URL(
            string: "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=debug-preview&sessid=123456"
        )
        debugPreviewOutcome = MoodleAttendanceWebOutcome(
            kind: kind,
            message: message,
            courseModuleID: 1234
        )
        isShowingAttendance = true
    }
    #endif
}

private struct MoodleAttendanceSubmissionView: View {
    let attendanceURL: URL
    let previewOutcome: MoodleAttendanceWebOutcome?
    let onQRCodeExpired: () -> Void
    let onReturnHome: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var webManager = MoodleWebManager()
    @State private var showsWebResponse = false
    @State private var verificationState: VerificationState = .idle
    @State private var isVerificationRequest = false
    @State private var lastResolvedOutcome: MoodleAttendanceWebOutcome?
    @State private var hasDismissedSharePrompt = false
    @State private var isShowingShareSheet = false

    init(
        attendanceURL: URL,
        previewOutcome: MoodleAttendanceWebOutcome? = nil,
        onQRCodeExpired: @escaping () -> Void = {},
        onReturnHome: @escaping () -> Void = {}
    ) {
        self.attendanceURL = attendanceURL
        self.previewOutcome = previewOutcome
        self.onQRCodeExpired = onQRCodeExpired
        self.onReturnHome = onReturnHome
    }

    private enum VerificationState {
        case idle
        case checking
        case verified(status: String, detail: String)
        case warning(String)
    }

    private var outcome: MoodleAttendanceWebOutcome? {
        lastResolvedOutcome ?? webManager.attendanceOutcome ?? previewOutcome
    }

    private var shouldShowWebResponse: Bool {
        guard webManager.errorMessage == nil, outcome != nil else { return false }
        return showsWebResponse || opensWebAutomatically
    }

    /// Quick check-in steps the app shows itself while the school page stays
    /// loaded underneath: the 確認簽到 page and the 簽到已暫存 waiting page.
    private var isNativeQuickStep: Bool {
        guard webManager.errorMessage == nil, let outcome else { return false }
        return outcome.kind == .pending
            || (outcome.kind == .requiresAction && webManager.quickConfirm != nil)
    }

    private var opensWebAutomatically: Bool {
        outcome?.opensWebResponseAutomatically == true && !isNativeQuickStep
    }

    private var hasConfirmedAttendance: Bool {
        guard webManager.errorMessage == nil, let outcome else { return false }
        return outcome.allowsAttendanceLinkSharing
    }

    /// Quick check-in codes expire within a minute and reloading one may submit
    /// it again, so only Moodle's own attendance links are shared or re-verified.
    private var isQuickCheckIn: Bool {
        MoodleAttendanceQRCode.isQuickCheckIn(attendanceURL)
    }

    private var shouldShowSharePrompt: Bool {
        hasConfirmedAttendance && !isQuickCheckIn && !hasDismissedSharePrompt && !shouldShowWebResponse
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            if previewOutcome == nil {
                AttendanceSubmissionWebView(manager: webManager)
                    .ignoresSafeArea(edges: .bottom)
                    .opacity(shouldShowWebResponse ? 1 : 0)
                    .allowsHitTesting(shouldShowWebResponse)
            }

            if !shouldShowWebResponse {
                resultContent
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if shouldShowSharePrompt {
                sharePrompt
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.28), value: shouldShowSharePrompt)
        .sheet(isPresented: $isShowingShareSheet) {
            AttendanceLinkShareSheet(url: attendanceURL)
                .ignoresSafeArea()
        }
        .navigationTitle("點名結果")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: onReturnHome) {
                    Label("主頁", systemImage: "house")
                }
                .accessibilityLabel("回到主頁")
            }

            if showsWebResponse, !opensWebAutomatically {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("摘要") {
                        showsWebResponse = false
                    }
                }
            }
        }
        .onAppear {
            if previewOutcome == nil {
                webManager.loadWithSSO(targetURL: attendanceURL.absoluteString)
            }
        }
        .onDisappear { webManager.cancel() }
        .onChange(of: webManager.attendanceOutcome) { _, newValue in
            guard let newValue else { return }
            if newValue.kind == .expired { onQRCodeExpired() }

            if isVerificationRequest {
                isVerificationRequest = false
                switch newValue.kind {
                case .recorded, .alreadyRecorded:
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    verificationState = .verified(
                        status: "已寫入",
                        detail: "已用相同 Session 向 M 園區重新查核"
                    )
                    showsWebResponse = false
                case .requiresAction, .pending:
                    verificationState = .warning("M 園區仍顯示可填寫表單，無法確認這次點名已寫入。")
                    showsWebResponse = true
                case .expired, .failed:
                    verificationState = .warning(newValue.message)
                    showsWebResponse = false
                case .unknown:
                    verificationState = .warning("M 園區沒有回傳可確認的驗證結果。")
                    showsWebResponse = false
                }
                return
            }

            if let lastResolvedOutcome,
               (lastResolvedOutcome.kind == .recorded || lastResolvedOutcome.kind == .alreadyRecorded),
               (newValue.kind == .unknown || newValue.opensWebResponseAutomatically) {
                return
            }

            lastResolvedOutcome = newValue
            showsWebResponse = false
            if !newValue.opensWebResponseAutomatically {
                UINotificationFeedbackGenerator().notificationOccurred(
                    newValue.kind == .recorded || newValue.kind == .alreadyRecorded ? .success : .error
                )
            }
        }
        .onChange(of: isNativeQuickStep) { wasNative, isNative in
            // Leave a page the student opened alone until the step changes.
            showsWebResponse = false
            if wasNative, !isNative, outcome?.kind == .requiresAction {
                // Picked for the on-site check: the code is on the page now.
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
    }

    private var sharePrompt: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            HStack(alignment: .top, spacing: Theme.Spacing.small) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 3) {
                    Text("你已完成點名")
                        .font(.headline.weight(.semibold))
                    Text("要分享這次的點名連結嗎？")
                        .font(.footnote)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }

            HStack(spacing: Theme.Spacing.small) {
                Button("不用分享") {
                    withAnimation(.snappy(duration: 0.22)) {
                        hasDismissedSharePrompt = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                Button {
                    hasDismissedSharePrompt = true
                    isShowingShareSheet = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Label("分享連結", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(Theme.Spacing.medium)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large, style: .continuous)
        )
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.top, Theme.Spacing.small)
        .padding(.bottom, Theme.Spacing.small)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var resultContent: some View {
        if let message = webManager.errorMessage {
            stateView(
                icon: "exclamationmark.triangle.fill",
                color: .orange,
                title: "無法完成點名",
                message: message,
                showsVerification: false
            )
        } else if let outcome {
            switch outcome.kind {
            case .recorded:
                stateView(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    title: "點名成功",
                    message: outcome.message,
                    showsVerification: true
                )
            case .alreadyRecorded:
                stateView(
                    icon: "checkmark.seal.fill",
                    color: .green,
                    title: "已完成點名",
                    message: outcome.message,
                    showsVerification: true
                )
            case .expired:
                stateView(
                    icon: "qrcode.viewfinder",
                    color: .orange,
                    title: "QR Code 已過期",
                    message: outcome.message,
                    showsVerification: false
                )
            case .failed:
                stateView(
                    icon: "xmark.circle.fill",
                    color: .red,
                    title: "點名未完成",
                    message: outcome.message,
                    showsVerification: false
                )
            case .unknown:
                stateView(
                    icon: "questionmark.circle",
                    color: .orange,
                    title: "無法確認點名結果",
                    message: outcome.message,
                    showsVerification: false
                )
            case .pending:
                quickStep(
                    icon: "hourglass",
                    title: "簽到已暫存",
                    message: "請留在教室並保持這個畫面開啟。老師完成點名後會顯示結果；被抽中現場複核時會自動顯示複核碼。"
                ) {
                    ProgressView()
                        .controlSize(.large)
                        .accessibilityLabel("等待老師完成點名")
                }
            case .requiresAction:
                if isNativeQuickStep {
                    quickConfirmStep
                }
            }
        } else {
            loadingContent
        }
    }

    private var quickConfirmStep: some View {
        let isReady = webManager.quickConfirm?.isReady == true
        let isConfirming = webManager.isConfirmingQuickCheckIn
        return quickStep(
            icon: "qrcode",
            title: "確認 QR Code 簽到",
            message: isReady ? "現在可以確認簽到。" : "學校要求掃描後稍候幾秒才能確認。"
        ) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                webManager.confirmQuickCheckIn()
            } label: {
                HStack(spacing: Theme.Spacing.small) {
                    if isConfirming {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "checkmark.circle")
                    }
                    Text(quickConfirmTitle(isReady: isReady, isConfirming: isConfirming))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                }
                .font(.headline.weight(.semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!isReady || isConfirming)
            .animation(.snappy, value: webManager.quickConfirm)
        }
    }

    private func quickConfirmTitle(isReady: Bool, isConfirming: Bool) -> String {
        if isConfirming { return "正在送出…" }
        if isReady { return "確認簽到" }
        if let seconds = webManager.quickConfirm?.secondsLeft { return "請等待 \(seconds) 秒" }
        return "請稍候"
    }

    private func quickStep<Action: View>(
        icon: String,
        title: String,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.large) {
                Image(systemName: icon)
                    .font(.largeTitle.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(Theme.Spacing.large)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
                    .adaptiveGlass(in: Circle())
                    .padding(.top, Theme.Spacing.xlarge)

                VStack(spacing: Theme.Spacing.small) {
                    Text(title)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Color(.label))
                    Text(message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: Theme.Spacing.small) {
                    action()

                    Button {
                        showsWebResponse = true
                    } label: {
                        Label("查看 M 園區頁面", systemImage: "safari")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding(.horizontal, Theme.Spacing.large)
            .padding(.bottom, Theme.Spacing.xlarge)
        }
    }

    private var loadingContent: some View {
        VStack(spacing: Theme.Spacing.medium) {
            ProgressView()
                .controlSize(.large)
            Text("正在送出點名…")
                .font(.headline.weight(.semibold))
            Text("請不要離開此頁，正在等待 M 園區確認。")
                .font(.subheadline)
                .foregroundStyle(Color(.secondaryLabel))
                .multilineTextAlignment(.center)
        }
        .padding(Theme.Spacing.xlarge)
    }

    private func stateView(
        icon: String,
        color: Color,
        title: String,
        message: String,
        showsVerification: Bool
    ) -> some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.large) {
                Image(systemName: icon)
                    .font(.largeTitle.weight(.medium))
                    .foregroundStyle(color)
                    .padding(Theme.Spacing.large)
                    .background(color.opacity(0.12), in: Circle())
                .adaptiveGlass(in: Circle())
                .padding(.top, Theme.Spacing.xlarge)

                VStack(spacing: Theme.Spacing.small) {
                    Text(title)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Color(.label))
                    Text(message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .multilineTextAlignment(.center)
                }

                resultDetailCard(color: color, showsVerification: showsVerification)

                VStack(spacing: Theme.Spacing.small) {
                    if !showsVerification {
                        Button {
                            dismiss()
                        } label: {
                            Label("重新掃描 QR Code", systemImage: "qrcode.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    if showsVerification, !isQuickCheckIn {
                        Button {
                            verifyAttendanceRecord()
                        } label: {
                            HStack(spacing: Theme.Spacing.small) {
                                if case .checking = verificationState {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                }
                                Text(verificationButtonTitle)
                            }
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(color)
                        .controlSize(.large)
                        .disabled(isVerifying)
                    }

                    if webManager.errorMessage == nil {
                        Button {
                            showsWebResponse = true
                        } label: {
                            Label("查看 M 園區回應", systemImage: "safari")
                                .font(.headline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    if showsVerification {
                        Button("返回掃描") {
                            dismiss()
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .padding(.top, Theme.Spacing.xsmall)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.large)
            .padding(.bottom, Theme.Spacing.xlarge)
        }
    }

    private func resultDetailCard(color: Color, showsVerification: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            HStack(spacing: Theme.Spacing.small) {
                Image(systemName: "server.rack")
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text("M 園區回應")
                        .font(.headline.weight(.semibold))
                    Text(showsVerification
                         ? (isQuickCheckIn ? "伺服器已接受點名" : "伺服器已接受點名，可再核對出席紀錄")
                         : "伺服器未確認這次點名")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                }
                Spacer()
                Image(systemName: showsVerification ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(color)
            }

            Divider()

            HStack {
                Label("點名時段", systemImage: "clock")
                    .foregroundStyle(Color(.secondaryLabel))
                Spacer()
                Text(MoodlePresentation.time(.now))
                    .fontWeight(.semibold)
            }
            .font(.footnote)

            if let sessionID = MoodleAttendanceQRCode.sessionID(from: attendanceURL) {
                HStack {
                    Label("Session", systemImage: "number")
                        .foregroundStyle(Color(.secondaryLabel))
                    Spacer()
                    Text("\(sessionID)")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(.footnote)
            }

            verificationStatus
        }
        .padding(Theme.Spacing.medium)
        .adaptiveGlass(
            in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large, style: .continuous)
        )
    }

    @ViewBuilder
    private var verificationStatus: some View {
        switch verificationState {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: Theme.Spacing.small) {
                ProgressView()
                Text("正在讀取 M 園區出席紀錄…")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color(.secondaryLabel))
        case .verified(let status, let detail):
            HStack(alignment: .top, spacing: Theme.Spacing.small) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已驗證：\(status)")
                        .font(.headline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
        case .warning(let message):
            HStack(alignment: .top, spacing: Theme.Spacing.small) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
    }

    private var isVerifying: Bool {
        if case .checking = verificationState { return true }
        return false
    }

    private var verificationButtonTitle: String {
        switch verificationState {
        case .checking: return "驗證中…"
        case .verified: return "重新驗證出席紀錄"
        case .idle, .warning: return "驗證出席紀錄"
        }
    }

    private func verifyAttendanceRecord() {
        verificationState = .checking

        if previewOutcome != nil {
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                verificationState = .verified(
                    status: "已寫入",
                    detail: "Debug 模式已完成相同 Session 的模擬核對"
                )
            }
            return
        }

        isVerificationRequest = true
        webManager.verifyAttendanceSubmission()
    }
}

private struct AttendanceSubmissionWebView: UIViewRepresentable {
    let manager: MoodleWebManager

    func makeUIView(context: Context) -> WKWebView {
        manager.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

enum AttendanceLinkEntryError: Error {
    case invalid
    case expired

    var message: String {
        switch self {
        case .invalid:
            return "這不是有效的 M 園區點名連結"
        case .expired:
            return "這個點名連結已過期，請向同學取得最新的連結"
        }
    }
}

private struct AttendanceLinkEntrySheet: View {
    let resolve: (String) -> Result<URL, AttendanceLinkEntryError>
    let onOpen: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.large) {
                    pasteSection
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Theme.Spacing.medium)
                            .background(.red, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .transition(.opacity)
                    }
                    manualEntrySection
                }
                .padding(Theme.Spacing.large)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("輸入連結")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        // A solid background keeps text readable over the camera preview behind the sheet.
        .presentationBackground(Color(.systemGroupedBackground))
        .presentationDetents([.medium, .large])
    }

    private var pasteSection: some View {
        VStack(spacing: Theme.Spacing.medium) {
            VStack(spacing: Theme.Spacing.xsmall) {
                Text("複製同學分享的點名連結後按下方按鈕")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                Text("貼上有效連結會立即開始點名，訊息中的其他文字會自動略過。")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .multilineTextAlignment(.center)

            PasteButton(payloadType: String.self) { values in
                guard let value = values.first else { return }
                Task { @MainActor in
                    text = value
                    // A valid pasted link opens immediately, matching a QR scan.
                    submit(value)
                }
            }
            .controlSize(.extraLarge)
            .buttonBorderShape(.capsule)
            .tint(.accentColor)
            .accessibilityHint("貼上點名連結並立即點名")
        }
        .frame(maxWidth: .infinity)
    }

    private var manualEntrySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Text("或手動輸入連結")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))

            TextField(
                "https://euni.niu.edu.tw/mod/attendance/…",
                text: $text,
                axis: .vertical
            )
            .font(.body)
            .foregroundStyle(Color(.label))
            .lineLimit(1...4)
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit { submit(text) }
            .onChange(of: text) { _, _ in withAnimation { errorMessage = nil } }
            .padding(Theme.Spacing.medium)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel("點名連結")

            Button {
                submit(text)
            } label: {
                Text("點名")
                    .font(.headline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submit(_ value: String) {
        switch resolve(value) {
        case .success(let url):
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onOpen(url)
        case .failure(let error):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            withAnimation { errorMessage = error.message }
        }
    }
}

private struct AttendanceLinkShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum MoodleAttendanceQRCode {
    /// The school's NIU 快速點名 plugin. Its QR codes expire within a minute:
    /// QR only opens `qrcheckin.php`, GPS＋QR the GPS page `checkin.php`.
    /// GPS only has no QR; students open `checkin.php` from the Attendance activity.
    static let quickCheckInPrefix = "/local/niuattendancequick/"

    static func isQuickCheckIn(_ url: URL) -> Bool {
        url.path.lowercased().hasPrefix(quickCheckInPrefix)
    }

    /// Normalizes Moodle's `attendance.php?qrpass&sessid`, or a quick check-in
    /// page such as `qrcheckin.php?sessionid&code`.
    static func validatedURL(from rawValue: String) -> URL? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "euni.niu.edu.tw",
              components.port == nil || components.port == 443,
              components.user == nil,
              components.password == nil
        else { return nil }

        let path = components.path.lowercased()
        if path.hasPrefix(quickCheckInPrefix) {
            return quickCheckInURL(components, path: path)
        }
        guard path == "/mod/attendance/attendance.php" else { return nil }

        let queryItems = components.queryItems ?? []
        guard queryItems.count == 2,
              let qrPass = queryItems.first(where: { $0.name.lowercased() == "qrpass" })?.value,
              !qrPass.isEmpty,
              qrPass.count <= 256,
              let sessionValue = queryItems.first(where: { $0.name.lowercased() == "sessid" })?.value,
              let sessionID = Int(sessionValue),
              sessionID > 0
        else { return nil }

        // Forward only the expected values, discarding fragments and URL decorations.
        components.queryItems = [
            URLQueryItem(name: "qrpass", value: qrPass),
            URLQueryItem(name: "sessid", value: sessionValue)
        ]
        components.scheme = "https"
        components.host = "euni.niu.edu.tw"
        components.path = path
        components.port = nil
        components.fragment = nil
        return components.url
    }

    /// The teacher's display page carries only the session; a student link
    /// also carries the code that proves the scan.
    private static func quickCheckInURL(_ components: URLComponents, path: String) -> URL? {
        let page = path.dropFirst(quickCheckInPrefix.count)
        guard components.fragment == nil,
              page.hasSuffix(".php"),
              page.dropLast(4).range(of: "^[a-z0-9_]+$", options: .regularExpression) != nil
        else { return nil }

        var items: [URLQueryItem] = []
        for item in components.queryItems ?? [] {
            let name = item.name.lowercased()
            guard let value = item.value, value.count <= 256,
                  !items.contains(where: { $0.name == name })
            else { return nil }
            items.append(URLQueryItem(name: name, value: value))
        }
        guard (2...4).contains(items.count),
              let session = items.first(where: { $0.name == "sessionid" })?.value,
              let sessionID = Int(session), sessionID > 0,
              items.allSatisfy({ $0.name == "sessionid" || $0.value?.isEmpty == false })
        else { return nil }

        var normalized = URLComponents()
        normalized.scheme = "https"
        normalized.host = "euni.niu.edu.tw"
        normalized.path = path
        normalized.queryItems = items
        return normalized.url
    }

    /// Accepts a link pasted from a classmate's message, which may include surrounding text.
    static func validatedURL(fromSharedText text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 2_048 else { return nil }
        if let url = validatedURL(from: value) { return url }

        // Tokens are split on whitespace and full-width punctuation that chat apps add around links.
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "「」『』（）()<>《》，。、：；！？\"'"))
        for token in value.components(separatedBy: separators) where !token.isEmpty {
            let candidate = token.lowercased().hasPrefix("euni.niu.edu.tw/") ? "https://" + token : token
            if let url = validatedURL(from: candidate) { return url }
        }
        return nil
    }

    static func sessionID(from url: URL) -> Int? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { ["sessid", "sessionid"].contains($0.name.lowercased()) })?.value
        else { return nil }
        return Int(value)
    }
}

@MainActor
final class MoodleAttendanceScanner: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    enum State: Equatable {
        case idle
        case requestingPermission
        case ready
        case denied
        case unavailable
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var zoomFactor: CGFloat = 1
    @Published private(set) var maxZoomFactor: CGFloat = 1
    @Published private(set) var isTorchAvailable = false
    @Published private(set) var isTorchOn = false

    let session = AVCaptureSession()
    var onCode: ((String) -> Void)?

    var zoomPresets: [CGFloat] {
        [1, 2, 4].filter { $0 <= maxZoomFactor }
    }

    private let metadataOutput = AVCaptureMetadataOutput()
    private let metadataQueue = DispatchQueue(label: "tw.edu.niu.attendance.metadata")
    private let sessionQueue = DispatchQueue(label: "tw.edu.niu.attendance.session", qos: .userInitiated)
    private var captureDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isConfiguring = false
    private var isPreviewReady = false
    private var isActive = false
    private var isAcceptingCodes = true
    private var pinchStartZoom: CGFloat = 1

    override init() {
        super.init()
        #if DEBUG
        NSLog("[AttendanceCamera] scanner allocated")
        #endif
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionInterruptionEnded),
            name: AVCaptureSession.interruptionEndedNotification,
            object: session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification,
            object: session
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        #if DEBUG
        NSLog("[AttendanceCamera] scanner released")
        #endif
    }

    func start() {
        isActive = true
        isAcceptingCodes = true
        let authorization = AVCaptureDevice.authorizationStatus(for: .video)
        print("[AttendanceCamera] permission=\(authorization.rawValue)")
        switch authorization {
        case .authorized:
            configureIfNeeded()
        case .notDetermined:
            state = .requestingPermission
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self, self.isActive else { return }
                if granted {
                    self.configureIfNeeded()
                } else {
                    self.state = .denied
                }
            }
        case .denied, .restricted:
            state = .denied
        @unknown default:
            state = .failed("無法確認相機權限狀態")
        }
    }

    func stop() {
        isActive = false
        isAcceptingCodes = false
        setTorch(false)
        let captureSession = session
        sessionQueue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    func setPreviewReady(_ ready: Bool) {
        guard isPreviewReady != ready else { return }
        isPreviewReady = ready
        if ready { startSessionIfNeeded() }
    }

    func resumeScanning() {
        guard isActive else { return }
        isAcceptingCodes = true
        startSessionIfNeeded()
    }

    func pauseScanning() {
        isAcceptingCodes = false
    }

    func setZoom(_ factor: CGFloat, animated: Bool = false) {
        guard let captureDevice else { return }
        let clamped = min(max(factor, 1), maxZoomFactor)
        do {
            try captureDevice.lockForConfiguration()
            if animated {
                captureDevice.ramp(toVideoZoomFactor: clamped, withRate: 8)
            } else {
                captureDevice.videoZoomFactor = clamped
            }
            captureDevice.unlockForConfiguration()
            zoomFactor = clamped
        } catch {
            state = .failed("無法調整相機焦距")
        }
    }

    func updateZoom(scale: CGFloat, state gestureState: UIGestureRecognizer.State) {
        switch gestureState {
        case .began:
            pinchStartZoom = zoomFactor
        case .changed:
            setZoom(pinchStartZoom * scale)
        default:
            break
        }
    }

    func focus(at point: CGPoint) {
        guard let captureDevice else { return }
        do {
            try captureDevice.lockForConfiguration()
            if captureDevice.isFocusPointOfInterestSupported {
                captureDevice.focusPointOfInterest = point
                if captureDevice.isFocusModeSupported(.continuousAutoFocus) {
                    captureDevice.focusMode = .continuousAutoFocus
                } else if captureDevice.isFocusModeSupported(.autoFocus) {
                    captureDevice.focusMode = .autoFocus
                }
            }
            if captureDevice.isExposurePointOfInterestSupported {
                captureDevice.exposurePointOfInterest = point
                captureDevice.exposureMode = .continuousAutoExposure
            }
            captureDevice.unlockForConfiguration()
        } catch {
            // Continuous autofocus remains active if tap-to-focus cannot be applied.
        }
    }

    func toggleTorch() {
        setTorch(!isTorchOn)
    }

    @objc private func sessionInterruptionEnded() {
        Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }
            self.state = .ready
            self.startSessionIfNeeded()
        }
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
        if let error {
            print("[AttendanceCamera] runtime error code=\(error.code.rawValue)")
        }
        Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }
            if error?.code == .mediaServicesWereReset {
                self.startSessionIfNeeded()
            } else {
                self.state = .failed("相機暫時中斷，請重試")
            }
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let value = metadataObjects
            .compactMap({ $0 as? AVMetadataMachineReadableCodeObject })
            .first(where: { $0.type == .qr })?
            .stringValue
        else { return }

        Task { @MainActor [weak self] in
            guard let self, self.isAcceptingCodes else { return }
            self.isAcceptingCodes = false
            self.onCode?(value)
        }
    }

    private func configureIfNeeded() {
        if isConfigured {
            startSessionIfNeeded()
            return
        }
        guard !isConfiguring else { return }

        guard let device = bestBackCamera() else {
            print("[AttendanceCamera] no back camera")
            state = .unavailable
            return
        }

        print("[AttendanceCamera] device=\(device.deviceType.rawValue)")
        isConfiguring = true
        state = .idle
        let captureSession = session
        let output = metadataOutput
        let callbackQueue = metadataQueue
        // Configuration, start and stop must all run on the same serial queue.
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let result = Self.configureSession(captureSession, device: device, output: output)
            if case .success = result {
                output.setMetadataObjectsDelegate(self, queue: callbackQueue)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConfiguring = false
                switch result {
                case .success:
                    self.captureDevice = device
                    self.maxZoomFactor = min(max(device.activeFormat.videoMaxZoomFactor, 1), 12)
                    self.isTorchAvailable = device.hasTorch
                    self.isConfigured = true
                    self.configureContinuousFocus(on: device)
                    self.startSessionIfNeeded()
                case .failure(let error):
                    guard self.isActive else { return }
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    private enum CameraSetupError: LocalizedError {
        case inputUnavailable
        case outputUnavailable
        case qrUnavailable
        case deviceError(String)

        var errorDescription: String? {
            switch self {
            case .inputUnavailable: return "無法連接相機，請關閉其他使用相機的 App 後重試"
            case .outputUnavailable: return "無法建立 QR Code 掃描輸出，請重試"
            case .qrUnavailable: return "目前相機設定不支援 QR Code 掃描"
            case .deviceError(let message): return message
            }
        }
    }

    nonisolated private static func configureSession(
        _ session: AVCaptureSession, device: AVCaptureDevice, output: AVCaptureMetadataOutput
    ) -> Result<Void, CameraSetupError> {
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if session.canSetSessionPreset(.high) { session.sessionPreset = .high }

            guard session.canAddInput(input) else {
                print("[AttendanceCamera] cannot add input")
                return .failure(.inputUnavailable)
            }
            session.addInput(input)
            // Metadata output support depends on the video input already being attached.
            guard session.canAddOutput(output) else {
                session.removeInput(input)
                print("[AttendanceCamera] cannot add metadata output")
                return .failure(.outputUnavailable)
            }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                session.removeOutput(output)
                session.removeInput(input)
                print("[AttendanceCamera] QR metadata unavailable")
                return .failure(.qrUnavailable)
            }
            output.metadataObjectTypes = [.qr]
            print("[AttendanceCamera] configured QR capture")
            return .success(())
        } catch {
            let nsError = error as NSError
            print("[AttendanceCamera] setup error domain=\(nsError.domain) code=\(nsError.code)")
            return .failure(.deviceError(error.localizedDescription))
        }
    }

    private func bestBackCamera() -> AVCaptureDevice? {
        // Use the physical main camera so scanning does not depend on virtual
        // multi-camera switching. Zoom remains available on this device.
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func configureContinuousFocus(on device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = true
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        } catch {
            // The scanner remains usable with the camera's default focus behavior.
        }
    }

    private func startSessionIfNeeded() {
        guard isConfigured, isActive, isPreviewReady else { return }
        let captureSession = session
        sessionQueue.async { [weak self] in
            if !captureSession.isRunning {
                captureSession.startRunning()
            }
            let running = captureSession.isRunning
            print("[AttendanceCamera] running=\(running)")
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.state = running ? .ready : .failed("相機未能啟動，請重試")
            }
        }
    }

    private func setTorch(_ enabled: Bool) {
        guard let captureDevice, captureDevice.hasTorch else { return }
        do {
            try captureDevice.lockForConfiguration()
            captureDevice.torchMode = enabled ? .on : .off
            captureDevice.unlockForConfiguration()
            isTorchOn = enabled
        } catch {
            isTorchOn = false
        }
    }
}

private struct AttendanceCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onFocus: (CGPoint) -> Void
    let onPinch: (CGFloat, UIGestureRecognizer.State) -> Void
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> AttendancePreviewView {
        let view = AttendancePreviewView()
        view.onFocus = onFocus
        view.onPinch = onPinch
        view.onReady = onReady
        view.connect(to: session)
        return view
    }

    func updateUIView(_ uiView: AttendancePreviewView, context: Context) {
        uiView.onFocus = onFocus
        uiView.onPinch = onPinch
        uiView.onReady = onReady
    }

    static func dismantleUIView(_ uiView: AttendancePreviewView, coordinator: ()) {
        uiView.onReady?(false)
        uiView.onReady = nil
    }
}

private final class AttendancePreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    var onFocus: ((CGPoint) -> Void)?
    var onPinch: ((CGFloat, UIGestureRecognizer.State) -> Void)?
    var onReady: ((Bool) -> Void)?
    private var hasAnnouncedReady = false
    private var previewObservation: NSKeyValueObservation?

    func connect(to session: AVCaptureSession) {
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.session = session
        previewObservation = previewLayer.observe(\.isPreviewing, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.logPreviewState()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateReadiness()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // This is the backing layer, so UIKit already sizes it to our bounds.
        updateReadiness()
    }

    private func updateReadiness() {
        let ready = window != nil && bounds.width > 0 && bounds.height > 0
            && previewLayer.session != nil
        guard ready != hasAnnouncedReady else { return }
        hasAnnouncedReady = ready
        logPreviewState()
        onReady?(ready)
    }

    private func logPreviewState() {
        let connection = previewLayer.connection
        print("[AttendanceCamera] preview window=\(window != nil) size=\(Int(bounds.width))x\(Int(bounds.height)) connected=\(connection != nil) enabled=\(connection?.isEnabled ?? false) active=\(connection?.isActive ?? false) displaying=\(previewLayer.isPreviewing)")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTap(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(didPinch(_:))))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        let layerPoint = recognizer.location(in: self)
        onFocus?(previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint))
    }

    @objc private func didPinch(_ recognizer: UIPinchGestureRecognizer) {
        onPinch?(recognizer.scale, recognizer.state)
    }
}

#Preview("點名成功") {
    NavigationStack {
        MoodleAttendanceSubmissionView(
            attendanceURL: URL(
                string: "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=preview&sessid=123456"
            )!,
            previewOutcome: MoodleAttendanceWebOutcome(
                kind: .recorded,
                message: "您在此上課時段的出席已被記錄。",
                courseModuleID: 1234
            )
        )
    }
}
