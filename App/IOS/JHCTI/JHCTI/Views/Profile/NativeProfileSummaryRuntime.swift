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

    init(store: SessionStore) {
        self.store = store
    }

    func load() async {
        tourismProfile = nil
        memberLevel = "普通会员"
        workAccess = []
        error = nil
        guard let token = store.session?.accessToken, let expectedPrincipal = nativeTourismPrincipal(token) else { return }
        let api = MobileAPI(store: store)
        do {
            let profile = try await api.get("/api/JHCTITourismAuth/GetMyProfile", authenticated: true,
                expectedPrincipal: expectedPrincipal) as? [String: Any]
            guard store.session?.accessToken == token else { return }
            tourismProfile = profile
        } catch {
            if store.session?.accessToken == token { self.error = error.localizedDescription }
            return
        }
        if let summary = try? await api.get("/api/JHCTIMemberProgram/GetMySummary", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [String: Any],
           let name = nativeProfileMemberLevelName(summary),
           !name.isEmpty, store.session?.accessToken == token { memberLevel = name }
        var verified: [String] = []
        if let diningRoles = try? await api.get("/api/JHCTIDining/GetMyWorkRoles", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !diningRoles.isEmpty { verified.append("餐饮工作台") }
        if let merchants = try? await api.get("/api/JHCTIMerchant/GetWorkbenchMerchantOptions", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !merchants.isEmpty { verified.append("商户工作台") }
        // 核销暂停期间，有授权的经办人仍要从这里进入并核对原提交。
        if let coupons = try? await api.get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?page=1&pageSize=50",
            authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
           ((coupons["data"] ?? coupons["Data"]) as? [[String: Any]])?.isEmpty == false { verified.append("平台消费券核销") }
        if let activities = try? await api.get("/api/JHCTIActivity/GetMyAssignedVerificationActivities", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !activities.isEmpty { verified.append("活动现场签到") }
        if await api.featureEnabled("F-TKT-004"),
           let points = try? await api.get("/api/JHCTITicket/GetMyVerificationPoints", authenticated: true,
            expectedPrincipal: expectedPrincipal) as? [[String: Any]],
           !points.isEmpty { verified.append("门票核销") }
        if store.session?.accessToken == token { workAccess = verified }
    }
}
