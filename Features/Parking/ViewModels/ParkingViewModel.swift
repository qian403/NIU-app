import Foundation
import Combine

@MainActor
final class ParkingViewModel: ObservableObject {
    @Published private(set) var overview: ParkingOverview?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// 校方系統拒絕（例如查無帳號），和網路問題分開提示。
    @Published private(set) var errorIsFromSchool = false
    @Published private(set) var updatedAt: Date?
    /// 使用者選的車種；沒選時依已有的車位決定。
    @Published var selectedKind: ParkingKind?

    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var sessionID: String?
    private var account = ""

    private let service: any ParkingServing
    private let currentSession: @MainActor () -> String?
    private let currentAccount: @MainActor () -> String?

    init(service: (any ParkingServing)? = nil,
         currentSession: @escaping @MainActor () -> String? = { UserDefaults.standard.string(forKey: StorageKeys.authSessionID) },
         currentAccount: @escaping @MainActor () -> String? = { UserDefaults.standard.string(forKey: StorageKeys.username) }) {
        self.service = service ?? ParkingService()
        self.currentSession = currentSession
        self.currentAccount = currentAccount
    }

    deinit { task?.cancel() }

    var shownKind: ParkingKind { selectedKind ?? overview?.preferredKind ?? .scooter }

    func loadIfNeeded() {
        guard overview == nil, !isLoading else { return }
        reload()
    }

    /// 重新讀取；新資料取得前保留目前畫面。換帳號時先清掉前一位的資料。
    func reload() {
        task?.cancel()
        generation = UUID()
        guard let session = currentSession(), let owner = currentAccount()?.lowercased(), !owner.isEmpty else {
            clear()
            errorMessage = "請先登入校務帳號"
            return
        }
        if !account.isEmpty, owner != account || session != sessionID { clear() }
        sessionID = session
        account = owner
        isLoading = true
        errorMessage = nil
        let operation = generation
        task = Task { [weak self, service] in
            do {
                let result = try await service.overview(account: owner)
                guard let self, self.isCurrent(operation) else { return }
                self.overview = result
                self.updatedAt = Date()
                self.errorIsFromSchool = false
            } catch {
                guard let self, self.isCurrent(operation) else { return }
                if !Self.isCancellation(error) {
                    self.errorMessage = Self.message(for: error)
                    self.errorIsFromSchool = Self.isSchoolRefusal(error)
                }
            }
            guard let self, self.generation == operation else { return }
            self.isLoading = false
            self.task = nil
        }
    }

    /// 下拉更新用：等這次讀取結束。
    func reloadAndWait() async {
        reload()
        await task?.value
    }

    func webEntry(path: String) async throws -> URL {
        guard let owner = currentAccount()?.lowercased(), !owner.isEmpty, owner == account,
              currentSession() == sessionID else { throw ParkingError.sessionExpired }
        return try await service.webEntry(account: owner, path: path)
    }

    private func clear() {
        overview = nil
        updatedAt = nil
        selectedKind = nil
        errorIsFromSchool = false
    }

    private func isCurrent(_ operation: UUID) -> Bool {
        !Task.isCancelled && generation == operation && sessionID == currentSession()
            && account == currentAccount()?.lowercased()
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func isSchoolRefusal(_ error: Error) -> Bool {
        switch error as? ParkingError {
        case .accountNotFound, .signInIncomplete: true
        default: false
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? ParkingError {
            switch error {
            case .accountNotFound: return "停車系統查無你的帳號"
            case .signInIncomplete: return "停車系統沒有完成登入"
            case .sessionExpired: return "登入已過期，請重新登入校務帳號"
            case .invalidResponse: return "停車系統回應格式不符"
            case .server: return "停車系統暫時無法使用，請稍後再試"
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "目前無法連線，請連上網路後重試"
            case .timedOut: return "停車系統回應逾時，請稍後重試"
            case .userAuthenticationRequired: return "登入已過期，請重新登入校務帳號"
            case .resourceUnavailable: return "校務入口找不到停車系統"
            default: return "暫時無法讀取停車系統"
            }
        }
        return "暫時無法讀取停車系統"
    }
}
