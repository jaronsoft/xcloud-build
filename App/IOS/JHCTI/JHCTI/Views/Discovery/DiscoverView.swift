import Foundation
import SwiftUI
import AVFoundation
import VisionKit

private let maximumSearchResults = 20_000
private let searchContentChangedStatus = 409

private func nativeSearchHistoryWords(_ response: Any) throws -> [String] {
    guard let rows = response as? [[String: Any]], rows.count <= 20 else {
        throw MobileAPIError.unavailable("搜索记录回执格式异常，请重试。")
    }
    var seen = Set<[UInt16]>()
    var words: [String] = []
    for row in rows {
        let upper = row["Keyword"] as? String
        let lower = row["keyword"] as? String
        guard (row["Keyword"] == nil || upper != nil), (row["keyword"] == nil || lower != nil),
              let raw = upper ?? lower, upper == nil || lower == nil || upper == lower else {
            throw MobileAPIError.unavailable("搜索记录回执格式异常，请重试。")
        }
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, raw.utf16.count <= 80 else {
            throw MobileAPIError.unavailable("搜索记录回执格式异常，请重试。")
        }
        if seen.insert(Array(word.utf16)).inserted { words.append(word) }
    }
    return words
}

private func nativePublicHotwords(_ response: Any) throws -> [String] {
    guard let rows = response as? [String], rows.count <= 20 else {
        throw MobileAPIError.unavailable("热门搜索格式异常，请重试。")
    }
    var seen = Set<String>()
    var words: [String] = []
    for raw in rows {
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word.utf16.count <= 80 else {
            throw MobileAPIError.unavailable("热门搜索格式异常，请重试。")
        }
        let key = word.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        if seen.insert(key).inserted { words.append(word) }
    }
    return words
}

private struct SearchHistoryLoadKey: Equatable {
    let principal: String?
    let revision: Int
    let foreground: Bool
}

struct NativeHomeSearchRequest: Equatable {
    private let id = UUID()
    let keyword: String
    let principal: String?
}

struct DiscoverView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var store: SessionStore
    @Binding var pendingHomeSearch: NativeHomeSearchRequest?
    let onMap: () -> Void
    @State private var keyword = ""
    @State private var searchedKeyword = ""
    @State private var results: [[String: Any]] = []
    @State private var resultPage = 1
    @State private var resultTotal = 0
    @State private var continuationToken: String?
    @State private var accessStates: [String: NativePublicFeatureAccessState] = [:]
    @State private var moduleStatusLoading = true
    @State private var moduleStatusError = false
    @State private var moduleStatusRevision = 0
    @State private var hotwordsRefreshRevision = 0
    @State private var hasAppeared = false
    @State private var showClosedTicketNotice = false
    @State private var hotwords: [String] = []
    @State private var hotwordsBusy = true
    @State private var hotwordsError = false
    @State private var searchHistory: [String] = []
    @State private var historyBusy = false
    @State private var historyError: String?
    @State private var historyPrincipal: String?
    @State private var clearingHistoryFor: Set<String> = []
    @State private var historyClearUnconfirmed = false
    @State private var historyRevision = 0
    @State private var historyRequestSequence = 0
    @State private var loading = false
    @State private var loadingMore = false
    @State private var moreError: String?
    @State private var moreRequiresRestart = false
    @State private var searchSequence = 0
    @State private var searchPrincipal: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var error: String?
    @State private var showSceneScanner = false
    @State private var scanBusy = false
    @State private var scanError: String?
    @State private var scanSequence = 0
    @State private var selectedDestination: [String: Any]?

    private var currentSessionPrincipal: String? { nativeTourismPrincipal(store.session?.accessToken) }

    var body: some View {
        let principal = currentSessionPrincipal
        let historyLoadKey = SearchHistoryLoadKey(principal: principal, revision: historyRevision, foreground: scenePhase == .active)
        let searchBelongsToSession = searchPrincipal == principal
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("发现江都").font(.system(size: NativeTypography.size(24), weight: .bold, design: .serif))
                            .foregroundStyle(Brand.ink)
                        Text("搜索景点、导览路线、门票、活动、商品、住宿、线路、餐饮和攻略")
                            .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted)
                    }
                    .padding(.vertical, 15)
                    HStack {
                        Text("也可以扫描景点、门票、活动、商品、住宿或线路码进入对应页面。")
                            .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                        Spacer(minLength: 8)
                        Button {
                            Task { await startSceneScan() }
                        } label: {
                            Label(scanBusy ? "正在扫码…" : "扫码", systemImage: "qrcode.viewfinder")
                                .font(.system(size: NativeTypography.size(13), weight: .semibold))
                        }
                        .disabled(scanBusy)
                    }
                    if let scanError {
                        Button("\(scanError)　重试扫码") { Task { await startSceneScan() } }
                            .font(.system(size: NativeTypography.size(13))).foregroundStyle(.red)
                            .disabled(scanBusy)
                    }
                    HStack(spacing: 8) {
                        TextField("搜索江都文旅内容", text: Binding(get: { keyword }, set: { value in
                            guard keyword != value else { return }
                            keyword = value
                            searchedKeyword = ""
                            resetSearchResults()
                        }))
                            .font(.system(size: NativeTypography.size(14))).submitLabel(.search)
                            .onSubmit { startSearch(for: keyword, principal: principal) }
                        Button("搜索") { startSearch(for: keyword, principal: principal) }
                            .font(.system(size: NativeTypography.size(14), weight: .semibold))
                            .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 36)
                            .background(Brand.primary, in: Capsule())
                    }
                    .padding(8).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    if searchBelongsToSession && loading { ProgressView().tint(Brand.primary) }
                    if searchBelongsToSession, let error {
                        Button("\(error)　点此重试") { startSearch(for: searchedKeyword, principal: principal) }
                            .font(.system(size: NativeTypography.size(14))).foregroundStyle(.red)
                    }
                    if !searchBelongsToSession || searchedKeyword.isEmpty {
                        if moduleStatusLoading || moduleStatusError {
                            HStack(spacing: 10) {
                                Text(moduleStatusLoading ? "正在确认服务开放状态…"
                                    : accessStates.values.allSatisfy { $0 == .unavailable }
                                        ? "暂时无法确认服务状态，入口已暂停。"
                                        : "部分服务状态无法确认，对应入口已暂停。")
                                    .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                                Spacer(minLength: 0)
                                if moduleStatusError {
                                    Button("重试") { moduleStatusRevision += 1 }
                                        .disabled(moduleStatusLoading)
                                        .font(.system(size: NativeTypography.size(12), weight: .semibold))
                                }
                            }
                        }
                        DiscoveryCategoryGrid(store: store, accessStates: accessStates, onMap: onMap,
                            onClosedTicket: { showClosedTicketNotice = true })
                        if historyLoadKey.foreground, let principal = historyLoadKey.principal, historyPrincipal == principal {
                            searchHistorySection(principal: principal)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("热门搜索").font(.system(size: NativeTypography.size(16), weight: .semibold)).foregroundStyle(Brand.ink)
                            if hotwordsBusy {
                                Text("正在加载热门关键词…").font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.muted)
                            } else if hotwordsError {
                                Button("热门搜索暂时无法加载，点击重试") { hotwordsRefreshRevision += 1 }
                                    .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.primary)
                            } else if hotwords.isEmpty {
                                Text("暂时没有可展示的热门搜索，直接输入关键词试试。")
                                    .font(.system(size: NativeTypography.size(13))).foregroundStyle(Brand.muted)
                            } else {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack {
                                        ForEach(hotwords.indices, id: \.self) { index in
                                            let word = hotwords[index]
                                            Button(word) { keyword = word; startSearch(for: word, principal: principal) }
                                                .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.primary)
                                                .padding(.horizontal, 12).padding(.vertical, 8)
                                                .background(Color(red: 0.9, green: 0.95, blue: 0.93), in: Capsule())
                                        }
                                    }
                                }
                            }
                        }
                    } else if moreRequiresRestart {
                        Button("搜索结果已发生变化。　重新搜索") {
                            startSearch(for: searchedKeyword, principal: principal)
                        }
                        .font(.system(size: NativeTypography.size(14))).foregroundStyle(.red)
                    } else {
                        if !loading && results.isEmpty && error == nil {
                            Text("没有找到已发布的相关内容。")
                                .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.muted)
                        }
                        if results.contains(where: { searchResultAccess($0) == .unavailable }) {
                            HStack {
                                Text(moduleStatusLoading ? "正在确认详情开放状态…" : "部分详情状态暂不可用。")
                                    .font(.footnote).foregroundStyle(Brand.muted)
                                if !moduleStatusLoading {
                                    Button("重新检查") { moduleStatusRevision += 1 }
                                }
                            }
                        }
                        ForEach(results.indices.filter { searchResultIsOpen(results[$0]) }, id: \.self) { index in
                            let result = results[index]
                            let available = searchResultIsOpen(result)
                            Button {
                                guard searchPrincipal == currentSessionPrincipal, searchResultIsOpen(result) else { return }
                                selectedDestination = result
                            } label: {
                                HStack(spacing: 10) {
                                    searchCover(result["ImageUrl"] as? String)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(result["Title"] as? String ?? "文旅内容")
                                            .font(.system(size: NativeTypography.size(16), weight: .semibold)).foregroundStyle(Brand.ink)
                                        Text(result["Summary"] as? String ?? "查看详情")
                                            .font(.system(size: NativeTypography.size(14))).lineLimit(1).foregroundStyle(Brand.muted)
                                    }
                                    Spacer()
                                    if available { Image(systemName: "chevron.right").foregroundStyle(Brand.muted) }
                                    else if !moduleStatusLoading {
                                        Text(searchResultAccess(result) == .closed ? "暂未开放" : "开放状态待确认")
                                            .font(.caption).foregroundStyle(Brand.muted)
                                    }
                                }
                                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain).disabled(!available)
                        }
                        if resultTotal > maximumSearchResults {
                            Text("搜索结果较多，当前最多展示前 20,000 条，请缩小关键词范围。")
                                .font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
                        }
                        if !results.isEmpty && results.count < min(resultTotal, maximumSearchResults) {
                            if let moreError {
                                Button("\(moreError)　点此重试") {
                                    startLoadingMore(principal: principal)
                                }
                                    .font(.system(size: NativeTypography.size(14))).foregroundStyle(.red)
                            } else {
                                Button {
                                    startLoadingMore(principal: principal)
                                } label: {
                                    HStack(spacing: 6) {
                                        if loadingMore { ProgressView().tint(Brand.primary) }
                                        Text(loadingMore ? "正在加载…" : "加载更多（\(results.count)/\(resultTotal)）")
                                    }.frame(maxWidth: .infinity).padding(.vertical, 10)
                                }
                                .disabled(loadingMore || loading)
                                .font(.system(size: NativeTypography.size(14), weight: .medium))
                            }
                        } else if !results.isEmpty && resultTotal <= maximumSearchResults {
                            Text("已显示全部内容").font(.system(size: NativeTypography.size(12)))
                                .foregroundStyle(Brand.muted).frame(maxWidth: .infinity).padding(.vertical, 8)
                        }
                    }
                }
                // 自绘底栏覆盖在导航容器上方，列表末尾的翻页按钮需要留出点击空间。
                .padding(.horizontal, 16).padding(.bottom, 85)
            }
            .background(Brand.background)
            .navigationDestination(isPresented: Binding(
                get: { selectedDestination != nil },
                set: { if !$0 { selectedDestination = nil } }
            )) {
                if let selectedDestination { searchDestination(selectedDestination) }
            }
            .sheet(isPresented: $showSceneScanner) {
                NavigationStack {
                    NativeActivityQrScanner(inputLabel: "场景码", onCode: { code in
                        showSceneScanner = false
                        let sequence = scanSequence
                        Task { await resolveSceneCode(code, sequence: sequence) }
                    }, onFailure: { message in
                        scanSequence += 1
                        showSceneScanner = false
                        scanBusy = false
                        scanError = message
                    })
                    .ignoresSafeArea()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") {
                                scanSequence += 1
                                showSceneScanner = false
                                scanBusy = false
                            }
                        }
                    }
                }
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
            }
            .alert(ticketAccessTitle, isPresented: $showClosedTicketNotice) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(ticketAccessNotice)
            }
            .task(id: "\(scenePhase)-\(hotwordsRefreshRevision)") {
                guard scenePhase == .active else { return }
                await loadLanding()
            }
            .task(id: "\(scenePhase)-\(moduleStatusRevision)") {
                if scenePhase == .active { await loadFeatureStatuses() }
            }
            .task(id: pendingHomeSearch) { [request = pendingHomeSearch] in
                // 消费导航请求后清空，视图重建时不会把首页旧关键词提交给当前会话。
                guard !Task.isCancelled, let request, pendingHomeSearch == request else { return }
                pendingHomeSearch = nil
                guard request.principal == currentSessionPrincipal else { return }
                keyword = request.keyword
                startSearch(for: request.keyword, principal: request.principal)
            }
            .task(id: historyLoadKey) {
                if historyLoadKey.foreground { await loadSearchHistory(principal: historyLoadKey.principal) }
            }
            .onChange(of: currentSessionPrincipal, initial: true) { _, principal in
                guard searchPrincipal != principal else { return }
                searchPrincipal = principal
                keyword = ""
                searchedKeyword = ""
                selectedDestination = nil
                resetSearchResults()
            }
            .onAppear {
                if hasAppeared {
                    hotwordsRefreshRevision += 1
                } else {
                    hasAppeared = true
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    accessStates = [:]
                    moduleStatusLoading = true
                    moduleStatusError = false
                    pausePendingSearch()
                }
                if phase != .active {
                    historyRequestSequence += 1
                    searchHistory = []
                    historyBusy = false
                    historyError = nil
                    scanSequence += 1
                    scanBusy = false
                    showSceneScanner = false
                }
            }
            .onDisappear { pausePendingSearch() }
        }
    }

    @MainActor
    private func startSceneScan() async {
        guard !scanBusy, scenePhase == .active else { return }
        scanBusy = true
        scanError = nil
        guard DataScannerViewController.isSupported else {
            scanError = "当前设备不支持相机扫码，请使用微信扫码或其他已支持的客户端。"
            scanBusy = false
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let granted: Bool
        if status == .authorized { granted = true }
        else if status == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: .video) }
        else { granted = false }
        guard scenePhase == .active else { scanBusy = false; return }
        guard granted && DataScannerViewController.isAvailable else {
            scanError = "相机权限未开启或设备暂不可用，请在系统设置中允许相机后重试。"
            scanBusy = false
            return
        }
        scanSequence += 1
        showSceneScanner = true
    }

    @MainActor
    private func resolveSceneCode(_ rawCode: String, sequence: Int) async {
        guard sequence == scanSequence, scenePhase == .active else { return }
        let token = store.session?.accessToken
        let principal = nativeTourismPrincipal(token)
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#%"))
        guard !code.isEmpty, let encoded = code.addingPercentEncoding(withAllowedCharacters: allowed) else {
            scanError = "没有读取到有效二维码内容，请重试。"
            scanBusy = false
            return
        }
        do {
            let response = try await MobileAPI(store: store).get("/api/JHCTIScan/Resolve?code=\(encoded)",
                authenticated: token != nil, expectedPrincipal: principal) as? [String: Any]
            guard sequence == scanSequence, scenePhase == .active,
                  nativeTourismPrincipal(store.session?.accessToken) == principal else {
                if sequence == scanSequence { scanBusy = false }
                return
            }
            guard let response else { throw MobileAPIError.unavailable("扫码回执格式异常，请重试。") }
            guard let target = nativeControlledSceneTarget(response) else {
                let message = nativeControlledSceneMessage(response)
                throw MobileAPIError.unavailable(message ?? "二维码无效或目标暂不可用，请重新扫码。")
            }
            selectedDestination = target
        } catch {
            if sequence == scanSequence, scenePhase == .active,
               nativeTourismPrincipal(store.session?.accessToken) == principal {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? String(error.localizedDescription.prefix(200))
                scanError = String(message.prefix(200))
            }
        }
        if sequence == scanSequence { scanBusy = false }
    }

    private func nativeControlledSceneTarget(_ response: [String: Any]) -> [String: Any]? {
        func stringField(_ upper: String, _ lower: String) -> String? {
            let keys = [upper, lower].filter { response[$0] != nil }
            guard !keys.isEmpty,
                  let value = response[keys[0]] as? String,
                  keys.dropFirst().allSatisfy({ (response[$0] as? String) == value }) else { return nil }
            return value
        }
        let availabilityKeys = ["IsAvailable", "isAvailable"].filter { response[$0] != nil }
        guard !availabilityKeys.isEmpty,
              availabilityKeys.allSatisfy({ (response[$0] as? Bool) == true }),
              stringField("ResultCode", "resultCode") == "Ready",
              let id = stringField("Id", "id"), isValidScanIdentifier(id),
              let title = stringField("Title", "title"),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 200,
              let targetPath = stringField("TargetPath", "targetPath"), targetPath.count <= 500,
              let scene = stringField("SceneType", "sceneType") else { return nil }

        let type: String
        let normalizedPath: String
        switch scene {
        case "Attraction": type = "ScenicSpot"; normalizedPath = "/attractions/\(id)"
        case "Activity": type = "Activity"; normalizedPath = "/activities/\(id)"
        case "Product": type = "Product"; normalizedPath = "/products/\(id)"
        case "Hotel": type = "Hotel"; normalizedPath = "/hotels/\(id)"
        case "TravelRoute": type = "TravelRoute"; normalizedPath = "/travel-routes/\(id)"
        case "Ticket":
            let pattern = #"^/attractions/([1-9][0-9]{0,18})/tickets\?ticketTypeId=([1-9][0-9]{0,18})$"#
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: targetPath, range: NSRange(targetPath.startIndex..., in: targetPath)),
                  let attractionRange = Range(match.range(at: 1), in: targetPath),
                  let ticketRange = Range(match.range(at: 2), in: targetPath) else { return nil }
            let attractionID = String(targetPath[attractionRange])
            let ticketID = String(targetPath[ticketRange])
            guard isValidScanIdentifier(attractionID), ticketID == id else { return nil }
            type = "Ticket"
            normalizedPath = "/attractions/\(attractionID)/tickets"
        default: return nil
        }
        guard scene == "Ticket" || targetPath == normalizedPath else { return nil }
        return ["Type": type, "Id": id, "Title": title, "TargetPath": normalizedPath]
    }

    private func nativeControlledSceneMessage(_ response: [String: Any]) -> String? {
        let keys = ["Message", "message"].filter { response[$0] != nil }
        guard let message = response[keys.first ?? ""] as? String,
              keys.dropFirst().allSatisfy({ (response[$0] as? String) == message }),
              !message.isEmpty, message.count <= 200 else { return nil }
        return message
    }

    private func isValidScanIdentifier(_ value: String) -> Bool {
        value.range(of: "^[1-9][0-9]{0,18}$", options: .regularExpression) != nil
            && Int64(value).map { $0 > 0 && String($0) == value } == true
    }

    private var ticketAccessNotice: String {
        switch accessStates["tickets"] {
        case .closed: return "景区门票功能暂未开放，你仍可浏览景点介绍。"
        case .pendingConfirmation: return "景区门票开放状态待确认，请稍后重试；你仍可浏览景点介绍。"
        case .unavailable, nil: return "暂时无法确认景区门票开放状态，请检查网络后重试；你仍可浏览景点介绍。"
        case .open: return "你仍可浏览景点介绍。"
        }
    }

    private var ticketAccessTitle: String {
        accessStates["tickets"] == .closed ? "景区门票暂未开放" : "景区门票暂不可用"
    }

    @ViewBuilder
    private func searchHistorySection(principal: String) -> some View {
        let clearing = clearingHistoryFor.contains(principal)
        HStack {
            Text("最近搜索").font(.system(size: NativeTypography.size(16), weight: .semibold)).foregroundStyle(Brand.ink)
            Spacer()
            if !searchHistory.isEmpty {
                Button("清空") { Task { await clearSearchHistory(principal: principal) } }
                    .font(.system(size: NativeTypography.size(12))).disabled(historyBusy || clearing)
            }
        }
        if historyClearUnconfirmed {
            Text("未收到清空确认，请核对最新记录。").font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
        }
        if historyError != nil && !clearing {
            Button("重试读取搜索记录") { historyRevision += 1 }
                .font(.system(size: NativeTypography.size(12)))
        }
        if clearing || historyBusy {
            ProgressView(clearing ? "正在清空搜索记录…" : "正在加载搜索记录…").tint(Brand.primary)
        } else if historyError == nil && searchHistory.isEmpty {
            Text("暂无搜索记录").font(.system(size: NativeTypography.size(12))).foregroundStyle(Brand.muted)
        }
        if !searchHistory.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Array(searchHistory.enumerated()), id: \.offset) { _, word in
                        Button(word) {
                            keyword = word
                            startSearch(for: word, principal: principal)
                        }
                        .font(.system(size: NativeTypography.size(14))).foregroundStyle(Brand.primary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(red: 0.9, green: 0.95, blue: 0.93), in: Capsule())
                        .disabled(clearing)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func searchDestination(_ result: [String: Any]) -> some View {
        let type = (result["Type"] as? String ?? result["type"] as? String ?? "").lowercased()
        let id = result["Id"] as? String ?? result["id"] as? String ?? ""
        let title = result["Title"] as? String ?? result["title"] as? String ?? "景点"
        let targetPath = result["TargetPath"] as? String ?? result["targetPath"] as? String ?? ""
        let components = URLComponents(string: "https://local.invalid\(targetPath)")
        let pathParts = components?.path.split(separator: "/").map(String.init) ?? []
        let guideRouteIDs = components?.queryItems?.filter { $0.name == "routeId" }.compactMap(\.value) ?? []
        let articleSiteIDs = components?.queryItems?.filter { $0.name == "siteid" }.compactMap(\.value) ?? []
        let parentID = pathParts.count >= 2 && pathParts[0] == "attractions" ? pathParts[1] : ""
        let validID: (String) -> Bool = { value in
            value.range(of: "^[1-9][0-9]{0,18}$", options: .regularExpression) != nil
                && Int64(value).map { $0 > 0 && String($0) == value } == true
        }
        switch type {
        case "scenicspot" where pathParts.count == 2 && pathParts[0] == "attractions" && id == parentID && validID(id):
            if let item = ResourceItem(["Id": id, "Name": title, "ResourceType": "ScenicSpot"]) {
                ResourceDetailView(store: store, item: item, onVisibilityChange: nil)
            }
        case "guideroute" where pathParts.count == 3 && pathParts[0] == "attractions"
            && pathParts[2] == "guide" && validID(parentID) && validID(id)
            && (guideRouteIDs.isEmpty || guideRouteIDs == [id]):
            if let item = ResourceItem(["Id": parentID, "Name": title, "ResourceType": "ScenicSpot"]) {
                ResourceDetailView(store: store, item: item, onVisibilityChange: nil, initialGuideRouteID: id)
            }
        case "ticket" where pathParts.count == 3 && pathParts[0] == "attractions"
            && pathParts[2] == "tickets" && validID(parentID) && validID(id):
            NativeTicketBookingView(store: store, resourceId: parentID, resourceName: title,
                admissionType: "", initialTicketTypeID: id)
        case "activity" where pathParts.count == 2 && pathParts[0] == "activities" && pathParts[1] == id && validID(id):
            ActivityDetailView(store: store, id: id)
        case "product" where pathParts.count == 2 && pathParts[0] == "products" && pathParts[1] == id && validID(id):
            ProductDetailView(store: store, id: id, fallbackCover: result["ImageUrl"] as? String)
        case "hotel" where pathParts.count == 2 && pathParts[0] == "hotels" && pathParts[1] == id && validID(id):
            HotelPublicDetailView(store: store, id: id)
        case "travelroute" where pathParts.count == 2 && pathParts[0] == "travel-routes" && pathParts[1] == id && validID(id):
            TravelRouteDetailView(store: store, id: id)
        case "diningstore" where pathParts.count == 2 && pathParts[0] == "restaurants" && pathParts[1] == id && validID(id):
            DiningPublicDetailView(store: store, id: id)
        case "article" where components?.percentEncodedPath == "/articles/\(id)" && pathParts.count == 2
            && pathParts[0] == "articles" && pathParts[1] == id && validID(id) && components?.fragment == nil
            && components?.queryItems?.count == 1 && articleSiteIDs.count == 1 && validID(articleSiteIDs[0]):
            ArticleDetailView(store: store, id: id, siteID: articleSiteIDs[0])
        default:
            searchDestinationUnavailable()
        }
    }

    private func searchResultIsOpen(_ result: [String: Any]) -> Bool {
        scenePhase == .active && !moduleStatusLoading && searchResultAccess(result) == .open
    }

    private func searchResultAccess(_ result: [String: Any]) -> NativePublicFeatureAccessState {
        let category = switch (result["Type"] as? String ?? result["type"] as? String ?? "").lowercased() {
        case "scenicspot": "map"
        case "guideroute", "article": "articles"
        case "ticket": "tickets"
        case "activity": "activities"
        case "product": "products"
        case "hotel": "hotels"
        case "travelroute": "routes"
        case "diningstore": "dining"
        default: ""
        }
        return accessStates[category] ?? .unavailable
    }

    private func searchDestinationUnavailable() -> some View {
        ContentUnavailableView("内容暂不可用", systemImage: "exclamationmark.circle",
            description: Text("搜索目标与内容类型不匹配，请返回后重试。"))
    }

    @ViewBuilder
    private func searchCover(_ path: String?) -> some View {
        if let url = MobileAPI(store: store).mediaURL(path) {
            CachedRemoteImage(url: url) { Image("Hero").resizable().scaledToFill() }
                .frame(width: 58, height: 58).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Image("Hero").resizable().scaledToFill()
                .frame(width: 58, height: 58).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func loadLanding() async {
        guard !Task.isCancelled, scenePhase == .active else { return }
        hotwords = []
        hotwordsBusy = true
        hotwordsError = false
        defer {
            if !Task.isCancelled, scenePhase == .active { hotwordsBusy = false }
        }
        do {
            let response = try await MobileAPI(store: store).get("/api/JHCTISearch/GetPublicHotwords", noStore: true)
            guard !Task.isCancelled, scenePhase == .active else { return }
            hotwords = try nativePublicHotwords(response)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, scenePhase == .active { hotwordsError = true }
        }
    }

    private func loadSearchHistory(principal: String?) async {
        guard !Task.isCancelled, scenePhase == .active, currentSessionPrincipal == principal else { return }
        if historyPrincipal != principal {
            historyPrincipal = principal
            searchHistory = []
            historyBusy = false
            historyError = nil
            historyClearUnconfirmed = false
        }
        guard let principal, !clearingHistoryFor.contains(principal) else { return }
        historyRequestSequence += 1
        let requestID = historyRequestSequence
        func isCurrentRead() -> Bool {
            !Task.isCancelled && scenePhase == .active
                && currentSessionPrincipal == principal && historyRequestSequence == requestID
        }
        historyBusy = true
        historyError = nil
        defer { if isCurrentRead() { historyBusy = false } }
        do {
            let response = try await MobileAPI(store: store).get("/api/JHCTISearch/GetMyHistory", authenticated: true,
                expectedPrincipal: principal, requireExplicitResponse: true)
            guard isCurrentRead() else { return }
            let words = try nativeSearchHistoryWords(response)
            searchHistory = words
            if words.isEmpty { historyClearUnconfirmed = false }
        } catch is CancellationError { return }
        catch { if isCurrentRead() { historyError = "搜索记录暂时无法加载。" } }
    }

    private func clearSearchHistory(principal: String) async {
        guard scenePhase == .active, currentSessionPrincipal == principal, !historyBusy,
              clearingHistoryFor.insert(principal).inserted else { return }
        historyRequestSequence += 1
        historyClearUnconfirmed = false
        defer {
            clearingHistoryFor.remove(principal)
            if currentSessionPrincipal == principal {
                historyBusy = scenePhase == .active
                historyRevision += 1
            }
        }
        do {
            let result = try await MobileAPI(store: store).delete("/api/JHCTISearch/ClearMyHistory", authenticated: true,
                expectedPrincipal: principal, requireExplicitResponse: true, canRefresh: false)
            guard (result as? String) == "" else { throw MobileAPIError.unavailable("清空搜索记录回执格式异常。") }
            if currentSessionPrincipal == principal { searchHistory = [] }
        } catch {
            if currentSessionPrincipal == principal { historyClearUnconfirmed = true }
        }
    }

    private func loadFeatureStatuses() async {
        moduleStatusLoading = true
        moduleStatusError = false
        accessStates = [:]
        let api = MobileAPI(store: store)
        let modules = DiscoveryCategory.all.filter { $0.featureID.hasPrefix("MODULE-") }
        let moduleStatuses = await api.publicModuleAccessStates(modules.map(\.featureID))
        guard !Task.isCancelled, scenePhase == .active else { return }
        let ticketStatus = await api.featureAccessState("F-TKT-002", forceRefresh: true)
        guard !Task.isCancelled, scenePhase == .active else { return }
        var statuses = Dictionary(uniqueKeysWithValues: modules.map { ($0.id, moduleStatuses[$0.featureID] ?? .unavailable) })
        statuses["tickets"] = ticketStatus
        accessStates = statuses
        moduleStatusError = statuses.values.contains(.unavailable)
        moduleStatusLoading = false
    }

    private func resetSearchResults() {
        cancelSearchRequest()
        resultPage = 1
        resultTotal = 0
        results = []
        continuationToken = nil
        loading = false
        loadingMore = false
        error = nil
        moreError = nil
        moreRequiresRestart = false
    }

    private func cancelSearchRequest() {
        searchSequence += 1
        searchTask?.cancel()
        searchTask = nil
    }

    private func pausePendingSearch() {
        guard loading || loadingMore else { return }
        // 暂停后保留已确认的结果及续页令牌，由用户决定是否重试。
        cancelSearchRequest()
        if loading { error = "搜索已暂停。" }
        if loadingMore { moreError = "加载更多已暂停。" }
        loading = false
        loadingMore = false
    }

    private func startSearch(for term: String, principal requestPrincipal: String?) {
        guard currentSessionPrincipal == requestPrincipal else { return }
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        searchPrincipal = requestPrincipal
        resetSearchResults()
        searchedKeyword = query
        guard !query.isEmpty else { return }
        guard query.utf16.count <= 80 else {
            error = "搜索词最多 80 个字符，请缩短后再试。"
            return
        }
        guard scenePhase != .background else {
            error = "搜索已暂停。"
            return
        }
        loading = true
        let sequence = searchSequence
        searchTask = Task { await searchNow(for: query, principal: requestPrincipal, sequence: sequence) }
    }

    private func searchNow(for query: String, principal requestPrincipal: String?, sequence: Int) async {
        // 请求层可能刷新访问令牌；只要账号与会话仍一致，就应接收本次回执。
        func isCurrent() -> Bool { sequence == searchSequence && currentSessionPrincipal == requestPrincipal }
        defer { if isCurrent() { loading = false; searchTask = nil } }
        guard isCurrent(), !Task.isCancelled else { return }
        do {
            guard let requestPath = searchRequestPath(keyword: query, page: 1),
                  let page = try await MobileAPI(store: store).get(requestPath,
                    authenticated: requestPrincipal != nil,
                    expectedPrincipal: requestPrincipal, requireExplicitResponse: true) as? [String: Any],
                  let parsed = nativeSearchResultPage(page, page: 1, pageSize: 20) else {
                throw MobileAPIError.unavailable("搜索结果格式异常，请重试。")
            }
            guard isCurrent(), !Task.isCancelled else { return }
            results = parsed.rows; resultTotal = parsed.total; resultPage = 1
            continuationToken = parsed.continuationToken
            if requestPrincipal != nil {
                historyRequestSequence += 1
                historyRevision += 1
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(), !Task.isCancelled else { return }
            if (error as? MobileAPIError)?.httpStatusCode == searchContentChangedStatus {
                requireSearchRestart()
                moduleStatusRevision += 1
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    private func startLoadingMore(principal requestPrincipal: String?) {
        guard scenePhase != .background, !loadingMore, !loading, results.count < min(resultTotal, maximumSearchResults),
              !searchedKeyword.isEmpty, searchPrincipal == requestPrincipal,
              currentSessionPrincipal == requestPrincipal else { return }
        loadingMore = true; moreError = nil
        let sequence = searchSequence
        searchTask = Task { await loadMoreSearchResults(principal: requestPrincipal, sequence: sequence) }
    }

    private func loadMoreSearchResults(principal requestPrincipal: String?, sequence: Int) async {
        func isCurrent() -> Bool { sequence == searchSequence && currentSessionPrincipal == requestPrincipal }
        defer { if isCurrent() { loadingMore = false; searchTask = nil } }
        guard isCurrent(), !Task.isCancelled else { return }
        let nextPage = resultPage + 1
        let previousToken = continuationToken
        let api = MobileAPI(store: store)
        do {
            guard let requestPath = searchRequestPath(keyword: searchedKeyword, page: nextPage, continuationToken: previousToken),
                  let response = try await api.get(requestPath,
                    authenticated: requestPrincipal != nil,
                    expectedPrincipal: requestPrincipal, requireExplicitResponse: true) as? [String: Any] else {
                throw MobileAPIError.unavailable("搜索结果格式异常，请重试。")
            }
            guard isCurrent(), !Task.isCancelled else { return }
            if nativeSearchPageIsOutOfRange(response, page: nextPage, pageSize: 20) {
                requireSearchRestart()
                return
            }
            guard let parsed = nativeSearchResultPage(response, page: nextPage, pageSize: 20) else {
                throw MobileAPIError.unavailable("搜索结果格式异常，请重试。")
            }
            if let previousToken, parsed.continuationToken == previousToken {
                throw MobileAPIError.unavailable("搜索续页回执未更新，请重试加载更多。")
            }
            let existingKeys = Set(results.compactMap { row -> String? in
                guard let type = (row["Type"] as? String ?? row["type"] as? String),
                      let id = (row["Id"] as? String ?? row["id"] as? String) else { return nil }
                return "\(type.lowercased()):\(id)"
            })
            let nextKeys = parsed.rows.compactMap { row -> String? in
                guard let type = (row["Type"] as? String ?? row["type"] as? String),
                      let id = (row["Id"] as? String ?? row["id"] as? String) else { return nil }
                return "\(type.lowercased()):\(id)"
            }
            guard nextKeys.count == parsed.rows.count, Set(nextKeys).count == nextKeys.count,
                  existingKeys.isDisjoint(with: nextKeys), parsed.total == resultTotal else {
                requireSearchRestart()
                return
            }
            results.append(contentsOf: parsed.rows); resultPage = nextPage
            continuationToken = parsed.continuationToken
        } catch {
            guard isCurrent(), !Task.isCancelled, !(error is CancellationError) else { return }
            if (error as? MobileAPIError)?.httpStatusCode == searchContentChangedStatus {
                requireSearchRestart()
                moduleStatusRevision += 1
            } else {
                moreError = error.localizedDescription
            }
        }
    }

    private func requireSearchRestart() {
        // 服务端判定旧分页失效后保留关键词，撤下可能已经下线的结果。
        resetSearchResults()
        moreRequiresRestart = true
    }

    private func searchRequestPath(keyword: String, page: Int, continuationToken: String? = nil) -> String? {
        guard page > 0 else { return nil }
        var components = URLComponents()
        components.path = "/api/JHCTISearch/Search"
        var items = [
            URLQueryItem(name: "keyword", value: keyword),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "pageSize", value: "20"),
            // 由 API 使用当前已发布站点，并在续页时核对站点范围。
            URLQueryItem(name: "articleSiteId", value: "0"),
        ]
        if let continuationToken { items.append(URLQueryItem(name: "continuationToken", value: continuationToken)) }
        components.queryItems = items
        // ASP.NET 查询绑定会把未编码的加号解读为空格，保留关键词中的字面加号。
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.string
    }
}
