import Foundation

@main
struct NativeManualCouponRecoveryCheck {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = NativeManualCouponRecovery(principal: "11:session", merchantId: "21", storeId: "31", directory: directory)!
        let reopened = NativeManualCouponRecovery(principal: "11:new-session", merchantId: "21", storeId: "31", directory: directory)!
        let other = NativeManualCouponRecovery(principal: "12:session", merchantId: "21", storeId: "31", directory: directory)!
        let differentStore = NativeManualCouponRecovery(principal: "11:session", merchantId: "21", storeId: "32", directory: directory)!
        let first = UUID().uuidString, second = UUID().uuidString
        let saved = try scope.remember(first)
        let duplicate = try reopened.remember(first)
        _ = try reopened.remember(second)
        let ids = try reopened.read(), others = try other.read(), differentStores = try differentStore.read()
        precondition(saved && !duplicate && ids == [second, first] && others.isEmpty && differentStores.isEmpty)
        try reopened.forget(first)
        let remaining = try scope.read()
        precondition(remaining == [second])
        precondition(scope.receiptPath("?other=1") == nil)

        let fields: [String: Any] = ["Id": "9007199254740993", "CouponClaimId": "9007199254740994", "MerchantId": "21",
            "StoreId": "31", "SubmissionRequestId": first, "OrderReference": "ORDER-1", "CampaignType": "Platform",
            "Status": "Redeemed", "ActualAmount": 50, "EligibleAmount": 40, "DiscountAmount": 10, "HasReceiptPhoto": false]
        func parse(_ fields: [String: Any]) -> NativeManualCouponReceipt? {
            NativeManualCouponReceipt(response: fields, scope: scope, requestId: first)
        }
        precondition(parse(fields)?.orderReference == "ORDER-1")
        precondition(parse(fields.merging(["Status": "Reversed"]) { _, new in new })?.status == "Reversed")
        for (key, value) in ["SubmissionRequestId": second, "StoreId": "32", "PayableAmount": 30, "DiscountAmount": 41,
                             "CouponClaimId": 9007199254740994 as Int64, "Status": "PendingPayment", "HasReceiptPhoto": 0,
                             "ActualAmount": "50"] as [String: Any] {
            precondition(parse(fields.merging([key: value]) { _, new in new }) == nil)
        }
        print("iOS 手工核销回执和原提交编号验证通过")
    }
}
