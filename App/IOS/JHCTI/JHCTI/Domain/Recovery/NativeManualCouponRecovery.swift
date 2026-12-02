import CoreFoundation
import CryptoKit
import Foundation

struct NativeManualCouponRecovery: Equatable {
    let merchantId: String
    let storeId: String
    private let file: URL

    init?(principal: String, merchantId: String, storeId: String, directory: URL? = nil) {
        let claims = principal.split(separator: ":", maxSplits: 1)
        guard claims.count == 2, let account = claims.first.map(String.init),
              [account, merchantId, storeId].allSatisfy(Self.validId),
              let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        self.merchantId = merchantId
        self.storeId = storeId
        let digest = SHA256.hash(data: Data("tourism:\(account):\(merchantId):\(storeId)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        file = root.appendingPathComponent("ManualCouponRecovery", isDirectory: true).appendingPathComponent("\(digest)-v1.json")
    }

    func read() throws -> [String] {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        let ids = try JSONDecoder().decode([String].self, from: data)
        guard ids.allSatisfy(Self.validRequestId), Set(ids).count == ids.count else { throw CocoaError(.fileReadCorruptFile) }
        return ids
    }

    /// 确认落盘后才发送核销，重开 App 时可以查询原编号。
    func remember(_ id: String) throws -> Bool {
        guard Self.validRequestId(id) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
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

    static func validId(_ value: Any?) -> Bool {
        guard let text = value as? String, let id = Int64(text) else { return false }
        return id > 0 && String(id) == text
    }

    private static func validRequestId(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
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
