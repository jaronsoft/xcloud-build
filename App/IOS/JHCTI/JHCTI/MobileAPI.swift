import Foundation
import CoreFoundation
import Security
import CryptoKit
import UIKit

enum NativePublicFeatureAccessState: Equatable {
    case open
    case closed
    case pendingConfirmation
    case unavailable

    func message(featureName: String, action: String) -> String {
        switch self {
        case .open:
            return ""
        case .closed:
            return "\(featureName)暂未开放；\(action)"
        case .pendingConfirmation:
            return "\(featureName)开放状态待确认；\(action)"
        case .unavailable:
            return "暂时无法确认\(featureName)开放状态，请检查网络后重新读取。"
        }
    }
}


enum MobileAPIError: LocalizedError {
    case unavailable(String)
    case transient(message: String, retryAfterSeconds: Int?)
    case forbidden(String)
    case rejected(statusCode: Int, message: String, retryAfterSeconds: Int? = nil)

    var httpStatusCode: Int? {
        switch self {
        case .unavailable: return nil
        case .transient: return nil
        case .forbidden: return 403
        case let .rejected(statusCode, _, _): return statusCode
        }
    }

    var errorDescription: String? {
        switch self {
        case let .unavailable(message), let .transient(message, _), let .forbidden(message), let .rejected(_, message, _): return message
        }
    }
}

@MainActor
final class MobileAPI {
    let store: SessionStore
    let baseURL: URL
    private let transport: URLSession
    private struct RefreshFlight {
        let id: UUID
        let token: String
        let task: Task<TourismSession, Error>
    }
    private static var refreshFlights: [ObjectIdentifier: RefreshFlight] = [:]
    private struct RefreshRejected: Error {}

    private static func apiErrorMessage(_ envelope: [String: Any]) -> String? {
        func read(_ value: Any?) -> String? {
            guard let object = value as? [String: Any] else { return nil }
            return ["Msg", "msg", "Message", "message"].compactMap { object[$0] as? String }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return read(envelope) ?? read(envelope["Data"]) ?? read(envelope["data"])
    }

    private static func allowsAPIURL(_ url: URL) -> Bool {
        if url.scheme == "https" { return true }
        #if DEBUG
        return url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "")
        #else
        return false
        #endif
    }

    func performNetworkRequest<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            guard let urlError = error as? URLError else { throw error }
            let message = urlError.code == .timedOut
                ? "请求超时，请稍后重试。"
                : "暂时无法连接服务，请检查网络后重试。"
            throw MobileAPIError.transient(message: message, retryAfterSeconds: nil)
        }
    }

    init(store: SessionStore, transport: URLSession = .shared) {
        self.store = store
        self.transport = transport
        let configured = Bundle.main.object(forInfoDictionaryKey: "JHCTIAPIBaseURL") as? String ?? ""
        guard let url = URL(string: configured), Self.allowsAPIURL(url) else {
            preconditionFailure("正式环境须配置 HTTPS JHCTIAPIBaseURL；Debug 仅可使用 HTTPS 或本机回环 HTTP")
        }
        baseURL = url
    }

    func nativeTourismPrincipal(_ token: String) -> String {
        let parts = token.split(separator: ".")
        if parts.count == 3 {
            var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            if let data = Data(base64Encoded: payload),
               let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let subject = claims["sub"] as? String, !subject.isEmpty,
               let sessionId = claims["sid"] as? String, !sessionId.isEmpty {
                return subject + ":" + sessionId
            }
        }
        return SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func get(_ path: String, authenticated: Bool = false, expectedPrincipal: String? = nil,
             timeoutInterval: TimeInterval = 12, requireExplicitResponse: Bool = false,
             noStore: Bool = false) async throws -> Any {
        try await request(path, method: "GET", body: nil, authenticated: authenticated, canRefresh: true,
                          expectedPrincipal: expectedPrincipal, timeoutInterval: timeoutInterval,
                          requireExplicitResponse: requireExplicitResponse, noStore: noStore)
    }

    func getImage(_ path: String, expectedPrincipal: String) async throws -> Data {
        guard let data = try await request(path, method: "GET", body: nil, authenticated: true, canRefresh: true,
                                           expectedPrincipal: expectedPrincipal, imageResponse: true) as? Data else {
            throw MobileAPIError.unavailable("图片响应无效")
        }
        return data
    }

    func getPublicCached(_ path: String, forceRefresh: Bool = false, allowStale: Bool = false) async throws -> Any {
        let key = baseURL.absoluteString + path
        if !forceRefresh, let cached = NativePublicCache.shared.publicData(for: key, allowStale: allowStale) { return cached }
        let value = try await get(path)
        NativePublicCache.shared.savePublicData(value, for: key)
        return value
    }

    func post(_ path: String, body: [String: Any], authenticated: Bool = false,
              expectedPrincipal: String? = nil, timeoutInterval: TimeInterval = 12, canRefresh: Bool = true,
              requireExplicitResponse: Bool = false) async throws -> Any {
        try await request(path, method: "POST", body: body, authenticated: authenticated,
                          canRefresh: canRefresh, expectedPrincipal: expectedPrincipal, timeoutInterval: timeoutInterval,
                          requireExplicitResponse: requireExplicitResponse)
    }

    func postJSON(_ path: String, body: Any, authenticated: Bool = false,
                  expectedPrincipal: String? = nil, requireExplicitResponse: Bool = false,
                  timeoutInterval: TimeInterval = 12) async throws -> Any {
        try await request(path, method: "POST", body: body, authenticated: authenticated, canRefresh: true,
                          expectedPrincipal: expectedPrincipal, timeoutInterval: timeoutInterval,
                          requireExplicitResponse: requireExplicitResponse)
    }

    func postCouponRedemptionWithReceipt(_ body: [String: Any], photo: Data,
                                        expectedPrincipal: String, canRefresh: Bool = true) async throws -> Any {
        guard photo.count <= 5 * 1024 * 1024, let old = store.session,
              nativeTourismPrincipal(old.accessToken) == expectedPrincipal,
              let url = URL(string: "/api/JHCTICouponClaim/ConfirmRedemptionWithReceipt", relativeTo: baseURL) else {
            throw MobileAPIError.unavailable("小票图片无效、超过 5 MB 或登录账号已变化")
        }
        let boundary = "JHCTI-\(UUID().uuidString)"
        let json = try JSONSerialization.data(withJSONObject: body)
        var data = Data()
        data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"requestJson\"\r\n\r\n".utf8))
        data.append(json); data.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"receipt.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        data.append(photo); data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(old.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (responseData, response) = try await performNetworkRequest { try await transport.upload(for: request, from: data) }
        try Task.checkCancellation()
        guard store.session.map({ nativeTourismPrincipal($0.accessToken) }) == expectedPrincipal else {
            throw MobileAPIError.unavailable("登录账号已变化，请重新操作")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let envelope = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] ?? [:]
        let apiStatus = envelope["status"] as? Int ?? envelope["Status"] as? Int
        if status == 401 || apiStatus == 401 {
            guard canRefresh else { throw MobileAPIError.unavailable("登录状态已失效，请重新登录后核销") }
            _ = try await refreshSession(old)
            return try await postCouponRedemptionWithReceipt(body, photo: photo, expectedPrincipal: expectedPrincipal, canRefresh: false)
        }
        let successes = ["Success", "success"].compactMap { envelope[$0] }
        if !(200..<300).contains(status) || successes.contains(where: { $0 as? Bool == false }) {
            let message = Self.apiErrorMessage(envelope)
            throw MobileAPIError.rejected(statusCode: (200..<300).contains(status) ? apiStatus ?? status : status,
                                           message: message ?? "核销及小票上传失败，请核对结果")
        }
        let fields = ["Response", "response"].compactMap { envelope[$0] }
        guard !successes.isEmpty, successes.allSatisfy({
            guard let value = $0 as? NSNumber else { return false }
            return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
        }), apiStatus == 200, fields.count == 1, let result = fields.first else {
            throw MobileAPIError.unavailable("核销回执未确认，请稍后核对结果。")
        }
        return result
    }

    func delete(_ path: String, authenticated: Bool = false, expectedPrincipal: String? = nil,
                requireExplicitResponse: Bool = false, canRefresh: Bool = true) async throws -> Any {
        try await request(path, method: "DELETE", body: nil, authenticated: authenticated, canRefresh: canRefresh,
                          expectedPrincipal: expectedPrincipal, requireExplicitResponse: requireExplicitResponse)
    }

    func featureAccessState(_ id: String, allowStale: Bool = false, forceRefresh: Bool = false) async -> NativePublicFeatureAccessState {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let status = try? await getPublicCached("/api/JHCTIFeatureAccess/GetPublicStatus?featureId=\(encoded)",
                                                       forceRefresh: forceRefresh, allowStale: allowStale) as? [String: Any] else {
            return .unavailable
        }
        return Self.parsePublicFeatureAccessState(status, expectedID: id)
    }

    func publicModuleAccessStates(_ ids: [String]) async -> [String: NativePublicFeatureAccessState] {
        do {
            guard let rows = try await get("/api/JHCTIFeatureAccess/GetPublicModuleStatuses",
                                          requireExplicitResponse: true) as? [[String: Any]] else { return [:] }
            return Self.readPublicModuleAccessStates(rows, expectedIDs: ids)
        } catch {
            // 旧版部署缺少批量路由时才逐项查询，避免使用失败批次里的旧开放状态。
            guard let status = (error as? MobileAPIError)?.httpStatusCode, status == 404 || status == 405 else { return [:] }
            var statuses: [String: NativePublicFeatureAccessState] = [:]
            for id in ids {
                guard !Task.isCancelled else { return [:] }
                statuses[id] = await featureAccessState(id, forceRefresh: true)
            }
            return statuses
        }
    }

    private static func readPublicModuleAccessStates(_ rows: [[String: Any]], expectedIDs: [String]) -> [String: NativePublicFeatureAccessState] {
        let expected = Set(expectedIDs)
        var statuses: [String: NativePublicFeatureAccessState] = [:]
        for row in rows {
            guard let id = publicFeatureField(row, "FeatureId") as? String, !id.isEmpty else { return [:] }
            guard expected.contains(id) else { continue }
            guard statuses[id] == nil else { return [:] }
            statuses[id] = parsePublicFeatureAccessState(row, expectedID: id)
        }
        return statuses
    }

    private static func publicFeatureField(_ status: [String: Any], _ pascal: String) -> Any? {
        let camel = pascal.prefix(1).lowercased() + pascal.dropFirst()
        let primary = status[pascal]
        let alternate = status[camel]
        if let primary, let alternate {
            if let left = primary as? String, let right = alternate as? String {
                if left != right { return nil }
            } else if let left = primary as? NSNumber, let right = alternate as? NSNumber {
                if CFGetTypeID(left) != CFGetTypeID(right) || left != right { return nil }
            } else {
                return nil
            }
        }
        return primary ?? alternate
    }

    private static func parsePublicFeatureAccessState(_ status: [String: Any], expectedID: String) -> NativePublicFeatureAccessState {
        func boolean(_ name: String) -> Bool? {
            guard let number = publicFeatureField(status, name) as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        guard publicFeatureField(status, "FeatureId") as? String == expectedID,
              let configured = boolean("IsConfigured"), let enabled = boolean("IsEnabled") else { return .unavailable }
        switch publicFeatureField(status, "Status") as? String {
        case "Open": return configured && enabled ? .open : .unavailable
        case "Closed": return configured && !enabled ? .closed : .unavailable
        case "PendingConfirmation": return !configured && !enabled ? .pendingConfirmation : .unavailable
        default: return .unavailable
        }
    }

    func featureEnabled(_ id: String, allowStale: Bool = false, forceRefresh: Bool = false) async -> Bool {
        await featureAccessState(id, allowStale: allowStale, forceRefresh: forceRefresh) == .open
    }

    func passwordLoginEnabled() async throws -> Bool {
        try await get("/api/JHCTITourismAuth/GetLoginAvailability") as? Bool == true
    }

    func smsLoginEnabled() async throws -> Bool {
        try await get("/api/JHCTITourismAuth/GetH5SmsLoginAvailability") as? Bool == true
    }

    func passwordRecoveryEnabled() async throws -> Bool {
        try await get("/api/JHCTITourismAuth/GetPasswordRecoveryAvailability") as? Bool == true
    }

    func captcha() async throws -> (key: String, image: Data) {
        guard let key = try await get("/api/auth/snowflake") as? String,
              let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let value = try await get("/api/auth/generate-captcha?keyid=\(encoded)") as? String,
              let image = Data(base64Encoded: value) else {
            throw MobileAPIError.unavailable("图形验证码加载失败，请刷新重试")
        }
        return (key, image)
    }

    func sendPhoneCode(phone: String, captchaKey: String, captcha: String) async throws -> String? {
        try await post("/api/JHCTITourismAuth/SendPhoneVerificationCode",
                       body: ["PhoneNumber": phone, "CaptchaKey": captchaKey, "Captcha": captcha]) as? String
    }

    func sendPhoneChangeCode(phone: String, purpose: String, captchaKey: String, captcha: String, version: Int64,
                             expectedPrincipal: String, verificationToken: String? = nil) async throws -> String? {
        var body: [String: Any] = ["PhoneNumber": phone, "Purpose": purpose, "CaptchaKey": captchaKey, "Captcha": captcha, "Version": version]
        body["VerificationToken"] = verificationToken
        return try await post("/api/JHCTITourismAuth/SendPhoneChangeCode", body: body,
                       authenticated: true, expectedPrincipal: expectedPrincipal) as? String
    }

    func verifyPhoneChangeAccount(password: String?, code: String?, version: Int64, expectedPrincipal: String) async throws -> String {
        var body: [String: Any] = ["Version": version]
        body["CurrentPassword"] = password
        body["CurrentSmsCode"] = code
        guard let token = try await post("/api/JHCTITourismAuth/VerifyPhoneChangeAccount", body: body,
            authenticated: true, expectedPrincipal: expectedPrincipal) as? String,
            token.count == 32 else { throw MobileAPIError.unavailable("账号验证响应无效") }
        return token
    }

    func changePhoneNumber(verificationToken: String, newPhone: String, newCode: String,
                           version: Int64, expectedPrincipal: String) async throws -> [String: Any] {
        guard let profile = try await post("/api/JHCTITourismAuth/ChangeMyPhoneNumber",
            body: ["VerificationToken": verificationToken, "NewPhoneNumber": newPhone, "NewSmsCode": newCode, "Version": version],
            authenticated: true, expectedPrincipal: expectedPrincipal) as? [String: Any] else {
            throw MobileAPIError.unavailable("手机号更换响应无效")
        }
        return profile
    }

    func sendPasswordRecoveryCode(phone: String, captchaKey: String, captcha: String) async throws -> String? {
        try await post("/api/JHCTITourismAuth/SendPasswordRecoveryCode",
                       body: ["PhoneNumber": phone, "CaptchaKey": captchaKey, "Captcha": captcha]) as? String
    }

    func resetPasswordWithPhoneCode(phone: String, code: String, password: String) async throws {
        _ = try await post("/api/JHCTITourismAuth/ResetPasswordWithPhoneCode",
                           body: ["PhoneNumber": phone, "SmsCode": code, "Password": password])
    }

    func mediaURL(_ path: String?) -> URL? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty,
              path.utf8.count <= 2048, !path.hasPrefix("//"), !path.contains("\\"),
              path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: path, relativeTo: baseURL)?.absoluteURL,
              Self.allowsAPIURL(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil else { return nil }
        return url
    }

    func refreshSession(_ old: TourismSession) async throws -> TourismSession {
        let principal = nativeTourismPrincipal(old.accessToken)
        guard let current = store.session, nativeTourismPrincipal(current.accessToken) == principal else {
            throw MobileAPIError.unavailable("登录账号已变化，请重新操作")
        }
        if current.accessToken != old.accessToken { return current }
        let key = ObjectIdentifier(store)
        if let flight = Self.refreshFlights[key], flight.token == old.accessToken {
            return try await flight.task.value
        }
        let id = UUID()
        // 刷新令牌只能轮换一次，共享任务独立于单个页面取消，避免丢失已轮换的登录态。
        let task = Task { @MainActor in
            defer { if Self.refreshFlights[key]?.id == id { Self.refreshFlights[key] = nil } }
            do {
                let result = try await request("/api/JHCTITourismAuth/Refresh", method: "POST",
                    body: ["RefreshToken": old.refreshToken], authenticated: false, canRefresh: false)
                guard let value = result as? [String: Any],
                      let token = value["AccessToken"] as? String, !token.isEmpty,
                      let refresh = value["RefreshToken"] as? String, !refresh.isEmpty,
                      nativeTourismPrincipal(token) == principal else {
                    throw MobileAPIError.unavailable("登录续期响应无效，请重新核对登录状态")
                }
                guard store.session?.accessToken == old.accessToken else {
                    throw MobileAPIError.unavailable("登录账号已变化，请重新操作")
                }
                let next = TourismSession(accessToken: token, refreshToken: refresh, userName: old.userName)
                guard store.save(next) else { throw MobileAPIError.unavailable("登录状态保存失败，请重试") }
                return next
            } catch is RefreshRejected {
                if store.session?.accessToken == old.accessToken { store.clear() }
                throw MobileAPIError.unavailable("登录已失效，请重新登录")
            }
        }
        Self.refreshFlights[key] = RefreshFlight(id: id, token: old.accessToken, task: task)
        return try await task.value
    }

    private func request(_ path: String, method: String, body: Any?, authenticated: Bool, canRefresh: Bool,
                         expectedPrincipal: String? = nil, timeoutInterval: TimeInterval = 12,
                         requireExplicitResponse: Bool = false, imageResponse: Bool = false,
                         noStore: Bool = false) async throws -> Any {
        guard path.hasPrefix("/api/"), let url = URL(string: path, relativeTo: baseURL) else {
            throw MobileAPIError.unavailable("请求路径无效")
        }
        let requestSession = store.session
        try Task.checkCancellation()
        let principal = authenticated ? expectedPrincipal ?? requestSession.map({ nativeTourismPrincipal($0.accessToken) }) : nil
        if authenticated && requestSession == nil { throw MobileAPIError.unavailable("请先登录后继续") }
        if let expectedPrincipal, requestSession.map({ nativeTourismPrincipal($0.accessToken) }) != expectedPrincipal {
            throw MobileAPIError.unavailable("登录账号已变化，请重新操作")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = timeoutInterval
        if noStore { urlRequest.cachePolicy = .reloadIgnoringLocalCacheData }
        urlRequest.setValue(imageResponse ? "image/jpeg, image/png" : "application/json", forHTTPHeaderField: "Accept")
        if imageResponse || noStore { urlRequest.setValue("no-store", forHTTPHeaderField: "Cache-Control") }
        if authenticated, let token = requestSession?.accessToken {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: Any
            if var fields = body as? [String: Any], [
                "/api/JHCTITourismAuth/LoginWithPhonePassword",
                "/api/JHCTITourismAuth/LoginWithPhoneCode",
                "/api/JHCTITourismAuth/Refresh",
            ].contains(path) {
                let device = UIDevice.current
                var hardware = utsname()
                let model = uname(&hardware) == 0
                    ? withUnsafeBytes(of: &hardware.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    : device.model
                var info = [
                    "Terminal": "IosApp", "OsName": device.systemName, "OsVersion": device.systemVersion,
                    "DeviceType": device.userInterfaceIdiom == .pad ? "tablet" : device.userInterfaceIdiom == .phone ? "phone" : "other",
                    "Brand": "Apple", "Model": model,
                ]
                #if targetEnvironment(simulator)
                info["DeviceType"] = "simulator"
                info["Model"] = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? device.model
                #endif
                info["AppVersion"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                info["BuildNumber"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                if !path.hasSuffix("/Refresh") {
                    info["InstanceId"] = store.tourismClientInstanceID()
                }
                fields["ClientInfo"] = info
                payload = fields
            } else {
                payload = body
            }
            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        let (data, response) = try await performNetworkRequest {
            try await transport.data(for: urlRequest)
        }
        try Task.checkCancellation()
        if let principal, store.session.map({ nativeTourismPrincipal($0.accessToken) }) != principal {
            throw MobileAPIError.unavailable("登录账号已变化，请重新操作")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let retryAfter = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
            .flatMap(Int.init).map { min(60, max(0, $0)) }
        let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let apiStatus = envelope["status"] as? Int ?? envelope["Status"] as? Int
        // HTTP 失败由传输状态决定；成功传输才读取业务状态。
        let responseStatus = (200..<300).contains(status) ? apiStatus ?? status : status
        if authenticated && responseStatus == 401 {
            if canRefresh, let old = requestSession {
                _ = try await refreshSession(old)
                try Task.checkCancellation()
                return try await request(path, method: method, body: body, authenticated: true,
                                         canRefresh: false, expectedPrincipal: principal, timeoutInterval: timeoutInterval,
                                         requireExplicitResponse: requireExplicitResponse, imageResponse: imageResponse)
            }
            if store.session?.accessToken == requestSession?.accessToken { store.clear() }
            throw MobileAPIError.unavailable("登录已失效，请重新登录")
        }
        if responseStatus == 401 {
            if path == "/api/JHCTITourismAuth/Refresh" { throw RefreshRejected() }
            throw MobileAPIError.rejected(statusCode: responseStatus, message: "登录已失效，请重新登录")
        }
        if !(200..<300).contains(status) || (envelope["Success"] as? Bool == false) || (envelope["success"] as? Bool == false) {
            let message = Self.apiErrorMessage(envelope)
            if responseStatus == 403 {
                throw MobileAPIError.forbidden(message ?? "当前账号无权执行此操作")
            }
            throw MobileAPIError.rejected(statusCode: responseStatus,
                                           message: message ?? "请求失败，请稍后重试",
                                           retryAfterSeconds: retryAfter)
        }
        if imageResponse {
            let mediaType = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "")
                .split(separator: ";", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
            guard ["image/jpeg", "image/png"].contains(mediaType), !data.isEmpty, data.count <= 5 * 1024 * 1024 else {
                throw MobileAPIError.unavailable("小票图片格式或大小无效")
            }
            return data
        }
        if requireExplicitResponse {
            // 查无记录须由成功响应中的 null 明确表示，空响应不能用于解除待核对状态。
            guard let value = Self.explicitResponseValue(envelope) else {
                if method == "POST" {
                    throw MobileAPIError.transient(message: "业务回执未确认，请稍后查询。", retryAfterSeconds: retryAfter)
                }
                throw MobileAPIError.unavailable("核对回执格式异常，请重新查询。")
            }
            return value
        }
        return envelope["Response"] ?? envelope["response"] ?? envelope["Data"] ?? envelope["data"] ?? NSNull()
    }

    static func explicitResponseValue(_ envelope: [String: Any]) -> Any? {
        let values = ["Response", "response"].compactMap { envelope[$0] }
        let successes = ["Success", "success"].compactMap { envelope[$0] }
        let statuses = ["Status", "status"].compactMap { envelope[$0] }
        guard values.count == 1, !successes.isEmpty, successes.allSatisfy({
            guard let value = $0 as? NSNumber else { return false }
            return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
        }), !statuses.isEmpty, statuses.allSatisfy({
            guard let value = $0 as? NSNumber else { return false }
            return CFGetTypeID(value) != CFBooleanGetTypeID() && value.doubleValue == 200
        }) else { return nil }
        return values.first
    }

    func login(phone: String, password: String, agreementIDs: [String]) async throws {
        guard let value = try await post("/api/JHCTITourismAuth/LoginWithPhonePassword",
                                         body: ["PhoneNumber": phone, "Password": password, "AgreementIds": agreementIDs]) as? [String: Any],
              let token = value["AccessToken"] as? String,
              let refresh = value["RefreshToken"] as? String else {
            throw MobileAPIError.unavailable("登录响应无效")
        }
        let user = value["User"] as? [String: Any]
        guard store.save(TourismSession(accessToken: token, refreshToken: refresh,
                                        userName: user?["NickName"] as? String ?? "")) else {
            throw MobileAPIError.unavailable("登录状态保存失败，请重试")
        }
    }

    func loginWithPhoneCode(phone: String, code: String, agreementIDs: [String]) async throws {
        guard let value = try await post("/api/JHCTITourismAuth/LoginWithPhoneCode",
                                         body: ["PhoneNumber": phone, "SmsCode": code, "AgreementIds": agreementIDs]) as? [String: Any],
              let token = value["AccessToken"] as? String,
              let refresh = value["RefreshToken"] as? String else {
            throw MobileAPIError.unavailable("登录响应无效")
        }
        let user = value["User"] as? [String: Any]
        guard store.save(TourismSession(accessToken: token, refreshToken: refresh,
                                        userName: user?["NickName"] as? String ?? "")) else {
            throw MobileAPIError.unavailable("登录状态保存失败，请重试")
        }
    }

    func logout() async {
        let principal = store.session.map { nativeTourismPrincipal($0.accessToken) }
        defer {
            if let principal, store.session.map({ nativeTourismPrincipal($0.accessToken) }) == principal { store.clear() }
        }
        _ = try? await post("/api/JHCTITourismAuth/Logout", body: [:], authenticated: true,
                            expectedPrincipal: principal)
    }
}
