import AVFoundation
import CoreFoundation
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

private func isStoreCheckoutRefundPending(_ order: [String: Any]) -> Bool {
    order["Status"] as? String == "Redeemed" && nativeBusinessTimestamp(order["RefundRequestedAt"]) != nil
}

private func storeCheckoutAmountLabel(_ order: [String: Any]) -> String {
    switch order["Status"] as? String {
    case "PendingPayment": "应付"
    case "Redeemed": "实付"
    case "Closed": "原应付"
    case "Reversed": "原实付"
    default: "订单金额"
    }
}

private func storeCheckoutAmount(_ value: Any?) -> Decimal? {
    let text: String
    if let value = value as? String {
        guard value.range(of: #"\A(?:0|[1-9][0-9]{0,11})(?:\.[0-9]{1,2})?\z"#, options: .regularExpression) != nil else { return nil }
        text = value
    } else if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite {
        text = value.stringValue
    } else { return nil }
    guard var amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
          amount >= 0, amount < 1_000_000_000_000 else { return nil }
    var rounded = Decimal()
    NSDecimalRound(&rounded, &amount, 2, .plain)
    return rounded == amount ? amount : nil
}

private struct NativeCheckoutRefundForm: View {
    let id: String
    let amount: Decimal
    let submit: (String) -> Void
    @State private var reason = ""
    @State private var confirm = false
    private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        TextField("退款原因", text: $reason).textFieldStyle(.roundedBorder)
        if trimmed.utf8.count > 80 { Text("退款原因最多 80 字节，约 26 个汉字。").foregroundStyle(.red) }
        Button("整单退款", role: .destructive) { confirm = true }
            .disabled(trimmed.isEmpty || trimmed.utf8.count > 80)
            .alert("确认整单退款？", isPresented: $confirm) {
                Button("确认退款", role: .destructive) { submit(trimmed) }
                Button("再核对", role: .cancel) {}
            } message: {
                Text("原单 HC\(id)\n微信原路退 ¥\(NSDecimalNumber(decimal: amount).stringValue)\n\(trimmed)")
            }
    }
}

private struct NativeRecentCheckout: Identifiable {
    let id: String
    let row: [String: Any]
    let createdAt: String
    let expiresAt: ContinuousClock.Instant
}

struct NativeCouponVerificationView: View {
    private enum AmountField: Hashable { case actual, eligible }
    private struct CheckoutScope: Hashable {
        let principal: String
        let merchant: String
        let store: String
        let includeStore: Bool
    }

    @FocusState private var focusedAmount: AmountField?
    @ObservedObject var store: SessionStore
    var initialMerchantID: String? = nil
    var ordersOnly = false
    @State private var refundBusy = false
    @State private var checkoutRefresh = 0
    @State private var refundError: String?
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
    @State private var preferredMerchantID: String?
    @State private var preferredStoreID: String?
    @State private var code = ""
    @State private var manualEntryOpen = false
    @State private var preview: [String: Any]?
    @Environment(\.scenePhase) private var scenePhase
    @State private var checkoutCategory = ""
    @State private var checkoutSummary = ""
    @State private var checkoutScanDeadline: Date?
    @State private var checkoutScanExpired = false
    @State private var checkoutOrders: [NativeRecentCheckout] = []
    @State private var checkoutListError: String?
    @State private var checkoutListLoading = false
    @State private var checkoutOrdersOpen = false
    @State private var checkoutListRequest = 0
    @State private var checkoutAccessRevision = 0
    @State private var checkoutOrder: [String: Any]?
    @State private var checkoutOrderStatusNotice: String?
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
    @State private var manualReceiptNumber: String?
    @State private var manualRecoveryTask: Task<Void, Never>?
    @State private var verificationVisible = false

    private var selectedStore: [String: Any]? { stores.first { ($0["Id"] as? String) == selectedStoreId } }
    private var canReadStoreCheckoutOrders: Bool { selectedStore?["CanReadStoreCheckoutOrders"] as? Bool == true }
    private var checkoutScope: CheckoutScope? {
        guard let principal, selectedStore?["CanReadCheckout"] as? Bool == true else { return nil }
        return CheckoutScope(principal: principal, merchant: selectedMerchantId, store: selectedStoreId,
                             includeStore: canReadStoreCheckoutOrders)
    }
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
        Group {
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
                                if !loading && selectedStoreId.isEmpty, let error {
                                    Text(error).font(.footnote).foregroundStyle(.red)
                                }
                                if selectedStoreId.isEmpty, preferredStoreID != nil {
                                    Button("重新核对门店授权") { revision += 1 }
                                        .disabled(loading || confirming)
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
                    if !ordersOnly && !featureOpen && !merchants.isEmpty {
                        Button("暂不可核销 · 查看状态") { showFeatureStatus = true }
                            .font(.subheadline)
                    }
                    if !ordersOnly && selectedStore?["CanRead"] as? Bool == true {
                        Button("查看核销记录") {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                scroll.scrollTo("coupon-records", anchor: .top)
                            }
                        }
                            .buttonStyle(.bordered)
                    }
                    if !ordersOnly { manualRecoveryPanel }
                    if !ordersOnly && featureOpen && canRedeem {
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
                    if selectedStore?["CanReadCheckout"] as? Bool == true { checkoutOrdersPanel }
                    else if ordersOnly && selectedStore != nil { Text("当前门店没有现场订单查询权限。") }
                    if !ordersOnly && selectedStore?["CanRead"] as? Bool == true {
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
            .disabled(refundBusy)
            .navigationTitle(ordersOnly ? "订单管理与退款" : "平台消费券核销").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $checkoutOrdersOpen) {
                NativeCouponCheckoutOrdersView(
                    orders: $checkoutOrders,
                    error: $checkoutListError,
                    loading: $checkoutListLoading,
                    onRefresh: { await loadCheckoutOrders() },
                    onSuspend: { checkoutListRequest += 1; checkoutOrders = [] },
                    onLookup: { try await lookupCheckoutOrder($0) },
                    onSelect: { row in
                        guard checkoutOrdersOpen, let scope = checkoutScope,
                              row["StoreId"] as? String == scope.store,
                              row["MerchantId"] as? String == scope.merchant else { return false }
                        checkoutOrder = row
                        refundError = nil
                        checkoutRefresh += 1
                        checkoutOrderStatusNotice = nil
                        return true
                    }
                )
            }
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
            .onChange(of: checkoutScope) { _, _ in
                clearCheckoutAccess()
                checkoutListError = nil
            }
            .task(id: "\(checkoutRefresh)-\(refundBusy)-\(scenePhase)-\(principal ?? "")-\(selectedMerchantId)-\(selectedStoreId)-\(canReadStoreCheckoutOrders)-\(selectedStore?["CanReadCheckout"] as? Bool == true)-\(checkoutOrder?["Id"] as? String ?? "")") {
                if scenePhase == .active && !refundBusy { await watchStoreCheckout() }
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
                preferredMerchantID = nil; preferredStoreID = nil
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
                        if let manualReceiptNumber { CopyOrderNumber(manualReceiptNumber, prefix: "交易单号 ") }
                        Text(manualRecoveryMessage).font(.subheadline).foregroundStyle(Brand.ink)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @MainActor private func resetManualRecovery() {
        manualRecoveryTask?.cancel(); manualRecoveryTask = nil
        pendingManualIds = []; manualReceiptNumber = nil; manualRecoveryMessage = nil
    }

    @MainActor private func loadManualAttempts() {
        do { pendingManualIds = try manualRecovery?.read() ?? [] }
        catch { pendingManualIds = []; manualReceiptNumber = nil; manualRecoveryMessage = "待核对记录暂时无法读取。" }
    }

    @MainActor private func checkManualReceipt(_ id: String) {
        guard manualRecoveryTask == nil, !confirming, pendingManualIds.contains(id),
              let principal, let recovery = manualRecovery, let path = recovery.receiptPath(id) else { return }
        let accessRevision = checkoutAccessRevision
        manualReceiptNumber = nil; manualRecoveryMessage = nil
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
                    guard checkoutAccessRevision == accessRevision else { return }
                    let path = "/api/JHCTICouponClaim/GetMyStoreCheckoutReceipt?merchantId=\(recovery.merchantId)&storeId=\(recovery.storeId)&requestId=\(id)"
                    let checkout = try await MobileAPI(store: store).get(path, authenticated: true, expectedPrincipal: principal,
                                                                       requireExplicitResponse: true)
                    guard isCurrent(), checkoutAccessRevision == accessRevision else { return }
                    if checkout is NSNull {
                        manualReceiptNumber = nil; manualRecoveryMessage = "暂未查到核销结果，已保留原提交编号。"
                        return
                    }
                    guard let receipt = checkout as? [String: Any], let receiptId = receipt["Id"] as? String, validId(receiptId),
                          receipt["SubmissionRequestId"] as? String == id,
                          validatedStoreCheckoutStatus(receipt, id: receiptId,
                                                       merchantId: recovery.merchantId, storeId: recovery.storeId) != nil else {
                        throw MobileAPIError.unavailable("现场支付回执与原提交不一致，已保留原提交编号。")
                    }
                    try recovery.forget(id)
                    loadManualAttempts()
                    if requestId == id { clearPreview(); code = ""; error = nil }
                    checkoutOrder = receipt
                    checkoutOrderStatusNotice = nil
                    return
                }
                guard let receipt = NativeManualCouponReceipt(response: result, scope: recovery, requestId: id) else {
                    throw MobileAPIError.unavailable("核销回执与原提交不一致，请稍后核对。")
                }
                try recovery.forget(id)
                loadManualAttempts()
                if requestId == id { clearPreview(); code = ""; error = nil }
                let status = receipt.status == "Reversed" ? "已撤销" : "已核销，优惠 ¥\(NSDecimalNumber(decimal: receipt.discount).stringValue)"
                manualReceiptNumber = receipt.orderReference
                manualRecoveryMessage = "\(status)。"
                if selectedStore?["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
            } catch {
                guard isCurrent(), checkoutAccessRevision == accessRevision else { return }
                if !handleStoreAccessDenied(error) { manualReceiptNumber = nil; manualRecoveryMessage = error.localizedDescription }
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

    @MainActor private func refundCheckout(id: String, amount: Decimal, reason: String) async {
        guard !refundBusy, scenePhase == .active, let scope = checkoutScope,
              checkoutOrder?["Id"] as? String == id, checkoutOrder?["CanRefundCheckout"] as? Bool == true,
              amount > 0, storeCheckoutAmount(checkoutOrder?["PayableAmount"]) == amount else { return }
        let revision = checkoutAccessRevision
        func current() -> Bool {
            checkoutScope == scope && checkoutAccessRevision == revision && checkoutOrder?["Id"] as? String == id
        }
        refundBusy = true
        refundError = nil
        defer { refundBusy = false }
        do {
            let result = try await MobileAPI(store: store).post("/api/JHCTICouponClaim/RefundCheckout",
                body: ["MerchantId": scope.merchant, "StoreId": scope.store, "RedemptionId": id, "Reason": reason],
                authenticated: true, expectedPrincipal: scope.principal, timeoutInterval: 60, canRefresh: false,
                requireExplicitResponse: true)
            guard current() else { return }
            guard let row = result as? [String: Any],
                  let state = validatedStoreCheckoutStatus(row, id: id, merchantId: scope.merchant, storeId: scope.store),
                  storeCheckoutAmount(row["PayableAmount"]) == amount,
                  state == "Reversed" || isStoreCheckoutRefundPending(row) else {
                throw MobileAPIError.unavailable("退款回执待核对")
            }
            checkoutOrder = row
        } catch {
            guard current(), !handleStoreAccessDenied(error) else { return }
            refundError = "退款结果待核对，请刷新原订单。"
        }
    }

    @ViewBuilder private func refundPanel(_ row: [String: Any]) -> some View {
        if let id = row["Id"] as? String, let amount = storeCheckoutAmount(row["PayableAmount"]) {
            Text("\(storeCheckoutAmountLabel(row)) ¥\(NSDecimalNumber(decimal: amount).stringValue)")
            if let refundError { Text(refundError).foregroundStyle(.red) }
            if row["Status"] as? String == "Redeemed" && (row["RefundRequestedAt"] == nil || row["RefundRequestedAt"] is NSNull) {
                if row["CanRefundCheckout"] as? Bool != true || row["PaymentProvider"] as? String != "wechat" {
                    Text(row["CheckoutRefundRestriction"] as? String ?? "请刷新订单核对退款权限。")
                } else if refundError == nil && checkoutOrderStatusNotice == nil {
                    NativeCheckoutRefundForm(id: id, amount: amount) { reason in
                        Task { await refundCheckout(id: id, amount: amount, reason: reason) }
                    }.id(id)
                }
            }
            Button(refundBusy ? "正在提交…" : "刷新订单状态") {
                checkoutOrderStatusNotice = "正在核对订单…"
                refundError = nil
                checkoutRefresh += 1
            }
        }
    }

    private var checkoutOrdersPanel: some View {
        GroupBox("现场支付") {
            VStack(alignment: .leading, spacing: 8) {
                Text(canReadStoreCheckoutOrders
                     ? "可查看门店最近 10 分钟内的订单，也可按原订单号查询。"
                     : "可查看本人最近 10 分钟内生成的订单，也可按原订单号查询。")
                    .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.muted)
                if let checkoutOrder {
                    CopyOrderNumber(checkoutOrder["OrderReference"] as? String ?? "", prefix: "当前订单 ", suffix: " · \(storeCheckoutLabel(checkoutOrder))")
                        .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.ink)
                }
                if ordersOnly, let checkoutOrder { refundPanel(checkoutOrder) }
                if let checkoutOrderStatusNotice {
                    Text(checkoutOrderStatusNotice)
                        .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.muted)
                }
                Button("查询现场支付订单") {
                    guard checkoutScope != nil else { return }
                    checkoutOrdersOpen = true
                }
                .buttonStyle(.bordered).tint(Brand.primary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func storeCheckoutLabel(_ order: [String: Any]) -> String {
        if isStoreCheckoutRefundPending(order) { return "退款处理中" }
        if order["PaymentClosePending"] as? Bool == true || order["PaymentPreparationPending"] as? Bool == true { return "支付结果确认中" }
        let state = order["Status"] as? String ?? ""
        return ["PendingPayment": "正在支付", "Redeemed": "已支付，消费券已核销", "Closed": "已关闭",
                "Reversed": "已取消 / 已退款"][state] ?? state
    }

    private func validatedStoreCheckoutStatus(_ row: [String: Any], id: String, merchantId: String, storeId: String) -> String? {
        guard row["Id"] as? String == id, row["OrderReference"] as? String == "HC\(id)",
              row["MerchantId"] as? String == merchantId, row["StoreId"] as? String == storeId,
              let status = row["Status"] as? String,
              ["PendingPayment", "Redeemed", "Closed", "Reversed"].contains(status),
              let actual = storeCheckoutAmount(row["ActualAmount"]),
              let discount = storeCheckoutAmount(row["DiscountAmount"]),
              let payable = storeCheckoutAmount(row["PayableAmount"]),
              payable > 0, actual - discount == payable else { return nil }
        return status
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

    @MainActor private func clearCheckoutAccess() {
        // 废弃权限失效前发出的查询，避免迟到的成功回执恢复旧订单。
        checkoutAccessRevision += 1
        checkoutListRequest += 1
        checkoutOrdersOpen = false
        checkoutOrders = []
        checkoutOrder = nil
        refundError = nil
        checkoutOrderStatusNotice = nil
        checkoutListLoading = false
    }

    @MainActor private func handleStoreAccessDenied(_ cause: Error) -> Bool {
        let status = (cause as? MobileAPIError)?.httpStatusCode
        guard status == 401 || status == 403 else { return false }
        // 本机待核对编号仍属于原门店，可在恢复授权后重新查询。
        preferredMerchantID = selectedMerchantId; preferredStoreID = selectedStoreId
        selectedStoreId = ""; stores = []
        recordRequestSequence += 1; records = []; recordPage = 1; recordTotal = 0
        receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
        recordReadTask?.cancel(); recordReadTask = nil
        previewReadTask?.cancel(); previewReadTask = nil; previewing = false
        scannerOpen = false; scannerScope = nil; scannerSessionToken = ""; pendingCouponScan = nil
        confirmDialog = false; code = ""; clearPreview()
        resetManualRecovery(); clearCheckoutAccess()
        loading = false; error = cause.localizedDescription
        return true
    }

    @MainActor private func loadCheckoutOrders() async {
        guard scenePhase == .active else { return }
        guard let scope = checkoutScope else {
            checkoutListLoading = false
            checkoutListError = "请重新选择已授权的门店。"
            return
        }
        let merchant = scope.merchant, storeId = scope.store
        checkoutListRequest += 1
        let request = checkoutListRequest
        checkoutOrders = []
        checkoutListLoading = true
        checkoutListError = nil
        defer { if checkoutListRequest == request { checkoutListLoading = false } }
        do {
            let requestedAt = ContinuousClock.now
            guard let rows = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetMyStoreCheckouts?merchantId=\(merchant)&storeId=\(storeId)&recentOnly=true&includeStore=\(scope.includeStore)",
                authenticated: true, expectedPrincipal: scope.principal, requireExplicitResponse: true) as? [[String: Any]] else {
                throw MobileAPIError.unavailable("订单列表信息异常，暂不能显示；这不代表某笔订单失效。请刷新重试。")
            }
            guard !Task.isCancelled, scenePhase == .active, checkoutListRequest == request, checkoutScope == scope else { return }
            guard rows.count <= 20 else {
                throw MobileAPIError.unavailable("订单列表信息异常，暂不能显示；这不代表某笔订单失效。请刷新重试。")
            }
            let businessTime = DateFormatter()
            businessTime.locale = Locale(identifier: "en_US_POSIX")
            businessTime.timeZone = TimeZone(identifier: "Asia/Shanghai")
            businessTime.dateFormat = "yyyy-MM-dd HH:mm"
            var ids = Set<String>()
            let recent = try rows.map { row in
                guard let id = row["Id"] as? String, validId(id), ids.insert(id).inserted,
                      validatedStoreCheckoutStatus(row, id: id, merchantId: merchant, storeId: storeId) != nil,
                      let createdAt = nativeBusinessTimestamp(row["CreatedAt"]),
                      let remaining = row["RecentListRemainingMilliseconds"] as? Int, (1...600_000).contains(remaining) else {
                    throw MobileAPIError.unavailable("订单列表信息异常，暂不能显示；这不代表某笔订单失效。请刷新重试。")
                }
                // 以请求起点计算展示期限，网络传输耗时不能延长订单可见时间。
                return NativeRecentCheckout(id: id, row: row, createdAt: businessTime.string(from: createdAt),
                                            expiresAt: requestedAt.advanced(by: .milliseconds(remaining)))
            }
            let now = ContinuousClock.now
            checkoutOrders = recent.filter { $0.expiresAt > now }
        } catch {
            guard !Task.isCancelled, scenePhase == .active, checkoutListRequest == request, checkoutScope == scope else { return }
            if !handleStoreAccessDenied(error) { checkoutListError = error.localizedDescription }
        }
    }

    @MainActor private func lookupCheckoutOrder(_ input: String) async throws -> [String: Any] {
        let reference = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let id = String(reference.dropFirst(2))
        guard reference.hasPrefix("HC"), let number = Int64(id), number > 0, String(number) == id else {
            throw MobileAPIError.unavailable("请输入以 HC 开头的完整原订单号。")
        }
        guard let scope = checkoutScope else {
            throw MobileAPIError.unavailable("请重新选择已授权的门店。")
        }
        let merchant = scope.merchant, storeId = scope.store
        let revision = checkoutAccessRevision
        let result: Any
        do {
            result = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetMyStoreCheckout?id=\(id)&merchantId=\(merchant)&storeId=\(storeId)&includeStore=\(scope.includeStore)",
                authenticated: true, expectedPrincipal: scope.principal, requireExplicitResponse: true)
        } catch {
            guard !Task.isCancelled, checkoutScope == scope, checkoutAccessRevision == revision else { throw CancellationError() }
            if handleStoreAccessDenied(error) { throw CancellationError() }
            throw error
        }
        try Task.checkCancellation()
        guard checkoutScope == scope, checkoutAccessRevision == revision else { throw CancellationError() }
        guard let row = result as? [String: Any],
              validatedStoreCheckoutStatus(row, id: id, merchantId: merchant, storeId: storeId) != nil else {
            throw MobileAPIError.unavailable("现场订单回执无法确认，请核对原订单号和门店后重试。")
        }
        return row
    }

    @MainActor private func watchStoreCheckout() async {
        guard let scope = checkoutScope, let id = checkoutOrder?["Id"] as? String, validId(id) else { return }
        let merchant = scope.merchant, storeId = scope.store
        let revision = checkoutAccessRevision
        repeat {
            guard let previous = checkoutOrder else { return }
            let refundPending = isStoreCheckoutRefundPending(previous)
            var interval = refundPending ? 15_000 : 2_500
            do {
                let result = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetMyStoreCheckout?id=\(id)&merchantId=\(merchant)&storeId=\(storeId)&includeStore=\(scope.includeStore)",
                    authenticated: true, expectedPrincipal: scope.principal, requireExplicitResponse: true) as? [String: Any]
                guard !Task.isCancelled, scenePhase == .active, checkoutScope == scope, checkoutAccessRevision == revision,
                      checkoutOrder?["Id"] as? String == id else { return }
                guard let result, let status = validatedStoreCheckoutStatus(result, id: id, merchantId: merchant, storeId: storeId) else {
                    throw MobileAPIError.unavailable("现场订单回执无效")
                }
                if refundPending, status != "Reversed", !isStoreCheckoutRefundPending(result) {
                    throw MobileAPIError.unavailable("现场订单退款状态待确认")
                }
                checkoutOrder = result
                checkoutOrderStatusNotice = nil
                if isStoreCheckoutRefundPending(result) { interval = 15_000 }
                else if status != "PendingPayment" { return }
            } catch {
                guard !Task.isCancelled, scenePhase == .active, checkoutScope == scope, checkoutAccessRevision == revision,
                      checkoutOrder?["Id"] as? String == id else { return }
                let status = (error as? MobileAPIError)?.httpStatusCode
                if handleStoreAccessDenied(error) { return }
                if status == 404 {
                    checkoutOrder = nil
                    checkoutOrderStatusNotice = "当前订单已无法查询，请核对原订单号。"
                    return
                }
                checkoutOrderStatusNotice = "暂未确认最新状态，正在重试。"
                interval = max(interval, 5_000)
            }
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
            if data == nil { error = "无法读取或压缩小票照片，或压缩后仍超过 5 MB，请重新选择。" }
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
        guard !jpeg.isEmpty, jpeg.count <= 5 * 1024 * 1024 else { return nil }
        return jpeg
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
            HStack { CopyOrderNumber(row["OrderReference"] as? String ?? "", prefix: "交易单号 "); Spacer()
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
            if !handleStoreAccessDenied(error) { receiptError = error.localizedDescription }
        }
    }

    @MainActor private func startMerchantSearch() {
        guard !loading, !previewing, !confirming else { return }
        let keyword = String(merchantSearch.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        Task { await loadData(keyword: keyword, searching: true) }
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

    @MainActor private func loadData(keyword: String = "", searching: Bool = false) async {
        let preferredMerchant = preferredMerchantID ?? initialMerchantID
        let requestedMerchant = searching ? nil : preferredMerchant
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
            var query = "page=1&pageSize=50&keyword=\(encodedMerchantQuery(keyword))"
            if let requestedMerchant {
                guard validId(requestedMerchant) else { throw MobileAPIError.unavailable("工作台商户编号无效。") }
                query += "&merchantId=\(requestedMerchant)"
            }
            guard let page = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptionMerchantOptions?\(query)",
                      authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
                  merchantListSequence == sequence, principal == expectedPrincipal else {
                throw MobileAPIError.unavailable("核销商户回执无效，请重试。")
            }
            try Task.checkCancellation()
            let (rows, total) = try readMerchantPage(page, page: 1)
            if let requestedMerchant, total > 1 || rows.contains(where: { $0["Id"] as? String != requestedMerchant }) {
                throw MobileAPIError.unavailable("核销商户授权回执与所选商户不符，请重试。")
            }
            merchantQuery = keyword; merchantPage = 1; merchantTotal = total
            merchants = rows
            let selected: [String: Any]?
            if let preferredMerchant {
                selected = rows.first { $0["Id"] as? String == preferredMerchant }
            } else {
                selected = rows.first
            }
            if let selected { await selectMerchant(selected, preservingStore: true) }
            else if requestedMerchant != nil { error = "原商户的核销授权已变化，请查询并选择已授权商户。" }
            else if rows.isEmpty { error = searching ? "没有找到有核销授权的商户。" : "当前账号没有可读取或核销的平台消费券商户授权。" }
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

    @MainActor private func selectMerchant(_ merchant: [String: Any], preservingStore: Bool = false) async {
        guard let expectedPrincipal = principal, let merchantId = merchant["Id"] as? String else { return }
        let requestedStore = preservingStore && preferredMerchantID == merchantId ? preferredStoreID : nil
        preferredMerchantID = merchantId; preferredStoreID = requestedStore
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
            if let requestedStore {
                if let storeRow = stores.first(where: { $0["Id"] as? String == requestedStore }) {
                    selectStore(storeRow)
                } else {
                    error = "原门店的核销授权已变化，请重新选择已授权门店。"
                    loading = false
                }
            } else if let storeRow = stores.first(where: { $0["CanRedeem"] as? Bool == true }) ?? stores.first {
                selectStore(storeRow)
            } else { loading = false }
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
        preferredStoreID = selectedStoreId
        loadManualAttempts()
        clearReceiptDraft()
        receiptRequestSequence += 1; receiptImage = nil; receiptLoadingId = nil; receiptError = nil
        orderReference = defaultOrderReference(merchantName: selectedMerchant?["Name"] as? String ?? "")
        resetRequestKey(); error = nil; scanError = nil
        if !ordersOnly && row["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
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
        guard let expectedPrincipal = principal, featureOpen, canRedeem else {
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
            if principal == expectedPrincipal, previewRequestSequence == requestSequence { previewing = false }
            if previewRequestSequence == requestSequence { previewReadTask = nil }
        }
        do {
            let value = try await MobileAPI(store: store).post("/api/JHCTICouponClaim/PreviewRedemption",
                body: ["CouponCode": normalized, "MerchantId": merchantId, "StoreId": storeId, "AcceptCheckoutScan": true],
                authenticated: true, expectedPrincipal: expectedPrincipal)
            guard principal == expectedPrincipal, previewRequestSequence == requestSequence,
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
            if principal == expectedPrincipal, previewRequestSequence == requestSequence,
               selectedMerchantId == merchantId, selectedStoreId == storeId, !handleStoreAccessDenied(error) {
                scanError = error.localizedDescription
            }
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
        let accessRevision = checkoutAccessRevision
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
            verificationVisible && confirmSequence == sequence && principal == expectedPrincipal &&
                manualRecovery == recovery && requestId == submittedId && (!checkout || checkoutAccessRevision == accessRevision)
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
            if checkout {
                checkoutOrder = result
                checkoutOrderStatusNotice = nil
            }
            else { error = "核销成功，优惠 ¥\(money(result["DiscountAmount"]) ?? "—")。" }
            if selectedStore?["CanRead"] as? Bool == true { startLoadingRecords(page: 1) }
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            if handleStoreAccessDenied(error) { return }
            let status = (error as? MobileAPIError)?.httpStatusCode
            if firstAttempt, let status, [400, 413, 415, 422].contains(status) {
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
        catch { manualReceiptNumber = nil; manualRecoveryMessage = "本机待核对编号暂时无法清除。" }
    }

    @MainActor private func startLoadingRecords(page: Int, append: Bool = false) {
        recordReadTask?.cancel()
        recordReadTask = Task {
            await loadRecords(page: page, append: append)
        }
    }

    @MainActor private func loadRecords(page: Int, append: Bool = false) async {
        guard let expectedPrincipal = principal, validId(selectedMerchantId), validId(selectedStoreId) else { return }
        recordRequestSequence += 1
        let requestSequence = recordRequestSequence
        let merchantId = selectedMerchantId
        let storeId = selectedStoreId
        loading = true
        defer { if principal == expectedPrincipal, recordRequestSequence == requestSequence { loading = false } }
        do {
            guard let value = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetRedemptions?merchantId=\(merchantId)&storeId=\(storeId)&page=\(page)&pageSize=20",
                      authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any],
                  let rows = (value["data"] ?? value["Data"]) as? [[String: Any]],
                  let total = (value["dataCount"] ?? value["DataCount"]) as? Int,
                  (value["Page"] ?? value["page"]) as? Int == page,
                  (value["PageSize"] ?? value["pageSize"]) as? Int == 20,
                  let expectedRows = nativeReportExpectedRows(page: page, total: total, pageSize: 20),
                  rows.count == expectedRows,
                  (!append || (total == recordTotal && Int64(records.count) == (Int64(page) - 1) * 20)),
                  principal == expectedPrincipal, recordRequestSequence == requestSequence,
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
            if principal == expectedPrincipal, recordRequestSequence == requestSequence,
               selectedMerchantId == merchantId, selectedStoreId == storeId, !handleStoreAccessDenied(error) {
                self.error = error.localizedDescription
            }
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

private struct NativeCouponCheckoutOrdersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var orderReference = ""
    @State private var lookupRequest: String?
    @State private var lookupError: String?
    @State private var lookupRevision = 0
    @State private var refreshRevision = 0
    @Binding var orders: [NativeRecentCheckout]
    @Binding var error: String?
    @Binding var loading: Bool
    let onRefresh: () async -> Void
    let onSuspend: () -> Void
    let onLookup: (String) async throws -> [String: Any]
    let onSelect: ([String: Any]) -> Bool

    var body: some View {
        List {
            Section {
                Text("显示最近 10 分钟内创建的现场支付订单，按支付状态排序，最多 20 条。")
                    .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.muted)
                Button("刷新订单") {
                    loading = true
                    refreshRevision += 1
                }.disabled(loading || scenePhase != .active)
                if loading || scenePhase != .active {
                    ProgressView("正在读取现场订单…")
                } else if let error {
                    Text(error).foregroundStyle(.red)
                } else if orders.isEmpty {
                    Text("最近 10 分钟内没有现场支付订单。").foregroundStyle(Brand.muted)
                }
            }
            Section("近期订单") {
                ForEach(scenePhase == .active && !loading ? orders : []) { order in
                    let row = order.row
                    let payable = (row["PayableAmount"] as? String) ?? (row["PayableAmount"] as? NSNumber)?.stringValue ?? "—"
                    Button {
                        guard lookupRequest == nil, scenePhase == .active,
                              order.expiresAt > ContinuousClock.now, onSelect(row) else { return }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(Self.statusLabel(row["Status"] as? String, row))
                                    .font(.system(size: NativeTypography.size(13), weight: .semibold))
                                    .foregroundStyle(Self.statusColor(row["Status"] as? String))
                                Spacer()
                                Text(order.createdAt)
                                    .font(.caption).foregroundStyle(Brand.muted)
                            }
                            CopyOrderNumber(row["OrderReference"] as? String ?? "", suffix: " · \(storeCheckoutAmountLabel(row)) ¥\(payable)")
                                .font(.system(size: NativeTypography.size(15), weight: .medium)).foregroundStyle(Brand.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .disabled(lookupRequest != nil)
                }
            }
            Section("按原订单号查询") {
                TextField("以 HC 开头的完整订单号", text: $orderReference)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .disabled(lookupRequest != nil || scenePhase != .active)
                Button(lookupRequest == nil ? "查询原单" : "正在查询…") {
                    lookupError = nil
                    lookupRequest = orderReference
                    lookupRevision += 1
                }
                .disabled(scenePhase != .active || lookupRequest != nil || orderReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let lookupError { Text(lookupError).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden).background(Brand.background)
        .navigationTitle("现场支付订单").navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            loading = true
            if phase != .active {
                // 恢复前台时重新查近期订单，原单号继续保留供操作人再查。
                onSuspend()
                lookupRequest = nil
                lookupError = nil
                lookupRevision += 1
            }
            refreshRevision += 1
        }
        .task(id: refreshRevision) {
            if scenePhase == .active { await onRefresh() }
        }
        .task(id: orders.map(\.expiresAt).min()) {
            guard let expiry = orders.map(\.expiresAt).min() else { return }
            do { try await Task.sleep(until: expiry, clock: .continuous) }
            catch { return }
            guard !Task.isCancelled else { return }
            let now = ContinuousClock.now
            orders.removeAll { $0.expiresAt <= now }
        }
        .task(id: lookupRevision) {
            guard scenePhase == .active, let lookupRequest else { return }
            let revision = lookupRevision
            defer { if lookupRevision == revision { self.lookupRequest = nil } }
            do {
                let row = try await onLookup(lookupRequest)
                try Task.checkCancellation()
                guard scenePhase == .active, lookupRevision == revision, onSelect(row) else { return }
                dismiss()
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { lookupError = error.localizedDescription }
            }
        }
    }

    private static func statusLabel(_ status: String?, _ row: [String: Any]) -> String {
        if isStoreCheckoutRefundPending(row) { return "退款处理中" }
        if row["PaymentClosePending"] as? Bool == true || row["PaymentPreparationPending"] as? Bool == true { return "支付处理中" }
        return switch status {
        case "PendingPayment": "正在支付"
        case "Reversed": "已取消 / 已退款"
        case "Redeemed": "已支付"
        case "Closed": "已关闭"
        default: status ?? "状态未知"
        }
    }

    private static func statusColor(_ status: String?) -> Color {
        switch status {
        case "PendingPayment": Brand.primary
        case "Reversed": .orange
        case "Redeemed": .green
        default: Brand.muted
        }
    }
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
