import SwiftUI
import UIKit

private struct SupportedCouponCampaign: Identifiable {
    let id: String
    let name: String
}

private struct SupportedCouponStore: Identifiable {
    let id: String
    let name: String
    let merchantName: String
    let address: String?
    let canRedeem: Bool?
    let latitude: Double?
    let longitude: Double?
    let coordinateSystem: String?
}

private struct SupportedCouponStoresPage {
    let campaigns: [SupportedCouponCampaign]
    let campaignID: String
    let stores: [SupportedCouponStore]
    let page: Int
    let total: Int
}

private enum SupportedCouponStoresError: Error {
    case invalidResponse
    case pageOutOfRange
}

private enum SupportedCouponStoresResponse {
    static let pageSize = 20

    private static func field(_ row: [String: Any], _ name: String) -> Any? {
        if let value = row[name] { return value }
        return row[name.prefix(1).lowercased() + String(name.dropFirst())]
    }

    private static func identifier(_ value: Any?) -> String? {
        guard let text = value as? String, let number = Int64(text), number > 0,
              String(number) == text else { return nil }
        return text
    }

    static func parse(_ value: Any?, requestedID: String, requestedPage: Int) throws -> SupportedCouponStoresPage {
        guard let response = value as? [String: Any],
              let campaignRows = field(response, "Campaigns") as? [[String: Any]],
              let selectedID = field(response, "CampaignId") as? String else {
            throw SupportedCouponStoresError.invalidResponse
        }
        let campaigns = try campaignRows.map { row in
            guard let id = identifier(field(row, "Id")), let name = field(row, "Name") as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SupportedCouponStoresError.invalidResponse
            }
            return SupportedCouponCampaign(id: id, name: name)
        }
        guard Set(campaigns.map(\.id)).count == campaigns.count,
              (campaigns.isEmpty ? selectedID == "0" : campaigns.contains { $0.id == selectedID }),
              let pageData = field(response, "Stores") as? [String: Any],
              let storeRows = field(pageData, "Data") as? [[String: Any]],
              let page = field(pageData, "Page") as? Int,
              let pageSize = field(pageData, "PageSize") as? Int,
              let pageCount = field(pageData, "PageCount") as? Int,
              let total = field(pageData, "DataCount") as? Int, total >= 0 else {
            throw SupportedCouponStoresError.invalidResponse
        }
        let expectedPage = selectedID == requestedID ? requestedPage : 1
        guard page == expectedPage, pageSize == Self.pageSize,
              pageCount == Int((Int64(total) + Int64(Self.pageSize) - 1) / Int64(Self.pageSize)) else {
            throw SupportedCouponStoresError.invalidResponse
        }
        if requestedPage > 1, selectedID == requestedID, requestedPage > pageCount {
            throw SupportedCouponStoresError.pageOutOfRange
        }
        let expectedRows = total == 0 ? 0 : min(Self.pageSize, total - (expectedPage - 1) * Self.pageSize)
        guard storeRows.count == expectedRows else { throw SupportedCouponStoresError.invalidResponse }
        let stores = try storeRows.map { row in
            let rawAddress = field(row, "Address")
            let rawLatitude = field(row, "Latitude")
            let rawLongitude = field(row, "Longitude")
            let rawSystem = field(row, "CoordinateSystem")
            let rawCanRedeem = field(row, "CanRedeem")
            guard let id = identifier(field(row, "Id")),
                  let name = field(row, "Name") as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let merchant = field(row, "MerchantName") as? String,
                  !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  rawAddress == nil || rawAddress is NSNull || rawAddress is String,
                  rawLatitude == nil || rawLatitude is NSNull || rawLatitude is NSNumber,
                  rawLongitude == nil || rawLongitude is NSNull || rawLongitude is NSNumber,
                  rawSystem == nil || rawSystem is NSNull || rawSystem is String,
                  rawCanRedeem == nil || rawCanRedeem is Bool else {
                throw SupportedCouponStoresError.invalidResponse
            }
            return SupportedCouponStore(id: id, name: name, merchantName: merchant, address: rawAddress as? String,
                                        canRedeem: rawCanRedeem as? Bool, latitude: (rawLatitude as? NSNumber)?.doubleValue,
                                        longitude: (rawLongitude as? NSNumber)?.doubleValue,
                                        coordinateSystem: rawSystem as? String)
        }
        guard Set(stores.map(\.id)).count == stores.count else { throw SupportedCouponStoresError.invalidResponse }
        return SupportedCouponStoresPage(campaigns: campaigns, campaignID: selectedID,
                                         stores: stores, page: expectedPage, total: total)
    }

}

struct NativeCouponSupportedStoresView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var store: SessionStore
    let revision: Int

    @State private var requestedID = "0"
    @State private var requestedPage = 1
    @State private var retry = 0
    @State private var lastRevision: Int?
    @State private var result: SupportedCouponStoresPage?
    @State private var resultRequestID: String?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        let current = resultRequestID == requestedID ? result : nil
        let selectedID = current?.campaignID ?? requestedID
        VStack(alignment: .leading, spacing: 12) {
            Text("按消费券活动查看可用门店；到店使用仍以核销预检结果为准。")
                .font(.caption).foregroundStyle(Brand.muted)
            if let campaigns = result?.campaigns, campaigns.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(campaigns) { campaign in
                            Button(campaign.name) {
                                requestedID = campaign.id; requestedPage = 1; retry += 1
                            }
                            .buttonStyle(.bordered)
                            .tint(selectedID == campaign.id ? Brand.primary : Brand.muted)
                            .disabled(loading && selectedID == campaign.id)
                            .frame(minHeight: 44)
                            .accessibilityAddTraits(selectedID == campaign.id ? .isSelected : [])
                        }
                    }
                }
            } else if let campaign = result?.campaigns.first {
                Text(campaign.name).font(.headline).foregroundStyle(Brand.ink)
            }
            LazyVStack(spacing: 10) {
                ForEach(current?.stores ?? []) { location in
                    SupportedCouponStoreCard(store: store, location: location)
                }
            }
            if loading { ProgressView("正在加载支持门店…").frame(maxWidth: .infinity).padding(16) }
            if let error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Button("重试") {
                        if result == nil { requestedPage = 1 }
                        retry += 1
                    }.buttonStyle(.bordered).tint(Brand.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
            }
            if !loading, error == nil, current?.stores.isEmpty == true {
                Text(current?.campaigns.isEmpty == true ? "当前没有可查询门店的消费券活动。" : "这张消费券暂无可展示的支持门店。")
                    .font(.caption).foregroundStyle(Brand.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            if !loading, error == nil, let current, current.stores.count < current.total {
                Button("加载更多门店") {
                    resultRequestID = current.campaignID
                    requestedID = current.campaignID; requestedPage = current.page + 1
                }
                .buttonStyle(.bordered).tint(Brand.primary).frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(requestedID)-\(requestedPage)-\(retry)-\(revision)-\(scenePhase == .active)") {
            guard scenePhase == .active else { result = nil; loading = false; return }
            // 名单已清空或用户主动刷新时，不能从原来的续页开始累积。
            if requestedPage > 1, result == nil || lastRevision != revision {
                result = nil
                requestedPage = 1
                return
            }
            lastRevision = revision
            await load()
        }
    }

    @MainActor private func load() async {
        let campaignID = requestedID
        let page = requestedPage
        loading = true; error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let api = MobileAPI(store: store)
            let path = "/api/JHCTICouponClaim/GetPublicSupportedStores?campaignId=\(campaignID)&page=\(page)&pageSize=\(SupportedCouponStoresResponse.pageSize)"
            let response: Any
            do {
                response = try await api.get(path, timeoutInterval: 12)
            } catch let MobileAPIError.rejected(statusCode, _, retryAfter) where statusCode == 503 && (retryAfter ?? 0) > 0 {
                // 等待服务端退避后补查原页；任务取消时不再发送。
                let delay = (retryAfter ?? 0) * 1_000 + Int.random(in: 250...1_000)
                try await Task.sleep(for: .milliseconds(delay))
                try Task.checkCancellation()
                response = try await api.get(path, timeoutInterval: 12)
            }
            let parsed = try SupportedCouponStoresResponse.parse(response, requestedID: campaignID, requestedPage: page)
            guard !Task.isCancelled else { return }
            if page > 1, let current = result, current.campaignID == parsed.campaignID {
                let seen = Set(current.stores.map(\.id))
                let stores = current.stores + parsed.stores
                if current.page + 1 != parsed.page || current.total != parsed.total
                    || parsed.stores.contains(where: { seen.contains($0.id) })
                    || stores.count != min(parsed.page * SupportedCouponStoresResponse.pageSize, parsed.total) {
                    result = nil
                    requestedPage = 1
                    return
                }
                result = SupportedCouponStoresPage(campaigns: parsed.campaigns, campaignID: parsed.campaignID,
                                                   stores: stores, page: parsed.page, total: parsed.total)
            } else if page > 1, parsed.page > 1 {
                result = nil
                requestedPage = 1
            } else { result = parsed }
            resultRequestID = campaignID
        } catch SupportedCouponStoresError.pageOutOfRange {
            if !Task.isCancelled {
                result = nil
                requestedPage = 1
            }
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? MobileAPIError)?.httpStatusCode == 403 {
                result = nil
                self.error = "消费券支持门店暂未开放查询。"
            } else {
                self.error = "暂时无法加载支持门店。"
            }
        }
    }
}

private struct SupportedCouponMapPlace: Identifiable {
    let id: String
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double
}

private struct SupportedCouponStoreCard: View {
    @Environment(\.openURL) private var openURL
    let store: SessionStore
    let location: SupportedCouponStore

    @State private var searchState = "idle"
    @State private var places = [SupportedCouponMapPlace]()
    @State private var searchTerm = ""
    @State private var searchTerms = [String]()
    @State private var searchRevision = 0
    @State private var copied = false

    private var terms: [String] {
        let values = [location.name, location.address ?? ""].map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        }.filter { !$0.isEmpty }
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private var coordinate: (latitude: Double, longitude: Double)? {
        guard let latitude = location.latitude, let longitude = location.longitude,
              let system = location.coordinateSystem?.trimmingCharacters(in: .whitespacesAndNewlines),
              !system.isEmpty, system.uppercased() != "UNKNOWN",
              let point = MapCoordinate.wgs84(latitude: latitude, longitude: longitude, system: system),
              point.latitude != 0 || point.longitude != 0 else { return nil }
        return (point.latitude, point.longitude)
    }

    private var mapSearchKeyword: String {
        let address = location.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return address.isEmpty ? "\(location.name) 扬州市江都区" : address
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(location.name).font(.subheadline.weight(.semibold))
                    .foregroundStyle(location.canRedeem == false ? Brand.muted : Brand.ink)
                Spacer(minLength: 8)
                if location.canRedeem == false { Text("待支持").font(.caption).foregroundStyle(Brand.muted) }
            }
            if location.merchantName != location.name {
                Text(location.merchantName).font(.caption).foregroundStyle(Brand.muted)
            }
            Button {
                if let point = coordinate, openMap(latitude: point.latitude, longitude: point.longitude, name: location.name) {
                    return
                }
                if searchState == "ready" || searchState == "empty" || searchState == "error" { searchState = "idle" }
                else { searchTerms = terms; searchRevision += 1 }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(location.address?.isEmpty == false ? location.address ?? "" : "地址暂未公布")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(coordinate == nil ? "地图搜索" : "去导航")
                }
                .font(.caption).foregroundStyle(Brand.primary).frame(minHeight: 44)
            }
            .buttonStyle(.plain).disabled(searchState == "loading")
            .accessibilityLabel("\(coordinate == nil ? "在地图搜索" : "导航到")\(location.name)")
            if searchState == "loading" { ProgressView("正在搜索地图…").font(.caption) }
            if searchState == "empty" {
                Text("地图暂未找到匹配地点。").font(.caption).foregroundStyle(Brand.muted)
            }
            if searchState == "error" {
                Text("地图搜索暂时不可用。").font(.caption).foregroundStyle(.red)
            }
            if searchState == "ready" {
                Text("请选择匹配的地点").font(.caption.weight(.semibold))
                ForEach(places) { place in
                    Button {
                        if !openMap(latitude: place.latitude, longitude: place.longitude, name: place.name) {
                            searchState = "error"
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name)
                            if !place.address.isEmpty { Text(place.address).font(.caption2).foregroundStyle(Brand.muted) }
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.buttonStyle(.plain).foregroundStyle(Brand.primary)
                }
            }
            if searchState != "idle" && searchState != "loading" {
                HStack(spacing: 12) {
                    if searchState == "error" { Button("重试") { searchTerms = terms; searchRevision += 1 } }
                    if searchState == "error" || searchState == "empty", let url = mapURL(query: mapSearchKeyword) {
                        Link("在 Apple 地图搜索", destination: url)
                    }
                    if searchState == "ready", terms.count > 1, searchTerm != terms[1] {
                        Button("按地址搜索") { searchTerms = [terms[1]]; searchRevision += 1 }
                    }
                }.font(.caption).buttonStyle(.borderless)
            }
            Button(location.address?.isEmpty == false ? "复制地址" : "复制门店名") { copyAddress() }
                .font(.caption).buttonStyle(.borderless)
            if copied { Text("已复制").font(.caption2).foregroundStyle(Brand.primary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(location.canRedeem == false ? Color(uiColor: .secondarySystemBackground) : Color.white,
                    in: RoundedRectangle(cornerRadius: 14))
        .task(id: searchRevision) {
            guard searchRevision > 0 else { return }
            await searchMap(searchTerms)
        }
    }

    private func openMap(latitude: Double, longitude: Double, name: String) -> Bool {
        guard let url = mapURL(query: name, coordinate: (latitude, longitude)) else { return false }
        openURL(url)
        return true
    }

    private func mapURL(query: String, coordinate: (latitude: Double, longitude: Double)? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "https"; components.host = "maps.apple.com"
        var items = [URLQueryItem(name: "q", value: query)]
        if let coordinate {
            items.append(URLQueryItem(name: "ll", value: "\(coordinate.latitude),\(coordinate.longitude)"))
        }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    private func copyAddress() {
        UIPasteboard.general.string = location.address?.isEmpty == false ? location.address : location.name
        copied = true
    }

    @MainActor private func searchMap(_ keywords: [String]) async {
        guard !keywords.isEmpty else { return }
        searchState = "loading"; places = []
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?+#"))
        do {
            for term in keywords {
                guard let encoded = term.addingPercentEncoding(withAllowedCharacters: allowed) else { continue }
                let path = "/api/JHCTIMap/SearchPublicPois?facilityType=Other&southLatitude=32.28&northLatitude=32.82" +
                    "&westLongitude=119.40&eastLongitude=119.93&keyword=\(encoded)"
                guard let response = try await MobileAPI(store: store).get(path, timeoutInterval: 12) as? [[String: Any]] else {
                    throw SupportedCouponStoresError.invalidResponse
                }
                guard !Task.isCancelled else { return }
                let candidates = response.enumerated().compactMap { index, row -> SupportedCouponMapPlace? in
                    guard let name = row["Name"] as? String, !name.isEmpty,
                          let latitude = row["Latitude"] as? Double,
                          let longitude = row["Longitude"] as? Double,
                          let system = row["CoordinateSystem"] as? String,
                          let point = MapCoordinate.wgs84(latitude: latitude, longitude: longitude, system: system),
                          point.latitude != 0 || point.longitude != 0 else { return nil }
                    return SupportedCouponMapPlace(id: "\(index)-\(name)", name: name,
                                                   address: row["Address"] as? String ?? "",
                                                   latitude: point.latitude, longitude: point.longitude)
                }.prefix(5)
                if !candidates.isEmpty {
                    places = Array(candidates); searchTerm = term; searchState = "ready"; return
                }
            }
            searchState = "empty"
        } catch {
            if !Task.isCancelled { searchState = "error" }
        }
    }
}
