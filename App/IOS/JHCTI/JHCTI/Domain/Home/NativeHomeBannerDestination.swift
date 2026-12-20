import Foundation

func homeBannerSlideWithDefaultTarget(_ slide: [String: Any], banner: [String: Any]) -> [String: Any] {
    let keys = ["TargetPath", "targetPath"]
    // 显式空字符串和冲突字段保留给地址校验，只为缺省值继承默认地址。
    guard keys.allSatisfy({ slide[$0] == nil || slide[$0] is NSNull }) else { return slide }
    let defaultTarget = consistentHomeStringField(banner, upperKey: "TargetPath", lowerKey: "targetPath")
    guard defaultTarget.isValid, let path = defaultTarget.value else { return slide }
    var resolved = slide
    resolved.removeValue(forKey: "targetPath")
    resolved["TargetPath"] = path
    return resolved
}

struct NativeHomeBannerDestination {
    let path: String
    let id: String?
    let siteID: String
    let guideRouteID: String?
    let featureID: String?

    init?(rawPath: String) {
        guard let target = normalizeHomeBannerTargetPath(rawPath),
              target.hasPrefix("/"), !target.hasPrefix("//"),
              !target.contains("\\"), !target.contains(".."),
              let components = URLComponents(string: "https://jhcti.invalid\(target)"),
              components.host == "jhcti.invalid", components.scheme == "https" else { return nil }

        let articleTarget = components.path == "/subpackages/tourism/article/index"
        let detailTargets: Set<String> = [
            "/subpackages/activities/activity/index", "/subpackages/tourism/article/index",
            "/subpackages/commerce/product/index", "/subpackages/tourism/hotel/index",
            "/subpackages/dining/restaurant/index", "/subpackages/tourism/route/index",
            "/subpackages/tourism/resource/index", "/subpackages/tourism/facility/index"
        ]
        let guideTarget = components.path == "/subpackages/tourism/resource/index"
        let allowedQueryNames = articleTarget ? Set(["id", "siteid"])
            : guideTarget ? Set(["id", "guideRouteId"])
            : detailTargets.contains(components.path) ? Set(["id"]) : []
        let queryItems = components.queryItems ?? []
        guard queryItems.allSatisfy({ allowedQueryNames.contains($0.name) }) else { return nil }

        let idItems = queryItems.filter { $0.name == "id" }
        let targetID = idItems.count == 1 ? idItems.first?.value : nil
        let validTargetID = targetID.flatMap { value -> String? in
            guard isValidHomeRecommendationTargetID(value) else { return nil }
            return value
        }
        guard !detailTargets.contains(components.path) || validTargetID != nil else { return nil }

        let siteItems = queryItems.filter { $0.name == "siteid" }
        guard !articleTarget || (siteItems.count <= 1 && siteItems.allSatisfy { item in
            item.value.map { isValidHomeRecommendationTargetID($0) } == true
        }) else { return nil }

        let guideRouteItems = queryItems.filter { $0.name == "guideRouteId" }
        guard guideTarget ? (guideRouteItems.count <= 1 && guideRouteItems.allSatisfy { item in
            item.value.map { isValidHomeRecommendationTargetID($0) } == true
        }) : guideRouteItems.isEmpty else { return nil }

        path = components.path
        id = validTargetID
        siteID = siteItems.first?.value ?? "1"
        guideRouteID = guideRouteItems.first?.value
        switch components.path {
        case "/pages/map/index": featureID = rawPath.split(separator: "?", maxSplits: 1).first == "/tickets" ? "F-TKT-002" : "MODULE-SCENIC"
        case "/subpackages/tourism/resource/index": featureID = guideRouteItems.isEmpty ? "MODULE-SCENIC" : "MODULE-GUIDE"
        case "/subpackages/tourism/facility/index": featureID = "MODULE-SCENIC"
        case "/subpackages/activities/activity/index", "/subpackages/activities/activities/index": featureID = "MODULE-ACTIVITY"
        case "/subpackages/tourism/article/index", "/subpackages/tourism/articles/index",
             "/subpackages/tourism/intangible-heritage/index": featureID = "MODULE-GUIDE"
        case "/subpackages/commerce/product/index", "/subpackages/commerce/products/index": featureID = "MODULE-PRODUCT"
        case "/subpackages/tourism/hotel/index", "/subpackages/tourism/hotels/index": featureID = "MODULE-HOTEL"
        case "/subpackages/dining/restaurant/index", "/subpackages/dining/restaurants/index": featureID = "MODULE-DINING"
        case "/subpackages/tourism/route/index", "/subpackages/tourism/routes/index": featureID = "MODULE-TRAVEL-ROUTE"
        case "/pages/discover/index", "/pages/profile/index", "/subpackages/coupons/index": featureID = nil
        default: return nil
        }
    }
}
