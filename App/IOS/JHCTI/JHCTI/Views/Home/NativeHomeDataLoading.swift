import SwiftUI
import CoreFoundation

struct NativeHomeLayoutSnapshot {
    let value: [String: Any]
    let deadline: Date?

    init(_ value: Any, fetchedAt: Date, now: Date = Date()) throws {
        guard let layout = value as? [String: Any] else { throw MobileAPIError.unavailable("首页配置格式异常，请重试。") }
        func quickEntryFlag(_ raw: Any?) throws -> Bool? {
            guard let raw else { return nil }
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw MobileAPIError.unavailable("首页快捷入口配置格式异常，请重试。")
            }
            return number.boolValue
        }
        let quickEntries = try quickEntryFlag(layout["HasConfiguredQuickEntries"])
        let camelQuickEntries = try quickEntryFlag(layout["hasConfiguredQuickEntries"])
        if let quickEntries, let camelQuickEntries, quickEntries != camelQuickEntries {
            throw MobileAPIError.unavailable("首页快捷入口配置格式异常，请重试。")
        }
        func milliseconds(_ raw: Any?) throws -> Int64? {
            if raw == nil || raw is NSNull { return nil }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let amount = Int64(exactly: number.doubleValue), amount > 0, amount <= 9_007_199_254_740_991 else {
                throw MobileAPIError.unavailable("首页运营排期格式异常，请重试。")
            }
            return amount
        }
        let pascal = layout["NextComponentChangeAfterMilliseconds"]
        let camel = layout["nextComponentChangeAfterMilliseconds"]
        let first = try milliseconds(pascal)
        let second = try milliseconds(camel)
        if pascal != nil && camel != nil && first != second {
            throw MobileAPIError.unavailable("首页运营排期格式异常，请重试。")
        }
        let deadline = (first ?? second).map { fetchedAt.addingTimeInterval(Double($0) / 1000) }
        if let deadline, deadline <= now { throw MobileAPIError.unavailable("首页运营配置已到更新时间，请重试。") }
        self.value = layout
        self.deadline = deadline
    }
}

private let nativePublicHomePath = "/api/JHCTIHomePage/GetPublicHome"

extension MobileAPI {
    func cachedHomeLayout() -> NativeHomeLayoutSnapshot? {
        guard let cached = NativePublicCache.shared.publicDataSnapshot(for: baseURL.absoluteString + nativePublicHomePath, allowStale: true) else { return nil }
        return try? NativeHomeLayoutSnapshot(cached.value, fetchedAt: cached.fetchedAt)
    }

    func fetchHomeLayout(isCurrent: () -> Bool) async throws -> NativeHomeLayoutSnapshot {
        let value = try await get(nativePublicHomePath)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let receivedAt = Date()
        let layout = try NativeHomeLayoutSnapshot(value, fetchedAt: receivedAt, now: receivedAt)
        NativePublicCache.shared.savePublicData(value, for: baseURL.absoluteString + nativePublicHomePath, fetchedAt: receivedAt)
        return layout
    }
}

@MainActor
extension HomeView {
    func clearExpiredHomeLayout() {
        guard let deadline = homeLayoutDeadline, deadline <= Date() else { return }
        homeLoadGeneration += 1
        homeLayoutDeadline = nil
        components = []
        quickEntryItems = []
        operationComponents = []
        featured = []
        catalogs = []
        configuredOrder = []
        moduleRows = [:]
        moduleErrors = [:]
        quickEntriesConfigured = false
        fallbackShortcutIndices = []
    }

    func load(forceRefresh: Bool = false, cachedLayout: NativeHomeLayoutSnapshot? = nil) async {
        clearExpiredHomeLayout()
        homeLoadGeneration += 1
        let generation = homeLoadGeneration
        let allowStale = cachedLayout != nil
        func isCurrentLoad() -> Bool {
            !Task.isCancelled && generation == homeLoadGeneration
        }
        let hasVisibleContent = !components.isEmpty
        loading = !hasVisibleContent
        error = nil
        if !initialLoadCompleted {
            initialLoadCompleted = true
            onInitialLoadComplete()
        }
        do {
            let api = MobileAPI(store: store)
            var featureUnavailable = false
            func isFeatureOpen(_ featureID: String) async -> Bool {
                if featureID.isEmpty { return true }
                let access = await api.featureAccessState(featureID, allowStale: allowStale, forceRefresh: forceRefresh)
                if !allowStale && access == .unavailable { featureUnavailable = true }
                return access == .open
            }
            func actionOpen(_ key: String, _ path: String) async -> Bool {
                let targets = [key, path].map {
                    $0.prefix { $0 != "?" && $0 != "#" }.lowercased()
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                }
                if targets.contains("group-buy"), !(await isFeatureOpen("F-FNB-007")) { return false }
                if targets.contains("flash-sale"), !(await isFeatureOpen("F-OPS-005")) { return false }
                if targets.contains("coupon-center"), !(await isFeatureOpen("F-OPS-012")) {
                    return await isFeatureOpen("F-OPS-005")
                }
                return true
            }
            let layout: NativeHomeLayoutSnapshot
            if let cachedLayout { layout = cachedLayout }
            else { layout = try await api.fetchHomeLayout(isCurrent: isCurrentLoad) }
            guard isCurrentLoad() else { return }
            if let deadline = layout.deadline, deadline <= Date() {
                throw MobileAPIError.unavailable("首页运营配置已到更新时间，请重试。")
            }
            homeLayoutDeadline = layout.deadline
            let value = layout.value
            let componentRows = value["Components"] as? [[String: Any]] ?? value["components"] as? [[String: Any]] ?? []
            components = componentRows.map { canonicalHomeComponent($0) as? [String: Any] ?? $0 }
            let configuredQuickEntries = components.filter {
                ($0["ComponentType"] as? String ?? $0["componentType"] as? String ?? "").lowercased() == "quickentry"
                    && ($0["IsEnabled"] as? Bool ?? $0["isEnabled"] as? Bool ?? true)
            }.sorted {
                ($0["SortOrder"] as? Int ?? $0["sortOrder"] as? Int ?? 0)
                    < ($1["SortOrder"] as? Int ?? $1["sortOrder"] as? Int ?? 0)
            }
            let validQuickEntries = configuredQuickEntries.filter(isValidHomeQuickEntryTarget)
            let hasConfiguredQuickEntries = value["HasConfiguredQuickEntries"] as? Bool == true
                || value["hasConfiguredQuickEntries"] as? Bool == true || components.contains {
                ($0["ComponentType"] as? String ?? $0["componentType"] as? String ?? "").lowercased() == "quickentry"
            }
            quickEntriesConfigured = hasConfiguredQuickEntries
            var availableQuickEntries: [[String: Any]] = []
            for entry in validQuickEntries {
                if availableQuickEntries.count >= 8 { break }
                let targetType = homeQuickEntryTargetType(entry)
                let pageKey = (entry["InternalPageKey"] as? String ?? entry["internalPageKey"] as? String ?? "").lowercased()
                let title = entry["Title"] as? String ?? entry["title"] as? String ?? ""
                let targetPath = entry["TargetPath"] as? String ?? entry["targetPath"] as? String ?? ""
                let featureID = homeModuleIdForTarget(targetType, pageKey, title, targetPath)
                guard await actionOpen(pageKey, targetPath) else { continue }
                let featureOpen = await isFeatureOpen(featureID)
                guard isCurrentLoad() else { return }
                if featureOpen {
                    availableQuickEntries.append(entry)
                }
            }
            quickEntryItems = availableQuickEntries
            loading = false
            let fallbackShortcutFeatures = [
                "F-TKT-002", "MODULE-SCENIC", "MODULE-DINING", "MODULE-HOTEL",
                "MODULE-ACTIVITY", "MODULE-GUIDE", "MODULE-GUIDE", "MODULE-TRAVEL-ROUTE"
            ]
            var visibleFallbackShortcuts: [Int] = []
            if !hasConfiguredQuickEntries {
                for (index, featureID) in fallbackShortcutFeatures.enumerated() {
                    if visibleFallbackShortcuts.count == 8 { break }
                    let featureOpen = await isFeatureOpen(featureID)
                    guard isCurrentLoad() else { return }
                    if featureOpen {
                        visibleFallbackShortcuts.append(index)
                    }
                }
            }
            fallbackShortcutIndices = visibleFallbackShortcuts
            var visibleOperations: [[String: Any]] = []
            for item in components {
                let componentType = (item["ComponentType"] as? String ?? item["componentType"] as? String ?? "").lowercased()
                guard ["servicestatus", "noticebar", "promobanner"].contains(componentType),
                      item["IsEnabled"] as? Bool ?? item["isEnabled"] as? Bool ?? true else { continue }
                let targetType = (item["TargetType"] as? String ?? item["targetType"] as? String ?? "").lowercased()
                let pageKey = (item["InternalPageKey"] as? String ?? item["internalPageKey"] as? String ?? "").lowercased()
                let title = item["Title"] as? String ?? item["title"] as? String ?? ""
                let targetPath = item["TargetPath"] as? String ?? item["targetPath"] as? String ?? ""
                let featureID = homeModuleIdForTarget(targetType, pageKey, title, targetPath)
                guard await actionOpen(pageKey, targetPath) else { continue }
                let targetOpen = await isFeatureOpen(featureID)
                guard isCurrentLoad() else { return }
                if targetOpen { visibleOperations.append(item) }
            }
            operationComponents = visibleOperations.enumerated().sorted { left, right in
                let leftOrder = left.element["SortOrder"] as? Int ?? left.element["sortOrder"] as? Int ?? 0
                let rightOrder = right.element["SortOrder"] as? Int ?? right.element["sortOrder"] as? Int ?? 0
                return leftOrder == rightOrder ? left.offset < right.offset : leftOrder < rightOrder
            }.map(\.element)
            quickEntriesConfigured = hasConfiguredQuickEntries
            loading = false
            let rawModules = value["AppModules"] as? [[String: Any]] ?? value["appModules"] as? [[String: Any]] ?? [
                ["Key": "featured", "Title": "精选推荐", "IsEnabled": true, "SortOrder": 0],
                ["Key": "activities", "Title": "最新活动", "IsEnabled": true, "SortOrder": 1]
            ]
            let moduleKeyCounts = Dictionary(grouping: rawModules.compactMap { row in
                (row["Key"] as? String ?? row["key"] as? String)?.lowercased()
            }, by: { $0 }).mapValues(\.count)
            let uniqueModules = rawModules.filter { row in
                guard let key = row["Key"] as? String ?? row["key"] as? String else { return false }
                return moduleKeyCounts[key.lowercased()] == 1
            }
            let candidates = uniqueModules.compactMap(CatalogModule.init).sorted { $0.sortOrder < $1.sortOrder }
            var enabled: [CatalogModule] = []
            var published: [String: [[String: Any]]] = [:]
            var catalogErrors: [String: String] = [:]
            for module in candidates {
                let featureEnabled = await isFeatureOpen(module.featureID)
                guard isCurrentLoad() else { return }
                guard featureEnabled else { continue }
                enabled.append(module)
                let pageSize = min(4, module.displayCount)
                do {
                    guard let page = try await api.getPublicCached(module.listPath(pageSize: pageSize),
                        forceRefresh: forceRefresh, allowStale: allowStale) as? [String: Any] else {
                        if module.id == "articles" { catalogErrors[module.id] = "首页文旅资讯分页回执异常，请刷新后重试。" }
                        continue
                    }
                    if module.id == "articles" {
                        guard let parsed = nativePublicCatalogPage(page, page: 1, pageSize: pageSize) else {
                            catalogErrors[module.id] = "首页文旅资讯分页回执异常，请刷新后重试。"
                            continue
                        }
                        guard nativePublicArticleRows(parsed.rows) else {
                            catalogErrors[module.id] = "首页文旅资讯编号无效或重复，请重试。"
                            continue
                        }
                        published[module.id] = parsed.rows
                    } else {
                        published[module.id] = page["data"] as? [[String: Any]] ?? page["Data"] as? [[String: Any]] ?? page["Items"] as? [[String: Any]] ?? []
                    }
                } catch is CancellationError {
                    return
                } catch {
                    if module.id == "articles" { catalogErrors[module.id] = "首页文旅资讯暂时无法加载，请重试。" }
                }
            }
            guard isCurrentLoad() else { return }
            catalogs = enabled
            moduleRows = published
            moduleErrors = catalogErrors
            let featuredModule = uniqueModules.first {
                ($0["Key"] as? String ?? $0["key"] as? String) == "featured"
                    && ($0["IsEnabled"] as? Bool ?? $0["isEnabled"] as? Bool ?? false)
            }
            featuredSortOrder = featuredModule?["SortOrder"] as? Int ?? featuredModule?["sortOrder"] as? Int ?? 0
            configuredOrder = uniqueModules.enumerated().filter {
                $0.element["IsEnabled"] as? Bool ?? $0.element["isEnabled"] as? Bool ?? false
            }
                .sorted { left, right in
                    let leftOrder = left.element["SortOrder"] as? Int ?? left.element["sortOrder"] as? Int ?? 0
                    let rightOrder = right.element["SortOrder"] as? Int ?? right.element["sortOrder"] as? Int ?? 0
                    return leftOrder == rightOrder ? left.offset < right.offset : leftOrder < rightOrder
                }
                .compactMap { $0.element["Key"] as? String ?? $0.element["key"] as? String }
                .filter { key in key == "featured" || enabled.contains(where: { $0.id == key }) }
            featuredTitle = (featuredModule?["Title"] as? String ?? featuredModule?["title"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 } ?? "精选推荐"
            let scenicEnabled = await isFeatureOpen("MODULE-SCENIC")
            guard isCurrentLoad() else { return }
            let excludedRecommendationTypes = Set(["banner", "quickentry", "servicestatus", "noticebar", "promobanner"])
            let configuredRecommendations = components.filter { item in
                let type = (item["ComponentType"] as? String ?? item["componentType"] as? String ?? "").lowercased()
                let enabled = item["IsEnabled"] as? Bool ?? item["isEnabled"] as? Bool ?? true
                return !type.isEmpty && !excludedRecommendationTypes.contains(type) && enabled
            }
            var visibleRecommendations: [[String: Any]] = []
            for item in configuredRecommendations {
                guard let typeValue = homeRecommendationTargetType(item) else { continue }
                let type = typeValue.lowercased()
                guard ["internalpage", "scenicspot", "ticket", "article", "activity", "product", "hotel", "travelroute", "diningstore"].contains(type) else { continue }
                if type == "internalpage" {
                    guard homeRecommendationInternalPageKey(item) != nil else { continue }
                } else {
                    guard isValidHomeRecommendationTargetID(homeRecommendationTargetID(item)) else { continue }
                }
                let pageKey = (item["InternalPageKey"] as? String ?? item["internalPageKey"] as? String ?? "").lowercased()
                let title = item["Title"] as? String ?? item["title"] as? String ?? ""
                let targetPath = item["TargetPath"] as? String ?? item["targetPath"] as? String ?? ""
                let featureID = homeModuleIdForTarget(type, pageKey, title, targetPath)
                guard await actionOpen(pageKey, targetPath) else { continue }
                let targetModuleOpen = await isFeatureOpen(featureID)
                guard isCurrentLoad() else { return }
                if targetModuleOpen {
                    visibleRecommendations.append(item)
                }
            }
            if !visibleRecommendations.isEmpty {
                featured = visibleRecommendations
            } else if featuredModule != nil && scenicEnabled {
                let response: [String: Any]?
                do {
                    response = try await api.getPublicCached("/api/JHCTITourismResource/GetPublicPage?page=1&pageSize=8",
                        forceRefresh: forceRefresh, allowStale: allowStale) as? [String: Any]
                } catch is CancellationError {
                    return
                } catch {
                    response = nil
                }
                guard isCurrentLoad() else { return }
                featured = response?["data"] as? [[String: Any]] ?? response?["Data"] as? [[String: Any]] ?? []
            } else { featured = [] }
            if featureUnavailable { error = "服务状态暂时无法确认" }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentLoad() else { return }
            if !hasVisibleContent { self.error = "首页暂时无法加载" }
        }
        guard isCurrentLoad() else { return }
        loading = false
        if !initialLoadCompleted {
            initialLoadCompleted = true
            onInitialLoadComplete()
        }
    }
}
