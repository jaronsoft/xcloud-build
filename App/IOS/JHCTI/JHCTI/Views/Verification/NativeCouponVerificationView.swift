import AVFoundation
import Foundation
import SwiftUI
import VisionKit
import PhotosUI
import UIKit

private struct NativeCouponReceiptImage: Identifiable {
    let id: String
    let data: Data
}

private struct NativeCouponReceiptCameraRequest: Identifiable {
    let id = UUID()
    let accessToken: String
}

struct NativeCouponVerificationView: View {
    private enum AmountField: Hashable { case actual, eligible }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedAmount: AmountField?
    @ObservedObject var store: SessionStore
    @State private var merchants: [[String: Any]] = []
    @State private var stores: [[String: Any]] = []
    @State private var selectedMerchantId = ""
    @State private var selectedStoreId = ""
    @State private var code = ""
    @State private var manualEntryOpen = false
    @State private var preview: [String: Any]?
    @Environment(\.scenePhase) private var scenePhase
    @State private var checkoutCategory = "餐饮"
    @State private var checkoutSummary = ""
    @State private var checkoutScanDeadline: Date?
    @State private var checkoutScanExpired = false
    @State private var checkoutOrders = [[String: Any]]()
    @State private var checkoutOrder: [String: Any]?
    @State private var records: [[String: Any]] = []
    @State private var recordPage = 1
    @State private var recordTotal = 0
    @State private var orderReference = ""
    @State private var receiptPhoto: Data?
    @State private var receiptPickerItem: PhotosPickerItem?
    @State private var receiptCameraRequest: NativeCouponReceiptCameraRequest?
    @State private var receiptPhotoTask: Task<Void, Never>?
    @State private var receiptDraftSequence = 0
    @State private var actualAmount = ""
    @State private var eligibleAmount = ""
    @State private var actualProductIds: Set<String> = []
    @State private var reverseTarget: [String: Any]?
    @State private var reverseReason = ""
    @State private var loading = true
    @State private var previewing = false
    @State private var confirming = false
    @State private var confirmSequence = 0
    @State private var reversing = false
    @State private var featureOpen = false
    @State private var error: String?
    @State private var scannerOpen = false
    @State private var scannerSessionToken = ""
    @State private var cameraAvailable = false
    @State private var showFeatureStatus = false
    @State private var confirmDialog = false
    @State private var revision = 0
    @State private var requestId: String?
    @State private var requestFingerprint = ""
    @State private var reverseRequestId: String?
    @State private var reverseEpoch = 0
    @State private var pendingReversals: [NativeCouponReversalAttempt] = []
    @State private var reversalMessage: String?
    @State private var reversalTask: Task<Void, Never>?
    @State private var recordRequestSequence = 0
    @State private var previewRequestSequence = 0
    @State private var previewReadTask: Task<Void, Never>?
    @State private var merchantReadTask: Task<Void, Never>?
    @State private var merchantRequestSequence = 0
    @State private var recordReadTask: Task<Void, Never>?
    @State private var receiptImage: NativeCouponReceiptImage?
    @State private var receiptLoadingId: String?
    @State private var receiptError: String?
    @State private var receiptRequestSequence = 0
    @State private var pendingManualIds: [String] = []
    @State private var manualRecoveryMessage: String?
    @State private var manualRecoveryTask: Task<Void, Never>?
    @State private var verificationVisible = false

    private var selectedStore: [String: Any]? { stores.first { ($0["Id"] as? String) == selectedStoreId } }
    private var selectedMerchant: [String: Any]? { merchants.first { ($0["Id"] as? String) == selectedMerchantId } }
    private var canRedeem: Bool { selectedStore?["CanRedeem"] as? Bool == true }
    private var productRestricted: Bool { preview?["ProductRestricted"] as? Bool == true }
    private var requiresCheckout: Bool { preview?["RequiresCheckout"] as? Bool == true }
    private var principal: String? { store.session.map { MobileAPI(store: store).nativeTourismPrincipal($0.accessToken) } }
    private var manualRecovery: NativeManualCouponRecovery? {
        guard let principal, (selectedStore?["CanReadCheckout"] as? Bool ?? canRedeem) else { return nil }
        return NativeManualCouponRecovery(principal: principal, merchantId: selectedMerchantId, storeId: selectedStoreId)
    }
    private var reversalRecovery: NativeManualCouponRecovery? {
        guard let principal, selectedStore?["CanRead"] as? Bool == true else { return nil }
        return NativeManualCouponRecovery(principal: principal, merchantId: selectedMerchantId, storeId: selectedStoreId, reversal: true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("授权商户与门店") {
                        VStack(alignment: .leading, spacing: 9) {
                            if loading && merchants.isEmpty { ProgressView("正在读取授权…") }
                            if merchants.isEmpty && !loading {
                                Text(error ?? (featureOpen ? "当前账号没有消费券核销商户授权。" : "平台消费券核销功能暂未开放。"))
                                    .font(.system(size: NativeTypography.size(14))).foregroundStyle(error == nil ? Brand.muted : .red)
                                Button("重新读取") { revision += 1 }
                                if !featureOpen { Button("查看开放状态") { showFeatureStatus = true } }
                            }
                            if !merchants.isEmpty {
                                Menu {
                                    ForEach(merchants.indices, id: \.self) { index in
                                        let item = merchants[index]
                                        Button(item["Name"] as? String ?? "商户") { startSelectingMerchant(item) }
                                    }
                                } label: { selectionLabel("商户", selected: merchants.first { $0["Id"] as? String == selectedMerchantId }?["Name"] as? String ?? "选择商户") }
                                    .disabled(loading || previewing || confirming || reversing)
                                if !stores.isEmpty {
                                    Menu {
                                        ForEach(stores.indices, id: \.self) { index in
                                            let item = stores[index]
                                            Button("\(item["Name"] as? String ?? "门店") · \(item["CanRedeem"] as? Bool == true ? "可核销" : "只读")") {
                                                selectStore(item)
                                            }
                                        }
                                    } label: { selectionLabel("门店", selected: stores.first { $0["Id"] as? String == selectedStoreId }?["Name"] as? String ?? "选择门店") }
                                    .disabled(loading || previewing || confirming || reversing)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !featureOpen && !merchants.isEmpty {
                        Button("暂不可核销 · 查看状态") { showFeatureStatus = true }
                            .font(.subheadline)
                    }
                    manualRecoveryPanel
                    reversalRecoveryPanel
                    if selectedStore?["CanReadCheckout"] as? Bool == true { checkoutOrdersPanel }
                    if featureOpen && canRedeem {
                        VStack(alignment: .leading, spacing: 14) {
                            verificationEntry
                            if let preview {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(requiresCheckout ? "扫码成功，请填写消费金额" : "验券通过", systemImage: "checkmark.circle.fill")
                                        .font(.headline).foregroundStyle(Brand.primary)
                                    Text(preview["CampaignName"] as? String ?? "平台消费券").font(.headline)
                                    Text("优惠 ¥\(money(preview["CouponAmount"]) ?? "—") · 最低消费 ¥\(money(preview["MinimumSpend"]) ?? "—")")
                                    Text("有效期至 \(timeText(preview["ValidUntil"]))").foregroundStyle(Brand.ink)
                                }
                                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(Brand.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                                TextField(requiresCheckout ? "小票编号（选填）" : "交易单号（可修改）", text: $orderReference)
                                    .disabled(confirming).onChange(of: orderReference) { _, _ in resetRequestKey() }
                                if requiresCheckout {
                                    Picker("消费类别", selection: $checkoutCategory) {
                                        ForEach(["餐饮", "食品", "文创", "其他"], id: \.self) { Text($0) }
                                    }.disabled(confirming).onChange(of: checkoutCategory) { _, _ in resetRequestKey() }
                                    TextField("消费摘要（必填）", text: $checkoutSummary)
                                        .disabled(confirming).onChange(of: checkoutSummary) { _, _ in resetRequestKey() }
                                    if checkoutScanExpired { Text("录入已超时，请重新扫码。").foregroundStyle(.red) }
                                }
                                Text("本次消费金额（必填）")
                                    .font(.system(size: NativeTypography.size(16), weight: .semibold)).foregroundStyle(Brand.ink)
                                HStack(spacing: 8) {
                                    Text("¥").font(.system(size: NativeTypography.size(23), weight: .bold)).foregroundStyle(Brand.primary)
                                    TextField("输入小票或 POS 实际金额", text: $actualAmount)
                                        .font(.system(size: NativeTypography.size(22), weight: .bold)).keyboardType(.decimalPad)
                                        .focused($focusedAmount, equals: .actual).disabled(confirming)
                                        .onChange(of: actualAmount) { _, _ in resetRequestKey() }
                                    if focusedAmount == .actual { Button("完成") { focusedAmount = nil } }
                                }.padding(12).background(Brand.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                                Text("按实际交易凭证填写，确认前不会使用消费券。")
                                    .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                                if productRestricted {
                                    Text("选择本次交易中的适用商品").font(.system(size: NativeTypography.size(14), weight: .medium))
                                    ForEach((preview["EligibleProducts"] as? [[String: Any]] ?? []).indices, id: \.self) { index in
                                        let product = (preview["EligibleProducts"] as? [[String: Any]] ?? [])[index]
                                        let id = product["Id"] as? String ?? ""
                                        Toggle(product["Name"] as? String ?? "适用商品", isOn: Binding(
                                            get: { actualProductIds.contains(id) },
                                            set: { value in if value { actualProductIds.insert(id) } else { actualProductIds.remove(id) }; resetRequestKey() }))
                                            .disabled(confirming)
                                    }
                                    HStack {
                                        TextField("适用商品金额", text: $eligibleAmount).keyboardType(.decimalPad)
                                            .focused($focusedAmount, equals: .eligible).disabled(confirming)
                                            .onChange(of: eligibleAmount) { _, _ in resetRequestKey() }
                                        if focusedAmount == .eligible { Button("完成") { focusedAmount = nil } }
                                    }
                                }
                                Divider()
                                if !requiresCheckout { receiptEntry }
                                Button { confirmDialog = true } label: {
                                    Text(confirming ? "正在提交…" : requiresCheckout ? "生成待支付单" : "确认核销")
                                        .frame(maxWidth: .infinity, minHeight: 28)
                                }
                                    .buttonStyle(.borderedProminent).tint(Brand.primary)
                                    .disabled(confirming || manualRecoveryTask != nil || !validConfirmation)
                            }
                            if let error { Text(error).font(.system(size: NativeTypography.size(14))).foregroundStyle(.red) }
                        }
                        .textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    if selectedStore?["CanRead"] as? Bool == true {
                        GroupBox("核销记录") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack { Text("共 \(recordTotal) 条").font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted); Spacer()
                                    Button("刷新") { startLoadingRecords(page: 1) }.disabled(loading) }
                                if records.isEmpty && loading { ProgressView() }
                                if records.isEmpty && !loading { Text("暂无核销记录。") .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted) }
                                ForEach(records.indices, id: \.self) { index in recordCard(records[index]) }
                                if let receiptError { Text(receiptError).font(.system(size: NativeTypography.size(13))).foregroundStyle(.red) }
                                if records.count < recordTotal {
                                    Button("加载更多") { startLoadingRecords(page: recordPage + 1, append: true) }.disabled(loading)
                                }
                                if selectedStore?["CanRead"] as? Bool == true, !records.isEmpty, let error {
                                    Text(error).font(.system(size: NativeTypography.size(14))).foregroundStyle(.red)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let target = reverseTarget {
                        GroupBox(reverseRequestId == nil ? "撤销这笔核销" : "原记录仍为已核销") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("交易单号：\(target["OrderReference"] as? String ?? "—")。撤销原因会记入核销记录。")
                                    .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted)
                                TextField(reverseRequestId == nil ? "撤销原因（2 至 500 字）" : "填写原撤销原因", text: $reverseReason, axis: .vertical).lineLimit(3...5).disabled(reversing)
                                if let error { Text(error).font(.system(size: NativeTypography.size(14))).foregroundStyle(.red) }
                                HStack {
                                    Button("取消") { reverseTarget = nil; reverseReason = "" }.disabled(reversing)
                                    Spacer()
                                    Button(reversing ? "正在撤销…" : reverseRequestId == nil ? "确认撤销" : "按原编号重试", role: .destructive) { Task { await reverseRedemption() } }
                                        .disabled(reversing || reverseReason.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(16)
            }
            .background(Brand.background)
            .navigationTitle("平台消费券核销").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .confirmationDialog(requiresCheckout ? "生成待支付单？" : "确认核销这张平台消费券？",
                                isPresented: $confirmDialog, titleVisibility: .visible) {
                Button(requiresCheckout ? "发送给顾客付款" : "确认核销") { Task { await confirmRedemption() } }
                Button("再核对一下", role: .cancel) {}
            } message: {
                Text("交易金额 ¥\(actualAmount)，预计优惠 ¥\(estimatedDiscountText)。\(requiresCheckout ? "顾客确认支付后完成核销。" : "确认后消费券将立即使用。")")
            }
            .task(id: checkoutScanDeadline) {
                guard let deadline = checkoutScanDeadline else { return }
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                if !Task.isCancelled { checkoutScanExpired = true }
            }
            .task(id: "\(principal ?? "")-\(selectedMerchantId)-\(selectedStoreId)") {
                checkoutOrders = []; checkoutOrder = nil
                await loadCheckoutOrders()
            }
            .task(id: "\(scenePhase)-\(checkoutOrder?["Id"] as? String ?? "")") {
                if scenePhase == .active { await watchStoreCheckout() }
            }
            .sheet(isPresented: $scannerOpen) {
                NativeActivityQrScanner(inputLabel: "消费券码", onCode: { value in
                    guard !scannerSessionToken.isEmpty,
                          store.session?.accessToken == scannerSessionToken else {
                        code = ""; clearPreview(); scannerOpen = false; scannerSessionToken = ""
                        error = "登录账号已变化，请重新读取授权后扫码。"
                        return
                    }
                    let scanned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    scannerOpen = false; scannerSessionToken = ""
                    clearPreview()
                    if !scanned.isEmpty && scanned.count <= 128 {
                        code = scanned
                        startInspect()
                    } else {
                        code = ""; manualEntryOpen = true; error = "未读取到有效消费券码，请手工输入。"
                    }
                }, onFailure: { message in
                    if store.session?.accessToken != scannerSessionToken {
                        code = ""; clearPreview(); error = "登录账号已变化，请重新读取授权后扫码。"
                    } else { error = message }
                    cameraAvailable = false; scannerOpen = false; scannerSessionToken = ""
                })
                    .ignoresSafeArea()
            }
            .sheet(item: $receiptCameraRequest) { request in
                NativeCouponReceiptCameraPicker { image in
                    guard receiptCameraRequest?.id == request.id, store.session?.accessToken == request.accessToken,
                          featureOpen, canRedeem, preview != nil, !confirming else { return }
                    receiptPickerItem = nil
                    updateReceiptPhoto(image)
                    resetRequestKey()
                }
            }
            .onChange(of: receiptPickerItem) { _, item in
                if let item { startReceiptPhotoRead(item) }
            }
            .sheet(isPresented: $showFeatureStatus, onDismiss: { revision += 1 }) {
                NativeFeaturePendingView(store: store, featureId: "F-OPS-012")
            }
            .sheet(item: $receiptImage) { item in
                NavigationStack {
                    ScrollView([.horizontal, .vertical]) {
                        if let image = UIImage(data: item.data) {
                            Image(uiImage: image).resizable().scaledToFit().padding(12)
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "photo").font(.system(size: 30))
                                Text("小票图片无法显示")
                            }.foregroundStyle(Brand.muted).padding(24)
                        }
                    }
                    .navigationTitle("核销小票")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { receiptImage = nil } } }
                }
            }
            .task(id: "\(principal ?? "")-\(revision)") { await loadData() }
            .onAppear { verificationVisible = true; loadManualAttempts(); loadReversalAttempts() }
            .onChange(of: principal) { _, _ in
                resetManualRecovery()
                resetReversalRecovery()
                previewReadTask?.cancel(); previewReadTask = nil
                merchantReadTask?.cancel(); merchantReadTask = nil
                recordReadTask?.cancel(); recordReadTask = nil
                receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
                merchantRequestSequence += 1
                recordRequestSequence += 1; previewRequestSequence += 1
                merchants = []; stores = []; records = []; preview = nil; selectedMerchantId = ""; selectedStoreId = ""
                code = ""; orderReference = ""; actualAmount = ""; eligibleAmount = ""; actualProductIds = []; reverseTarget = nil; error = nil
                clearReceiptDraft()
                resetRequestKey()
                previewing = false; confirmSequence += 1; confirming = false; reversing = false; confirmDialog = false
                scannerOpen = false; scannerSessionToken = ""
            }
            .onDisappear {
                verificationVisible = false; resetManualRecovery()
                resetReversalRecovery()
                confirmSequence += 1; confirming = false; confirmDialog = false
                previewReadTask?.cancel(); previewReadTask = nil
                merchantReadTask?.cancel(); merchantReadTask = nil
                recordReadTask?.cancel(); recordReadTask = nil
                receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil
                merchantRequestSequence += 1
                recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
                code = ""; preview = nil; requestId = nil; scannerOpen = false; scannerSessionToken = ""
                clearReceiptDraft()
            }
        }
    }

    @ViewBuilder private var manualRecoveryPanel: some View {
        if manualRecovery != nil && (!pendingManualIds.isEmpty || manualRecoveryMessage != nil) {
            GroupBox("待确认的手工核销") {
                VStack(alignment: .leading, spacing: 6) {
                    if manualRecoveryTask != nil { ProgressView("正在核对…") }
                    else if pendingManualIds.count == 1, let id = pendingManualIds.first {
                        Button("核对结果") { checkManualReceipt(id) }.disabled(confirming || reversing)
                    } else if !pendingManualIds.isEmpty {
                        Menu("核对结果（\(pendingManualIds.count) 笔）") {
                            ForEach(pendingManualIds, id: \.self) { id in
                                Button(id) { checkManualReceipt(id) }
                            }
                        }.disabled(confirming || reversing)
                    }
                    if let manualRecoveryMessage {
                        Text(manualRecoveryMessage).font(.subheadline).foregroundStyle(Brand.ink)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var reversalRecoveryPanel: some View {
        if reversalRecovery != nil && (!pendingReversals.isEmpty || reversalMessage != nil) {
            GroupBox("待核对的撤销") {
                VStack(alignment: .leading, spacing: 6) {
                    if reversalTask != nil { ProgressView("正在核对…") }
                    else if pendingReversals.count == 1, let pending = pendingReversals.first {
                        Button("核对原撤销") { checkReversal(pending) }.disabled(confirming || reversing || manualRecoveryTask != nil)
                    } else if !pendingReversals.isEmpty {
                        Menu("核对原撤销（\(pendingReversals.count) 笔）") {
                            ForEach(pendingReversals, id: \.marker) { pending in
                                Button("原核销 \(pending.redemptionId)") { checkReversal(pending) }
                            }
                        }.disabled(confirming || reversing || manualRecoveryTask != nil)
                    }
                    if let reversalMessage { Text(reversalMessage).font(.subheadline).foregroundStyle(Brand.ink) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @MainActor private func resetReversalRecovery() {
        reverseEpoch += 1
        reversalTask?.cancel(); reversalTask = nil
        pendingReversals = []; reversalMessage = nil
        reverseTarget = nil; reverseReason = ""; reverseRequestId = nil; reversing = false
    }

    @MainActor private func loadReversalAttempts() {
        do { pendingReversals = try reversalRecovery?.readReversals() ?? [] }
        catch { pendingReversals = []; reversalMessage = "撤销待核对编号暂时无法读取。" }
    }

    @MainActor private func checkReversal(_ pending: NativeCouponReversalAttempt) {
        guard reversalTask == nil, manualRecoveryTask == nil, !confirming, !reversing, verificationVisible,
              let principal, let recovery = reversalRecovery, let path = recovery.reversalPath(pending.redemptionId) else { return }
        let epoch = reverseEpoch
        reversalMessage = nil; reverseTarget = nil; reverseReason = ""; reverseRequestId = nil; error = nil
        reversalTask = Task {
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && verificationVisible && reverseEpoch == epoch && self.principal == principal && reversalRecovery == recovery
            }
            defer { if isCurrent() { reversalTask = nil } }
            do {
                let value = try await MobileAPI(store: store).get(path, authenticated: true, expectedPrincipal: principal, requireExplicitResponse: true)
                guard isCurrent() else { return }
                guard let result = NativeCouponReversalLookup(value, scope: recovery, redemptionId: pending.redemptionId) else {
                    throw MobileAPIError.unavailable("原核销回执异常。")
                }
                switch result {
                case .missing: reversalMessage = "暂未找到原核销记录，已保留编号。"
                case .record(let row):
                    if row["Status"] as? String == "Reversed" {
                        try recovery.forget(pending.marker); loadReversalAttempts()
                        reversalMessage = "已核对，原核销记录已撤销。"; startLoadingRecords(page: 1)
                    } else if featureOpen && row["CanReverse"] as? Bool == true && selectedStore?["CanReverse"] as? Bool == true {
                        reverseRequestId = pending.requestId; reverseTarget = row
                    } else { reversalMessage = "原记录仍为已核销，当前不可撤销。" }
                }
            } catch {
                if isCurrent() { reversalMessage = "暂时无法核对撤销结果，已保留编号。" }
            }
        }
    }

    @MainActor private func resetManualRecovery() {
        manualRecoveryTask?.cancel(); manualRecoveryTask = nil
        pendingManualIds = []; manualRecoveryMessage = nil
    }

    @MainActor private func loadManualAttempts() {
        do { pendingManualIds = try manualRecovery?.read() ?? [] }
        catch { pendingManualIds = []; manualRecoveryMessage = "待核对记录暂时无法读取。" }
    }

    @MainActor private func checkManualReceipt(_ id: String) {
        guard manualRecoveryTask == nil, !confirming, !reversing, pendingManualIds.contains(id),
              let principal, let recovery = manualRecovery, let path = recovery.receiptPath(id) else { return }
        manualRecoveryMessage = nil
        manualRecoveryTask = Task {
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && verificationVisible && self.principal == principal && manualRecovery == recovery
            }
            defer { if isCurrent() { manualRecoveryTask = nil } }
            do {
                let result = try await MobileAPI(store: store).get(path, authenticated: true, expectedPrincipal: principal,
                                                                    requireExplicitResponse: true)
                guard isCurrent() else { return }
                if result is NSNull {
                    let path = "/api/JHCTICouponClaim/GetMyStoreCheckoutReceipt?merchantId=\(recovery.merchantId)&storeId=\(recovery.storeId)&requestId=\(id)"
                    let checkout = try await MobileAPI(store: store).get(path, authenticated: true, expectedPrincipal: principal,
                                                                       requireExplicitResponse: true)
                    guard isCurrent() else { return }
                    if let receipt = checkout as? [String: Any], let receiptId = receipt["Id"] as? String, validId(receiptId),
                       receipt["StoreId"] as? String == recovery.storeId, receipt["MerchantId"] as? String == recovery.merchantId,
                       receipt["OrderReference"] as? String == "HC\(receiptId)", receipt["SubmissionRequestId"] as? String == id {
                        try recovery.forget(id)
                        loadManualAttempts()
                        if requestId == id { clearPreview(); code = ""; error = nil }
                        checkoutOrder = receipt
                    } else {
                        manualRecoveryMessage = "暂未查到核销结果，已保留原提交编号。"
                    }
                    return
                }
                guard let receipt = NativeManualCouponReceipt(response: result, scope: recovery, requestId: id) else {
                    throw MobileAPIError.unavailable("核销回执与原提交不一致，请稍后核对。")
                }
                try recovery.forget(id)
                loadManualAttempts()
                if requestId == id { clearPreview(); code = ""; error = nil }
                let status = receipt.status == "Reversed" ? "已撤销" : "已核销，优惠 ¥\(NSDecimalNumber(decimal: receipt.discount).stringValue)"
                manualRecoveryMessage = "交易单号 \(receipt.orderReference) \(status)。"
                if selectedStore?["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
            } catch {
                if isCurrent() { manualRecoveryMessage = error.localizedDescription }
            }
        }
    }

    private var verificationEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("验券与核销").font(.headline)
                Spacer()
                if preview != nil {
                    Button("重新扫码") { Task { await requestScannerAccess() } }
                        .disabled(confirming || receiptPhotoTask != nil)
                }
            }
            if preview == nil {
                Button { Task { await requestScannerAccess() } } label: {
                    Label(previewing ? "正在验券…" : "扫描消费券二维码", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).tint(Brand.primary).disabled(previewing || confirming)
                DisclosureGroup("手工输入券码", isExpanded: $manualEntryOpen) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("消费券码", text: Binding(get: { code }, set: { value in
                            clearPreview()
                            code = String(value.prefix(128))
                            error = nil
                        }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("验券并预览") { startInspect() }
                            .buttonStyle(.bordered)
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(.top, 8)
                }.font(.subheadline).disabled(previewing || confirming)
            } else {
                Button("手工换券") {
                    clearPreview(); code = ""; manualEntryOpen = true; error = nil
                }.font(.subheadline).disabled(confirming)
            }
        }
    }

    private var receiptEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("小票照片（选填）").font(.subheadline.weight(.semibold))
            ViewThatFits(in: .horizontal) {
                HStack { receiptButtons }
                VStack(alignment: .leading) { receiptButtons }
            }
            Text(receiptPhotoTask != nil ? "正在读取照片…" : receiptPhoto == nil ? "确认核销时上传，图片最大 5 MB。" : "已添加，确认核销时上传。")
                .font(.footnote).foregroundStyle(Brand.ink)
            if receiptPhoto != nil || receiptPhotoTask != nil {
                Button("移除照片") { clearReceiptDraft(); resetRequestKey() }.font(.footnote).disabled(confirming)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var receiptButtons: some View {
        Button {
            guard preview != nil, !confirming, let token = store.session?.accessToken else { return }
            receiptCameraRequest = NativeCouponReceiptCameraRequest(accessToken: token)
        } label: { Label("拍摄小票", systemImage: "camera") }
        .buttonStyle(.bordered).disabled(confirming || receiptPhotoTask != nil)
        PhotosPicker(selection: $receiptPickerItem, matching: .images) {
            Label("从相册选择", systemImage: "photo")
        }.buttonStyle(.bordered).disabled(confirming || receiptPhotoTask != nil)
    }

    private var validConfirmation: Bool {
        guard receiptPhotoTask == nil, let preview,
              decimal(preview["CouponAmount"]).map({ $0 > 0 }) == true,
              let minimum = decimal(preview["MinimumSpend"]),
              validMoneyText(actualAmount),
              let actual = Decimal(string: actualAmount.trimmingCharacters(in: .whitespacesAndNewlines)), actual > 0,
              actual <= Decimal(string: "999999999999.99")!,
              requiresCheckout || !orderReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              orderReference.trimmingCharacters(in: .whitespacesAndNewlines).count <= 120 else { return false }
        if requiresCheckout {
            let basis = productRestricted ? decimal(eligibleAmount) ?? 0 : actual
            guard let face = decimal(preview["CouponAmount"]), let deadline = checkoutScanDeadline, deadline > Date(),
                  !checkoutScanExpired, basis >= minimum, actual > min(face, basis), actual <= 99_999_999.99,
                  (1...230).contains(checkoutSummary.trimmingCharacters(in: .whitespacesAndNewlines).count) else { return false }
        }
        if productRestricted {
            guard validMoneyText(eligibleAmount),
                  let eligible = Decimal(string: eligibleAmount.trimmingCharacters(in: .whitespacesAndNewlines)),
                  eligible > 0, eligible <= actual, eligible >= minimum,
                  !actualProductIds.isEmpty else { return false }
            let ids = Set((preview["EligibleProducts"] as? [[String: Any]] ?? []).compactMap { $0["Id"] as? String })
            return actualProductIds.isSubset(of: ids)
        }
        return true
    }

    private var checkoutOrdersPanel: some View {
        GroupBox("现场支付") {
            VStack(alignment: .leading, spacing: 8) {
                if let checkoutOrder {
                    Text(storeCheckoutLabel(checkoutOrder)).font(.headline).foregroundStyle(Brand.primary)
                    Text("订单 \(checkoutOrder["OrderReference"] as? String ?? "—") · 应付 ¥\(money(checkoutOrder["PayableAmount"]) ?? "—")")
                }
                ForEach(checkoutOrders.indices, id: \.self) { index in
                    let row = checkoutOrders[index]
                    Button("\(row["OrderReference"] as? String ?? "现场订单") · \(storeCheckoutLabel(row))") {
                        checkoutOrder = row
                    }
                }
                Button("刷新现场订单") { Task { await loadCheckoutOrders() } }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func storeCheckoutLabel(_ order: [String: Any]) -> String {
        if order["PaymentClosePending"] as? Bool == true || order["PaymentPreparationPending"] as? Bool == true { return "支付结果确认中" }
        let state = order["Status"] as? String ?? ""
        return ["PendingPayment": "等待顾客支付", "Redeemed": "已支付，消费券已核销", "Closed": "订单已关闭",
                "Reversed": "已退款"][state] ?? state
    }

    private func validStoreCheckoutReceipt(_ receipt: [String: Any], checkout: Bool, manualReference: String, payable: Decimal) -> Bool {
        let state = receipt["Status"] as? String
        if !checkout {
            return state == "Redeemed" && receipt["OrderReference"] as? String == manualReference
                && (receipt["PayableAmount"] == nil || receipt["PayableAmount"] is NSNull)
        }
        guard let id = receipt["Id"] as? String, let state else { return false }
        return ["PendingPayment", "Redeemed", "Closed", "Reversed"].contains(state)
            && receipt["OrderReference"] as? String == "HC\(id)" && decimal(receipt["PayableAmount"]) == payable
    }

    @MainActor private func loadCheckoutOrders() async {
        guard let principal, selectedStore?["CanReadCheckout"] as? Bool == true else { return }
        let merchant = selectedMerchantId, storeId = selectedStoreId
        do {
            let rows = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetMyStoreCheckouts?merchantId=\(merchant)&storeId=\(storeId)",
                authenticated: true, expectedPrincipal: principal) as? [[String: Any]]
            guard !Task.isCancelled, self.principal == principal, selectedMerchantId == merchant, selectedStoreId == storeId else { return }
            checkoutOrders = (rows ?? []).filter { validId($0["Id"]) && $0["StoreId"] as? String == storeId && $0["MerchantId"] as? String == merchant }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @MainActor private func watchStoreCheckout() async {
        guard let principal, let id = checkoutOrder?["Id"] as? String, validId(id),
              selectedStore?["CanReadCheckout"] as? Bool == true else { return }
        let merchant = selectedMerchantId, storeId = selectedStoreId
        repeat {
            var interval = 2500
            do {
                let result = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetStoreCheckout?id=\(id)&merchantId=\(merchant)&storeId=\(storeId)",
                    authenticated: true, expectedPrincipal: principal) as? [String: Any]
                guard !Task.isCancelled, self.principal == principal, selectedMerchantId == merchant,
                      selectedStoreId == storeId, checkoutOrder?["Id"] as? String == id else { return }
                if let result, result["Id"] as? String == id, result["StoreId"] as? String == storeId,
                   result["MerchantId"] as? String == merchant {
                    checkoutOrder = result
                    if result["Status"] as? String != "PendingPayment" { await loadCheckoutOrders(); return }
                }
            } catch { interval = 5000 }
            try? await Task.sleep(for: .milliseconds(interval))
        } while !Task.isCancelled
    }

    @MainActor private func clearReceiptDraft() {
        receiptDraftSequence += 1
        receiptPhotoTask?.cancel()
        receiptPhotoTask = nil
        receiptPickerItem = nil
        receiptCameraRequest = nil
        receiptPhoto = nil
    }

    @MainActor private func startReceiptPhotoRead(_ item: PhotosPickerItem) {
        guard let token = store.session?.accessToken, featureOpen, canRedeem, preview != nil, !confirming else { return }
        receiptPhotoTask?.cancel()
        receiptDraftSequence += 1
        let sequence = receiptDraftSequence
        receiptPhoto = nil
        error = nil
        resetRequestKey()
        receiptPhotoTask = Task {
            let data = try? await item.loadTransferable(type: Data.self)
            // 相册读取可能在切换账号、门店或关闭表单后才返回。
            guard !Task.isCancelled, receiptDraftSequence == sequence,
                  store.session?.accessToken == token, featureOpen, canRedeem, preview != nil else { return }
            receiptPhotoTask = nil
            updateReceiptPhoto(data.flatMap { UIImage(data: $0) })
            if receiptPhoto == nil { receiptPickerItem = nil }
        }
    }

    @MainActor private func updateReceiptPhoto(_ image: UIImage?) {
        receiptPhoto = nil
        guard let jpeg = image?.jpegData(compressionQuality: 0.82) else { error = "读取小票照片失败，请重新选择。"; return }
        guard jpeg.count <= 5 * 1024 * 1024 else { error = "照片超过 5 MB，请重新拍摄或选择。"; return }
        receiptPhoto = jpeg
        error = nil
    }

    private var estimatedDiscountText: String {
        guard let coupon = decimal(preview?["CouponAmount"]),
              let base = decimal(productRestricted ? eligibleAmount : actualAmount) else { return "—" }
        return NSDecimalNumber(decimal: min(coupon, base)).stringValue
    }

    private func selectionLabel(_ title: String, selected: String) -> some View {
        HStack { Text(title).foregroundStyle(Brand.muted); Spacer(); Text(selected).foregroundStyle(Brand.ink); Image(systemName: "chevron.down").foregroundStyle(Brand.muted) }
            .font(.system(size: NativeTypography.size(14))).padding(10).background(Brand.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func recordCard(_ row: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text("交易单号 \(row["OrderReference"] as? String ?? "—")").font(.system(size: NativeTypography.size(14), weight: .medium)); Spacer()
                Text(row["Status"] as? String == "Redeemed" ? "已核销" : "已撤销").font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.primary) }
            Text("交易 ¥\(money(row["ActualAmount"]) ?? "—") · 优惠 ¥\(money(row["DiscountAmount"]) ?? "—")")
                .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.ink)
            Text(timeText(row["RedeemedAt"])).font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
            if row["HasReceiptPhoto"] as? Bool == true, selectedStore?["CanRead"] as? Bool == true {
                Button(receiptLoadingId == (row["Id"] as? String) ? "正在读取小票…" : "查看小票") {
                    Task { await viewReceipt(row) }
                }
                .font(.system(size: NativeTypography.size(13), weight: .medium))
                .disabled(receiptLoadingId != nil)
            }
            if row["Status"] as? String == "Reversed" {
                Text("撤销：\(row["ReversalReason"] as? String ?? "—") · \(timeText(row["ReversedAt"]))")
                    .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
            } else if featureOpen && row["CanReverse"] as? Bool == true && selectedStore?["CanReverse"] as? Bool == true {
                Button("撤销核销") {
                    guard reversalTask == nil, !reversing else { return }
                    if let pending = pendingReversals.first(where: { $0.redemptionId == row["Id"] as? String }) { checkReversal(pending); return }
                    reverseTarget = row; reverseReason = ""; reverseRequestId = nil
                }
                    .font(.system(size: NativeTypography.size(14), weight: .medium)).foregroundStyle(.red)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Brand.background, in: RoundedRectangle(cornerRadius: 8))
    }

    @MainActor private func viewReceipt(_ row: [String: Any]) async {
        guard selectedStore?["CanRead"] as? Bool == true,
              row["HasReceiptPhoto"] as? Bool == true,
              let id = row["Id"] as? String, id.allSatisfy(\.isNumber),
              validId(selectedMerchantId), validId(selectedStoreId),
              row["MerchantId"] as? String == selectedMerchantId,
              row["StoreId"] as? String == selectedStoreId,
              let token = store.session?.accessToken else { return }
        let api = MobileAPI(store: store)
        let principal = api.nativeTourismPrincipal(token)
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        receiptRequestSequence += 1
        let sequence = receiptRequestSequence
        receiptLoadingId = id; receiptError = nil
        defer { if receiptRequestSequence == sequence { receiptLoadingId = nil } }
        do {
            let path = "/api/JHCTICouponClaim/GetRedemptionReceiptPhoto?id=\(id)&merchantId=\(merchantId)&storeId=\(storeId)"
            let data = try await api.getImage(path, expectedPrincipal: principal)
            guard receiptRequestSequence == sequence,
                  store.session.map({ api.nativeTourismPrincipal($0.accessToken) }) == principal,
                  selectedMerchantId == merchantId, selectedStoreId == storeId,
                  selectedStore?["CanRead"] as? Bool == true,
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return }
            receiptImage = NativeCouponReceiptImage(id: id, data: data)
        } catch {
            guard receiptRequestSequence == sequence,
                  store.session.map({ api.nativeTourismPrincipal($0.accessToken) }) == principal,
                  selectedMerchantId == merchantId, selectedStoreId == storeId else { return }
            receiptError = error.localizedDescription
        }
    }

    @MainActor private func loadData() async {
        merchantReadTask?.cancel(); merchantReadTask = nil
        recordReadTask?.cancel(); recordReadTask = nil
        merchantRequestSequence += 1; recordRequestSequence += 1
        guard let expectedPrincipal = principal else {
            loading = false; error = "请使用已获授权的文旅工作人员账号登录。"; return
        }
        loading = true; error = nil; featureOpen = false
        do {
            let status = try? await MobileAPI(store: store).get("/api/JHCTIFeatureAccess/GetPublicStatus?featureId=F-OPS-012") as? [String: Any]
            guard !Task.isCancelled, principal == expectedPrincipal else { return }
            featureOpen = status?["IsEnabled"] as? Bool == true
            if !featureOpen { clearPreview(); code = "" }
            guard let page = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?page=1&pageSize=100",
                      authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
                  let rows = (page["data"] ?? page["Data"]) as? [[String: Any]],
                  principal == expectedPrincipal else { throw MobileAPIError.unavailable("核销商户回执无效，请重试。") }
            guard rows.allSatisfy({ validId($0["Id"]) && (($0["Name"] as? String)?.isEmpty == false) }) else {
                throw MobileAPIError.unavailable("核销商户信息不完整，请刷新重试。")
            }
            merchants = rows
            let selected = rows.first { $0["Id"] as? String == selectedMerchantId } ?? rows.first
            if let selected { await selectMerchant(selected) }
            else { clearReceiptDraft(); stores = []; records = []; error = "当前账号没有可读取或核销的平台消费券商户授权。" }
        } catch {
            guard !Task.isCancelled else { return }
            if principal == expectedPrincipal { self.error = error.localizedDescription }
        }
        if principal == expectedPrincipal { loading = false }
    }

    @MainActor private func startSelectingMerchant(_ merchant: [String: Any]) {
        merchantReadTask?.cancel()
        receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
        merchantRequestSequence += 1
        let sequence = merchantRequestSequence
        merchantReadTask = Task {
            await selectMerchant(merchant)
            if merchantRequestSequence == sequence { merchantReadTask = nil }
        }
    }

    @MainActor private func selectMerchant(_ merchant: [String: Any]) async {
        guard let expectedPrincipal = principal, let merchantId = merchant["Id"] as? String else { return }
        resetManualRecovery()
        resetReversalRecovery()
        recordReadTask?.cancel(); recordReadTask = nil
        previewReadTask?.cancel(); previewReadTask = nil
        recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
        selectedMerchantId = merchantId; selectedStoreId = ""; stores = []; records = []; preview = nil; error = nil
        clearReceiptDraft()
        do {
            guard let rows = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptionStoreOptions?merchantId=\(merchantId)",
                      authenticated: true, expectedPrincipal: expectedPrincipal) as? [[String: Any]],
                  !Task.isCancelled, principal == expectedPrincipal, selectedMerchantId == merchantId,
                  rows.allSatisfy({ validId($0["Id"]) && $0["MerchantId"] as? String == merchantId
                    && $0["IsEnabled"] as? Bool != nil && $0["CanRead"] as? Bool != nil
                    && $0["CanRedeem"] as? Bool != nil && $0["CanReverse"] as? Bool != nil }) else {
                throw MobileAPIError.unavailable("核销门店回执无效，请重试。")
            }
            stores = rows.filter { $0["IsEnabled"] as? Bool == true && ($0["CanRead"] as? Bool == true
                || $0["CanRedeem"] as? Bool == true || $0["CanReadCheckout"] as? Bool == true) }
            if let storeRow = stores.first(where: { $0["CanRedeem"] as? Bool == true }) ?? stores.first { selectStore(storeRow) }
            else { loading = false }
        } catch {
            guard !Task.isCancelled else { return }
            if principal == expectedPrincipal, selectedMerchantId == merchantId { self.error = error.localizedDescription; loading = false }
        }
    }

    @MainActor private func selectStore(_ row: [String: Any]) {
        resetManualRecovery()
        resetReversalRecovery()
        recordReadTask?.cancel(); recordReadTask = nil
        previewReadTask?.cancel(); previewReadTask = nil
        recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
        loading = false
        selectedStoreId = row["Id"] as? String ?? ""; preview = nil; code = ""; records = []; recordPage = 1; recordTotal = 0
        loadManualAttempts(); loadReversalAttempts()
        clearReceiptDraft()
        receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
        orderReference = defaultOrderReference(merchantName: selectedMerchant?["Name"] as? String ?? "")
        resetRequestKey(); error = nil
        if row["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
    }

    @MainActor private func startInspect() {
        guard previewReadTask == nil, !previewing, !confirming else { return }
        previewReadTask = Task { await inspect() }
    }

    @MainActor private func inspect() async {
        guard let token = store.session?.accessToken, featureOpen, canRedeem else {
            previewReadTask = nil; error = "请选择具有核销权限的商户门店。"; return
        }
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 128 else {
            previewReadTask = nil; error = "请输入有效消费券码（最多 128 字符）。"; return
        }
        previewRequestSequence += 1
        let requestSequence = previewRequestSequence
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        previewing = true; preview = nil; error = nil
        defer {
            if store.session?.accessToken == token, previewRequestSequence == requestSequence { previewing = false }
            if previewRequestSequence == requestSequence { previewReadTask = nil }
        }
        do {
            let value = try await MobileAPI(store: store).post("/api/JHCTICouponClaim/PreviewRedemption",
                body: ["CouponCode": normalized, "MerchantId": merchantId, "StoreId": storeId, "AcceptCheckoutScan": true], authenticated: true)
            guard store.session?.accessToken == token, previewRequestSequence == requestSequence,
                  selectedMerchantId == merchantId, selectedStoreId == storeId,
                  code.trimmingCharacters(in: .whitespacesAndNewlines) == normalized,
                  let result = value as? [String: Any],
                  !(result["PreviewToken"] as? String ?? "").isEmpty,
                  (result["CampaignName"] as? String)?.isEmpty == false,
                  decimal(result["CouponAmount"]).map({ $0 > 0 }) == true,
                  decimal(result["MinimumSpend"]) != nil,
                  result["ProductRestricted"] as? Bool != true || (result["EligibleProducts"] as? [[String: Any]])?.allSatisfy({
                    validId($0["Id"]) && ($0["Name"] as? String)?.isEmpty == false
                  }) == true else {
                throw MobileAPIError.unavailable("验券回执信息不完整，请重新验券。")
            }
            preview = result
            let checkout = result["RequiresCheckout"] as? Bool == true
            orderReference = checkout ? "" : defaultOrderReference()
            checkoutScanDeadline = checkout ? Date().addingTimeInterval(result["CheckoutQrRemainingSeconds"] as? Double ?? 0) : nil
            checkoutScanExpired = false; checkoutSummary = ""
            actualAmount = ""; eligibleAmount = ""; actualProductIds = []
            resetRequestKey()
        } catch {
            guard !Task.isCancelled else { return }
            if store.session?.accessToken == token, previewRequestSequence == requestSequence,
                selectedMerchantId == merchantId, selectedStoreId == storeId { self.error = error.localizedDescription }
        }
    }

    private func defaultOrderReference() -> String {
        defaultOrderReference(merchantName: selectedMerchant?["Name"] as? String ?? "")
    }

    private func defaultOrderReference(merchantName: String) -> String {
        let normalizedMerchantName = merchantName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let timestamp = ISO8601DateFormatter().string(from: Date()).filter(\.isNumber)
        let prefix = normalizedMerchantName.isEmpty ? "" : "\(normalizedMerchantName.prefix(80))-"
        return "\(prefix)\(timestamp)".prefix(120).description
    }

    @MainActor private func confirmRedemption() async {
        guard verificationVisible, !confirming, manualRecoveryTask == nil, featureOpen, let preview, canRedeem,
              validConfirmation, let expectedPrincipal = principal else { return }
        guard let recovery = manualRecovery else { error = "无法保存原提交编号，请重新登录后再试。"; return }
        let normalizedOrder = orderReference.trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = Decimal(string: actualAmount.trimmingCharacters(in: .whitespacesAndNewlines))!
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        let couponAmount = decimal(preview["CouponAmount"])!
        let eligible = Decimal(string: eligibleAmount.trimmingCharacters(in: .whitespacesAndNewlines))
        let eligibleForDiscount = productRestricted ? eligible! : actual
        let checkout = requiresCheckout
        let submittedReceipt = checkout ? nil : receiptPhoto
        var payload: [String: Any] = ["PreviewToken": preview["PreviewToken"] ?? "", "MerchantId": merchantId,
            "StoreId": storeId, "OrderReference": normalizedOrder, "ActualAmount": NSDecimalNumber(decimal: actual),
            "EligibleAmount": productRestricted ? NSDecimalNumber(string: eligibleAmount) : NSNull(),
            "ActualProductIds": productRestricted ? Array(actualProductIds) : []]
        if checkout { payload["ConsumptionSummary"] = "\(checkoutCategory) · \(checkoutSummary.trimmingCharacters(in: .whitespacesAndNewlines))" }
        let fingerprint = "\(preview["PreviewToken"] ?? "")|\(merchantId)|\(storeId)|\(normalizedOrder)|\(actualAmount)|\(eligibleAmount)|\(actualProductIds.sorted().joined(separator: ","))|\(payload["ConsumptionSummary"] ?? "")"
        if requestFingerprint != fingerprint || requestId == nil { requestFingerprint = fingerprint; requestId = UUID().uuidString }
        guard let submittedId = requestId else { return }
        let firstAttempt: Bool
        do { firstAttempt = try recovery.remember(submittedId); loadManualAttempts() }
        catch { self.error = "无法保存原提交编号，请检查设备存储后重试。"; return }
        confirming = true; error = nil
        confirmSequence += 1
        let sequence = confirmSequence
        @MainActor func isCurrent() -> Bool {
            verificationVisible && confirmSequence == sequence && principal == expectedPrincipal && manualRecovery == recovery && requestId == submittedId
        }
        defer { if confirmSequence == sequence { confirming = false } }
        do {
            let completePayload = payload.merging(["RequestId": submittedId]) { _, new in new }
            let api = MobileAPI(store: store)
            let response: Any = if let submittedReceipt { try await api.postCouponRedemptionWithReceipt(completePayload, photo: submittedReceipt, expectedPrincipal: expectedPrincipal) }
                else { try await api.postJSON("/api/JHCTICouponClaim/ConfirmRedemption", body: completePayload,
                    authenticated: true, expectedPrincipal: expectedPrincipal, requireExplicitResponse: true, timeoutInterval: 120) }
            let result = response as? [String: Any]
            guard isCurrent(), !Task.isCancelled else { return }
            guard let result,
                  validId(result["Id"]), validId(result["CouponClaimId"]),
                  result["CampaignType"] as? String == "Platform",
                  result["SubmissionRequestId"] as? String == submittedId,
                  result["MerchantId"] as? String == merchantId,
                  result["StoreId"] as? String == storeId,
                  validStoreCheckoutReceipt(result, checkout: checkout, manualReference: normalizedOrder,
                                            payable: actual - min(couponAmount, eligibleForDiscount)),
                  (result["HasReceiptPhoto"] as? Bool ?? false) == (submittedReceipt != nil),
                  decimal(result["ActualAmount"]) == actual,
                  decimal(result["EligibleAmount"]) == eligibleForDiscount,
                  decimal(result["DiscountAmount"]).map({ $0 > 0 && $0 == min(couponAmount, eligibleForDiscount) }) == true else {
                throw MobileAPIError.unavailable("核销回执无法确认，请按原提交编号核对。")
            }
            forgetManualAttempt(submittedId, recovery: recovery)
            self.preview = nil; code = ""; orderReference = ""; actualAmount = ""; eligibleAmount = ""; actualProductIds = []
            clearReceiptDraft()
            resetRequestKey()
            if checkout { checkoutOrder = result; await loadCheckoutOrders() }
            else { error = "核销成功，优惠 ¥\(money(result["DiscountAmount"]) ?? "—")。" }
            if selectedStore?["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            if firstAttempt, let status = (error as? MobileAPIError)?.httpStatusCode, [400, 403, 413, 415, 422].contains(status) {
                forgetManualAttempt(submittedId, recovery: recovery)
            }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func forgetManualAttempt(_ id: String, recovery: NativeManualCouponRecovery) {
        do { try recovery.forget(id); loadManualAttempts() }
        catch { manualRecoveryMessage = "本机待核对编号暂时无法清除。" }
    }

    @MainActor private func startLoadingRecords(page: Int, append: Bool = false) {
        recordReadTask?.cancel()
        recordReadTask = Task {
            await loadRecords(page: page, append: append)
        }
    }

    @MainActor private func loadRecords(page: Int, append: Bool = false) async {
        guard let token = store.session?.accessToken, validId(selectedMerchantId), validId(selectedStoreId) else { return }
        recordRequestSequence += 1
        let requestSequence = recordRequestSequence
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        loading = true
        defer { if store.session?.accessToken == token, recordRequestSequence == requestSequence { loading = false } }
        do {
            guard let value = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptions?merchantId=\(merchantId)&storeId=\(storeId)&page=\(page)&pageSize=20", authenticated: true) as? [String: Any],
                  let rows = (value["data"] ?? value["Data"]) as? [[String: Any]],
                  let total = (value["dataCount"] ?? value["DataCount"]) as? Int,
                  (value["Page"] ?? value["page"]) as? Int == page,
                  (value["PageSize"] ?? value["pageSize"]) as? Int == 20,
                  let expectedRows = nativeReportExpectedRows(page: page, total: total, pageSize: 20),
                  rows.count == expectedRows,
                  (!append || (total == recordTotal && Int64(records.count) == (Int64(page) - 1) * 20)),
                  store.session?.accessToken == token, recordRequestSequence == requestSequence,
                  selectedMerchantId == merchantId, selectedStoreId == storeId,
                  rows.allSatisfy({ validId($0["Id"]) && validId($0["CouponClaimId"])
                    && $0["MerchantId"] as? String == merchantId && $0["StoreId"] as? String == storeId
                    && $0["CampaignType"] as? String == "Platform" && ["Redeemed", "Reversed"].contains($0["Status"] as? String ?? "")
                    && decimal($0["ActualAmount"]).map({ $0 > 0 }) == true && decimal($0["DiscountAmount"]) != nil
                    && ($0["HasReceiptPhoto"] as? Bool) != nil }) else {
                throw MobileAPIError.unavailable("核销记录回执异常，请刷新重试。")
            }
            records = append ? records + rows : rows; recordPage = page; recordTotal = total
        } catch {
            guard !Task.isCancelled else { return }
            if store.session?.accessToken == token, recordRequestSequence == requestSequence,
                selectedMerchantId == merchantId, selectedStoreId == storeId { self.error = error.localizedDescription }
        }
    }

    @MainActor private func reverseRedemption() async {
        guard verificationVisible, featureOpen, !reversing, !confirming, reversalTask == nil, manualRecoveryTask == nil,
              let row = reverseTarget, row["CanReverse"] as? Bool == true, selectedStore?["CanReverse"] as? Bool == true,
              row["Status"] as? String == "Redeemed", let expectedPrincipal = principal, let recovery = reversalRecovery else { return }
        let reason = reverseReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...500).contains(reason.count), let id = row["Id"] as? String else { error = "撤销原因须为 2 至 500 个字符。"; return }
        guard let expectedClaimId = row["CouponClaimId"] as? String, validId(expectedClaimId),
              let expectedOrder = row["OrderReference"] as? String, let expectedAmount = decimal(row["ActualAmount"]),
              let expectedDiscount = decimal(row["DiscountAmount"]),
              let attempt = NativeCouponReversalAttempt(marker: "\(id):\(reverseRequestId ?? UUID().uuidString)") else {
            error = "原核销记录无效，请刷新后重试。"; return
        }
        do {
            if let pending = try recovery.readReversals().first(where: { $0.redemptionId == id && $0.requestId != attempt.requestId }) {
                checkReversal(pending); return
            }
            _ = try recovery.remember(attempt.marker); loadReversalAttempts()
        } catch { self.error = "无法保存待核对编号，请恢复设备存储后重试。"; return }
        let epoch = reverseEpoch
        func isCurrent() -> Bool { verificationVisible && reverseEpoch == epoch && principal == expectedPrincipal && reversalRecovery == recovery }
        reversing = true; error = nil; reversalMessage = nil
        defer { if isCurrent() { reversing = false } }
        do {
            let value = try await MobileAPI(store: store).post("/api/JHCTICouponClaim/ReverseRedemption", body: [
                "RedemptionId": id, "MerchantId": recovery.merchantId, "StoreId": recovery.storeId,
                "Reason": reason, "RequestId": attempt.requestId], authenticated: true, expectedPrincipal: expectedPrincipal,
                canRefresh: false, requireExplicitResponse: true) as? [String: Any]
            guard isCurrent() else { return }
            guard let value,
                  value["Id"] as? String == id, value["CouponClaimId"] as? String == expectedClaimId,
                  value["CampaignType"] as? String == "Platform", value["Status"] as? String == "Reversed",
                  value["MerchantId"] as? String == recovery.merchantId, value["StoreId"] as? String == recovery.storeId,
                  value["PayableAmount"] == nil || value["PayableAmount"] is NSNull, value["ReversalReason"] as? String == reason,
                  value["OrderReference"] as? String == expectedOrder,
                  decimal(value["ActualAmount"]) == expectedAmount,
                  decimal(value["DiscountAmount"]) == expectedDiscount else {
                throw MobileAPIError.unavailable("撤销回执无法确认，请刷新记录核对。")
            }
            do {
                try recovery.forget(attempt.marker); loadReversalAttempts(); reversalMessage = "核销已撤销。"
            } catch { reversalMessage = "核销已撤销，本机编号暂时无法清除。" }
            startLoadingRecords(page: 1)
        } catch { if isCurrent() { reversalMessage = "撤销结果待核对，请先核对原记录。" } }
        if isCurrent() { reverseTarget = nil; reverseReason = ""; reverseRequestId = nil }
    }

    @MainActor private func requestScannerAccess() async {
        guard let token = store.session?.accessToken, !token.isEmpty else { error = "请使用已获授权的文旅工作人员账号登录。"; return }
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        guard DataScannerViewController.isSupported else {
            manualEntryOpen = true; error = "当前设备不支持扫码，请手工输入券码。"; return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let granted = status == .authorized ? true : status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : false
        guard store.session?.accessToken == token else {
            scannerOpen = false; scannerSessionToken = ""; code = ""; clearPreview()
            error = "登录账号已变化，请重新读取授权后扫码。"; return
        }
        guard featureOpen, canRedeem, selectedMerchantId == merchantId, selectedStoreId == storeId, !confirming else { return }
        cameraAvailable = granted && DataScannerViewController.isAvailable
        scannerSessionToken = cameraAvailable ? token : ""
        if cameraAvailable { scannerOpen = true }
        else { manualEntryOpen = true; error = "相机权限未开启或设备不可用，请手工输入券码。" }
    }

    @MainActor private func clearPreview() {
        previewReadTask?.cancel(); previewReadTask = nil
        clearReceiptDraft()
        checkoutScanDeadline = nil; checkoutScanExpired = false; checkoutSummary = ""
        previewRequestSequence += 1; previewing = false; preview = nil; orderReference = ""; actualAmount = ""; eligibleAmount = ""; actualProductIds = []; resetRequestKey()
    }
    private func resetRequestKey() { requestId = nil; requestFingerprint = "" }
    private func validId(_ value: Any?) -> Bool { (value as? String).flatMap(Int64.init).map { $0 > 0 } == true }
    private func decimal(_ value: Any?) -> Decimal? {
        guard let value else { return nil }
        if let string = value as? String { return Decimal(string: string, locale: Locale(identifier: "en_US_POSIX")) }
        if let number = value as? NSNumber { return number.decimalValue }
        return nil
    }
    private func validMoneyText(_ text: String) -> Bool {
        text.range(of: "^[0-9]{1,12}(?:\\.[0-9]{1,2})?$", options: .regularExpression) != nil
    }
    private func money(_ value: Any?) -> String? { decimal(value).map { NSDecimalNumber(decimal: $0).stringValue } }
    private func timeText(_ value: Any?) -> String { (value as? String ?? "—").replacingOccurrences(of: "T", with: " ").prefix(16).description }
}

private struct NativeCouponReceiptCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(onImage: onImage, dismiss: dismiss) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onImage: (UIImage) -> Void
        let dismiss: DismissAction
        init(onImage: @escaping (UIImage) -> Void, dismiss: DismissAction) { self.onImage = onImage; self.dismiss = dismiss }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { onImage(image) }
            dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { dismiss() }
    }
}
