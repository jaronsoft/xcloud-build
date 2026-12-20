import SwiftUI
import UIKit

private enum NativeCouponPageError: Error, Equatable {
    case invalidResponse
    case pageOutOfRange
    case changed
}

struct NativeCouponsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .footnote) private var statusFontSize: CGFloat = 14
    @ScaledMetric(relativeTo: .largeTitle) private var couponAmountFontSize: CGFloat = 32
    @ObservedObject var store: SessionStore
    @Binding var tab: String
    @State private var claimOpen = false
    let onLogin: () -> Void
    @State private var status = ""
    @State private var campaigns = [[String: Any]]()
    @State private var claimNow = Date()
    @State private var campaignOwner: String?
    @State private var coupons = [[String: Any]]()
    @State private var campaignPage = 1
    @State private var couponPage = 1
    @State private var campaignTotal = 0
    @State private var couponTotal = 0
    @State private var loading = false
    @State private var loadingMore = false
    @State private var claimingID = ""
    private enum ProfileStatus { case checking, ready, missing, failed }
    @State private var profileStatus = ProfileStatus.checking
    @State private var nextManualRefreshAt = Date.distantPast
    @State private var error: String?
    @State private var retryPage: Int?
    @State private var retryTab: String?
    @State private var notice: String?
    @State private var claimFeedback: CouponClaimFeedback?
    @State private var pendingCampaign: (item: [String: Any], token: String, sequence: Int)?
    @State private var identityNotReady = false
    @State private var identityProfileOpen = false
    @State private var qrImage: Data?
    @State private var qrTitle = "消费券"
    @State private var qrCoupon: [String: Any]?
    @State private var qrIssuedAt = Date.distantPast
    @State private var scanStatus = ""
    @State private var checkoutOrder: [String: Any]?
    @State private var checkoutError: String?
    @State private var checkoutActionError: String?
    @State private var checkoutRevision = 0
    @State private var checkoutBusy = false
    @State private var awaitingCheckoutId: String?
    @State private var confirmNewCode = false
    @State private var replaceScannedCode = false
    @State private var checkoutWatch: NativeCouponCheckoutWatch?
    @State private var revision = 0
    @State private var requestSequence = 0

    private let pageSize = 20
    private static let receiptInterval: Duration = .seconds(120)
    @MainActor private static var receiptChecks = [String: (retryAt: ContinuousClock.Instant, cursor: String)]()
    // 原回执查询和领券共用服务端准入队列。
    private let couponClaimTimeout: TimeInterval = 45
    private let statuses = [("", "全部"), ("Available", "可使用"), ("Reserved", "使用中"), ("Redeemed", "已使用"), ("Expired", "已过期")]

    private var profileCheckToken: String? {
        guard tab == "claim", !campaigns.isEmpty, profileStatus == .checking,
              let token = store.session?.accessToken, nativeTourismPrincipal(token) == campaignOwner else { return nil }
        return token
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                headerAction(symbol: "xmark", label: "关闭消费券") { dismiss() }
                Spacer(minLength: 0)
                Text("优惠券与消费券")
                    .font(.system(size: NativeTypography.size(16), weight: .semibold))
                    .foregroundStyle(Brand.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                headerAction(symbol: "arrow.clockwise", label: "刷新消费券", disabled: tab != "stores" && (loading || loadingMore)) {
                    guard Date.now >= nextManualRefreshAt else { return }
                    nextManualRefreshAt = .now.addingTimeInterval(3)
                    revision += 1
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Brand.background)
            HStack(spacing: 0) {
                if claimOpen { tabButton("claim", title: "领券中心") }
                tabButton("mine", title: "我的券包")
                tabButton("stores", title: "支持门店")
            }.padding(.horizontal, 16)
            if tab == "claim", let claimFeedback {
                Group {
                    if claimFeedback == .limitReached {
                        couponLimitNotice
                    } else {
                        couponWarning(title: claimFeedback.title, message: claimFeedback.message) {
                            if claimFeedback == .uncertain || claimFeedback == .activeHolding {
                                Button("查看券包", action: openWallet).buttonStyle(.bordered).tint(Brand.primary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("商户优惠券用于商城结算；平台消费券按活动规则领取和核销。")
                        .font(.caption).foregroundStyle(Brand.muted)
                    if tab == "claim" {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(store.session == nil ? "登录后才能领取消费券" : "实名领取")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.ink)
                            Text("领券前需登记实名资料、验证手机号，并同意本活动使用实名资料。")
                                .font(.footnote).foregroundStyle(Brand.ink)
                            if store.session == nil {
                                Button("登录文旅账号", action: onLogin).buttonStyle(.borderedProminent)
                            } else if profileStatus == .missing {
                                Button("前往实名") { identityProfileOpen = true }.buttonStyle(.bordered)
                            } else if profileStatus == .failed {
                                Button("实名资料暂时无法读取，点击重试") { profileStatus = .checking }.buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Brand.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    } else if tab == "mine" {
                        if store.session == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("登录后查看我的消费券").font(.headline)
                                Text("登录文旅账号后，可查看券码、使用状态和有效期。")
                                    .font(.caption).foregroundStyle(Brand.muted)
                                Button("登录文旅账号", action: onLogin).buttonStyle(.borderedProminent)
                            }.merchantCard()
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(statuses, id: \.0) { value, label in
                                        let selected = status == value
                                        Button {
                                            guard !selected else { return }
                                            status = value; revision += 1
                                        } label: {
                                            Text(label)
                                                .font(.system(size: statusFontSize, weight: .medium))
                                                .fixedSize()
                                                .frame(minWidth: 54)
                                                .padding(.horizontal, 4)
                                                .frame(minHeight: 34)
                                                .foregroundStyle(selected ? Color.white : Brand.ink)
                                                .background(selected ? Brand.primary : Brand.primary.opacity(0.09), in: Capsule())
                                                .frame(minHeight: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(selected ? .isSelected : [])
                                    }
                                }
                            }
                        }
                    }
                    if let notice { Text(notice).font(.caption).foregroundStyle(Brand.primary).merchantCard() }
                    if tab != "stores" && loading && (tab == "claim" ? campaigns.isEmpty : coupons.isEmpty) {
                        ProgressView(tab == "claim" ? "正在读取领券活动…" : "正在读取我的消费券…")
                            .frame(maxWidth: .infinity).padding(24)
                    }
                    if retryTab == "mine", tab == "mine", let retryPage {
                        couponWarning(title: status.isEmpty ? "暂时无法加载券包" : "暂时无法加载\(statuses.first { $0.0 == status }?.1 ?? "")的券",
                                      message: "请稍后再试。") {
                            Button("重新加载") { Task { await loadCoupons(page: retryPage) } }
                                .buttonStyle(.bordered).tint(Brand.primary).disabled(loading)
                        }
                    } else if tab != "stores", let error {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error).font(.caption).foregroundStyle(.red)
                            if retryTab == tab, let retryPage {
                                Button("重试当前页") {
                                    Task {
                                        if tab == "claim" { await loadCampaigns(page: retryPage) }
                                        else { await loadCoupons(page: retryPage) }
                                    }
                                }.buttonStyle(.bordered).disabled(loading)
                            }
                        }.merchantCard()
                    }
                    if tab == "claim" {
                        let currentOwner = nativeTourismPrincipal(store.session?.accessToken) ?? ""
                        let ownsCampaigns = campaignOwner == currentOwner
                        if ownsCampaigns && !campaigns.isEmpty {
                            let deadlines = campaigns.flatMap { campaign in
                                ["StartsAt", "EndsAt"].compactMap { nativeBusinessTimestamp(field(campaign, $0)) }
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(campaigns.indices, id: \.self) { index in
                                    campaignCard(campaigns[index], now: claimNow, owner: currentOwner)
                                }
                            }
                            .task(id: deadlines) {
                                while !Task.isCancelled {
                                    let now = Date()
                                    claimNow = now
                                    guard let next = deadlines.filter({ $0 > now }).min() else { return }
                                    try? await Task.sleep(for: .seconds(min(60, next.timeIntervalSince(now))))
                                }
                            }
                        }
                        if ownsCampaigns && !loading && error == nil && campaigns.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("当前没有可领取的消费券活动。")
                                    .font(.caption).foregroundStyle(Brand.ink)
                                Text("只有处于活动时段且仍有库存的活动会显示在这里。")
                                    .font(.caption2).foregroundStyle(Brand.muted)
                            }.frame(maxWidth: .infinity, alignment: .leading).merchantCard()
                        }
                        if ownsCampaigns, retryTab != tab, campaigns.count < campaignTotal {
                            Button(loadingMore ? "正在加载…" : "加载更多活动") { Task { await loadCampaigns(page: campaignPage + 1) } }
                                .disabled(loadingMore).frame(maxWidth: .infinity)
                        }
                    } else if tab == "stores" {
                        NativeCouponSupportedStoresView(store: store, revision: revision)
                    } else if store.session != nil {
                        ForEach(coupons.indices, id: \.self) { index in couponCard(coupons[index]) }
                        if !loading && error == nil && coupons.isEmpty {
                            Text("这个分类暂时没有消费券。")
                                .font(.caption).foregroundStyle(Brand.muted).merchantCard()
                        }
                        if retryTab != tab, coupons.count < couponTotal {
                            Button(loadingMore ? "正在加载…" : "加载更多消费券") { Task { await loadCoupons(page: couponPage + 1) } }
                                .disabled(loadingMore).frame(maxWidth: .infinity)
                        }
                    }
                    if tab != "stores" {
                        Text("使用范围和门槛请查看活动规则，使用结果可在「我的券包」查看。")
                            .font(.caption2).foregroundStyle(Brand.muted)
                    }
                }.padding(16)
            }.background(Brand.background)
        }
        .accessibilityHidden(pendingCampaign != nil)
        .overlay {
            if pendingCampaign != nil { claimConsentDialog }
        }
        .task(id: profileCheckToken) {
            if let token = profileCheckToken { await checkProfile(token: token) }
        }
        .task(id: scenePhase) {
            claimOpen = false
            guard scenePhase == .active else { return }
            let open = await MobileAPI(store: store).featureEnabled("F-OPS-012", forceRefresh: true)
            if !Task.isCancelled { claimOpen = open }
        }
        .task(id: "\(revision)-\(tab)-\(status)-\(store.session?.accessToken ?? "")") {
            if tab == "claim" { await loadCampaigns(page: 1) }
            else if tab == "mine" { await loadCoupons(page: 1) }
        }
        .task(id: "\(tab)-\(scenePhase)-\(store.session?.accessToken ?? "")") {
            if tab == "mine", scenePhase == .active { await checkClaimReceipts() }
        }
        .onChange(of: store.session?.accessToken) { _, _ in
            requestSequence += 1; coupons = []; closeCouponSheet(); claimingID = ""
            error = nil; retryPage = nil; retryTab = nil; claimFeedback = nil
            clearClaimIdentityCheck()
            if tab == "mine" { revision += 1 }
        }
        .onChange(of: tab) { _, _ in
            clearClaimIdentityCheck()
        }
        .onDisappear {
            clearClaimIdentityCheck()
        }
        .alert("领券前请完成账号实名", isPresented: $identityNotReady) {
            Button("前往实名") { identityProfileOpen = true }
            Button("暂不领取", role: .cancel) {}
        } message: {
            Text("请填写本人的姓名和身份证号码。")
        }
        .sheet(isPresented: $identityProfileOpen, onDismiss: { profileStatus = .checking }) {
            NativeIdentityConsentView(store: store)
        }
        .sheet(isPresented: Binding(get: { qrCoupon != nil }, set: { if !$0 { closeCouponSheet() } })) {
            NavigationStack {
                ScrollView {
                VStack(spacing: 14) {
                    if checkoutOrder == nil, scanStatus == "Scanned" {
                        VStack(spacing: 6) {
                            Label("店员已扫码", systemImage: "checkmark.circle.fill").font(.title2.bold())
                            Text("请等待店员录入金额").font(.subheadline)
                        }
                        .foregroundStyle(Brand.primary)
                        .frame(maxWidth: .infinity).padding(16)
                        .background(Brand.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityElement(children: .combine)
                    }
                    if checkoutOrder?["Status"] as? String != "PendingPayment" {
                        Text(qrTitle).font(.subheadline)
                        if let qrCoupon { couponTerms(qrCoupon) }
                    }
                    if let checkoutOrder {
                        couponCheckoutContent(checkoutOrder)
                    } else if scanStatus == "Reserved" {
                        ProgressView("正在读取付款金额…")
                    } else if scanStatus == "ScanExpired" {
                        Text("录入已超时，正在刷新券码。")
                    } else if let qrImage, Date().timeIntervalSince(qrIssuedAt) < 120, let image = UIImage(data: qrImage) {
                        Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                            .frame(maxWidth: 280, maxHeight: 280).padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        Text("请让店员扫码，二维码会自动刷新。").font(.caption).foregroundStyle(Brand.muted)
                    } else if scanStatus == "Expired" || scanStatus == "Redeemed" {
                        Text(scanStatus == "Expired" ? "消费券已过期" : "消费券已核销")
                    } else if scanStatus != "Scanned" {
                        ProgressView("正在读取消费券状态…")
                    }
                    if checkoutOrder?["Status"] as? String != "PendingPayment" {
                        couponCheckoutFeedback()
                    }
                    if checkoutOrder == nil && scanStatus == "Scanned" {
                        Button("重新出示") { confirmNewCode = true }
                            .buttonStyle(.bordered)
                    }
                }.padding(24).frame(maxWidth: .infinity)
                }
                    .background(Brand.background)
                    .navigationTitle(checkoutOrder?["Status"] as? String == "PendingPayment" ? "确认付款"
                        : checkoutOrder != nil || scanStatus == "Reserved" ? "现场订单" : "出示消费券")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { closeCouponSheet() } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2)
                            }.accessibilityLabel("关闭").disabled(checkoutBusy)
                        }
                    }
                    .interactiveDismissDisabled(checkoutBusy)
                    .confirmationDialog("重新出示消费券？", isPresented: $confirmNewCode, titleVisibility: .visible) {
                        Button("确认重新出示") {
                            guard checkoutOrder == nil, scanStatus == "Scanned" else { return }
                            replaceScannedCode = true
                            checkoutWatch?.refresh()
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("本次核销码会更换，旧码将失效，消费券仍可使用。已生成付款单时保留原单。")
                    }
                    .task(id: "\(scenePhase)-\(display(qrCoupon.flatMap { field($0, "Id") }) ?? "")") {
                        if scenePhase == .active { await watchCouponCheckout() }
                    }
                    .task(id: qrIssuedAt) {
                        guard qrImage != nil else { return }
                        try? await Task.sleep(for: .seconds(max(0, qrIssuedAt.addingTimeInterval(120).timeIntervalSinceNow)))
                        if !Task.isCancelled { qrImage = nil }
                    }
            }
        }
    }

    private enum CouponClaimFeedback {
        case limitReached, activeHolding, uncertain, rejected

        var title: String {
            switch self {
            case .limitReached: "已达本活动领取上限"
            case .activeHolding: "已有同券型待用券"
            case .uncertain: "暂未确认是否领到"
            case .rejected: "本次未能领券"
            }
        }

        var message: String {
            switch self {
            case .limitReached: ""
            case .activeHolding: "请先使用已有券，或等券过期、待支付订单处理完后再领。"
            case .uncertain: "请先查看「我的券包」。如果没有这张券，可以回到活动再试一次。"
            case .rejected: "请刷新活动后再试。"
            }
        }
    }

    private var couponLimitNotice: some View {
        let title = Label(CouponClaimFeedback.limitReached.title, systemImage: "info.circle")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.ink)
        let action = Button(action: openWallet) {
            Text("查看券包")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Brand.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                action.fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                title
                action
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Brand.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private func openWallet() {
        status = ""
        switchTab("mine")
    }

    private func couponWarning<Actions: View>(title: String, message: String,
                                                @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3).foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).foregroundStyle(Brand.ink)
                Text(message).font(.subheadline).foregroundStyle(Brand.ink)
                actions()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.45)))
        .accessibilityElement(children: .contain)
    }

    private var claimConsentDialog: some View {
        GeometryReader { page in
            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea().accessibilityHidden(true)
                VStack(spacing: 12) {
                    Image(systemName: "person.text.rectangle")
                        .font(.title2).foregroundStyle(Brand.primary)
                        .accessibilityHidden(true)
                    Text("实名资料使用确认")
                        .font(.headline).foregroundStyle(Brand.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("本活动将使用你的实名资料，确认你能否领券及还能领几张。")
                        .font(.subheadline).foregroundStyle(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(role: .cancel) { pendingCampaign = nil } label: {
                            Text("暂不领取").frame(maxWidth: .infinity, minHeight: 36)
                        }.buttonStyle(.bordered)
                        Button {
                            guard let pending = pendingCampaign else { return }
                            pendingCampaign = nil
                            Task { await submitClaim(pending.item, expectedToken: pending.token, sequence: pending.sequence) }
                        } label: {
                            Text("同意领取").frame(maxWidth: .infinity, minHeight: 36)
                        }.buttonStyle(.borderedProminent)
                    }.tint(Brand.primary)
                }
                .multilineTextAlignment(.center)
                .padding(20)
                .frame(width: min(page.size.width * 0.9, 480))
                .background(.background, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape) { pendingCampaign = nil }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func headerAction(symbol: String, label: String, disabled: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Brand.primary)
                .frame(width: 36, height: 36)
                .background(Brand.primary.opacity(0.1), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .disabled(disabled)
    }

    private func switchTab(_ value: String) {
        tab = value; error = nil; retryPage = nil; retryTab = nil; notice = nil; claimFeedback = nil
    }

    private func tabButton(_ value: String, title: String) -> some View {
        Button { switchTab(value) } label: {
            Text(title).font(.system(size: NativeTypography.size(14), weight: tab == value ? .semibold : .regular))
                .foregroundStyle(tab == value ? Brand.primary : Brand.muted)
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .overlay(alignment: .bottom) { if tab == value { Brand.primary.frame(height: 2) } }
        }.buttonStyle(.plain)
    }

    private func couponTicket<Detail: View>(amount: Decimal?, minimum: Decimal?, available: Bool = true, upcoming: Bool = false,
                                           statusLabel: String? = nil,
                                           @ViewBuilder detail: () -> Detail) -> some View {
        let valueWidth: CGFloat = 94
        let valueBackground = if !available {
            Color(uiColor: .tertiarySystemFill)
        } else if upcoming {
            Color(red: 0.91, green: 0.96, blue: 1)
        } else {
            Color(red: 248.0 / 255, green: 241.0 / 255, blue: 226.0 / 255)
        }
        let cardBackground = available ? Color.white : Color(uiColor: .secondarySystemBackground)
        let faceInk = upcoming ? Self.previewBlue : Color(red: 134.0 / 255, green: 80.0 / 255, blue: 35.0 / 255)
        let termInk = Color(red: 118.0 / 255, green: 96.0 / 255, blue: 68.0 / 255)
        let value = VStack(spacing: 3) {
            if let statusLabel {
                couponStatusBadge(statusLabel, available: available)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let amount {
                let currency = Text("¥").font(.caption.weight(.semibold))
                let number = Text(verbatim: moneyText(amount))
                    .font(.system(size: couponAmountFontSize, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.5)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    currency
                    number
                }
                .foregroundStyle(available ? faceInk : Color(uiColor: .secondaryLabel))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("面额 \(moneyText(amount)) 元")
            } else {
                Text("金额待确认").font(.caption.weight(.semibold))
            }
            Text(minimum.map { $0 > 0 ? "满\(moneyText($0))元可用" : "无门槛" } ?? "门槛待确认")
                .font(.caption2)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(available ? termInk : Color(uiColor: .secondaryLabel))
        .padding(.horizontal, 7)
        .padding(.vertical, statusLabel == nil ? 12 : 7)

        let details = detail().padding(12).frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    value.frame(maxWidth: .infinity).background(valueBackground)
                    details
                }
            } else {
                HStack(spacing: 0) {
                    value.frame(width: valueWidth)
                    details
                }
                .background(alignment: .leading) {
                    valueBackground.frame(width: valueWidth)
                        .overlay { if statusLabel == nil { ticketPattern(ink: available ? faceInk : .gray) } }
                }
            }
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private func campaignCard(_ item: [String: Any], now: Date, owner: String) -> some View {
        let id = display(field(item, "Id")) ?? ""
        let amount = couponMoney(field(item, "CouponAmount"))
        let minimum = couponMoney(field(item, "MinimumSpend"))
        let remaining = integer(field(item, "RemainingQuantity"))
        let validityDays = integer(field(item, "ValidityDays"))
        let validity = validityDays > 0 ? "领后\(validityDays)天内有效，最迟至活动结束" : "有效至活动结束"
        let canClaim = store.session != nil
        let limit = integer(field(item, "PerUserLimit"))
        let limitReached = canClaim && field(item, "MyClaimLimitReached") as? Bool == true
        let start = nativeBusinessTimestamp(field(item, "StartsAt"))
        let upcoming = (start ?? .distantPast) > now
        let end = nativeBusinessTimestamp(field(item, "EndsAt"))
        let expired = (end ?? .distantFuture) <= now
        let time = (upcoming ? start : end).map { Self.campaignTime.string(from: $0) }
        let countdown = limitReached ? "可在我的券包查看" : expired ? "活动已结束"
            : (time ?? "时间待确认") + (upcoming ? " 开领" : " 截止")
        let quantity = upcoming ? " · 共\(remaining)张" : (!limitReached && !expired && remaining > 0 ? " · 剩\(remaining)张" : "")
        let actionLabel = claimingID == id ? "领取中…" : expired ? "已结束" : remaining <= 0 ? "已领完" : canClaim ? "立即领取" : "请先登录"
        let disabled = upcoming || limitReached || loading || expired || !canClaim || !claimingID.isEmpty || profileStatus != .ready
            || id.isEmpty || amount == nil || minimum == nil || remaining <= 0
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(spacing: 7))
        couponTicket(amount: amount, minimum: minimum, available: !limitReached, upcoming: upcoming) {
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text(display(field(item, "Name")) ?? "平台消费券")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(limitReached ? Color.secondary : Brand.ink)
                    if validityDays > 0 && !limitReached { Text(validity).font(.caption).foregroundStyle(Brand.muted) }
                    Text("每人限\(limit)张\(quantity)")
                        .font(.caption).foregroundStyle(Brand.muted)
                    if !limitReached, limit > 1, field(item, "SingleActiveCouponPerUser") as? Bool == true {
                        Text("未用或待支付时不可再领")
                            .font(.caption).foregroundStyle(Brand.muted)
                    }
                    Text(countdown)
                        .font(.caption.monospacedDigit()).foregroundStyle(upcoming ? Self.previewBlue : Brand.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if limitReached {
                    VStack(spacing: 1) {
                        Image(systemName: "checkmark").accessibilityHidden(true)
                        Text("已领取")
                    }
                    .font(.caption.bold()).frame(minWidth: 60, minHeight: 60)
                    .overlay(Circle().stroke(lineWidth: 1.5))
                    .overlay(Circle().inset(by: 4).stroke(lineWidth: 0.6))
                    .foregroundStyle(Color.secondary).rotationEffect(.degrees(-12))
                } else if upcoming {
                    VStack(spacing: 4) {
                        Image(systemName: "clock").font(.title3).accessibilityHidden(true)
                        Text("未开始").font(.caption.bold())
                    }.foregroundStyle(Self.previewBlue).frame(minWidth: 60)
                } else {
                    Button {
                        Task { await prepareClaim(item, owner: owner) }
                    } label: {
                        Text(actionLabel).font(.caption.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 5).frame(minWidth: 60, minHeight: 44)
                            .foregroundStyle(disabled ? Color.secondary : Color.white)
                            .background(disabled ? Color(uiColor: .systemGray5) : Color(red: 18.0 / 255, green: 109.0 / 255, blue: 98.0 / 255),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
        }
    }

    @ViewBuilder private func couponCard(_ item: [String: Any]) -> some View {
        let type = display(field(item, "CampaignType")) ?? ""
        let state = display(field(item, "Status")) ?? ""
        let amount = couponMoney(field(item, "CouponAmount"))
        let minimum = couponMoney(field(item, "MinimumSpend"))
        let available = state == "Available"
        let ink = available ? Brand.ink : Color(uiColor: .secondaryLabel)
        let label = ["Available": "可使用", "Reserved": "使用中", "Redeemed": "已使用", "Expired": "已过期"][state] ?? "状态待确认"
        let details = VStack(alignment: .leading, spacing: 6) {
            couponTitle(item, type: type)
            Text("有效期至 \(dateText(field(item, "ValidUntil")))")
                .font(.footnote).foregroundStyle(ink)
            if available {
                Text("领取时间 \(dateText(field(item, "ClaimedAt")))")
                    .font(.footnote).foregroundStyle(ink)
            } else {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("领取时间 \(dateText(field(item, "ClaimedAt")))")
                        if state == "Redeemed" {
                            Text("使用时间 \(display(field(item, "UsedAt")) == nil ? "时间未记录" : dateText(field(item, "UsedAt")))")
                            Text("使用地点 \(display(field(item, "UsedLocation")) ?? "地点未记录")")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                } label: {
                    Text("查看详情").fontWeight(.semibold)
                }
                .font(.footnote).tint(ink)
            }
            if state == "Available" && type == "Merchant" {
                Text("商城结算时选择使用，不支持现场扫码核销。")
                    .font(.caption).foregroundStyle(Brand.muted)
            } else if state == "Available" && type == "District" {
                Text("政府消费券按活动规则核验，当前券包不提供平台扫码入口。")
                    .font(.caption).foregroundStyle(Brand.muted)
            } else if state == "Available" && type != "Platform" {
                Text("券类型暂无法确认，请联系平台核对后再使用。")
                    .font(.caption).foregroundStyle(.red)
            }
            if ["Reserved", "Redeemed"].contains(state), field(item, "CheckoutOrderId") is String {
                if state == "Reserved" {
                    Button("继续支付") { openCouponSheet(item) }.buttonStyle(.borderedProminent).tint(Brand.primary)
                } else {
                    Button("查看现场订单") { openCouponSheet(item) }
                }
            }
        }
        let ticket = couponTicket(amount: amount, minimum: minimum, available: available, statusLabel: label) {
            details.foregroundStyle(ink)
        }
        if available && type == "Platform" && amount != nil && minimum != nil {
            ticket
                .contentShape(Rectangle())
                .onTapGesture { openCouponSheet(item) }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("轻点券卡出示消费券核销二维码")
        } else {
            ticket
        }
    }

    private func couponTitle(_ item: [String: Any], type: String) -> some View {
        Text("\(couponType(type)) · \(display(field(item, "CampaignName")) ?? "未命名券")")
            .font(.subheadline.weight(.semibold))
    }

    private func couponStatusBadge(_ label: String, available: Bool) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(available ? Brand.ink : Color(uiColor: .secondaryLabel))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(available ? Color(red: 193.0 / 255, green: 229.0 / 255, blue: 213.0 / 255) : Color(uiColor: .systemGray5),
                        in: RoundedRectangle(cornerRadius: 6))
    }

    @MainActor private func clearClaimIdentityCheck() {
        profileStatus = .checking
        pendingCampaign = nil; identityNotReady = false
    }

    @MainActor private func closeCampaignList() {
        campaigns = []; campaignPage = 1; campaignTotal = 0
        clearClaimIdentityCheck()
        retryPage = nil; retryTab = nil
        error = "消费券功能暂未开放，可到「我的券包」查看领取结果。"
    }

    @MainActor private func loadCampaigns(page target: Int) async {
        let principal = nativeTourismPrincipal(store.session?.accessToken)
        let cacheOwner = principal ?? ""
        guard target == 1 || campaignOwner == cacheOwner else { return }
        requestSequence += 1; let sequence = requestSequence
        pendingCampaign = nil
        loading = true; error = nil; retryPage = nil; retryTab = nil
        if target == 1 { campaignOwner = nil; campaigns = []; campaignTotal = 0 }
        else { loadingMore = true }
        defer { if sequence == requestSequence { loading = false; loadingMore = false } }
        do {
            let api = MobileAPI(store: store)
            let access = try await api.get("/api/JHCTIFeatureAccess/GetPublicStatus?featureId=F-OPS-012") as? [String: Any]
            guard sequence == requestSequence else { return }
            guard access?["Status"] as? String == "Open", access?["IsEnabled"] as? Bool == true else {
                closeCampaignList(); return
            }
            let action = principal == nil ? "GetClaimableCampaigns" : "GetMyClaimableCampaigns"
            let result = try await api.get("/api/JHCTICouponClaim/\(action)?page=\(target)&pageSize=\(pageSize)&includeUpcoming=true",
                authenticated: principal != nil, expectedPrincipal: principal,
                timeoutInterval: principal == nil ? 12 : couponClaimTimeout) as? [String: Any]
            guard sequence == requestSequence, principal == nativeTourismPrincipal(store.session?.accessToken) else { return }
            let parsed = try parseNativeCouponPage(result, requestedPage: target,
                previousRows: campaigns, previousTotal: campaignTotal)
            campaigns = target == 1 ? parsed.rows : campaigns + parsed.rows
            campaignOwner = cacheOwner
            campaignPage = target
            campaignTotal = parsed.total
        } catch {
            guard sequence == requestSequence else { return }
            if (error as? MobileAPIError)?.httpStatusCode == 403 {
                closeCampaignList()
            } else {
                if target > 1, let pageError = error as? NativeCouponPageError,
                   pageError == .pageOutOfRange || pageError == .changed {
                    campaigns = []; campaignPage = 1; campaignTotal = 0
                    await loadCampaigns(page: 1)
                    return
                }
                self.error = error.localizedDescription; retryPage = target; retryTab = "claim"
            }
        }
    }

    @MainActor private func loadCoupons(page target: Int) async {
        guard let token = store.session?.accessToken else { coupons = []; couponTotal = 0; loading = false; return }
        requestSequence += 1; let sequence = requestSequence
        loading = true; error = nil; retryPage = nil; retryTab = nil
        if target == 1 { coupons = []; couponTotal = 0 }
        else { loadingMore = true }
        defer { if sequence == requestSequence { loading = false; loadingMore = false } }
        do {
            let filter = status.isEmpty ? "" : "&status=\(status)"
            let result = try await MobileAPI(store: store).get("/api/JHCTICouponClaim/GetMyCouponPage?page=\(target)&pageSize=\(pageSize)\(filter)",
                authenticated: true, timeoutInterval: couponClaimTimeout) as? [String: Any]
            guard sequence == requestSequence, store.session?.accessToken == token else { return }
            let parsed = try parseNativeCouponPage(result, requestedPage: target,
                previousRows: coupons, previousTotal: couponTotal)
            coupons = target == 1 ? parsed.rows : coupons + parsed.rows
            couponPage = target
            couponTotal = parsed.total
        } catch {
            if sequence == requestSequence, store.session?.accessToken == token {
                if target > 1, let pageError = error as? NativeCouponPageError,
                   pageError == .pageOutOfRange || pageError == .changed {
                    coupons = []; couponPage = 1; couponTotal = 0
                    await loadCoupons(page: 1)
                    return
                }
                self.error = "暂时无法加载券包"
                retryPage = target; retryTab = "mine"
            }
        }
    }

    private func parseNativeCouponPage(_ value: [String: Any]?, requestedPage: Int,
        previousRows: [[String: Any]], previousTotal: Int) throws
        -> (rows: [[String: Any]], total: Int) {
        guard let value,
              let rows = (field(value, "Data") ?? field(value, "Items")) as? [[String: Any]],
              let page = field(value, "Page") as? Int,
              let size = field(value, "PageSize") as? Int,
              let pageCount = field(value, "PageCount") as? Int,
              let total = (field(value, "DataCount") ?? field(value, "Total")) as? Int,
              requestedPage > 0, page == requestedPage, size == pageSize, total >= 0,
              pageCount == (total == 0 ? 0 : (total - 1) / pageSize + 1) else {
            throw NativeCouponPageError.invalidResponse
        }
        if requestedPage > max(1, pageCount) { throw NativeCouponPageError.pageOutOfRange }
        let expectedCount = total == 0 ? 0 : min(pageSize, total - (requestedPage - 1) * pageSize)
        if rows.count != expectedCount {
            throw requestedPage > 1 ? NativeCouponPageError.changed : NativeCouponPageError.invalidResponse
        }
        let ids = try rows.map { row -> String in
            if let pascal = row["Id"], let camel = row["id"], String(describing: pascal) != String(describing: camel) {
                throw NativeCouponPageError.invalidResponse
            }
            guard let id = field(row, "Id") as? String, let number = Int64(id), number > 0,
                  String(number) == id else { throw NativeCouponPageError.invalidResponse }
            return id
        }
        if Set(ids).count != ids.count {
            throw requestedPage > 1 ? NativeCouponPageError.changed : NativeCouponPageError.invalidResponse
        }
        if requestedPage > 1 {
            let previousIDs = previousRows.compactMap { field($0, "Id") as? String }
            guard total == previousTotal, previousRows.count == (requestedPage - 1) * pageSize,
                  previousIDs.count == previousRows.count,
                  Set(previousIDs).count == previousIDs.count,
                  Set(previousIDs).isDisjoint(with: ids) else { throw NativeCouponPageError.changed }
        }
        return (rows, total)
    }

    private func couponClaimAttemptPrefix(_ principal: String) -> String { "jhcti.coupon.claim.attempt.v1.\(principal)." }

    private func couponClaimStoragePrincipal(_ principal: String) -> String {
        guard let separator = principal.firstIndex(of: ":") else { return principal }
        let subject = String(principal[..<separator])
        guard let number = Int64(subject), number > 0, String(number) == subject else { return principal }
        return "account:\(subject)"
    }

    private func validStoredClaimRequest(_ value: Any?) -> String? {
        guard let request = value as? String,
              request.range(of: "^[A-Za-z0-9._:-]{16,80}$", options: .regularExpression) != nil else { return nil }
        return request
    }

    private func storedClaimAttempts(principal: String) -> [String: String] {
        let prefix = couponClaimAttemptPrefix(couponClaimStoragePrincipal(principal))
        let legacyPrefix = couponClaimAttemptPrefix(principal)
        let defaults = UserDefaults.standard
        let entries = defaults.dictionaryRepresentation()
        var attempts = [String: String]()
        for (key, value) in entries {
            let matchedPrefix = key.hasPrefix(prefix) ? prefix : legacyPrefix
            guard key.hasPrefix(matchedPrefix), let request = validStoredClaimRequest(value) else { continue }
            let id = String(key.dropFirst(matchedPrefix.count))
            guard let number = Int64(id), number > 0, String(number) == id else { continue }
            if matchedPrefix == prefix {
                attempts[id] = request
            } else if entries[prefix + id] == nil {
                // 旧会话的记录先复制到账号名下，收到确认后再按原号清理。
                defaults.set(request, forKey: prefix + id)
                attempts[id] = request
            }
        }
        return attempts
    }

    private func saveClaimAttempt(principal: String, campaignID: String) -> String? {
        let key = couponClaimAttemptPrefix(couponClaimStoragePrincipal(principal)) + campaignID
        let legacyKey = couponClaimAttemptPrefix(principal) + campaignID
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: key) ?? defaults.object(forKey: legacyKey) ?? "coupon-\(UUID().uuidString)"
        guard let request = validStoredClaimRequest(stored) else { return nil }
        defaults.set(request, forKey: key)
        return defaults.string(forKey: key) == request ? request : nil
    }

    @discardableResult private func clearClaimAttempt(principal: String, campaignID: String, request: String) -> Bool {
        let defaults = UserDefaults.standard
        let keys = Set([couponClaimAttemptPrefix(couponClaimStoragePrincipal(principal)) + campaignID,
                        couponClaimAttemptPrefix(principal) + campaignID])
        let matching = keys.filter { defaults.string(forKey: $0) == request }
        for key in matching { defaults.removeObject(forKey: key) }
        return !matching.isEmpty
    }

    private func matchClaimReceipts(_ response: Any, to attempts: [String: String]) throws -> [String: String] {
        let invalid = MobileAPIError.unavailable("领券回执格式无效。")
        guard let rows = response as? [[String: Any]], rows.count <= attempts.count else { throw invalid }
        var matched = [String: String]()
        var couponIDs = Set<String>()
        for row in rows {
            func read(_ key: String) throws -> String? {
                let alias = key.prefix(1).lowercased() + key.dropFirst()
                if let upper = row[key], let lower = row[alias],
                   !(upper is String && (upper as? String) == (lower as? String)) { throw invalid }
                return (row[key] ?? row[alias]) as? String
            }
            guard let couponID = try read("Id"), let value = Int64(couponID), value > 0, String(value) == couponID,
                  couponIDs.insert(couponID).inserted, let campaignID = try read("CampaignId"), matched[campaignID] == nil,
                  let requestID = try read("RequestId"), attempts[campaignID] == requestID else { throw invalid }
            matched[campaignID] = requestID
        }
        return matched
    }

    @MainActor private func checkClaimReceipts() async {
        guard tab == "mine", !Task.isCancelled, let token = store.session?.accessToken else { return }
        let api = MobileAPI(store: store)
        let principal = api.nativeTourismPrincipal(token)
        let owner = couponClaimStoragePrincipal(principal)
        let active = { !Task.isCancelled && store.session?.accessToken == token && tab == "mine" && scenePhase == .active }
        guard !storedClaimAttempts(principal: principal).isEmpty else { return }
        while active() {
            if let retryAt = Self.receiptChecks[owner]?.retryAt, retryAt > .now {
                do { try await Task.sleep(until: retryAt, clock: .continuous) }
                catch { return }
            }
            let previous = Self.receiptChecks[owner]
            let now = ContinuousClock.now
            guard active(), now >= (previous?.retryAt ?? now) else { return }
            let attempts = storedClaimAttempts(principal: principal)
            let campaignIDs = attempts.keys.sorted()
            let offset = campaignIDs.firstIndex { $0 > (previous?.cursor ?? "") } ?? 0
            let batchIDs = campaignIDs.dropFirst(offset).prefix(pageSize)
            guard let lastID = batchIDs.last else { return }
            let batch = Dictionary(uniqueKeysWithValues: batchIDs.compactMap { id in
                attempts[id].map { (id, $0) }
            })
            Self.receiptChecks[owner] = (now.advanced(by: Self.receiptInterval), previous?.cursor ?? "")
            do {
                let body = batch.map { ["CampaignId": $0.key, "RequestId": $0.value] }
                let response = try await api.postJSON("/api/JHCTICouponClaim/GetMyClaimReceipts", body: body,
                    authenticated: true, expectedPrincipal: principal, requireExplicitResponse: true,
                    timeoutInterval: couponClaimTimeout)
                guard active() else { return }
                let matched = try matchClaimReceipts(response, to: batch)
                let recovered = matched.filter { id, request in
                    clearClaimAttempt(principal: principal, campaignID: id, request: request)
                }
                Self.receiptChecks[owner]?.cursor = lastID
                if !recovered.isEmpty {
                    status = ""; revision += 1
                }
                if offset + batchIDs.count == campaignIDs.count { return }
            } catch {
                guard active() else { return }
                if case let MobileAPIError.rejected(statusCode, _, retryAfter) = error, statusCode == 429 {
                    let interval = max(Self.receiptInterval, .seconds(retryAfter ?? 0))
                    Self.receiptChecks[owner]?.retryAt = .now.advanced(by: interval)
                }
                return
            }
        }
    }

    @MainActor private func prepareClaim(_ campaign: [String: Any], owner: String) async {
        if let start = nativeBusinessTimestamp(field(campaign, "StartsAt")), start > Date() { return }
        guard tab == "claim", !loading, !loadingMore, profileStatus == .ready,
              pendingCampaign == nil, !identityNotReady else { return }
        guard let token = store.session?.accessToken else { onLogin(); return }
        guard nativeTourismPrincipal(token) == owner, campaignOwner == owner else { return }
        let id = display(campaign["Id"]) ?? ""
        guard Int64(id).map({ $0 > 0 }) == true, claimingID.isEmpty else { return }
        pendingCampaign = (campaign, token, requestSequence)
    }

    @MainActor private func checkProfile(token: String) async {
        func isCurrentCheck() -> Bool { !Task.isCancelled && profileCheckToken == token }
        do {
            let profile = try await MobileAPI(store: store).get("/api/JHCTITourismAuth/GetMyTicketIdentityProfile", authenticated: true) as? [String: Any]
            guard isCurrentCheck() else { return }
            guard nativeTicketIdentityProfileValid(profile) else {
                throw MobileAPIError.unavailable("实名资料状态格式异常，请重新读取。")
            }
            if profile?["HasProfile"] as? Bool == true, profile?["IsPhoneVerified"] as? Bool == true,
               profile?["IsIdentityDataReadable"] as? Bool == false {
                profileStatus = .failed
                return
            }
            if nativeTicketIdentityBookingEligible(profile) {
                profileStatus = .ready
            } else {
                profileStatus = .missing
                identityNotReady = true
            }
        } catch { if isCurrentCheck() { profileStatus = .failed } }
    }

    @MainActor private func submitClaim(_ campaign: [String: Any], expectedToken token: String, sequence: Int) async {
        guard tab == "claim", !loading, !loadingMore,
              store.session?.accessToken == token, sequence == requestSequence else { return }
        let id = display(field(campaign, "Id")) ?? ""
        guard Int64(id).map({ $0 > 0 }) == true, claimingID.isEmpty,
              campaigns.contains(where: { display(field($0, "Id")) == id }) else { return }
        let principal = MobileAPI(store: store).nativeTourismPrincipal(token)
        guard let requestID = saveClaimAttempt(principal: principal, campaignID: id) else {
            claimFeedback = .rejected
            return
        }
        claimingID = id; error = nil; notice = nil; claimFeedback = nil
        defer { if store.session?.accessToken == token, claimingID == id { claimingID = "" } }
        do {
            let api = MobileAPI(store: store)
            let sendClaim = {
                let receipt = try await api.post("/api/JHCTICouponClaim/Claim", body: [
                    "CampaignId": id, "RequestId": requestID, "IdentityConsent": true
                ], authenticated: true, expectedPrincipal: principal, timeoutInterval: couponClaimTimeout,
                   requireExplicitResponse: true) as? [String: Any]
                let returnedCampaignID = receipt?["CampaignId"] ?? receipt?["campaignId"]
                let campaignMatches = returnedCampaignID == nil || returnedCampaignID as? String == id
                let campaignAliasesMatch = receipt?["CampaignId"] == nil || receipt?["campaignId"] == nil
                    || (receipt?["CampaignId"] as? String) == (receipt?["campaignId"] as? String)
                let idAliasesMatch = receipt?["Id"] == nil || receipt?["id"] == nil
                    || (receipt?["Id"] as? String) == (receipt?["id"] as? String)
                let typeAliasesMatch = receipt?["CampaignType"] == nil || receipt?["campaignType"] == nil
                    || (receipt?["CampaignType"] as? String) == (receipt?["campaignType"] as? String)
                guard let claimID = (receipt?["Id"] ?? receipt?["id"]) as? String,
                      let number = Int64(claimID), number > 0, String(number) == claimID,
                      (receipt?["CampaignType"] ?? receipt?["campaignType"]) as? String == "Platform",
                      campaignMatches, campaignAliasesMatch, idAliasesMatch, typeAliasesMatch else {
                    throw MobileAPIError.transient(message: "领券结果未确认，请稍后查询。", retryAfterSeconds: nil)
                }
            }
            do {
                try await sendClaim()
            } catch {
                guard let delay = couponClaimRetryDelay(for: error), store.session?.accessToken == token else { throw error }
                notice = "正在确认领券结果，请稍等…"
                try await Task.sleep(for: .milliseconds(delay))
                guard store.session?.accessToken == token else { throw MobileAPIError.unavailable("登录账号已变化，请重新操作") }
                try await sendClaim()
            }
            guard store.session?.accessToken == token else { return }
            clearClaimAttempt(principal: principal, campaignID: id, request: requestID)
            notice = "领取成功，已放入我的消费券。"
            status = ""
            tab = "mine"
        } catch {
            guard store.session?.accessToken == token, !Task.isCancelled else { return }
            notice = nil
            if (error as? MobileAPIError)?.httpStatusCode == 403, error.localizedDescription == "功能待开放" {
                if tab == "claim" {
                    requestSequence += 1
                    loading = false; loadingMore = false
                    closeCampaignList()
                }
            } else if error.localizedDescription == "已达到该活动每人领取上限" {
                if let index = campaigns.firstIndex(where: { display(field($0, "Id")) == id }) {
                    var campaign = campaigns.remove(at: index)
                    campaign["MyClaimLimitReached"] = true
                    campaigns.append(campaign)
                }
                claimFeedback = .limitReached
            } else if (error as? MobileAPIError)?.httpStatusCode == 409 {
                claimFeedback = .activeHolding
            } else if couponClaimRetryDelay(for: error) != nil {
                claimFeedback = .uncertain
            } else {
                claimFeedback = .rejected
            }
        }
    }

    private func couponClaimRetryDelay(for error: Error) -> Int? {
        switch error {
        case let MobileAPIError.transient(_, retryAfterSeconds):
            return min(60, max(0, retryAfterSeconds ?? 0)) * 1000 + Int.random(in: 250...1000)
        case let MobileAPIError.rejected(statusCode, _, retryAfterSeconds) where statusCode == 408 || statusCode == 429 || statusCode >= 500:
            return min(60, max(0, retryAfterSeconds ?? 0)) * 1000 + Int.random(in: 250...1000)
        default:
            return nil
        }
    }

    private func openCouponSheet(_ coupon: [String: Any]) {
        guard store.session?.accessToken != nil else { onLogin(); return }
        closeCouponSheet()
        qrTitle = "平台消费券 · \(display(field(coupon, "CampaignName")) ?? "未命名券")"
        scanStatus = display(field(coupon, "Status")) ?? ""
        qrCoupon = coupon
    }

    private func closeCouponSheet() {
        qrImage = nil
        qrCoupon = nil
        qrIssuedAt = .distantPast
        scanStatus = ""
        checkoutOrder = nil
        checkoutError = nil
        checkoutActionError = nil
        checkoutRevision += 1
        awaitingCheckoutId = nil
        confirmNewCode = false
        replaceScannedCode = false
    }

    @MainActor private func watchCouponCheckout() async {
        guard let coupon = qrCoupon, let id = field(coupon, "Id") as? String,
              Int64(id).map({ $0 > 0 }) == true, let token = store.session?.accessToken else { return }
        let api = MobileAPI(store: store)
        let principal = api.nativeTourismPrincipal(token)
        let openedOrder = field(coupon, "CheckoutOrderId") as? String
        let checkout = openedOrder != nil || field(coupon, "RequiresCheckout") as? Bool == true
        let watch = NativeCouponCheckoutWatch()
        checkoutWatch = watch
        var connection: Task<Void, Never>?
        var legacy = !checkout
        defer {
            connection?.cancel()
            if checkoutWatch === watch { checkoutWatch = nil }
        }
        while !Task.isCancelled && store.session?.accessToken == token {
            var delay = 2500
            var stateDeadline: Date?
            if !checkoutBusy {
                let revision = checkoutRevision
                do {
                    let startedAt = Date()
                    var snapshot: [String: Any]?
                    if !legacy {
                        do {
                            guard let value = try await api.get("/api/JHCTICouponClaim/GetMyCheckoutState?couponClaimId=\(id)",
                                authenticated: true, expectedPrincipal: principal, requireExplicitResponse: true) as? [String: Any] else {
                                throw MobileAPIError.unavailable("现场状态回执无效")
                            }
                            snapshot = value
                        } catch let failure as MobileAPIError where [404, 405].contains(failure.httpStatusCode ?? 0) {
                            legacy = true
                        }
                    }
                    let state: String?
                    if let snapshot {
                        state = field(snapshot, "ScanStatus") as? String
                    } else {
                        state = try await api.get("/api/JHCTICouponClaim/GetMyCouponScanStatus?couponClaimId=\(id)",
                            authenticated: true, expectedPrincipal: principal) as? String
                    }
                    try Task.checkCancellation()
                    guard !checkoutBusy, checkoutRevision == revision, store.session?.accessToken == token else { continue }
                    if let snapshot, field(snapshot, "RealtimeEnabled") as? Bool == true {
                        if connection == nil {
                            connection = Task { await watch.connect(baseURL: api.baseURL, claimID: id, token: token) }
                        }
                    } else {
                        connection?.cancel()
                        connection = nil
                    }
                    if let snapshot, let remaining = field(snapshot, "ScanStateRemainingMs") as? Double, remaining >= 0 {
                        stateDeadline = startedAt.addingTimeInterval(remaining / 1000)
                    }
                    scanStatus = state ?? ""
                    if scanStatus != "Available" { qrImage = nil }
                    if !checkout && (scanStatus == "Redeemed" || scanStatus == "Expired") {
                        checkoutError = nil
                        await loadCoupons(page: 1)
                        return
                    }
                    if checkout && (["Reserved", "Redeemed"].contains(scanStatus) || checkoutOrder != nil || openedOrder != nil) {
                        let orderId = checkoutOrder?["Id"] as? String ?? openedOrder
                        let suffix = orderId.flatMap { value in Int64(value).map { "&redemptionId=\($0)" } } ?? ""
                        let result = try await api.get("/api/JHCTICouponClaim/GetMyCheckout?couponClaimId=\(id)&nativeApp=true\(suffix)",
                            authenticated: true, expectedPrincipal: principal) as? [String: Any]
                        try Task.checkCancellation()
                        guard store.session?.accessToken == token else { return }
                        guard !checkoutBusy, checkoutRevision == revision else { continue }
                        if let result, result["CouponClaimId"] as? String == id,
                           let resultId = result["Id"] as? String, Int64(resultId).map({ $0 > 0 }) == true,
                           result["OrderReference"] as? String == "HC\(resultId)", orderId == nil || resultId == orderId {
                            let previous = checkoutOrder?["Status"] as? String
                            checkoutOrder = result
                            awaitingCheckoutId = nil
                            if result["Status"] as? String != "PendingPayment" { checkoutActionError = nil }
                            if previous != result["Status"] as? String, result["Status"] as? String != "PendingPayment" {
                                await loadCoupons(page: 1)
                            }
                            if result["Status"] as? String == "PendingPayment" {
                                if let expiry = nativeBusinessTimestamp(result["PaymentExpiresAt"]), expiry > Date() {
                                    stateDeadline = expiry
                                }
                            } else {
                                guard result["Status"] as? String == "Redeemed", nativeBusinessTimestamp(result["RefundRequestedAt"]) != nil else { return }
                                delay = 15_000
                            }
                        } else {
                            throw MobileAPIError.unavailable("现场订单回执待核对，请确认订单状态后再操作。")
                        }
                    }
                    guard !checkoutBusy, checkoutRevision == revision else { continue }
                    let replace = replaceScannedCode && scanStatus == "Scanned"
                    replaceScannedCode = false
                    if checkoutOrder == nil && (replace || scanStatus == "ScanExpired"
                        || (scanStatus == "Available" && Date().timeIntervalSince(qrIssuedAt) >= 90)) {
                        let issued = Date()
                        let prefix = "data:image/png;base64,"
                        let suffix = replace ? "&replaceScannedCode=true" : ""
                        guard let value = try await api.get("/api/JHCTICouponClaim/GetMyCouponQr?couponClaimId=\(id)\(suffix)",
                            authenticated: true, expectedPrincipal: principal) as? String,
                              value.hasPrefix(prefix), let image = Data(base64Encoded: String(value.dropFirst(prefix.count))) else {
                            throw MobileAPIError.unavailable("消费券二维码回执无效")
                        }
                        try Task.checkCancellation()
                        guard store.session?.accessToken == token else { return }
                        guard checkoutRevision == revision else { continue }
                        guard UIImage(data: image) != nil else {
                            throw MobileAPIError.unavailable("消费券二维码图片无效")
                        }
                        qrImage = image
                        qrIssuedAt = issued
                        scanStatus = "Available"
                        stateDeadline = nil
                    }
                    checkoutError = nil
                } catch is CancellationError { return }
                catch {
                    delay = 5000
                    if !Task.isCancelled, checkoutRevision == revision { checkoutError = error.localizedDescription }
                }
            }
            if watch.ready && checkoutError == nil && !checkoutBusy && awaitingCheckoutId == nil {
                let qrRefresh = scanStatus == "Available" ? qrIssuedAt.addingTimeInterval(90) : nil
                let next = [qrRefresh, stateDeadline].compactMap { $0 }.min()
                await watch.wait(until: next)
            } else {
                await watch.wait(until: Date().addingTimeInterval(Double(delay) / 1000))
            }
        }
    }

    @ViewBuilder private func couponCheckoutContent(_ order: [String: Any]) -> some View {
        let state = order["Status"] as? String ?? ""
        let methods = (order["PaymentMethods"] as? [[String: String]] ?? [])
            .filter { $0["Provider"] != "wechat" || NativeCouponWeChatPayment.isAvailable }
        let pending = state == "PendingPayment"
        let confirming = awaitingCheckoutId == order["Id"] as? String || order["PaymentClosePending"] as? Bool == true
            || order["PaymentPreparationPending"] as? Bool == true
        let amountLabel = ["PendingPayment": "应付金额", "Redeemed": "实付金额", "Closed": "原应付金额", "Reversed": "原实付金额"][state] ?? "订单金额"
        let refundPending = state == "Redeemed" && nativeBusinessTimestamp(order["RefundRequestedAt"]) != nil
        let status = pending ? (confirming ? "支付结果确认中" : "待支付") : refundPending ? "退款待确认"
            : ["Redeemed": "已支付，消费券已核销", "Closed": "订单已关闭", "Reversed": "已退款"][state] ?? state
        VStack(alignment: .leading, spacing: 14) {
            Text(display(field(order, "StoreName")) ?? display(field(order, "MerchantName")) ?? "现场订单")
                .font(.subheadline).foregroundStyle(Brand.muted)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(amountLabel).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(status).font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Brand.primary.opacity(0.12), in: Capsule())
                }
                Text(checkoutMoney(order["PayableAmount"]))
                    .font(.largeTitle.bold()).monospacedDigit()
                Divider()
                checkoutAmount("消费金额", order["ActualAmount"])
                checkoutAmount("消费券抵扣", order["DiscountAmount"], prefix: "−¥")
            }
            .padding(16).foregroundStyle(Brand.ink)
            .background(Brand.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            if pending {
                if nativeBusinessTimestamp(order["PaymentExpiresAt"]) != nil {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("订单有效至 \(dateText(order["PaymentExpiresAt"]))", systemImage: "clock").fontWeight(.semibold)
                        Text("到期未付，关单后可在「我的券包」查看。")
                    }
                    .font(.footnote).foregroundStyle(Brand.muted)
                }
                Divider()
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        if let reference = display(field(order, "OrderReference")) { CopyOrderNumber(reference, prefix: "现场订单号 ") }
                        if let qrCoupon { couponTerms(qrCoupon) }
                    }.font(.footnote).foregroundStyle(Brand.muted).padding(.top, 8)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("订单与用券详情").fontWeight(.semibold)
                        if let qrCoupon, let name = display(field(qrCoupon, "CampaignName")) {
                            Text(name).font(.caption).foregroundStyle(Brand.muted)
                        }
                    }.foregroundStyle(Brand.ink).frame(minHeight: 36)
                }.tint(Brand.primary).id(order["Id"] as? String)
                Divider()
                couponCheckoutFeedback(noPaymentMethods: !confirming && methods.isEmpty)
                if !confirming {
                    ForEach(methods, id: \.self) { method in
                        if let provider = method["Provider"], let scene = method["Scene"] {
                            Button {
                                Task { await submitCouponCheckout(order, provider: provider, scene: scene) }
                            } label: {
                                Text("\(provider == "wechat" ? "微信支付" : "支付宝") \(checkoutMoney(order["PayableAmount"]))")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }.buttonStyle(.borderedProminent).tint(Brand.primary).disabled(checkoutBusy
                                || (nativeBusinessTimestamp(order["PaymentStartDeadline"] ?? order["PaymentExpiresAt"]) ?? .distantPast) <= Date())
                        }
                    }
                }
                Button(role: .destructive) { Task { await submitCouponCheckout(order) } } label: {
                    Text("取消订单").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.plain).foregroundStyle(.red)
                    .disabled(checkoutBusy || awaitingCheckoutId != nil || order["PaymentClosePending"] as? Bool == true)
            } else if state == "Redeemed" || state == "Reversed" {
                VStack(alignment: .leading, spacing: 5) {
                    CopyOrderNumber(order["OrderReference"] as? String ?? "", prefix: "现场订单号 ")
                    if nativeBusinessTimestamp(order["RedeemedAt"]) != nil { Text("付款时间 \(dateText(order["RedeemedAt"]))") }
                    if state == "Reversed", nativeBusinessTimestamp(order["ReversedAt"]) != nil {
                        Text("退款完成 \(dateText(order["ReversedAt"]))")
                    } else if refundPending { Text("退款申请 \(dateText(order["RefundRequestedAt"]))") }
                }.font(.subheadline).foregroundStyle(Brand.muted)
            } else if state == "Closed" {
                Text("仍有效的券已回到「我的券包 → 可使用」。已到期的券可在「已过期」查看。")
                    .font(.footnote).foregroundStyle(Brand.muted)
            }
        }
    }

    private func couponTerms(_ coupon: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("最高可抵 ¥\(display(field(coupon, "CouponAmount")) ?? "待确认")")
                .font(.title3.weight(.semibold)).foregroundStyle(Brand.primary)
            Text(minimumText(field(coupon, "MinimumSpend"))).font(.subheadline).foregroundStyle(Brand.ink)
            Text("有效期至 \(dateText(field(coupon, "ValidUntil")))").font(.footnote).foregroundStyle(Brand.ink)
            Text("领取时间 \(dateText(field(coupon, "ClaimedAt")))").font(.footnote).foregroundStyle(Brand.muted)
        }
    }

    @ViewBuilder private func couponCheckoutFeedback(noPaymentMethods: Bool = false) -> some View {
        if let message = checkoutActionError ?? checkoutError
            ?? (noPaymentMethods ? "当前 App 暂无可用支付方式。可继续查询或取消订单。" : nil) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func checkoutAmount(_ label: String, _ value: Any?, prefix: String = "¥") -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.subheadline).foregroundStyle(Brand.muted)
            Spacer()
            Text(checkoutMoney(value, prefix: prefix)).font(.subheadline.bold()).monospacedDigit()
                .foregroundStyle(prefix == "¥" ? Brand.ink : Brand.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func checkoutMoney(_ value: Any?, prefix: String = "¥") -> String {
        couponMoney(value).map { prefix + $0.formatted(.number.precision(.fractionLength(2))) } ?? "—"
    }

    @MainActor private func submitCouponCheckout(_ order: [String: Any], provider: String? = nil, scene: String? = nil) async {
        guard !checkoutBusy, let id = order["Id"] as? String, let claimId = order["CouponClaimId"] as? String,
              let token = store.session?.accessToken else { return }
        checkoutBusy = true
        checkoutRevision += 1
        checkoutError = nil
        checkoutActionError = nil
        defer { checkoutBusy = false; checkoutWatch?.refresh() }
        do {
            let api = MobileAPI(store: store)
            let action = provider == nil ? "CloseMyCheckout" : "PayMyCheckout"
            var body = ["RedemptionId": id]
            if let provider, let scene { body["Provider"] = provider; body["Scene"] = scene }
            guard let result = try await api.postJSON("/api/JHCTICouponClaim/\(action)", body: body,
                authenticated: true, expectedPrincipal: api.nativeTourismPrincipal(token), requireExplicitResponse: true) as? [String: Any],
                store.session?.accessToken == token, result["Id"] as? String == id, result["CouponClaimId"] as? String == claimId,
                result["OrderReference"] as? String == "HC\(id)",
                let payable = couponMoney(order["PayableAmount"]), couponMoney(result["PayableAmount"]) == payable else {
                throw MobileAPIError.unavailable("现场订单回执待确认")
            }
            if result["Status"] as? String != "PendingPayment" { checkoutOrder = result; await loadCoupons(page: 1); return }
            guard let provider else { return }
            guard scenePhase == .active, result["PaymentEntryOpen"] as? Bool == true,
                  result["PaymentProvider"] as? String == provider, result["PaymentScene"] as? String == scene,
                  let expiry = nativeBusinessTimestamp(result["PaymentExpiresAt"]), expiry > Date(),
                  let payload = result["ClientPayload"] as? [String: String] else {
                throw MobileAPIError.unavailable("支付凭据待确认，请查询原订单")
            }
            if provider == "alipay", let raw = payload["approvalUrl"], let url = URL(string: raw),
               url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
                awaitingCheckoutId = id
                openURL(url) { accepted in
                    guard !accepted, store.session?.accessToken == token, checkoutOrder?["Id"] as? String == id else { return }
                    awaitingCheckoutId = nil
                    checkoutActionError = "收款失败，未能打开支付宝。请核对原订单后重试。"
                }
            } else if provider == "wechat" {
                try NativeCouponWeChatPayment.open(payload)
                awaitingCheckoutId = id
            } else {
                throw MobileAPIError.unavailable("支付跳转地址无效，请查询原订单")
            }
        } catch {
            guard store.session?.accessToken == token else { return }
            checkoutActionError = provider == nil ? error.localizedDescription : "收款失败。\(error.localizedDescription)"
        }
    }

    private func display(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return String(describing: value)
    }
    private func field(_ item: [String: Any], _ key: String) -> Any? {
        item[key] ?? item[key.prefix(1).lowercased() + String(key.dropFirst())]
    }
    private func integer(_ value: Any?) -> Int { (value as? Int) ?? Int(display(value) ?? "") ?? 0 }
    private func couponMoney(_ value: Any?) -> Decimal? {
        guard let text = display(value), let amount = Decimal(string: text), amount >= 0,
              amount <= Decimal(string: "999999999999.99")! else { return nil }
        var source = amount; var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 2, .plain)
        return rounded == amount ? amount : nil
    }
    private func moneyText(_ value: Decimal) -> String {
        let text = NSDecimalNumber(decimal: value).stringValue
        return text.hasSuffix(".00") ? String(text.dropLast(3)) : text.hasSuffix("0") && text.contains(".") ? String(text.dropLast()) : text
    }
    private func minimumText(_ value: Any?) -> String {
        guard let amount = couponMoney(value) else { return "门槛待确认" }
        return amount > 0 ? "满\(moneyText(amount))元可用" : "无门槛"
    }
    private static let previewBlue = Color(red: 0.02, green: 0.37, blue: 0.64)
    private static let campaignTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private func dateText(_ value: Any?) -> String {
        (display(value) ?? "時間未提供").replacingOccurrences(of: "T", with: " ").prefix(16).description
    }
    private func couponType(_ type: String) -> String {
        ["Platform": "平台消费券", "Merchant": "商户优惠券", "District": "政府消费券"][type] ?? "券类型待确认"
    }

    private func ticketPattern(ink: Color) -> some View {
        Canvas { context, size in
            let x = size.width
            var seam = Path()
            seam.move(to: CGPoint(x: x, y: 0))
            seam.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(seam, with: .color(ink.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for y in [CGFloat.zero, size.height] {
                context.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)), with: .color(Color(uiColor: .systemGroupedBackground)))
            }
            for offset in [5, 8, 11] {
                let y = size.height - CGFloat(offset)
                var wave = Path()
                wave.move(to: CGPoint(x: 0, y: y))
                wave.addCurve(to: CGPoint(x: x * 0.82, y: y + 6), control1: CGPoint(x: x * 0.3, y: y - 15), control2: CGPoint(x: x * 0.45, y: y + 12))
                context.stroke(wave, with: .color(ink.opacity(0.18)), lineWidth: 0.7)
            }
        }.allowsHitTesting(false)
    }
}

@MainActor
private final class NativeCouponCheckoutWatch {
    private let signals = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private(set) var ready = false

    func refresh() { signals.continuation.yield(()) }

    func wait(until deadline: Date?) async {
        let timer = deadline.map { deadline in
            Task {
                try await Task.sleep(for: .seconds(max(0.25, deadline.timeIntervalSinceNow)))
                refresh()
            }
        }
        defer { timer?.cancel() }
        var iterator = signals.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func connect(baseURL: URL, claimID: String, token: String) async {
        guard baseURL.scheme == "https",
              let endpoint = URL(string: "/Hub/CouponCheckout", relativeTo: baseURL),
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true) else { return }
        components.scheme = "wss"
        components.queryItems = [URLQueryItem(name: "couponClaimId", value: claimID)]
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let delays = [2, 5, 10, 30]
        var failures = 0
        while !Task.isCancelled {
            let socket = URLSession.shared.webSocketTask(with: request)
            socket.resume()
            do {
                try await withTaskCancellationHandler {
                    guard try await read(socket, timeout: 3) == "ready" else { return }
                    ready = true
                    failures = 0
                    refresh()
                    while !Task.isCancelled {
                        switch try await read(socket, timeout: 25) {
                        case "changed": refresh()
                        case "heartbeat": break
                        default: return
                        }
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            } catch {
                // 连接断开或心跳超时后由同一套查单流程接管。
            }
            socket.cancel(with: .goingAway, reason: nil)
            if ready {
                ready = false
                refresh()
            }
            try? await Task.sleep(for: .seconds(delays[failures]))
            failures = min(failures + 1, delays.count - 1)
        }
    }

    private func read(_ socket: URLSessionWebSocketTask, timeout: Int) async throws -> String? {
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { timer.cancel() }
        guard case let .string(message) = try await socket.receive(),
              let body = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any] else { return nil }
        return body["type"] as? String
    }
}
