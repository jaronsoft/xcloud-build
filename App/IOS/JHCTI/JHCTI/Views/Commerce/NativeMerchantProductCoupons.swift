import Foundation
import SwiftUI

private struct MerchantProductCoupon: Identifiable {
    let id: String
    let name: String
    let amount: Double
    let minimum: Double
    let remaining: Int
    let limit: Int
    let validityDays: Int
    let endsAt: String
}

private struct MerchantCouponPageChanged: Error {}

struct NativeMerchantProductCoupons: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var store: SessionStore
    let merchantID: String
    @State private var coupons = [MerchantProductCoupon]()
    @State private var total = 0
    @State private var page = 0
    @State private var loading = false
    @State private var access: NativePublicFeatureAccessState = .unavailable
    @State private var error: String?
    @State private var feedback: String?
    @State private var feedbackPrincipal: String?
    @State private var claimingID = ""
    @State private var revision = 0
    @State private var sequence = 0
    @State private var walletOpen = false
    @State private var profileOpen = false
    @State private var profileAfterWallet = false
    @State private var walletTab = "mine"

    private var principal: String? {
        nativeTourismPrincipal(store.session?.accessToken)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if access == .open && (!coupons.isEmpty || loading || error != nil || feedback != nil) ||
                access == .unavailable && (!coupons.isEmpty || error != nil) ||
                access == .closed && feedback != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("商户优惠券").font(.system(size: NativeTypography.size(16), weight: .semibold))
                        .foregroundStyle(Brand.ink)
                    Spacer()
                    Button("我的券包") { walletOpen = true }.font(.system(size: NativeTypography.size(12)))
                }
                Text("领取后可在符合条件的商城订单中使用。")
                    .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                ForEach(coupons) { coupon in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(format: "¥%.2f", coupon.amount))
                                .font(.system(size: NativeTypography.size(19), weight: .bold))
                                .foregroundStyle(Brand.primary)
                            Text(String(format: "满 ¥%.2f 可用", coupon.minimum))
                                .font(.system(size: NativeTypography.size(10))).foregroundStyle(Brand.muted)
                        }.frame(width: 88, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(coupon.name).font(.system(size: NativeTypography.size(13), weight: .semibold))
                                .foregroundStyle(Brand.ink)
                            Text(coupon.stockLabel)
                            Text(coupon.validityLabel)
                        }.font(.system(size: NativeTypography.size(10))).foregroundStyle(Brand.muted)
                        Spacer(minLength: 0)
                        Button(claimingID == coupon.id ? "领取中…" : principal == nil ? "登录领取" : "领取") {
                            if principal == nil { profileOpen = true }
                            else { Task { await claim(coupon) } }
                        }
                        .font(.system(size: NativeTypography.size(12), weight: .semibold))
                        .disabled(access != .open || loading || !claimingID.isEmpty)
                    }
                    if coupon.id != coupons.last?.id { Divider() }
                }
                if loading { ProgressView("正在读取优惠券…").font(.caption) }
                if let message = feedback, feedbackPrincipal == principal {
                    HStack {
                        Text(message).font(.caption).foregroundStyle(Brand.ink)
                        Button("查看券包") { walletOpen = true }.font(.caption)
                    }
                }
                if let error {
                    HStack {
                        Text(error).font(.caption).foregroundStyle(.red)
                        Button("重试") {
                            if coupons.isEmpty || access != .open { revision += 1 }
                            else { Task { await load(page: page + 1) } }
                        }.font(.caption)
                    }
                }
                if !loading && error == nil && coupons.count < total {
                    Button("查看更多优惠券") { Task { await load(page: page + 1) } }
                        .font(.system(size: NativeTypography.size(12)))
                }
            }
            }
        }
        .sheet(isPresented: $walletOpen, onDismiss: {
            if profileAfterWallet { profileAfterWallet = false; profileOpen = true }
        }) {
            NativeCouponsView(store: store, tab: $walletTab, onLogin: {
                profileAfterWallet = true
                walletOpen = false
            })
        }
        .sheet(isPresented: $profileOpen) {
            ProfileView(store: store, couponCenterRequested: false,
                onCouponCenterRequestHandled: {})
        }
        .task(id: "\(merchantID)-\(revision)") { await load(page: 1) }
        .onChange(of: principal) { _, _ in feedback = nil; feedbackPrincipal = nil; claimingID = "" }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { revision += 1 }
            else { sequence += 1; coupons = []; total = 0; loading = false }
        }
        .onDisappear { sequence += 1; loading = false; claimingID = "" }
    }

    @MainActor private func load(page target: Int) async {
        guard target == 1 || !loading && target == page + 1 else { return }
        sequence += 1
        let operation = sequence
        loading = true; error = nil
        if target == 1 { coupons = []; total = 0; page = 0 }
        defer { if operation == sequence { loading = false } }
        do {
            let api = MobileAPI(store: store)
            let gate = await api.featureAccessState("F-OPS-005", forceRefresh: true)
            guard operation == sequence else { return }
            access = gate
            guard gate == .open else {
                if gate == .closed { coupons = []; total = 0; page = 0; feedback = nil }
                else { error = "商户优惠券状态暂时无法确认，请重试。" }
                return
            }
            let raw = try await api.get("/api/JHCTICouponClaim/GetClaimableMerchantCampaigns?merchantId=\(merchantID)&page=\(target)&pageSize=20")
            guard operation == sequence else { return }
            let parsed = try parse(raw, requestedPage: target)
            coupons = target == 1 ? parsed.items : coupons + parsed.items
            total = parsed.total; page = target
        } catch is MerchantCouponPageChanged {
            guard operation == sequence else { return }
            revision += 1
        } catch {
            guard operation == sequence, !Task.isCancelled else { return }
            if (error as? MobileAPIError)?.httpStatusCode == 403 {
                coupons = []; total = 0; access = .closed
                return
            }
            self.error = target > 1 ? "更多优惠券暂时无法读取，请重试。" : "商户优惠券暂时无法读取，请重试。"
            access = .unavailable
        }
    }

    private func parse(_ raw: Any, requestedPage: Int) throws -> (items: [MerchantProductCoupon], total: Int) {
        func invalid(_ message: String) -> Error {
            requestedPage > 1 ? MerchantCouponPageChanged() : MobileAPIError.unavailable(message)
        }
        func field(_ row: [String: Any], _ name: String) -> Any? {
            row[name] ?? row[name.prefix(1).lowercased() + name.dropFirst()]
        }
        func id(_ value: Any?) -> String? {
            guard let value = value as? String, let number = Int64(value), number > 0,
                  String(number) == value else { return nil }
            return value
        }
        guard let response = raw as? [String: Any],
              let rows = (field(response, "Data") ?? field(response, "Items")) as? [[String: Any]],
              let returnedPage = field(response, "Page") as? Int, returnedPage == requestedPage,
              let size = field(response, "PageSize") as? Int, size == 20,
              let count = field(response, "DataCount") as? Int, count >= 0,
              let pageCount = field(response, "PageCount") as? Int,
              pageCount == (count == 0 ? 0 : (count - 1) / 20 + 1),
              requestedPage <= max(1, pageCount),
              rows.count == (count == 0 ? 0 : min(20, count - (requestedPage - 1) * 20)),
              requestedPage == 1 || count == total && coupons.count == (requestedPage - 1) * 20
        else { throw invalid("商户优惠券分页响应无效") }
        let items = try rows.map { row -> MerchantProductCoupon in
            guard let campaignID = id(field(row, "Id")),
                  id(field(row, "MerchantId")) == merchantID,
                  let name = field(row, "Name") as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  let amount = (field(row, "CouponAmount") as? NSNumber)?.doubleValue, amount.isFinite, amount > 0,
                  let minimum = (field(row, "MinimumSpend") as? NSNumber)?.doubleValue, minimum.isFinite, minimum >= 0,
                  let remaining = field(row, "RemainingQuantity") as? Int, remaining > 0,
                  let limit = field(row, "PerUserLimit") as? Int, limit > 0,
                  let days = field(row, "ValidityDays") as? Int, days >= 0,
                  let endsAt = field(row, "EndsAt") as? String, !endsAt.isEmpty
            else { throw invalid("商户优惠券活动响应无效") }
            return MerchantProductCoupon(id: campaignID, name: name, amount: amount,
                minimum: minimum, remaining: remaining, limit: limit, validityDays: days, endsAt: endsAt)
        }
        let existing = Set(coupons.map(\.id))
        guard Set(items.map(\.id)).count == items.count, items.allSatisfy({ !existing.contains($0.id) })
        else { throw invalid("商户优惠券列表已变化") }
        return (items, count)
    }

    @MainActor private func claim(_ coupon: MerchantProductCoupon) async {
        guard claimingID.isEmpty, let token = store.session?.accessToken,
              let principal = nativeTourismPrincipal(token),
              coupons.contains(where: { $0.id == coupon.id }) else { return }
        claimingID = coupon.id; feedback = nil
        defer { if claimingID == coupon.id { claimingID = "" } }
        do {
            let api = MobileAPI(store: store)
            let gate = await api.featureAccessState("F-OPS-005", forceRefresh: true)
            guard !Task.isCancelled, nativeTourismPrincipal(store.session?.accessToken) == principal else { return }
            guard gate == .open else {
                access = gate
                if gate == .closed { coupons = []; total = 0; page = 0; error = nil }
                else { error = "商户优惠券状态暂时无法确认，请重试。" }
                throw MobileAPIError.unavailable("商户优惠券暂未开放")
            }
            let subject = principal.split(separator: ":", maxSplits: 1).first.map(String.init) ?? principal
            let key = "jhcti.merchant.claim.attempt.v1.\(subject).\(coupon.id)"
            let defaults = UserDefaults.standard
            let request = defaults.string(forKey: key) ?? "merchant-coupon-\(UUID().uuidString)"
            guard request.range(of: "^[A-Za-z0-9._:-]{16,80}$", options: .regularExpression) != nil else {
                throw MobileAPIError.unavailable("领券请求记录异常，请先查看我的券包")
            }
            defaults.set(request, forKey: key)
            guard defaults.string(forKey: key) == request else {
                throw MobileAPIError.unavailable("领券请求无法保存")
            }
            let result = try await api.post("/api/JHCTICouponClaim/ClaimMerchant",
                body: ["CampaignId": coupon.id, "RequestId": request], authenticated: true,
                expectedPrincipal: principal, timeoutInterval: 45, requireExplicitResponse: true)
            guard nativeTourismPrincipal(store.session?.accessToken) == principal else { return }
            let receipt = result as? [String: Any]
            let returnedCampaignID = receipt?["CampaignId"] ?? receipt?["campaignId"]
            let campaignMatches = returnedCampaignID == nil || returnedCampaignID as? String == coupon.id
            let campaignAliasesMatch = receipt?["CampaignId"] == nil || receipt?["campaignId"] == nil
                || (receipt?["CampaignId"] as? String) == (receipt?["campaignId"] as? String)
            guard let receipt,
                  let claimID = (receipt["Id"] ?? receipt["id"]) as? String,
                  Int64(claimID).map({ $0 > 0 && String($0) == claimID }) == true,
                  (receipt["CampaignType"] ?? receipt["campaignType"]) as? String == "Merchant",
                  campaignMatches, campaignAliasesMatch
            else { throw MobileAPIError.unavailable("领券结果尚未确认，请先查看我的券包") }
            if defaults.string(forKey: key) == request { defaults.removeObject(forKey: key) }
            feedbackPrincipal = principal
            feedback = "领取成功，优惠券已加入我的券包。"
            revision += 1
        } catch {
            guard !Task.isCancelled, nativeTourismPrincipal(store.session?.accessToken) == principal else { return }
            feedbackPrincipal = principal
            feedback = error.localizedDescription
        }
    }
}

private extension MerchantProductCoupon {
    var stockLabel: String { "剩余 \(remaining) 张 · 每人限领 \(limit) 张" }
    var validityLabel: String {
        let period = validityDays > 0 ? "领取后 \(validityDays) 天内有效，最晚至活动结束" : "有效至活动结束"
        return "\(period) · \(endsAt.replacingOccurrences(of: "T", with: " ").prefix(16)) 截止"
    }
}
