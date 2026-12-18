import SwiftUI
import UIKit

struct LibraryCodeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var kind: LibraryCodeKind = .entrance
    @State private var image: UIImage?
    @State private var updatedAt: Date?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var refreshID = 0
    @State private var displayedRequest: RequestIdentity?
    @State private var handledRefreshID = 0
    @State private var isVisible = false
    private let service = LibraryCodeService.shared

    private struct RequestIdentity: Equatable {
        let account: String
        let kind: LibraryCodeKind
        let active: Bool
        let refreshID: Int
    }

    private var requestIdentity: RequestIdentity {
        RequestIdentity(
            account: appState.isAuthenticated ? appState.currentUser?.username ?? "" : "",
            kind: kind,
            active: scenePhase == .active,
            refreshID: refreshID
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Picker("通行碼類型", selection: $kind) {
                    ForEach(LibraryCodeKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                VStack(spacing: 8) {
                    Image(systemName: kind == .entrance ? "qrcode" : "barcode")
                        .font(.system(size: 32))
                        .foregroundStyle(.tint)
                    Text(kind == .entrance ? "圖書館門禁" : "圖書館櫃台借書")
                        .font(.title2.bold())
                    Text(kind == .entrance ? "僅限當日進出圖書館使用" : "請向圖書館櫃台出示此條碼")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                // Keep the same footprint for the image, loading and error states.
                Color.white
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        codeContent
                            .padding(20)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .privacySensitive()

                Text("最後更新：\(updatedAt?.formatted(date: .omitted, time: .standard) ?? "—")")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .opacity(showsUpdateTime ? 1 : 0)
                    .accessibilityHidden(!showsUpdateTime)

                Button {
                    refreshID += 1
                } label: {
                    Label("重新整理", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading || scenePhase != .active)

                Text("顯示期間每 5 分鐘自動更新，請連線取得最新圖碼。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .background {
            LibraryCodeBrightnessView(isActive: isVisible && scenePhase == .active)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .navigationTitle("圖書館通行碼")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: requestIdentity) {
            await displayCodes(for: requestIdentity)
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            clearCode()
        }
    }

    private var showsUpdateTime: Bool {
        updatedAt != nil && displayedRequest == requestIdentity && image != nil
    }

    @ViewBuilder
    private var codeContent: some View {
        if scenePhase != .active {
            Label("回到 App 後重新取得通行碼", systemImage: "lock.fill")
                .foregroundStyle(.black.opacity(0.65))
        } else if displayedRequest == requestIdentity, let image {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 360)
                .accessibilityLabel(kind.title)
        } else if displayedRequest == requestIdentity, let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.largeTitle)
                Text(errorMessage)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.black.opacity(0.65))
        } else {
            ProgressView("取得\(kind.title)中…")
                .tint(.gray)
                .foregroundStyle(.black.opacity(0.65))
        }
    }

    @MainActor
    private func displayCodes(for request: RequestIdentity) async {
        clearCode()
        displayedRequest = request
        guard request.active else { return }
        guard !request.account.isEmpty else {
            errorMessage = LibraryCodeError.missingAccount.localizedDescription
            return
        }
        // Only the 重新整理 button skips a code the portal would still show.
        var reload = request.refreshID != handledRefreshID
        handledRefreshID = request.refreshID
        let other: LibraryCodeKind = request.kind == .entrance ? .borrowing : .entrance
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!

        while !Task.isCancelled {
            if !reload, let code = service.cachedCode(for: request.kind, account: request.account) {
                show(code)
            } else {
                // Keep the previous code on screen until its replacement arrives,
                // unless it belongs to an earlier day.
                if let updatedAt, !calendar.isDate(updatedAt, inSameDayAs: Date()) {
                    image = nil
                    self.updatedAt = nil
                }
                errorMessage = nil
                isLoading = true
                do {
                    let code = try await service.code(for: request.kind, account: request.account, reload: reload)
                    try Task.checkCancellation()
                    guard requestIdentity == request else { return }
                    show(code)
                } catch {
                    guard !Task.isCancelled, requestIdentity == request else { return }
                    image = nil
                    updatedAt = nil
                    // Avoid displaying transport errors containing a credential-bearing URL.
                    errorMessage = (error as? LibraryCodeError)?.localizedDescription
                        ?? "無法連線至圖書館，請檢查網路後重新整理。"
                }
                isLoading = false
                reload = false
            }
            if image != nil { service.prefetch(other, account: request.account) }

            // Wait until the portal would replace this code, and drop it at
            // midnight in Taiwan, regardless of the device's time zone.
            let now = Date()
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
            let remaining = updatedAt.map { LibraryCodeService.codeLifetime - now.timeIntervalSince($0) }
                ?? LibraryCodeService.codeLifetime
            let delay = min(max(1, remaining), max(0.1, midnight.timeIntervalSince(now)))
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
        }
    }

    private func show(_ code: LibraryCodeService.Code) {
        image = code.image
        updatedAt = code.fetchedAt
        errorMessage = nil
    }

    private func clearCode() {
        image = nil
        updatedAt = nil
        errorMessage = nil
        isLoading = false
        displayedRequest = nil
    }
}

/// Owns a temporary brightness override for the screen displaying this page.
private struct LibraryCodeBrightnessView: UIViewRepresentable {
    let isActive: Bool

    func makeUIView(context: Context) -> BrightnessView { BrightnessView() }

    func updateUIView(_ uiView: BrightnessView, context: Context) {
        uiView.isActive = isActive
        uiView.updateBrightness()
    }

    static func dismantleUIView(_ uiView: BrightnessView, coordinator: ()) {
        uiView.isActive = false
        uiView.restoreBrightness()
    }

    final class BrightnessView: UIView {
        var isActive = false
        private var savedBrightness: CGFloat?
        private var adjustedScreen: UIScreen?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateBrightness()
        }

        func updateBrightness() {
            guard isActive, let screen = window?.windowScene?.screen else {
                restoreBrightness()
                return
            }
            guard adjustedScreen !== screen else { return }
            restoreBrightness()
            savedBrightness = screen.brightness
            adjustedScreen = screen
            screen.brightness = 1
        }

        func restoreBrightness() {
            if let adjustedScreen, let savedBrightness {
                adjustedScreen.brightness = savedBrightness
            }
            adjustedScreen = nil
            savedBrightness = nil
        }
    }
}
