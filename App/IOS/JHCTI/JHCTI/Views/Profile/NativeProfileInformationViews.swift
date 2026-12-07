import CoreFoundation
import SwiftUI

private func nativeProfileAgreementField(_ source: [String: Any], _ name: String) -> Any? {
    let camel = name.prefix(1).lowercased() + String(name.dropFirst())
    let hasPascal = source.keys.contains(name)
    let hasCamel = source.keys.contains(camel)
    guard hasPascal || hasCamel else { return nil }
    let pascal = source[name]
    let lower = source[camel]
    if hasPascal && hasCamel {
        guard let pascal, let lower,
              let left = try? JSONSerialization.data(withJSONObject: pascal, options: [.sortedKeys, .fragmentsAllowed]),
              let right = try? JSONSerialization.data(withJSONObject: lower, options: [.sortedKeys, .fragmentsAllowed]),
              left == right else { return nil }
    }
    return hasPascal ? pascal : lower
}

private func nativeProfileAgreementInteger(_ value: Any?) -> Int? {
    if let text = value as? String, text.range(of: "^[0-9]+$", options: .regularExpression) != nil {
        return Int(text)
    }
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite,
          number.doubleValue <= Double(Int32.max),
          number.doubleValue.rounded(.towardZero) == number.doubleValue else { return nil }
    return Int(exactly: number.int64Value)
}

private func nativeProfileAgreementSnowflake(_ value: Any?) -> String? {
    guard let text = value as? String,
          text.range(of: "^[1-9][0-9]{0,18}$", options: .regularExpression) != nil,
          let number = Int64(text), number > 0 else { return nil }
    return text
}

private func nativeProfileAgreementDate(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    var raw = trimmed
    if raw.count > 10 {
        let separator = raw.index(raw.startIndex, offsetBy: 10)
        if raw[separator] == " " { raw.replaceSubrange(separator...separator, with: "T") }
    }
    guard raw.range(of: "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(?:\\.\\d{1,7})?(?:Z|[+-]\\d{2}:?\\d{2})?$", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
    let zoneSuffix = raw.range(of: "(?:Z|[+-]\\d{2}:?\\d{2})$", options: [.regularExpression, .caseInsensitive])
    var datePart = zoneSuffix.map { String(raw[..<$0.lowerBound]) } ?? raw
    if let fraction = datePart.range(of: "\\.\\d{1,7}$", options: .regularExpression) {
        datePart.removeSubrange(fraction)
    }
    let calendar = Calendar(identifier: .gregorian)
    let timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let instant: Date
    if let suffix = zoneSuffix {
        var normalized = datePart + String(raw[suffix])
        normalized = normalized.replacingOccurrences(of: "([+-]\\d{2})(\\d{2})$", with: "$1:$2", options: .regularExpression)
        if normalized.hasSuffix("z") { normalized = String(normalized.dropLast()) + "Z" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        guard let parsed = parser.date(from: normalized) else { return nil }
        instant = parsed
    } else {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = calendar
        parser.timeZone = timeZone
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        parser.isLenient = false
        guard let parsed = parser.date(from: datePart), parser.string(from: parsed) == datePart else { return nil }
        instant = parsed
    }
    let display = DateFormatter()
    display.locale = Locale(identifier: "en_US_POSIX")
    display.calendar = calendar
    display.timeZone = timeZone
    display.dateFormat = "yyyy-MM-dd HH:mm"
    return display.string(from: instant)
}

struct AgreementContent: Identifiable {
    let id: String
    let kind: String
    let title: String
    let content: String
}

struct NativeProfileAgreementRecordsView: View {
    @Environment(\.dismiss) private var dismiss
    let store: SessionStore
    let owner: String
    @State private var page = 1
    @State private var retry = 0
    @State private var total = 0
    @State private var records: [Record] = []
    @State private var loading = true
    @State private var error: String?
    private let pageSize = 20

    private struct Record: Identifiable {
        let id: String
        let title: String
        let version: String
        let accepted: String
    }

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView("正在读取…")
                } else if let error {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { retry += 1 }
                } else if records.isEmpty {
                    Text("暂无协议确认记录。").foregroundStyle(Brand.muted)
                } else {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.title).font(.headline)
                            Text("版本 \(record.version) · \(record.accepted)").font(.caption).foregroundStyle(Brand.muted)
                        }
                    }
                }
                if page > 1 || total > pageSize {
                    HStack {
                        Button("上一页") { page -= 1 }.disabled(loading || page == 1)
                        Spacer()
                        Button("下一页") { page += 1 }.disabled(loading || error != nil || page * pageSize >= total)
                    }.buttonStyle(.borderless)
                }
            }
            .navigationTitle("协议确认记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
            .task(id: "\(page)-\(retry)") { await load() }
        }
    }

    private func load() async {
        loading = true
        error = nil
        records = []
        let currentPage = page
        defer { if !Task.isCancelled && currentPage == page { loading = false } }
        do {
            let api = MobileAPI(store: store)
            guard nativeTourismPrincipal(store.session?.accessToken) == owner,
                  let result = try await api.get("/api/JHCTIUserAgreement/GetMyAcceptances?page=\(currentPage)&pageSize=\(pageSize)",
                    authenticated: true, expectedPrincipal: owner, requireExplicitResponse: true) as? [String: Any],
                  let responsePage = nativeProfileAgreementInteger(nativeProfileAgreementField(result, "Page")),
                  let responseSize = nativeProfileAgreementInteger(nativeProfileAgreementField(result, "PageSize")),
                  let count = nativeProfileAgreementInteger(nativeProfileAgreementField(result, "DataCount")),
                  let responsePageCount = nativeProfileAgreementInteger(nativeProfileAgreementField(result, "PageCount")),
                  let rows = nativeProfileAgreementField(result, "Data") as? [[String: Any]],
                  count >= 0, count <= Int(Int32.max), responsePage == currentPage,
                  responseSize == pageSize, rows.count <= pageSize else {
                throw MobileAPIError.unavailable("协议确认记录暂时无法读取。")
            }
            let expectedPageCount = count == 0 ? 0 : (count - 1) / pageSize + 1
            let offset = (currentPage - 1) * pageSize
            let expectedRows = min(pageSize, max(0, count - offset))
            guard responsePageCount == expectedPageCount,
                  currentPage <= max(1, expectedPageCount),
                  rows.count == expectedRows else {
                throw MobileAPIError.unavailable("协议确认记录分页信息与请求不一致，请重新加载。")
            }
            guard !Task.isCancelled, currentPage == page, nativeTourismPrincipal(store.session?.accessToken) == owner else { return }
            let parsed = try rows.map { row -> Record in
                guard let id = nativeProfileAgreementSnowflake(nativeProfileAgreementField(row, "Id")),
                      nativeProfileAgreementSnowflake(nativeProfileAgreementField(row, "AgreementId")) != nil,
                      let type = nativeProfileAgreementField(row, "AgreementType") as? String,
                      type == "Terms" || type == "Privacy",
                      let key = nativeProfileAgreementField(row, "AgreementKey") as? String, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let version = nativeProfileAgreementField(row, "Version") as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let title = nativeProfileAgreementField(row, "Title") as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let acceptedRaw = nativeProfileAgreementField(row, "AcceptedAt") as? String,
                      let accepted = nativeProfileAgreementDate(acceptedRaw) else {
                    throw MobileAPIError.unavailable("协议确认记录暂时无法读取。")
                }
                return Record(id: id, title: title, version: version, accepted: accepted)
            }
            guard Set(parsed.map(\.id)).count == rows.count else {
                throw MobileAPIError.unavailable("协议确认记录暂时无法读取。")
            }
            total = count
            records = parsed
        } catch {
            if !Task.isCancelled, currentPage == page { self.error = "协议确认记录暂时无法读取。" }
        }
    }
}

struct NativeProfileAboutView: View {
    @EnvironmentObject private var releases: NativeAppReleases
    let store: SessionStore
    let currentVersion: String
    let onBack: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button("‹ 返回个人中心", action: onBack)
                    .font(.system(size: NativeTypography.size(14), weight: .medium))
                    .foregroundStyle(Brand.primary)
                Text("关于悦行江都")
                    .font(.system(size: NativeTypography.size(24), weight: .bold, design: .serif))
                    .foregroundStyle(Brand.ink)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image("Logo").resizable().scaledToFit().frame(width: 52, height: 52)
                        Text("悦行江都")
                            .font(.system(size: NativeTypography.size(18), weight: .semibold))
                            .foregroundStyle(Brand.ink)
                    }
                    Text("发现江都，规划旅程，体验本地文旅生活。")
                        .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted)
                    Brand.border.frame(height: 1)
                    HStack {
                        Text("当前版本").foregroundStyle(Brand.muted)
                        Spacer()
                        Text(currentVersion)
                            .foregroundStyle(Brand.ink)
                    }
                    .font(.system(size: NativeTypography.size(14)))
                    Button(releases.checking ? "正在检查…" : "检查更新") {
                        releases.check(api: MobileAPI(store: store), manually: true)
                    }
                    .disabled(releases.checking)
                    if let message = releases.manualMessage {
                        Text(message).font(.footnote).foregroundStyle(Brand.muted)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal, 16).padding(.top, 14)
        }
        .background(Brand.background)
    }
}

struct NativeAgreementContentView: View {
    let agreement: AgreementContent
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(agreement.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(agreement.title)
            .toolbar { Button("关闭", action: onClose) }
        }
    }
}

struct NativeProfileSessionActionsView: View {
    @ObservedObject var store: SessionStore
    let displayName: String
    let phone: String
    let hasPassword: Bool
    let profileVersion: Int64?
    let loggingOut: Bool
    let busy: Bool
    let onCancelAccount: () -> Void
    let onProfileUpdated: ([String: Any]) -> Void
    let onReloadProfile: () -> Void
    @State private var phoneChangeOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 23)).foregroundStyle(Brand.primary)
                        .frame(width: 42, height: 42)
                        .background(Brand.background, in: Circle()).accessibilityHidden(true)
                    Text(displayName)
                        .font(.system(size: NativeTypography.size(16), weight: .semibold)).foregroundStyle(Brand.ink)
                }
                Divider().overlay(Brand.border)
                Button { phoneChangeOpen = true } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("绑定手机号").font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.ink)
                            Text(phone).font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                        }
                        Spacer(minLength: 0)
                        Text("更换").font(.system(size: NativeTypography.size(12), weight: .medium)).foregroundStyle(Brand.primary)
                        Image(systemName: "chevron.forward").font(.system(size: 12)).foregroundStyle(Brand.muted).accessibilityHidden(true)
                    }
                    .frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更换手机号")
                .accessibilityValue(phone)
                .disabled(loggingOut || busy || profileVersion == nil)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 0) {
                Button(role: .destructive, action: onCancelAccount) {
                    Text("注销文旅账号").font(.system(size: NativeTypography.size(14), weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.red).disabled(loggingOut || busy)
                Text("注销后将退出所有设备，账号无法恢复。")
                    .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 14)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
        }
        .sheet(isPresented: $phoneChangeOpen) {
            if let profileVersion {
                NativeProfilePhoneChangeView(store: store, profileVersion: profileVersion, maskedPhone: phone, hasPassword: hasPassword,
                    onUpdated: onProfileUpdated, onReload: onReloadProfile)
            }
        }
    }
}

private struct NativeProfilePhoneChangeView: View {
    @ObservedObject var store: SessionStore
    let profileVersion: Int64
    let maskedPhone: String
    let hasPassword: Bool
    let onUpdated: ([String: Any]) -> Void
    let onReload: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var currentPassword = ""
    @State private var verificationToken: String?
    @State private var newPhone = ""
    @State private var currentCode = ""
    @State private var newCode = ""
    @State private var busy = false
    @State private var sendingCode = false
    @State private var error: String?
    @State private var mustReload = false

    private var currentProofEntered: Bool {
        hasPassword ? !currentPassword.isEmpty : validCode(currentCode)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("手机号") {
                    LabeledContent("原手机号", value: maskedPhone)
                }
                if let verificationToken {
                    Section("第 2 步 · 验证新手机号") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("新手机号").font(.subheadline.weight(.medium))
                            TextField("请输入 11 位新手机号", text: $newPhone)
                                .accessibilityLabel("新手机号")
                                .keyboardType(.numberPad).textContentType(.telephoneNumber)
                                .disabled(busy || sendingCode || mustReload)
                                .onChange(of: newPhone) { _, value in
                                    newPhone = String(value.filter { $0.isASCII && $0.isNumber }.prefix(11))
                                    newCode = ""
                                }
                        }
                        .padding(.vertical, 4)
                        NativeProfilePhoneCodeSender(store: store, phone: newPhone, purpose: "new", version: profileVersion,
                            verificationToken: verificationToken, canSend: validPhone(newPhone), disabled: busy || mustReload,
                            sending: $sendingCode, onVerificationExpired: resetVerification)
                            .id(verificationToken)
                        TextField("新手机号短信验证码", text: $newCode).keyboardType(.numberPad).textContentType(.oneTimeCode)
                            .disabled(busy || mustReload)
                    }
                } else {
                    Section("第 1 步 · 验证当前账号") {
                        if hasPassword {
                            SecureField("请输入当前账号密码", text: $currentPassword).textContentType(.password)
                                .privacySensitive().disabled(busy || mustReload)
                        } else {
                            NativeProfilePhoneCodeSender(store: store, phone: "", purpose: "current", version: profileVersion,
                                verificationToken: nil, canSend: true, disabled: busy || mustReload,
                                sending: $sendingCode, onVerificationExpired: resetVerification)
                            TextField("原手机号短信验证码", text: $currentCode).keyboardType(.numberPad).textContentType(.oneTimeCode)
                                .disabled(busy || mustReload)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Button(busy ? "处理中…" : mustReload ? "重新读取账号资料" : verificationToken == nil ? "验证并继续" : "确认更换手机号") {
                    if mustReload { onReload(); dismiss(); return }
                    Task {
                        if verificationToken == nil { await verifyCurrent() }
                        else { await submit() }
                    }
                }
                .disabled(sendingCode || (!mustReload && (busy || (verificationToken == nil
                    ? !currentProofEntered : !validPhone(newPhone) || !validCode(newCode)))))
            }
            .navigationTitle("更换手机号")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() }.disabled(busy || sendingCode) } }
            .interactiveDismissDisabled(busy || sendingCode)
            .onChange(of: scenePhase) { _, phase in if phase == .background { currentPassword = "" } }
        }
    }

    private func validPhone(_ value: String) -> Bool {
        value.range(of: "^1[3-9][0-9]{9}$", options: .regularExpression) != nil
    }

    private func validCode(_ value: String) -> Bool {
        value.range(of: "^[0-9]{6}$", options: .regularExpression) != nil
    }

    private func verifyCurrent() async {
        guard !busy, currentProofEntered, let token = store.session?.accessToken,
              let principal = nativeTourismPrincipal(token) else { return }
        busy = true; error = nil
        defer { busy = false; currentPassword = "" }
        do {
            let verified = try await MobileAPI(store: store).verifyPhoneChangeAccount(
                password: hasPassword ? currentPassword : nil, code: hasPassword ? nil : currentCode,
                version: profileVersion, expectedPrincipal: principal)
            guard (store.session?.accessToken).flatMap(nativeTourismPrincipal) == principal else { return }
            currentCode = ""
            verificationToken = verified
        } catch {
            self.error = error.localizedDescription
            mustReload = error.localizedDescription.contains("请刷新后重试")
        }
    }

    private func resetVerification() {
        verificationToken = nil
        newPhone = ""; newCode = ""
        error = "账号验证已过期，请重新验证。"
    }

    private func submit() async {
        guard !busy, let verificationToken, let token = store.session?.accessToken,
              let principal = nativeTourismPrincipal(token) else { error = "登录账号不可用，请重新登录"; return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let profile = try await MobileAPI(store: store).changePhoneNumber(
                verificationToken: verificationToken, newPhone: newPhone, newCode: newCode,
                version: profileVersion, expectedPrincipal: principal)
            guard store.session?.accessToken == token else { error = "登录账号已变化，请重新读取资料"; mustReload = true; return }
            onUpdated(profile)
            dismiss()
        } catch {
            if (error as? MobileAPIError)?.httpStatusCode == 428 {
                resetVerification()
            } else if (error as? MobileAPIError)?.httpStatusCode == 409 {
                self.error = error.localizedDescription
                mustReload = error.localizedDescription.contains("请刷新后重试")
            } else {
                self.error = "手机号更换结果暂不可确认；请重新读取账号资料核对绑定状态，不要直接重复提交。\(error.localizedDescription)"
                mustReload = true
            }
            currentPassword = ""
        }
    }
}

private struct NativeProfilePhoneCodeSender: View {
    @ObservedObject var store: SessionStore
    let phone: String
    let purpose: String
    let version: Int64
    let verificationToken: String?
    let canSend: Bool
    let disabled: Bool
    @Binding var sending: Bool
    let onVerificationExpired: () -> Void
    @State private var captchaKey = ""
    @State private var captcha = ""
    @State private var image: Data?
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("图形验证码", text: $captcha).textInputAutocapitalization(.never)
                if let image, let uiImage = UIImage(data: image) {
                    Button { Task { await loadCaptcha() } } label: {
                        Image(uiImage: uiImage).resizable().scaledToFit().frame(width: 92, height: 38)
                    }.buttonStyle(.plain).accessibilityLabel("刷新图形验证码").disabled(disabled || sending || loading)
                } else {
                    Button(loading ? "加载中…" : "刷新图形码") { Task { await loadCaptcha() } }
                        .buttonStyle(.borderless).disabled(disabled || sending || loading)
                }
            }
            Button(purpose == "current" ? "发送到原手机号" : "发送到新手机号") { Task { await sendCode() } }
            .disabled(sendBlocked || !canSend)
            .buttonStyle(.borderless)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task { await loadCaptcha() }
    }

    private var sendBlocked: Bool {
        disabled || sending || loading || captchaKey.isEmpty || captcha.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadCaptcha() async {
        guard !loading else { return }
        loading = true; captchaKey = ""; image = nil; captcha = ""
        defer { loading = false }
        do {
            let value = try await MobileAPI(store: store).captcha()
            captchaKey = value.key; image = value.image
        } catch { message = error.localizedDescription }
    }

    private func sendCode() async {
        guard !sendBlocked, canSend else { return }
        guard let token = store.session?.accessToken, let principal = nativeTourismPrincipal(token) else {
            message = "登录账号已变化，请重新操作"; return
        }
        sending = true; message = nil
        defer { sending = false }
        do {
            let code = try await MobileAPI(store: store).sendPhoneChangeCode(phone: phone,
                purpose: purpose, captchaKey: captchaKey, captcha: captcha.trimmingCharacters(in: .whitespacesAndNewlines),
                version: version, expectedPrincipal: principal, verificationToken: verificationToken)
            guard (store.session?.accessToken).flatMap(nativeTourismPrincipal) == principal else { message = "登录账号已变化，请重新操作"; return }
            if let code, !code.isEmpty { message = "验证码已发送（Development：\(code)）" }
            else { message = purpose == "current" ? "短信验证码已发送到原手机号" : "短信验证码已发送到新手机号" }
            await loadCaptcha()
        } catch {
            if (error as? MobileAPIError)?.httpStatusCode == 428 {
                onVerificationExpired()
                return
            }
            if let status = (error as? MobileAPIError)?.httpStatusCode,
               (400..<500).contains(status), status != 408, status != 429 {
                message = "验证码发送请求已被拒绝：\(error.localizedDescription)"
            } else {
                message = "验证码发送状态暂无法确认。若已收到短信，请填写验证码继续；否则先核对状态再决定是否重发：\(error.localizedDescription)"
            }
            await loadCaptcha()
        }
    }
}
