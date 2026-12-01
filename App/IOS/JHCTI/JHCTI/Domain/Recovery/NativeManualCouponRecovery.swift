import CoreFoundation
import CryptoKit
import Foundation

struct NativeManualCouponRecovery: Equatable {
    let merchantId: String
    let storeId: String
    private let file: URL
    private let reversal: Bool

    init?(principal: String, merchantId: String, storeId: String, directory: URL? = nil, reversal: Bool = false) {
        let claims = principal.split(separator: ":", maxSplits: 1)
        guard claims.count == 2, let account = claims.first.map(String.init),
              [account, merchantId, storeId].allSatisfy(Self.validId),
              let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        self.merchantId = merchantId
        self.storeId = storeId
        self.reversal = reversal
        let digest = SHA256.hash(data: Data("tourism:\(account):\(merchantId):\(storeId)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let suffix = reversal ? "-reversal-v1" : "-v1"
        file = root.appendingPathComponent("ManualCouponRecovery", isDirectory: true).appendingPathComponent("\(digest)\(suffix).json")
    }

    func read() throws -> [String] {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        let ids = try JSONDecoder().decode([String].self, from: data)
        guard ids.allSatisfy(validMarker), Set(ids).count == ids.count else { throw CocoaError(.fileReadCorruptFile) }
        return ids
    }

    /// 确认落盘后才发送核销，重开 App 时可以查询原编号。
    func remember(_ id: String) throws -> Bool {
        guard validMarker(id) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let ids = try read()
        if ids.contains(id) { return false }
        try write([id] + ids)
        return true
    }

    func forget(_ id: String) throws {
        let ids = try read()
        if ids.contains(id) { try write(ids.filter { $0 != id }) }
    }

    private func write(_ ids: [String]) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try JSONEncoder().encode(ids).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func receiptPath(_ id: String) -> String? {
        guard Self.validRequestId(id) else { return nil }
        return "/api/JHCTICouponClaim/GetMyManualRedemptionReceipt?merchantId=\(merchantId)&storeId=\(storeId)&requestId=\(id)"
    }

    func reversalPath(_ id: String) -> String? {
        guard reversal, Self.validId(id) else { return nil }
        return "/api/JHCTICouponClaim/GetRedemptions?merchantId=\(merchantId)&storeId=\(storeId)&redemptionId=\(id)&page=1&pageSize=1"
    }

    func readReversals() throws -> [NativeCouponReversalAttempt] {
        try read().compactMap(NativeCouponReversalAttempt.init(marker:))
    }

    private func validMarker(_ value: String) -> Bool {
        reversal ? NativeCouponReversalAttempt(marker: value) != nil : Self.validRequestId(value)
    }

    static func validId(_ value: Any?) -> Bool {
        guard let text = value as? String, let id = Int64(text) else { return false }
        return id > 0 && String(id) == text
    }

    private static func validRequestId(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }
}

struct NativeCouponReversalAttempt: Equatable {
    let redemptionId: String
    let requestId: String
    var marker: String { "\(redemptionId):\(requestId)" }

    init?(marker: String) {
        let pair = marker.split(separator: ":", maxSplits: 1).map(String.init)
        guard pair.count == 2, NativeManualCouponRecovery.validId(pair[0]), UUID(uuidString: pair[1]) != nil else { return nil }
        redemptionId = pair[0]; requestId = pair[1]
    }
}

enum NativeCouponReversalLookup {
    case missing
    case record([String: Any])

    init?(_ value: Any, scope: NativeManualCouponRecovery, redemptionId: String) {
        guard let page = value as? [String: Any], let rows = (page["data"] ?? page["Data"]) as? [[String: Any]],
              let count = (page["dataCount"] ?? page["DataCount"]) as? Int,
              (page["page"] ?? page["Page"]) as? Int == 1, (page["PageSize"] ?? page["pageSize"]) as? Int == 1,
              (page["pageCount"] ?? page["PageCount"]) as? Int == count, rows.count == count, count <= 1 else { return nil }
        if count == 0 { self = .missing; return }
        guard let row = rows.first, row["Id"] as? String == redemptionId, NativeManualCouponRecovery.validId(redemptionId),
              NativeManualCouponRecovery.validId(row["CouponClaimId"]),
              row["MerchantId"] as? String == scope.merchantId, row["StoreId"] as? String == scope.storeId,
              row["CampaignType"] as? String == "Platform", row["PayableAmount"] == nil || row["PayableAmount"] is NSNull,
              let status = row["Status"] as? String, ["Redeemed", "Reversed"].contains(status),
              let canReverse = row["CanReverse"] as? NSNumber, CFGetTypeID(canReverse) == CFBooleanGetTypeID(),
              let order = row["OrderReference"] as? String, !order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let actual = NativeManualCouponReceipt.amount(row["ActualAmount"]),
              let discount = NativeManualCouponReceipt.amount(row["DiscountAmount"]), discount <= actual,
              status != "Reversed" || !(row["ReversalReason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self = .record(row)
    }
}

struct NativeManualCouponReceipt {
    let status: String
    let orderReference: String
    let discount: Decimal

    init?(response: Any, scope: NativeManualCouponRecovery, requestId: String) {
        guard let row = response as? [String: Any],
              row["SubmissionRequestId"] as? String == requestId,
              row["MerchantId"] as? String == scope.merchantId, row["StoreId"] as? String == scope.storeId,
              NativeManualCouponRecovery.validId(row["Id"]), NativeManualCouponRecovery.validId(row["CouponClaimId"]),
              row["CampaignType"] as? String == "Platform", row["PayableAmount"] == nil || row["PayableAmount"] is NSNull,
              let status = row["Status"] as? String, ["Redeemed", "Reversed"].contains(status),
              let order = row["OrderReference"] as? String, !order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let photo = row["HasReceiptPhoto"] as? NSNumber, CFGetTypeID(photo) == CFBooleanGetTypeID(),
              let actual = Self.amount(row["ActualAmount"]), let eligible = Self.amount(row["EligibleAmount"]),
              let discount = Self.amount(row["DiscountAmount"]), discount <= eligible, eligible <= actual else { return nil }
        self.status = status
        orderReference = order
        self.discount = discount
    }

    fileprivate static func amount(_ value: Any?) -> Decimal? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.decimalValue > 0 else { return nil }
        return number.decimalValue
    }
}
