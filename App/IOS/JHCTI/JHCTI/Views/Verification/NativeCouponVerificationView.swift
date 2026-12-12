import AVFoundation
import Foundation
import ImageIO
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
    @State private var merchantSearch = ""
    @State private var merchantQuery = ""
    @State private var merchantPage = 0
    @State private var merchantTotal = 0
    @State private var merchantMoreLoading = false
    @State private var merchantMoreError: String?
    @State private var merchantPageTask: Task<Void, Never>?
    @State private var merchantListSequence = 0
    @State private var stores: [[String: Any]] = []
    @State private var selectedMerchantId = ""
    @State private var selectedStoreId = ""
    @State private var code = ""
    @State private var manualEntryOpen = false
    @State private var preview: [String: Any]?
    @Environment(\.scenePhase) private var scenePhase
    @State private var checkoutCategory = ""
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
    @State private var loading = true
    @State private var previewing = false
    @State private var confirming = false
    @State private var confirmSequence = 0
    @State private var featureOpen = false
    @State private var error: String?
    @State private var scannerOpen = false
    @State private var scannerSessionToken = ""
    @State private var scannerScope: (merchant: String, store: String)?
    @State private var pendingCouponScan: String?
    @State private var scanError: String?
    @State private var cameraAvailable = false
    @State private var showFeatureStatus = false
    @State private var confirmDialog = false
    @State private var revision = 0
    @State private var requestId: String?
    @State private var requestFingerprint = ""
    @State private var recordRequestSequence = 0
    @State private var previewRequestSequence = 0
    @State private var previewReadTask: Task<Void, Never>?
    @State private var merchantReadTask: Task<Void, Never>?
    @State private var merchantRequestSequence = 0
    @State private var recordReadTask: Task<Void, Never>?
    @State private var receiptImage: NativeCouponReceiptImage?
    @State private var showReceiptAtOriginalSize = false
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
    private let checkoutCategories = ["餐饮", "食品", "文创", "其他"]
    private var checkoutCategoryKey: String? { principal.map { "jhcti.couponVerification.category.v1.\($0)" } }

    private func loadCheckoutCategory() {
        let saved = checkoutCategoryKey.flatMap { UserDefaults.standard.string(forKey: $0) } ?? ""
        checkoutCategory = checkoutCategories.contains(saved) ? saved : ""
    }
    private var manualRecovery: NativeManualCouponRecovery? {
        guard let principal, (selectedStore?["CanReadCheckout"] as? Bool ?? canRedeem) else { return nil }
        return NativeManualCouponRecovery(principal: principal, merchantId: selectedMerchantId, storeId: selectedStoreId)
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("授权商户与门店") {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                TextField("商户名称或编码", text: $merchantSearch)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.search)
                                    .onSubmit { startMerchantSearch() }
                                Button("查询") { startMerchantSearch() }
                                    .disabled(loading || previewing || confirming)
                            }
                            .textFieldStyle(.roundedBorder)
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
                                    .disabled(loading || previewing || confirming)
                                if !stores.isEmpty {
                                    Menu {
                                        ForEach(stores.indices, id: \.self) { index in
                                            let item = stores[index]
                                            Button("\(item["Name"] as? String ?? "门店") · \(item["CanRedeem"] as? Bool == true ? "可核销" : "只读")") {
                                                selectStore(item)
                                            }
                                        }
                                    } label: { selectionLabel("门店", selected: stores.first { $0["Id"] as? String == selectedStoreId }?["Name"] as? String ?? "选择门店") }
                                    .disabled(loading || previewing || confirming)
                                }
                            }
                            if merchantPage * 50 < merchantTotal {
                                Button(merchantMoreLoading ? "正在加载商户…" : "加载更多商户（\(merchants.count)/\(merchantTotal)）") {
                                    merchantPageTask = Task { await loadMoreMerchants() }
                                }
                                .disabled(loading || merchantMoreLoading || previewing || confirming)
                            }
                            if let merchantMoreError { Text(merchantMoreError).font(.footnote).foregroundStyle(.red) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !featureOpen && !merchants.isEmpty {
                        Button("暂不可核销 · 查看状态") { showFeatureStatus = true }
                            .font(.subheadline)
                    }
                    if selectedStore?["CanRead"] as? Bool == true {
                        Button("查看核销记录") { scroll.scrollTo("coupon-records", anchor: .top) }
                            .buttonStyle(.bordered)
                    }
                    manualRecoveryPanel
                    if selectedStore?["CanReadCheckout"] as? Bool == true { checkoutOrdersPanel }
                    if featureOpen && canRedeem {
                        VStack(alignment: .leading, spacing: 14) {
                            verificationEntry.id("coupon-scan")
                            if let preview {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label("验券成功", systemImage: "checkmark.circle.fill")
                                        .font(.headline).foregroundStyle(Brand.primary)
                                    Text(preview["CampaignName"] as? String ?? "平台消费券").font(.headline)
                                    Text("优惠 ¥\(money(preview["CouponAmount"]) ?? "—") · 最低消费 ¥\(money(preview["MinimumSpend"]) ?? "—")")
                                    Text("有效期至 \(timeText(preview["ValidUntil"]))").foregroundStyle(Brand.ink)
                                }
                                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(Brand.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                                .id("coupon-preview")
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
                                if requiresCheckout {
                                    DisclosureGroup(checkoutCategory.isEmpty ? "补充交易资料（选填）" : "补充交易资料（选填） · \(checkoutCategory)") {
                                        Picker("消费类别", selection: Binding(get: { checkoutCategory }, set: { category in
                                            checkoutCategory = category
                                            if let key = checkoutCategoryKey { UserDefaults.standard.set(category, forKey: key) }
                                            resetRequestKey()
                                        })) {
                                            Text("不填写").tag("")
                                            ForEach(checkoutCategories, id: \.self) { Text($0).tag($0) }
                                        }
                                        TextField("消费摘要（选填）", text: $checkoutSummary)
                                            .onChange(of: checkoutSummary) { _, _ in resetRequestKey() }
                                        TextField("小票编号（选填）", text: $orderReference)
                                            .onChange(of: orderReference) { _, _ in resetRequestKey() }
                                    }.disabled(confirming)
                                    if checkoutScanExpired {
                                        Text("请扫描顾客当前出示的券码，已填写的消费金额会保留。").foregroundStyle(.red)
                                        Button("重新扫码") { Task { await requestScannerAccess() } }
                                            .disabled(confirming || receiptPhotoTask != nil)
                                    }
                                } else {
                                    TextField("交易单号（可修改）", text: $orderReference)
                                        .disabled(confirming).onChange(of: orderReference) { _, _ in resetRequestKey() }
                                }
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
                            if let error {
                                Text(error).font(.system(size: NativeTypography.size(14)))
                                    .foregroundStyle(error.hasPrefix("核销成功") ? Brand.primary : .red)
                            }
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
                                if !records.isEmpty, let error, !error.hasPrefix("核销成功") {
                                    Text(error).font(.system(size: NativeTypography.size(14))).foregroundStyle(.red)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.id("coupon-records")
                    }
                }.padding(16)
            }
            .onChange(of: previewRequestSequence) { _, _ in
                if previewing { scroll.scrollTo("coupon-scan", anchor: .top) }
            }
            .onChange(of: preview?["PreviewToken"] as? String) { _, token in
                if token != nil { scroll.scrollTo("coupon-preview", anchor: .top) }
            }
            .onChange(of: scanError) { _, value in
                if value != nil, preview == nil { scroll.scrollTo("coupon-scan", anchor: .top) }
            }
            }
            .background(Brand.background)
            .navigationTitle("平台消费券核销").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .confirmationDialog(requiresCheckout ? "生成待支付单？" : "确认核销这张平台消费券？",
                                isPresented: $confirmDialog, titleVisibility: .visible) {
                Button(requiresCheckout ? "生成订单" : "确认核销") { Task { await confirmRedemption() } }
                Button("再核对一下", role: .cancel) {}
            } message: {
                Text(confirmationAmountSummary)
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
            .sheet(isPresented: $scannerOpen, onDismiss: finishCouponScan) {
                NativeActivityQrScanner(inputLabel: "消费券码", onCode: { value in
                    guard scannerOpen, pendingCouponScan == nil else { return }
                    pendingCouponScan = value
                    scannerOpen = false
                }, onFailure: { message in
                    guard scannerOpen, store.session?.accessToken == scannerSessionToken else { return }
                    clearPreview(preserveTransaction: true)
                    scanError = message
                    manualEntryOpen = true; cameraAvailable = false; scannerOpen = false
                })
                    .ignoresSafeArea()
            }
            .sheet(item: $receiptCameraRequest) { request in
                NativeCouponReceiptCameraPicker { image in
                    guard receiptCameraRequest?.id == request.id, store.session?.accessToken == request.accessToken,
                          featureOpen, canRedeem, preview != nil, !confirming else { return }
                    receiptPickerItem = nil
                    prepareReceiptPhoto { Self.receiptJPEG(image) }
                }
            }
            .onChange(of: receiptPickerItem) { _, item in
                if let item { startReceiptPhotoRead(item) }
            }
            .sheet(isPresented: $showFeatureStatus, onDismiss: { revision += 1 }) {
                NativeFeaturePendingView(store: store, featureId: "F-OPS-012")
            }
            .sheet(item: $receiptImage, onDismiss: { showReceiptAtOriginalSize = false }) { item in
                NavigationStack {
                    GeometryReader { viewport in
                        if let image = UIImage(data: item.data) {
                            let fittedWidth = max(0, viewport.size.width - 24)
                            let largerThanViewport = image.size.width > fittedWidth
                            ScrollView(showReceiptAtOriginalSize ? [.horizontal, .vertical] : .vertical) {
                                Image(uiImage: image).resizable().scaledToFit()
                                    .frame(width: showReceiptAtOriginalSize ? max(fittedWidth, image.size.width) : fittedWidth)
                                    .padding(12)
                                    .accessibilityLabel("核销小票照片")
                            }
                            .toolbar {
                                if largerThanViewport {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button(showReceiptAtOriginalSize ? "适合宽度" : "查看原图") {
                                            showReceiptAtOriginalSize.toggle()
                                        }
                                    }
                                }
                            }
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
            .onAppear { verificationVisible = true; loadManualAttempts(); loadCheckoutCategory() }
            .onChange(of: principal) { _, _ in
                loadCheckoutCategory(); checkoutSummary = ""
                resetManualRecovery()
                previewReadTask?.cancel(); previewReadTask = nil
                merchantReadTask?.cancel(); merchantReadTask = nil
                merchantPageTask?.cancel(); merchantPageTask = nil; merchantListSequence += 1
                recordReadTask?.cancel(); recordReadTask = nil
                receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
                merchantRequestSequence += 1
                recordRequestSequence += 1; previewRequestSequence += 1
                merchants = []; stores = []; records = []; preview = nil; selectedMerchantId = ""; selectedStoreId = ""
                merchantSearch = ""; merchantQuery = ""; merchantPage = 0; merchantTotal = 0
                merchantMoreLoading = false; merchantMoreError = nil
                code = ""; orderReference = ""; actualAmount = ""; eligibleAmount = ""; actualProductIds = []; error = nil
                clearReceiptDraft()
                resetRequestKey()
                previewing = false; confirmSequence += 1; confirming = false; confirmDialog = false
                scannerOpen = false; scannerSessionToken = ""
                scannerScope = nil; pendingCouponScan = nil
                scanError = nil
            }
            .onDisappear {
                verificationVisible = false; resetManualRecovery()
                confirmSequence += 1; confirming = false; confirmDialog = false
                previewReadTask?.cancel(); previewReadTask = nil
                merchantReadTask?.cancel(); merchantReadTask = nil
                merchantPageTask?.cancel(); merchantPageTask = nil; merchantListSequence += 1
                recordReadTask?.cancel(); recordReadTask = nil
                receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil
                merchantRequestSequence += 1
                recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
                code = ""; preview = nil; requestId = nil; scannerOpen = false; scannerSessionToken = ""
                scannerScope = nil; pendingCouponScan = nil
                scanError = nil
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
                        Button("核对结果") { checkManualReceipt(id) }.disabled(confirming)
                    } else if !pendingManualIds.isEmpty {
                        Menu("核对结果（\(pendingManualIds.count) 笔）") {
                            ForEach(pendingManualIds, id: \.self) { id in
                                Button(id) { checkManualReceipt(id) }
                            }
                        }.disabled(confirming)
                    }
                    if let manualRecoveryMessage {
                        Text(manualRecoveryMessage).font(.subheadline).foregroundStyle(Brand.ink)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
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
        guard manualRecoveryTask == nil, !confirming, pendingManualIds.contains(id),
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
                Text("第 1 步 · 扫码验券").font(.headline)
                Spacer()
                if preview != nil {
                    Button("重新扫码") { Task { await requestScannerAccess() } }
                        .disabled(confirming || receiptPhotoTask != nil)
                }
            }
            if preview == nil {
                if let scanError {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("验券失败", systemImage: "exclamationmark.circle.fill").font(.headline)
                        Text(scanError).font(.subheadline)
                    }
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }
                Button { Task { await requestScannerAccess() } } label: {
                    Label(previewing ? "正在验券…" : scanError == nil ? "扫描消费券二维码" : "重新扫码", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).tint(Brand.primary).disabled(previewing || confirming)
                Text("验券通过后，可填写交易金额并添加小票照片。")
                    .font(.footnote).foregroundStyle(Brand.muted)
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
            if let receiptPhoto, let image = UIImage(data: receiptPhoto) {
                HStack(spacing: 12) {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("小票已附加").font(.subheadline.weight(.medium))
                        Text("确认核销时与本次交易一并上传")
                            .font(.caption).foregroundStyle(Brand.muted)
                    }
                    Spacer(minLength: 0)
                    Button("移除") { clearReceiptDraft(); resetRequestKey() }
                        .font(.footnote).disabled(confirming)
                }
                .padding(8)
                .background(Brand.background, in: RoundedRectangle(cornerRadius: 10))
            } else if receiptPhotoTask != nil {
                ProgressView("正在读取照片…")
            } else {
                Text("支持 JPG、PNG，最大 5 MB；确认核销时随单上传。")
                    .font(.caption).foregroundStyle(Brand.muted)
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
                  checkoutSummary.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count <= 230 else { return false }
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
        // 清空选择器绑定，允许用户再次选择同一张照片。
        receiptPickerItem = nil
        prepareReceiptPhoto {
            guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled,
                  let thumbnail = Self.receiptThumbnail(from: data) else { return nil }
            return Self.receiptJPEG(UIImage(cgImage: thumbnail))
        }
    }

    @MainActor private func prepareReceiptPhoto(_ encode: @escaping @Sendable () async -> Data?) {
        guard let token = store.session?.accessToken, featureOpen, canRedeem, preview != nil, !confirming else { return }
        receiptPhotoTask?.cancel()
        receiptDraftSequence += 1
        let sequence = receiptDraftSequence
        receiptPhoto = nil
        error = nil
        resetRequestKey()
        receiptPhotoTask = Task {
            let worker = Task.detached(priority: .userInitiated, operation: encode)
            let data = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            // 图片处理期间可能已切换账号、门店或关闭表单。
            guard !Task.isCancelled, receiptDraftSequence == sequence,
                  store.session?.accessToken == token, featureOpen, canRedeem, preview != nil else { return }
            receiptPhotoTask = nil
            receiptPhoto = data
            if data == nil { error = "无法读取或压缩小票照片，请重新选择。" }
        }
    }

    nonisolated private static let receiptMaxPixels: CGFloat = 2048

    nonisolated private static func receiptThumbnail(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(receiptMaxPixels)
        ] as CFDictionary)
    }

    nonisolated private static func receiptJPEG(_ image: UIImage) -> Data? {
        let original = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard original.width > 0, original.height > 0, !Task.isCancelled else { return nil }
        let scale = min(1, receiptMaxPixels / max(original.width, original.height))
        let size = CGSize(width: max(1, (original.width * scale).rounded(.down)),
                          height: max(1, (original.height * scale).rounded(.down)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rect = CGRect(origin: .zero, size: size)
        let jpeg = renderer.jpegData(withCompressionQuality: 0.82) { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(rect)
            image.draw(in: rect)
        }
        return jpeg.isEmpty || jpeg.count > 5 * 1024 * 1024 ? nil : jpeg
    }

    private var confirmationAmountSummary: String {
        let amount = decimal(actualAmount)
        let basis = productRestricted ? decimal(eligibleAmount) : amount
        let estimated = basis.flatMap { base in decimal(preview?["CouponAmount"]).map { min($0, base) } }
        let payable = amount.flatMap { total in estimated.map { total - $0 } }
        func formatted(_ value: Decimal?) -> String { value?.formatted(.number.precision(.fractionLength(2))) ?? "—" }
        var summary = "交易金额 ¥\(formatted(amount))\n预计优惠 ¥\(formatted(estimated))"
        if requiresCheckout {
            summary += "\n顾客应付 ¥\(formatted(payable))\n顾客付款成功后自动核销。"
        } else {
            summary += "\n确认后消费券将立即使用。"
        }
        return summary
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

    @MainActor private func startMerchantSearch() {
        guard !loading, !previewing, !confirming else { return }
        let keyword = String(merchantSearch.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        Task { await loadData(keyword: keyword) }
    }

    private func encodedMerchantQuery(_ keyword: String) -> String {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))
        return keyword.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private func readMerchantPage(_ value: [String: Any], page: Int, existing: [[String: Any]] = []) throws
        -> (rows: [[String: Any]], total: Int) {
        guard let rows = (value["data"] ?? value["Data"]) as? [[String: Any]],
              let total = (value["dataCount"] ?? value["DataCount"]) as? Int,
              let returnedPage = (value["page"] ?? value["Page"]) as? Int,
              let returnedSize = (value["pageSize"] ?? value["PageSize"]) as? Int,
              total >= 0, returnedPage == page, returnedSize == 50,
              rows.count == max(0, min(50, total - (page - 1) * 50)) else {
            throw MobileAPIError.unavailable("核销商户分页回执无效，请刷新重试。")
        }
        var known = Set(existing.compactMap { $0["Id"] as? String })
        for row in rows {
            guard validId(row["Id"]), let id = row["Id"] as? String,
                  let name = row["Name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  known.insert(id).inserted else {
                throw MobileAPIError.unavailable("核销商户信息不完整或重复，请刷新重试。")
            }
        }
        return (rows, total)
    }

    @MainActor private func loadData(keyword: String = "") async {
        let previousMerchantId = selectedMerchantId
        merchantListSequence += 1
        let sequence = merchantListSequence
        merchantPageTask?.cancel(); merchantPageTask = nil
        merchantMoreLoading = false; merchantMoreError = nil
        merchantSearch = keyword; merchantQuery = ""; merchantPage = 0; merchantTotal = 0
        merchantReadTask?.cancel(); merchantReadTask = nil
        recordReadTask?.cancel(); recordReadTask = nil
        merchantRequestSequence += 1; recordRequestSequence += 1
        merchants = []; stores = []; records = []; recordPage = 1; recordTotal = 0
        selectedMerchantId = ""; selectedStoreId = ""
        clearPreview(); clearReceiptDraft()
        guard let expectedPrincipal = principal else {
            loading = false; error = "请使用已获授权的文旅工作人员账号登录。"; return
        }
        loading = true; error = nil; featureOpen = false
        do {
            let status = try? await MobileAPI(store: store).get("/api/JHCTIFeatureAccess/GetPublicStatus?featureId=F-OPS-012") as? [String: Any]
            guard !Task.isCancelled, merchantListSequence == sequence, principal == expectedPrincipal else { return }
            featureOpen = status?["IsEnabled"] as? Bool == true
            if !featureOpen { clearPreview(); code = "" }
            let query = encodedMerchantQuery(keyword)
            guard let page = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?page=1&pageSize=50&keyword=\(query)",
                      authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
                  merchantListSequence == sequence, principal == expectedPrincipal else {
                throw MobileAPIError.unavailable("核销商户回执无效，请重试。")
            }
            let (rows, total) = try readMerchantPage(page, page: 1)
            merchantQuery = keyword; merchantPage = 1; merchantTotal = total
            merchants = rows
            let selected = rows.first { $0["Id"] as? String == previousMerchantId } ?? rows.first
            if let selected { await selectMerchant(selected) }
            else { error = keyword.isEmpty ? "当前账号没有可读取或核销的平台消费券商户授权。" : "没有找到有核销授权的商户。" }
        } catch {
            guard !Task.isCancelled, merchantListSequence == sequence else { return }
            if principal == expectedPrincipal { self.error = error.localizedDescription }
        }
        if merchantListSequence == sequence, principal == expectedPrincipal { loading = false }
    }

    @MainActor private func loadMoreMerchants() async {
        guard !loading, !merchantMoreLoading, merchantPage > 0, merchantPage * 50 < merchantTotal,
              let expectedPrincipal = principal else { return }
        let sequence = merchantListSequence
        let nextPage = merchantPage + 1
        merchantMoreLoading = true; merchantMoreError = nil
        do {
            let query = encodedMerchantQuery(merchantQuery)
            guard let value = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?page=\(nextPage)&pageSize=50&keyword=\(query)",
                authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any] else {
                throw MobileAPIError.unavailable("核销商户回执无效，请重试。")
            }
            guard !Task.isCancelled, merchantListSequence == sequence, principal == expectedPrincipal else { return }
            let (rows, total) = try readMerchantPage(value, page: nextPage, existing: merchants)
            guard !rows.isEmpty, total == merchantTotal else {
                throw MobileAPIError.unavailable("商户授权列表已变化，请重新读取。")
            }
            merchants.append(contentsOf: rows); merchantPage = nextPage
        } catch {
            if !Task.isCancelled, merchantListSequence == sequence, principal == expectedPrincipal {
                merchantMoreError = error.localizedDescription
            }
        }
        if merchantListSequence == sequence { merchantMoreLoading = false; merchantPageTask = nil }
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
        recordReadTask?.cancel(); recordReadTask = nil
        previewReadTask?.cancel(); previewReadTask = nil
        recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
        selectedMerchantId = merchantId; selectedStoreId = ""; stores = []; records = []; preview = nil; error = nil; scanError = nil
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
        recordReadTask?.cancel(); recordReadTask = nil
        previewReadTask?.cancel(); previewReadTask = nil
        recordRequestSequence += 1; previewRequestSequence += 1; previewing = false
        loading = false
        selectedStoreId = row["Id"] as? String ?? ""; preview = nil; code = ""; records = []; recordPage = 1; recordTotal = 0
        loadManualAttempts()
        clearReceiptDraft()
        receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
        orderReference = defaultOrderReference(merchantName: selectedMerchant?["Name"] as? String ?? "")
        resetRequestKey(); error = nil; scanError = nil
        if row["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
    }

    @MainActor private func startInspect(scannedCode: String? = nil) {
        guard previewReadTask == nil, !previewing, !confirming else { return }
        let enteredCode = scannedCode ?? code
        let previousCheckoutMode = preview?["RequiresCheckout"] as? Bool
        let preserveTransaction = scannedCode != nil
        clearPreview(preserveTransaction: preserveTransaction)
        previewReadTask = Task { await inspect(enteredCode, preserveTransaction: preserveTransaction, previousCheckoutMode: previousCheckoutMode) }
    }

    @MainActor private func inspect(_ enteredCode: String, preserveTransaction: Bool, previousCheckoutMode: Bool?) async {
        guard let token = store.session?.accessToken, featureOpen, canRedeem else {
            previewReadTask = nil; scanError = "请选择具有核销权限的商户门店。"; return
        }
        let normalized = enteredCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 128 else {
            previewReadTask = nil; scanError = "请输入有效消费券码（最多 128 字符）。"; return
        }
        let requestedAt = Date()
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
            if !preserveTransaction || previousCheckoutMode != checkout || orderReference.isEmpty {
                orderReference = checkout ? "" : defaultOrderReference()
            }
            checkoutScanDeadline = checkout ? requestedAt.addingTimeInterval(result["CheckoutQrRemainingSeconds"] as? Double ?? 0) : nil
            checkoutScanExpired = false
            if !preserveTransaction { actualAmount = ""; checkoutSummary = "" }
            eligibleAmount = ""; actualProductIds = []
            resetRequestKey()
        } catch {
            guard !Task.isCancelled else { return }
            if store.session?.accessToken == token, previewRequestSequence == requestSequence,
                selectedMerchantId == merchantId, selectedStoreId == storeId { scanError = error.localizedDescription }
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
        let summary = [checkoutCategory, checkoutSummary.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        if checkout && !summary.isEmpty { payload["ConsumptionSummary"] = summary }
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
                if checkout && status == 400 &&
                    (error.localizedDescription.contains("动态券码已更新或过期") || error.localizedDescription.contains("动态券码已过期")) {
                    checkoutScanExpired = true
                }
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

    @MainActor private func requestScannerAccess() async {
        guard !scannerOpen, scannerScope == nil else { return }
        guard let token = store.session?.accessToken, !token.isEmpty else { scanError = "请使用已获授权的文旅工作人员账号登录。"; return }
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        guard DataScannerViewController.isSupported else {
            clearPreview(preserveTransaction: true)
            manualEntryOpen = true; scanError = "当前设备不支持扫码，请手工输入券码。"; return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let granted = status == .authorized ? true : status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : false
        guard store.session?.accessToken == token else {
            scannerOpen = false; scannerSessionToken = ""; code = ""; clearPreview()
            scanError = "登录账号已变化，请重新读取授权后扫码。"; return
        }
        guard featureOpen, canRedeem, selectedMerchantId == merchantId, selectedStoreId == storeId, !confirming else { return }
        cameraAvailable = granted && DataScannerViewController.isAvailable
        scannerSessionToken = cameraAvailable ? token : ""
        if cameraAvailable {
            scannerScope = (merchantId, storeId)
            pendingCouponScan = nil
            scannerOpen = true
        }
        else {
            clearPreview(preserveTransaction: true)
            manualEntryOpen = true; scanError = "相机权限未开启或设备不可用，请手工输入券码。"
        }
    }

    @MainActor private func finishCouponScan() {
        let raw = pendingCouponScan
        let session = scannerSessionToken
        let scope = scannerScope
        pendingCouponScan = nil; scannerScope = nil; scannerSessionToken = ""
        // 等扫码面板关闭，再让当前商户和门店的页面显示验券结果。
        guard let raw, let scope, !session.isEmpty, store.session?.accessToken == session,
              selectedMerchantId == scope.merchant, selectedStoreId == scope.store, featureOpen, canRedeem else { return }
        let scanned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scanned.isEmpty, scanned.count <= 128 else {
            clearPreview(preserveTransaction: true)
            code = ""
            manualEntryOpen = true
            scanError = "未读取到有效消费券码，请重新扫码或手工输入。"
            return
        }
        code = ""
        startInspect(scannedCode: scanned)
    }

    @MainActor private func clearPreview(preserveTransaction: Bool = false) {
        previewReadTask?.cancel(); previewReadTask = nil
        clearReceiptDraft()
        scanError = nil
        checkoutScanDeadline = nil; checkoutScanExpired = false
        if !preserveTransaction { checkoutSummary = ""; orderReference = ""; actualAmount = "" }
        previewRequestSequence += 1; previewing = false; preview = nil; eligibleAmount = ""; actualProductIds = []; resetRequestKey()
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
