import SwiftUI
import PhotosUI
import VisionKit
@preconcurrency import AVFoundation

/// 掃描同學的試排 QR Code；沿用「課表好友」的 VisionKit 掃描器與照片解碼。
struct CoursePlannerScanView: View {
    let onShare: (PlannerShare) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var isVisible = false
    @State private var isAccepting = true
    @State private var message: String?
    @State private var scannerError: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var photoTask: Task<Void, Never>?
    @State private var isReadingPhoto = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.medium) {
                    ZStack {
                        Color.black
                        camera
                        if DataScannerViewController.isSupported, authorization == .authorized, scannerError == nil {
                            ViewfinderCorners()
                                .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                .padding(48)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 360)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.CornerRadius.xlarge, style: .continuous))

                    VStack(spacing: Theme.Spacing.small) {
                        if let message {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline)
                                .foregroundStyle(Theme.Colors.label)
                            Button {
                                self.message = nil
                                isAccepting = true
                            } label: {
                                Text("重新掃描").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Text("對準同學的試排 QR Code")
                                .font(.subheadline.weight(.medium))
                            Text("同學在「選課試排」右上角點分享就會出示 QR Code，也可以把圖片傳給你。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            HStack {
                                if isReadingPhoto { ProgressView() } else { Image(systemName: "photo.on.rectangle") }
                                Text("從照片選取")
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isReadingPhoto)
                        .accessibilityHint("選擇同學傳來的試排 QR Code 圖片或截圖")
                    }
                    .frame(maxWidth: 360)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.groupedBackground)
            .navigationTitle("掃描試排")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            isAccepting = false
            photoTask?.cancel()
            photoTask = nil
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            readPhoto(item)
        }
        .task {
            guard authorization == .notDetermined else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorization = granted ? .authorized : .denied
        }
    }

    @ViewBuilder
    private var camera: some View {
        if !DataScannerViewController.isSupported {
            cameraMessage("這台裝置不支援相機掃描，請改用「從照片選取」。")
        } else if authorization == .denied || authorization == .restricted {
            cameraMessage("請到「設定」允許 NIU App 使用相機，或改用「從照片選取」。", showsSettings: true)
        } else if authorization == .notDetermined {
            ProgressView().tint(.white)
        } else if let scannerError {
            cameraMessage(scannerError)
        } else {
            QRDataScanner(isScanning: isVisible && scenePhase == .active && isAccepting && message == nil && !isReadingPhoto,
                          onCode: handle,
                          onError: { scannerError = $0 })
        }
    }

    private func cameraMessage(_ text: String, showsSettings: Bool = false) -> some View {
        VStack(spacing: Theme.Spacing.small) {
            Image(systemName: "camera.badge.ellipsis").font(.largeTitle)
            Text(text).font(.subheadline).multilineTextAlignment(.center)
            if showsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("開啟設定") { openURL(url) }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
            }
        }
        .foregroundStyle(.white)
        .padding(Theme.Spacing.large)
    }

    /// 第一個可用的試排連結就結束掃描；其他 QR Code 只提示一次。
    private func handle(_ text: String) {
        guard isAccepting, message == nil else { return }
        if let share = PlannerShare(text: text) {
            isAccepting = false
            onShare(share)
        } else {
            message = "這不是 NIU-Life 的試排 QR Code。"
        }
    }

    private func readPhoto(_ item: PhotosPickerItem) {
        photoTask?.cancel()
        message = nil
        isReadingPhoto = true
        photoTask = Task {
            let codes: [String]?
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw CancellationError() }
                codes = try await Task.detached(priority: .userInitiated) {
                    try ScheduleExchangeViewModel.detectCodes(in: data)
                }.value
            } catch {
                codes = nil
            }
            guard !Task.isCancelled else { return }
            isReadingPhoto = false
            guard let codes else {
                message = "無法讀取這張照片。"
                return
            }
            if let share = codes.lazy.compactMap(PlannerShare.init(text:)).first {
                isAccepting = false
                onShare(share)
            } else {
                message = codes.isEmpty ? "照片中找不到 QR Code，請確認截圖清楚完整。" : "這不是 NIU-Life 的試排 QR Code。"
            }
        }
    }
}
