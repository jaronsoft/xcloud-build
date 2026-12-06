import SwiftUI
import CoreFoundation
import AVFoundation
import AVKit
import Combine
import VisionKit
import MapKit
import CoreLocation
import CryptoKit
import PhotosUI
import CoreTransferable
import ImageIO
import UIKit
import WebKit
import UniformTypeIdentifiers

struct ProfileView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject var store: SessionStore
    let couponCenterRequested: Bool
    let onCouponCenterRequestHandled: () -> Void
    private let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    @StateObject private var profileRuntime: NativeProfileSummaryRuntime
    @State private var aboutOpen = false
    @State var authOpen = false
    @State private var allServicesOpen = false
    @State private var activityRegistrationsOpen = false
    @State private var activityVerificationOpen = false
    @State private var ticketVerificationOpen = false
    @State private var couponVerificationOpen = false
    @State private var favoritesOpen = false
    @State private var memberLedgerOpen = false
    @State private var productReviewsOpen = false
    @State private var commerceOrdersOpen = false
    @State private var ticketOrdersOpen = false
    @State private var couponsOpen = false
    @State private var couponTab = "claim"
    @State private var returnToCouponsAfterLogin = false
    @State private var returnToIdentityAfterLogin = false
    @State private var diningPackageOrdersOpen = false
    @State private var supportTicketsOpen = false
    @State private var merchantOnboardingOpen = false
    @State private var bookingOrdersOpen = false
    @State private var bookingOrdersKind = "hotel"
    @State private var identityConsentOpen = false
    @State private var accountCancellationOpen = false
    @State private var accountCancellationWarningOpen = false
    @State private var accountCancellationPrincipal: String?
    @State private var cartOpen = false
    @State private var addressBookOpen = false
    @State private var merchantWorkbenchOpen = false
    @State private var restaurantWorkbenchOpen = false
    @State private var serviceNotice: String?
    @State var phone = ""
    @State var password = ""
    @State var smsCode = ""
    @State var captchaAnswer = ""
    @State var captchaKey = ""
    @State var captchaImage: Data?
    @State var smsMode = false
    @State var recoveryMode = false
    @State var smsEnabled = false
    @State var memberRegistrationEnabled = false
    @State var recoveryEnabled = false
    @State var recoveryPassword = ""
    @State var recoveryPasswordConfirm = ""
    @State var countdown = 0
    @State var countdownGeneration = 0
    @State var authRequestGeneration = 0
    @State var captchaRequestGeneration = 0
    @State var agreements: [AgreementContent] = []
    @State private var shownAgreement: AgreementContent?
    @State private var agreementRecordsOwner: String?
    @State var error: String?
    @State var busy = false
    @State var sendingPhoneCode = false
    @State private var loggingOut = false
    @State var loginEnabled = false
    @State var loginStatusLoading = true
    @State var loginStatusUnavailable = false
    @State private var loginStatusRevision = 0
    @State private var cacheBytes = 0
    @State private var cacheManagementOpen = false
    @State private var clearImageCacheSelected = true
    @State private var clearDataCacheSelected = true
    @State private var clearOtherCacheSelected = true

    init(store: SessionStore, couponCenterRequested: Bool, onCouponCenterRequestHandled: @escaping () -> Void) {
        self.store = store
        self.couponCenterRequested = couponCenterRequested
        self.onCouponCenterRequestHandled = onCouponCenterRequestHandled
        _profileRuntime = StateObject(wrappedValue: NativeProfileSummaryRuntime(store: store))
    }

    private var displayName: String {
        let name = profileRuntime.tourismProfile?["PendingDisplayName"] as? String ?? profileRuntime.tourismProfile?["DisplayName"] as? String ?? ""
        return name.isEmpty ? (store.session?.userName.isEmpty == false ? store.session!.userName : "欢迎来到悦行江都") : name
    }

    private var avatarURL: URL? {
        let path = profileRuntime.tourismProfile?["PendingAvatarUrl"] as? String ?? profileRuntime.tourismProfile?["AvatarUrl"] as? String
        return MobileAPI(store: store).mediaURL(path)
    }

    private var profileSubtitle: String? {
        guard store.session != nil else { return nil }
        if let path = profileRuntime.tourismProfile?["PendingAvatarUrl"] as? String, !path.isEmpty { return "头像审核中" }
        return profileRuntime.tourismProfile?["ProfileReviewStatus"] as? String == "Pending"
            ? "资料审核中；审核通过后对外生效" : nil
    }

    private var termsAgreement: AgreementContent? {
        agreements.first(where: { $0.kind == "Terms" })
    }

    private var privacyAgreement: AgreementContent? {
        agreements.first(where: { $0.kind == "Privacy" })
    }

    private var loginAvailable: Bool {
        loginEnabled || smsEnabled || recoveryEnabled
    }

    private func openWorkAccess(_ title: String) {
        switch title {
        case "商户工作台": merchantWorkbenchOpen = true
        case "餐饮工作台": restaurantWorkbenchOpen = true
        case "活动现场签到": activityVerificationOpen = true
        case "门票核销": ticketVerificationOpen = true
        case "平台消费券核销": couponVerificationOpen = true
        default: serviceNotice = title + "原生工作台正在完善"
        }
    }

    private func clearAccountAuthSecrets() {
        authRequestGeneration &+= 1
        captchaRequestGeneration &+= 1
        countdownGeneration &+= 1
        phone = ""; password = ""; smsCode = ""; captchaAnswer = ""; captchaKey = ""
        captchaImage = nil; recoveryPassword = ""; recoveryPasswordConfirm = ""
        smsMode = false; recoveryMode = false; countdown = 0; sendingPhoneCode = false
        shownAgreement = nil; error = nil
    }

    private func openAccountService(_ name: String) {
        allServicesOpen = false
        switch name {
        case "我的活动报名":
            if store.session == nil { serviceNotice = "请先登录文旅账号，再查看活动报名记录。" }
            else { activityRegistrationsOpen = true }
        case "我的收藏":
            if store.session == nil { serviceNotice = "请先登录文旅账号，再查看个人收藏。" }
            else { favoritesOpen = true }
        case "积分与成长值":
            if store.session == nil { serviceNotice = "请先登录文旅账号，再查看积分与成长值。" }
            else { memberLedgerOpen = true }
        case "我的商品评价":
            if store.session == nil { serviceNotice = "请先登录文旅账号，再查看商品评价。" }
            else { productReviewsOpen = true }
        case "门票核销":
            if store.session == nil { serviceNotice = "请先登录已获授权的文旅工作人员账号，再使用门票核销。" }
            else { ticketVerificationOpen = true }
        case "我的消费券": couponTab = "mine"; couponsOpen = true
        default: serviceNotice = name + "原生页面正在完善"
        }
    }

    private func openHelpService(_ name: String) {
        allServicesOpen = false
        switch name {
        case "客服与反馈":
            guard store.session != nil else { serviceNotice = "请先登录文旅账号，再提交问题或查看处理进度。"; return }
            supportTicketsOpen = true
        case "商户入驻":
            guard store.session != nil else { serviceNotice = "请先登录文旅账号，再提交商户入驻申请。"; return }
            merchantOnboardingOpen = true
        default: serviceNotice = name + "原生页面正在完善"
        }
    }

    var body: some View {
        NavigationStack {
            if aboutOpen {
                NativeProfileAboutView(store: store, currentVersion: currentVersion) { aboutOpen = false }
            } else if !authOpen {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("个人中心").font(.system(size: NativeTypography.size(24), weight: .bold, design: .serif))
                            .foregroundStyle(Brand.ink)
                            .padding(.bottom, 2)
                        NativeProfileIdentitySection(
                            displayName: displayName,
                            avatarURL: avatarURL,
                            subtitle: profileSubtitle,
                            isAuthenticated: store.session != nil,
                            memberLevel: profileRuntime.memberLevel,
                            workAccess: profileRuntime.workAccess,
                            onOpenProfile: { if store.session != nil && !loggingOut { authOpen = true } }
                        )
                        if store.session == nil {
                        VStack(alignment: .leading, spacing: 9) {
                            NativeProfileCategoryHeading(title: "文旅账号", icon: "person.crop.circle")
                            if loginStatusLoading {
                                ProgressView("正在读取登录服务状态…").font(.caption)
                            } else if loginStatusUnavailable {
                                Button("登录服务状态暂时无法确认，点此重试") { loginStatusRevision += 1 }
                                    .font(.caption)
                            } else if loginAvailable {
                                Text("登录后同步个人收藏、票券和行程信息。").font(.caption).foregroundStyle(Brand.muted)
                            }
                            Button { authOpen = true } label: {
                                Text("注册或登录")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(loginAvailable ? Brand.primary : Brand.muted, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .disabled(loginStatusLoading || !loginAvailable)
                            .buttonStyle(.plain)
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white, in: RoundedRectangle(cornerRadius: 11))
                        }
                        if let profileError = profileRuntime.error, store.session != nil {
                            Button("账号资料读取失败，点此重试：\(profileError)") { Task { await profileRuntime.load() } }
                                .font(.system(size: 14)).foregroundStyle(Brand.primary)
                        }
                        NativeProfileCommonServicesSection(
                            hasSession: store.session != nil,
                            onSelect: openCommonService,
                            onShowAll: { allServicesOpen = true }
                        )
                        profileInfoRow("实名状态", detail: store.session == nil ? "登录后查看 ›" : "查看或补充 ›") {
                            if store.session == nil {
                                returnToIdentityAfterLogin = true
                                authOpen = true
                            } else {
                                identityConsentOpen = true
                            }
                        }
                        .padding(.horizontal, 13)
                        .background(.white, in: RoundedRectangle(cornerRadius: 11))
                        if store.session != nil && !profileRuntime.workAccess.isEmpty {
                            NativeProfileWorkAccessSection(workAccess: profileRuntime.workAccess, onSelect: openWorkAccess)
                        }
                        if store.session != nil {
                            NativeProfileSettingsGroup(title: "账号与安全", icon: "lock.shield") {
                                profileInfoRow("账号管理") { authOpen = true }
                            }
                            .disabled(loggingOut)
                        }
                        NativeProfileSettingsGroup(title: "协议与隐私", icon: "doc.text") {
                            profileInfoRow("用户服务协议", detail: termsAgreement == nil ? "暂不可用" : nil,
                                           enabled: termsAgreement != nil) {
                                shownAgreement = termsAgreement
                            }
                            profileInfoRow("隐私政策", detail: privacyAgreement == nil ? "暂不可用" : nil,
                                           enabled: privacyAgreement != nil) {
                                shownAgreement = privacyAgreement
                            }
                            if store.session != nil {
                                profileInfoRow("协议确认记录") {
                                    agreementRecordsOwner = nativeTourismPrincipal(store.session?.accessToken)
                                }
                            }
                        }
                        NativeProfileSettingsGroup(title: "应用设置", icon: "gearshape") {
                            profileInfoRow("清理缓存", detail: ByteCountFormatter.string(fromByteCount: Int64(cacheBytes), countStyle: .file)) {
                                clearImageCacheSelected = true
                                clearDataCacheSelected = true
                                clearOtherCacheSelected = true
                                cacheManagementOpen = true
                            }
                            profileInfoRow("关于悦行江都", detail: "当前版本 \(currentVersion)") {
                                aboutOpen = true
                            }
                        }
                        if store.session != nil {
                            Button(role: .destructive, action: signOut) {
                                HStack(spacing: 7) {
                                    if loggingOut { ProgressView().controlSize(.small) }
                                    Text(loggingOut ? "正在退出…" : "退出登录")
                                        .font(.system(size: NativeTypography.size(16), weight: .semibold))
                                }
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(.white, in: RoundedRectangle(cornerRadius: 11))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                            .disabled(loggingOut || accountCancellationOpen)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 14)
                    // 单屏导航栈内的滚动内容可能延伸到自绘底栏后方，给页尾操作留出完整的触控空间。
                    .padding(.bottom, horizontalSizeClass == .compact ? 72 : 20)
                }
                .background(Brand.background)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if store.session != nil {
                            HStack(spacing: 10) {
                                Button { authOpen = false } label: {
                                    Image(systemName: "chevron.backward").font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Brand.primary).frame(width: 44, height: 44)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain).accessibilityLabel("返回个人中心").disabled(busy || sendingPhoneCode)
                                Text("账号管理").font(.system(size: NativeTypography.size(20), weight: .semibold))
                                    .foregroundStyle(Brand.ink).accessibilityAddTraits(.isHeader)
                            }
                        } else {
                            Button("‹ 返回个人中心") { authOpen = false }
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Brand.primary)
                                .disabled(busy || sendingPhoneCode)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("文旅账号").font(.system(size: 24, weight: .bold, design: .serif)).foregroundStyle(Brand.ink)
                                Text(loginEnabled ? "登录后同步个人收藏、票券和行程信息" : "登录服务状态由平台运营配置")
                                    .font(.system(size: 14)).foregroundStyle(Brand.muted)
                            }
                        }
                        if store.session == nil {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("用户协议").font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Brand.ink)
                                if let error, agreements.isEmpty {
                                    Text(error).font(.system(size: 14)).foregroundStyle(.red)
                                }
                                if agreements.isEmpty && error == nil {
                                    Text("正在读取当前生效版本…")
                                        .font(.system(size: 14)).foregroundStyle(Brand.muted)
                                }
                                ForEach(agreements) { item in
                                    Button { shownAgreement = item } label: {
                                        HStack {
                                            Text(item.title).foregroundStyle(Brand.ink)
                                            Spacer()
                                            Text("查看 ›").foregroundStyle(Brand.primary)
                                        }
                                        .font(.system(size: 14)).frame(height: 36)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        }
                        if store.session != nil {
                            NativeProfileSessionActionsView(
                                store: store,
                                displayName: displayName,
                                phone: profileRuntime.tourismProfile?["MaskedPhoneNumber"] as? String ?? "暂未读取",
                                hasPassword: (profileRuntime.tourismProfile?["HasPassword"]
                                    ?? profileRuntime.tourismProfile?["hasPassword"]) as? Bool == true,
                                profileVersion: ((profileRuntime.tourismProfile?["Version"]
                                    ?? profileRuntime.tourismProfile?["version"]) as? NSNumber)?.int64Value
                                    ?? Int64((profileRuntime.tourismProfile?["Version"]
                                        ?? profileRuntime.tourismProfile?["version"]) as? String ?? ""),
                                loggingOut: loggingOut,
                                busy: busy,
                                onCancelAccount: { accountCancellationWarningOpen = true },
                                onProfileUpdated: { _ in Task { await profileRuntime.load() } },
                                onReloadProfile: { Task { await profileRuntime.load() } }
                            )
                        } else {
                            NativeProfileAuthenticationForm(
                                loginEnabled: loginEnabled,
                                smsEnabled: smsEnabled,
                                memberRegistrationEnabled: memberRegistrationEnabled,
                                recoveryEnabled: recoveryEnabled,
                                captchaImage: captchaImage,
                                captchaKeyPresent: !captchaKey.isEmpty,
                                countdown: countdown,
                                sendingPhoneCode: sendingPhoneCode,
                                busy: busy,
                                agreementsAccepted: agreements.count == 2,
                                smsMode: $smsMode,
                                recoveryMode: $recoveryMode,
                                phone: $phone,
                                password: $password,
                                smsCode: $smsCode,
                                captchaAnswer: $captchaAnswer,
                                recoveryPassword: $recoveryPassword,
                                recoveryPasswordConfirm: $recoveryPasswordConfirm,
                                error: $error,
                                onLoadCaptcha: { Task { await loadCaptcha() } },
                                onSendPhoneCode: { Task { await sendPhoneCode() } },
                                onSubmit: { Task { await login() } }
                            )
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
                }
                .background(Brand.background)
            }
        }
        .task {
            cacheBytes = NativePublicCache.shared.sizeBytes() + URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage
        }
        .task(id: loginStatusRevision) { await loadAgreements() }
        .task(id: store.session?.accessToken) { await profileRuntime.load() }
        .onChange(of: nativeTourismPrincipal(store.session?.accessToken)) { _, _ in agreementRecordsOwner = nil }
            .alert("服务提示", isPresented: Binding(
                get: { serviceNotice != nil },
                set: { if !$0 { serviceNotice = nil } }
            )) { Button("知道了") { serviceNotice = nil } } message: {
                Text(serviceNotice ?? "")
            }
            .alert("确认注销文旅账号？", isPresented: $accountCancellationWarningOpen) {
                Button("暂不注销", role: .cancel) { }
                Button("继续注销", role: .destructive) {
                    accountCancellationPrincipal = store.session.flatMap { nativeTourismPrincipal($0.accessToken) }
                    accountCancellationOpen = true
                }
            } message: {
                Text("注销后将退出全部设备，且无法恢复。订单和必要记录仍按规定保留。继续后还需输入“注销”完成确认。")
            }
            .sheet(isPresented: $cacheManagementOpen) {
                NavigationStack {
                    List {
                        Section("选择要清理的缓存") {
                            Toggle("图片缓存　\(ByteCountFormatter.string(fromByteCount: Int64(NativePublicCache.shared.sizeBytes(in: "images")), countStyle: .file))", isOn: $clearImageCacheSelected)
                            Toggle("数据缓存　\(ByteCountFormatter.string(fromByteCount: Int64(NativePublicCache.shared.sizeBytes(in: "data")), countStyle: .file))", isOn: $clearDataCacheSelected)
                            Toggle("其他缓存　\(ByteCountFormatter.string(fromByteCount: Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage), countStyle: .file))", isOn: $clearOtherCacheSelected)
                        }
                        Section {
                            Button("清除所选缓存", role: .destructive) {
                                let cache = NativePublicCache.shared
                                if clearImageCacheSelected { cache.clearImages() }
                                if clearDataCacheSelected { cache.clearData() }
                                if clearOtherCacheSelected { URLCache.shared.removeAllCachedResponses() }
                                cacheBytes = cache.sizeBytes() + URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage
                                cacheManagementOpen = false
                                serviceNotice = "所选缓存已清理。下次查看时，所需内容会自动重新加载。"
                            }
                            .disabled(!clearImageCacheSelected && !clearDataCacheSelected && !clearOtherCacheSelected)
                        }
                    }
                    .navigationTitle("清理缓存")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { cacheManagementOpen = false } } }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $allServicesOpen) {
                NavigationStack {
                    List {
                        Section("购物与预订") {
                            ForEach(["我的购物车", "收货地址", "我的团购券", "我的住宿订单", "我的旅游线路"], id: \.self) { name in
                                Button(name) {
                                    allServicesOpen = false
                                    guard store.session != nil else { serviceNotice = "请先登录文旅账号，再查看个人服务。"; return }
                                    switch name {
                                    case "我的购物车": cartOpen = true
                                    case "收货地址": addressBookOpen = true
                                    case "我的团购券": diningPackageOrdersOpen = true
                                    default:
                                        bookingOrdersKind = name == "我的住宿订单" ? "hotel" : "route"
                                        bookingOrdersOpen = true
                                    }
                                }
                            }
                        }
                        Section("权益与收藏") {
                            ForEach(["积分与成长值", "我的收藏", "我的活动报名", "我的商品评价", "我的消费券", "门票核销"], id: \.self) { name in
                                Button(name) {
                                    openAccountService(name)
                                }
                            }
                        }
                        Section("帮助与入驻") {
                            ForEach(["客服与反馈", "商户入驻"], id: \.self) { name in
                                Button(name) {
                                    openHelpService(name)
                                }
                            }
                        }
                    }
                    .navigationTitle("全部服务")
                    .toolbar { Button("关闭") { allServicesOpen = false } }
                }
            }
            .sheet(item: $shownAgreement) { item in
                NativeAgreementContentView(agreement: item) { shownAgreement = nil }
            }
            .sheet(isPresented: Binding(
                get: { agreementRecordsOwner != nil },
                set: { if !$0 { agreementRecordsOwner = nil } }
            )) {
                if let owner = agreementRecordsOwner {
                    NativeProfileAgreementRecordsView(store: store, owner: owner)
                }
            }
            .sheet(isPresented: $activityRegistrationsOpen) {
                ActivityRegistrationsView(store: store)
            }
            .sheet(isPresented: $activityVerificationOpen) {
                ActivityVerificationView(store: store)
            }
            .sheet(isPresented: $ticketVerificationOpen) {
                NativeTicketVerificationView(store: store)
            }
            .sheet(isPresented: $couponVerificationOpen) {
                NativeCouponVerificationView(store: store)
            }
            .sheet(isPresented: $favoritesOpen) {
                NativeFavoritesView(store: store)
            }
            .sheet(isPresented: $memberLedgerOpen) {
                NativeMemberLedgerView(store: store)
            }
            .sheet(isPresented: $productReviewsOpen) {
                NativeProductReviewsView(store: store)
            }
            .sheet(isPresented: $commerceOrdersOpen) {
                NativeCommerceOrdersView(store: store)
            }
            .sheet(isPresented: $ticketOrdersOpen) {
                NativeTicketOrdersView(store: store)
            }
            .sheet(isPresented: $diningPackageOrdersOpen) {
                NativeDiningPackageOrdersView(store: store)
            }
            .sheet(isPresented: $couponsOpen) {
                NativeCouponsView(store: store, tab: $couponTab, onLogin: {
                    returnToCouponsAfterLogin = true
                    couponsOpen = false
                    authOpen = true
                })
            }
            .sheet(isPresented: $supportTicketsOpen) {
                NativeSupportTicketsView(store: store)
            }
            .sheet(isPresented: $merchantOnboardingOpen) {
                NativeMerchantOnboardingView(store: store)
            }
            .sheet(isPresented: $bookingOrdersOpen) {
                NativeBookingOrdersView(store: store, initialKind: bookingOrdersKind)
            }
            .sheet(isPresented: $merchantWorkbenchOpen) {
                MerchantWorkbenchView(store: store)
            }
            .sheet(isPresented: $restaurantWorkbenchOpen) {
                RestaurantWorkbenchView(store: store)
            }
            .sheet(isPresented: $identityConsentOpen) {
                NativeIdentityConsentView(store: store)
            }
            .sheet(isPresented: $accountCancellationOpen) {
                NativeAccountCancellationView(store: store, expectedPrincipal: accountCancellationPrincipal) { message in
                    accountCancellationOpen = false
                    accountCancellationPrincipal = nil
                    authOpen = false
                    clearAccountAuthSecrets()
                    serviceNotice = message
                }
            }
            .sheet(isPresented: $cartOpen) {
                NativeCartView(store: store)
            }
            .sheet(isPresented: $addressBookOpen) {
                NativeTradeAddressBookView(store: store)
            }
            .onChange(of: couponCenterRequested, initial: true) { _, requested in
                if requested {
                    openCouponCenter()
                    onCouponCenterRequestHandled()
                }
            }
            .onChange(of: authOpen) { _, open in
                guard !open else { return }
                if returnToCouponsAfterLogin {
                    returnToCouponsAfterLogin = false
                    if store.session != nil { couponsOpen = true }
                }
                if returnToIdentityAfterLogin {
                    returnToIdentityAfterLogin = false
                    if store.session != nil { identityConsentOpen = true }
                }
            }
    }

    private func openCouponCenter() {
        couponTab = "claim"
        couponsOpen = true
    }

    private func openCommonService(_ title: String) {
        if title == "我的订单" {
            guard store.session != nil else { serviceNotice = "请先登录文旅账号，再查看商城订单。"; return }
            commerceOrdersOpen = true
        } else if title == "我的票券" {
            guard store.session != nil else { serviceNotice = "请先登录文旅账号，再查看门票订单和凭证。"; return }
            ticketOrdersOpen = true
        } else if title == "我的优惠", store.session != nil {
            couponTab = "mine"
            couponsOpen = true
        } else if title == "消费券" {
            openCouponCenter()
        } else {
            serviceNotice = "\(title)原生页面正在完善"
        }
    }

    private func signOut() {
        guard !loggingOut else { return }
        loggingOut = true
        Task {
            await MobileAPI(store: store).logout()
            clearAccountAuthSecrets()
            loggingOut = false
        }
    }

    private func profileInfoRow(_ title: String, detail: String? = nil, enabled: Bool = true,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Brand.ink)
                Spacer()
                if let detail {
                    Text(detail).font(.system(size: NativeTypography.size(12)))
                        .foregroundStyle(Brand.muted).multilineTextAlignment(.trailing)
                }
                if enabled {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: NativeTypography.size(10), weight: .semibold))
                        .foregroundStyle(Brand.muted).accessibilityHidden(true)
                }
            }
            .font(.system(size: NativeTypography.size(14)))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Brand.border.frame(height: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

}
