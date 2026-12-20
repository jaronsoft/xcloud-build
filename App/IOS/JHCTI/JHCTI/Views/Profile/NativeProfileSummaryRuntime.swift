import Combine
import Foundation

private func nativeProfileMemberLevelName(_ summary: [String: Any]) -> String? {
    func levelName(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let level = value as? [String: Any] else { return nil }
        let hasName = level.keys.contains("Name")
        let hasCamelName = level.keys.contains("name")
        let name = level["Name"] as? String
        let camelName = level["name"] as? String
        guard (!hasName || name != nil), (!hasCamelName || camelName != nil),
              !(hasName && hasCamelName && name != camelName) else { return nil }
        return (hasName ? name : camelName)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let hasLevel = summary.keys.contains("CurrentLevel")
    let hasCamelLevel = summary.keys.contains("currentLevel")
    let current = hasLevel ? levelName(summary["CurrentLevel"]) : nil
    let camel = hasCamelLevel ? levelName(summary["currentLevel"]) : nil
    guard !(hasLevel && hasCamelLevel && current != camel) else { return nil }
    guard let name = hasLevel ? current : camel, !name.isEmpty else { return nil }
    return name
}

@MainActor
final class NativeProfileSummaryRuntime: ObservableObject {
    @Published private(set) var tourismProfile: [String: Any]?
    @Published private(set) var memberLevel = "普通会员"
    @Published private(set) var workAccess: [String] = []
    @Published private(set) var error: String?

    private let store: SessionStore
    private var loadSequence = 0

    init(store: SessionStore) {
        self.store = store
    }

    func clearWorkAccess() {
        loadSequence += 1
        workAccess = []
    }

    func load() async {
        loadSequence += 1
        let sequence = loadSequence
        tourismProfile = nil
        memberLevel = "普通会员"
        workAccess = []
        error = nil
        guard let expectedPrincipal = nativeTourismPrincipal(store.session?.accessToken) else { return }
        func isCurrent() -> Bool {
            !Task.isCancelled && loadSequence == sequence && nativeTourismPrincipal(store.session?.accessToken) == expectedPrincipal
        }
        let api = MobileAPI(store: store)
        do {
            guard let profile = try await api.get("/api/JHCTITourismAuth/GetMyProfile", authenticated: true,
                expectedPrincipal: expectedPrincipal) as? [String: Any] else {
                throw MobileAPIError.unavailable("账号资料回执无效，请重试。")
            }
            guard isCurrent() else { return }
            tourismProfile = profile
        } catch {
            if isCurrent() { self.error = error.localizedDescription }
            return
        }
        if let summary = try? await api.get("/api/JHCTIMemberProgram/GetMySummary", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [String: Any],
           let name = nativeProfileMemberLevelName(summary),
           !name.isEmpty, isCurrent() { memberLevel = name }
        guard isCurrent() else { return }
        var verified: [String] = []
        if let diningRoles = try? await api.get("/api/JHCTIDining/GetMyWorkRoles", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !diningRoles.isEmpty { verified.append("餐饮工作台") }
        if let merchants = try? await api.get("/api/JHCTIMerchant/GetWorkbenchMerchantOptions", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !merchants.isEmpty { verified.append("商户工作台") }
        // 核销暂停期间，有授权的经办人仍要从这里进入并核对原提交。
        if let coupons = try? await api.get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?page=1&pageSize=1",
            authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
           ((coupons["data"] ?? coupons["Data"]) as? [[String: Any]])?.isEmpty == false { verified.append("平台消费券核销") }
        if let activities = try? await api.get("/api/JHCTIActivity/GetMyAssignedVerificationActivities", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !activities.isEmpty { verified.append("活动现场签到") }
        if await api.featureEnabled("F-TKT-004"),
           let points = try? await api.get("/api/JHCTITicket/GetMyVerificationPoints", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !points.isEmpty { verified.append("门票核销") }
        if isCurrent() { workAccess = verified }
    }
}
