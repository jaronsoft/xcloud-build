import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

struct MerchantActivityWorkView: View {
    @ObservedObject var store: SessionStore
    let merchantID: String
    @State private var rows: [[String: Any]] = []
    @State private var total = 0
    @State private var page = 1
    @State private var loading = false
    @State private var saving = false
    @State private var submittingID = ""
    @State private var writeState: MerchantActivityWriteState = .unavailable
    @State private var reviewedWriteID: UUID?
    @State private var recoveredActivityID: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var editing: [String: Any]?
    @State private var name = ""
    @State private var description = ""
    @State private var venue = ""
    @State private var organizer = ""
    @State private var contactPhone = ""
    @State private var imageURLs: [String] = []
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var imageUpload: Task<Void, Never>?
    @State private var imageError: String?
    @State private var draftID = UUID()
    @State private var signupStart = ""
    @State private var signupEnd = ""
    @State private var activityStart = ""
    @State private var activityEnd = ""
    @State private var capacity = "100"
    @State private var revision = 0
    @State private var requestSequence = 0

    private var principal: String? { nativeTourismPrincipal(store.session?.accessToken) }
    private var writeNeedsReview: Bool { writeState != .ready }
    private var isReadOnly: Bool { Self.intValue(editing?["ReviewStatus"] ?? editing?["reviewStatus"], fallback: -1) == 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let notice { Text(notice).font(.caption).foregroundStyle(Brand.primary) }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                writeStatus
                if let resource = editing {
                    activityEditor(resource)
                } else {
                    HStack {
                        Button("新建活动") { openNew() }.buttonStyle(.borderedProminent).tint(Brand.primary)
                            .disabled(loading || writeNeedsReview || !submittingID.isEmpty)
                        Button(writeNeedsReview ? "刷新并核对" : "刷新") { Task { await load(page: 1, reviewingWrite: true) } }
                            .buttonStyle(.bordered).disabled(loading || !submittingID.isEmpty)
                    }
                    if loading && rows.isEmpty { ProgressView("正在读取活动…") }
                    if !loading && error == nil && rows.isEmpty { Text("当前商户暂无经营活动。").foregroundStyle(Brand.muted) }
                    ForEach(rows.indices, id: \.self) { index in activityCard(rows[index]) }
                    if !loading && rows.count < total {
                        Button(page >= (total + 19) / 20 ? "返回第一页" : "下一页") {
                            Task { await load(page: page >= (total + 19) / 20 ? 1 : page + 1) }
                        }.buttonStyle(.bordered).frame(maxWidth: .infinity).disabled(loading)
                    }
                }
            }
            .padding(16)
        }
        .background(Brand.background)
        .safeAreaInset(edge: .bottom) {
            if let editing, !isReadOnly {
                HStack(spacing: 12) {
                    Button("返回活动列表") { self.editing = nil; resetDraft(); error = nil }
                        .buttonStyle(.bordered).disabled(saving)
                    Button { Task { await saveDraft(resource: editing) } } label: {
                        Text(saving ? "正在保存…" : "保存草稿").frame(maxWidth: .infinity, minHeight: 24)
                    }.buttonStyle(.borderedProminent).tint(Brand.primary)
                        .disabled(saving || writeNeedsReview || imageUpload != nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .navigationTitle(editing == nil ? "经营活动" : (Self.text(editing?["Id"]) == "0" ? "新建经营活动" : "编辑活动"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(revision)-\(merchantID)-\(principal ?? "")") { if editing == nil { await load(page: 1) } }
        .onChange(of: principal) { _, _ in
            requestSequence += 1; rows = []; total = 0; editing = nil; resetDraft()
            error = nil; notice = nil; loading = false; saving = false; submittingID = ""
            reviewedWriteID = nil; recoveredActivityID = nil; refreshWriteState()
        }
        .onDisappear { requestSequence += 1; editing = nil; resetDraft() }
        .onChange(of: selectedPhoto) { _, item in if let item { startImageUpload(item) } }
    }

    @ViewBuilder private var writeStatus: some View {
        switch writeState {
        case .ready: EmptyView()
        case .sending:
            if !saving && submittingID.isEmpty { Text("活动请求仍在处理，请稍后刷新。") }
        case .unavailable:
            Text("暂时无法读取活动待核对记录。请刷新后重试。").font(.caption).foregroundStyle(.orange)
        case .pending:
            Text(editing == nil ? "活动写入结果待核对。请刷新列表，确认原草稿或审核状态。" : "活动写入结果待核对。请返回活动列表查看。")
                .font(.caption).foregroundStyle(.orange)
            if editing == nil, !loading, let reviewedWriteID, let principal {
                Button(recoveredActivityID == nil ? "已核对，恢复活动操作" : "已核对，打开原活动") {
                    if let activityID = recoveredActivityID {
                        Task { await openEditor(id: activityID, expectedPrincipal: principal, recoveryID: reviewedWriteID) }
                    } else {
                        _ = acknowledgeReviewedWrite(reviewedWriteID, principal: principal)
                    }
                }.buttonStyle(.bordered)
                if recoveredActivityID != nil, error != nil {
                    Button("已核对，仅恢复活动操作") { _ = acknowledgeReviewedWrite(reviewedWriteID, principal: principal) }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func refreshWriteState() {
        writeState = principal.map { store.merchantActivityWriteState(principal: $0, merchantID: merchantID) } ?? .unavailable
        if let reviewedWriteID, writeState != .pending(reviewedWriteID) { self.reviewedWriteID = nil; recoveredActivityID = nil }
    }

    @MainActor private func acknowledgeReviewedWrite(_ id: UUID, principal: String) -> Bool {
        guard self.principal == principal, reviewedWriteID == id, !loading else { return false }
        let acknowledged = store.acknowledgeMerchantActivityWrite(principal: principal, merchantID: merchantID, id: id)
        refreshWriteState()
        error = acknowledged ? nil : "待核对记录未能清理，请刷新后重试。"
        return acknowledged
    }

    private func activityCard(_ row: [String: Any]) -> some View {
        let id = Self.text(row["Id"] ?? row["id"])
        let status = Self.intValue(row["ReviewStatus"] ?? row["reviewStatus"], fallback: -1)
        let publication = Self.text(row["PublicationStatus"] ?? row["publicationStatus"])
        let remark = Self.text(row["ReviewRemark"] ?? row["reviewRemark"])
        return VStack(alignment: .leading, spacing: 8) {
            Text(Self.text(row["Name"] ?? row["name"]).isEmpty ? "未命名活动" : Self.text(row["Name"] ?? row["name"]))
                .font(.system(size: NativeTypography.size(16), weight: .semibold))
            Text("审核状态：\(Self.reviewLabel(status))\(publication.isEmpty ? "" : " · \(publication)")")
                .font(.caption).foregroundStyle(Brand.muted)
            if !remark.isEmpty { Text("审核意见：\(remark)").font(.caption).foregroundStyle(Brand.muted) }
            HStack(spacing: 10) {
                Button(status == 1 ? "审核中" : "编辑资料") { Task { await openEditor(id: id) } }
                    .buttonStyle(.bordered).disabled(status == 1 || writeNeedsReview || !submittingID.isEmpty)
                if status == 0 || status == 3 {
                    Button(submittingID == id ? "提交中…" : "提交审核") { Task { await submit(id: id) } }
                        .buttonStyle(.borderedProminent).tint(Brand.primary).disabled(writeNeedsReview || !submittingID.isEmpty)
                }
            }
        }
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private func activityEditor(_ resource: [String: Any]) -> some View {
        activitySection("基本资料") {
            field("活动名称", text: $name, limit: 160)
            field("举办地点", text: $venue, limit: 200)
            field("主办方", text: $organizer, limit: 160)
            field("联系电话", text: $contactPhone, limit: 24)
            field("活动介绍", text: $description, limit: 4000, multiline: true)
        }.disabled(isReadOnly || saving)
        activitySection("活动图片") {
            if !imageURLs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(imageURLs.enumerated()), id: \.offset) { index, path in
                            VStack(alignment: .leading, spacing: 5) {
                                AsyncImage(url: MobileAPI(store: store).mediaURL(path)) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Image(systemName: "photo").foregroundStyle(Brand.muted)
                                }
                                .frame(width: 94, height: 72).background(Brand.background).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                Text(index == 0 ? "封面" : "图片 \(index + 1)").font(.caption)
                                if !isReadOnly {
                                    Button("移除") { imageURLs.remove(at: index) }
                                        .font(.caption).accessibilityLabel("移除第 \(index + 1) 张活动图片")
                                }
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            if !isReadOnly {
                let pickerTitle = imageUpload == nil ? "从相册添加图片" : "正在上传图片…"
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(pickerTitle, systemImage: "photo.badge.plus")
                }.buttonStyle(.bordered).disabled(imageUpload != nil || imageURLs.count >= 20)
                Text("最多 20 张，第一张作为封面。").font(.footnote).foregroundStyle(Brand.ink)
            }
            if let imageError { Text(imageError).font(.footnote).foregroundStyle(.red) }
        }.disabled(saving)
        activitySection("时间与名额") {
            Text("北京时间").font(.footnote).foregroundStyle(Brand.ink)
            dateField("报名开始", value: $signupStart)
            dateField("报名截止", value: $signupEnd)
            if Self.array(resource["Sessions"] ?? resource["sessions"]).isEmpty {
                Divider()
                dateField("活动开始", value: $activityStart)
                dateField("活动结束", value: $activityEnd)
                field("报名名额", text: $capacity, limit: 7)
                    .keyboardType(.numberPad)
            } else {
                Text("已配置分场次报名，场次在管理端维护。")
                    .font(.caption).foregroundStyle(Brand.muted)
            }
        }.disabled(isReadOnly || saving)
        if isReadOnly {
            Text("活动正在审核中，当前只能查看。").font(.caption).foregroundStyle(Brand.muted)
        }
    }

    private func activitySection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func dateField(_ label: String, value: Binding<String>) -> some View {
        MerchantActivityDateField(label: label, value: value)
    }

    private func field(_ title: String, text: Binding<String>, limit: Int, multiline: Bool = false, placeholder: String = "") -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(Brand.muted)
            if multiline {
                TextEditor(text: text).frame(minHeight: 86).padding(5)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .onChange(of: text.wrappedValue) { _, value in if value.count > limit { text.wrappedValue = String(value.prefix(limit)) } }
            } else {
                TextField(placeholder.isEmpty ? title : placeholder, text: text).textFieldStyle(.roundedBorder)
                    .onChange(of: text.wrappedValue) { _, value in if value.count > limit { text.wrappedValue = String(value.prefix(limit)) } }
            }
        }
    }

    @MainActor private func load(page targetPage: Int, reviewingWrite: Bool = false) async {
        guard Int64(merchantID).map({ $0 > 0 }) == true,
              let token = store.session?.accessToken,
              let requestedPrincipal = nativeTourismPrincipal(token), principal == requestedPrincipal else {
            rows = []; total = 0; error = "当前账号或商户范围无效，请返回工作台重新进入。"; loading = false; return
        }
        requestSequence += 1; let sequence = requestSequence
        reviewedWriteID = nil; recoveredActivityID = nil
        refreshWriteState()
        let writeAtStart = writeState
        loading = true; error = nil; notice = nil
        do {
            guard let response = try await MobileAPI(store: store).get(
                "/api/JHCTIActivity/GetMyMerchantActivityPage?merchantId=\(merchantID)&page=\(targetPage)&pageSize=20", authenticated: true,
                expectedPrincipal: requestedPrincipal
            ) as? [String: Any],
            let loaded = response["data"] as? [[String: Any]] ?? response["Data"] as? [[String: Any]] else {
                throw MobileAPIError.unavailable("活动列表响应格式异常，请重试。")
            }
            let count = Self.intValue(response["dataCount"] ?? response["DataCount"], fallback: -1)
            guard Self.intValue(response["page"] ?? response["Page"], fallback: -1) == targetPage,
                  Self.intValue(response["PageSize"] ?? response["pageSize"], fallback: -1) == 20,
                  nativeReportExpectedRows(page: targetPage, total: count, pageSize: 20) == loaded.count,
                  loaded.allSatisfy({ Self.belongsToMerchant($0, merchantID: merchantID) }) else {
                throw MobileAPIError.unavailable("活动分页数据无效，请刷新重试。")
            }
            guard requestSequence == sequence, nativeTourismPrincipal(store.session?.accessToken) == requestedPrincipal else { return }
            rows = loaded; total = count; page = targetPage
            refreshWriteState()
            if reviewingWrite && writeState == writeAtStart, case let .pending(id) = writeState {
                let receipt = try await MobileAPI(store: store).get(
                    "/api/JHCTIActivity/GetMyMerchantActivityCreationReceipt?merchantId=\(merchantID)&requestId=\(id.uuidString)",
                    authenticated: true, expectedPrincipal: requestedPrincipal, requireExplicitResponse: true
                )
                guard requestSequence == sequence, principal == requestedPrincipal else { return }
                refreshWriteState()
                guard writeState == .pending(id) else { loading = false; return }
                if let activityID = Self.activityID(receipt) {
                    recoveredActivityID = activityID
                    notice = "原提交已创建活动，编号 \(activityID)。"
                } else if !(receipt is NSNull) {
                    throw MobileAPIError.unavailable("创建回执编号异常，请重新核对。")
                }
                reviewedWriteID = id
            }
        } catch is CancellationError {
            // 页面离开或刷新替换请求时，不把取消显示成活动读取故障。
        } catch {
            guard requestSequence == sequence, nativeTourismPrincipal(store.session?.accessToken) == requestedPrincipal else { return }
            self.error = error.localizedDescription
        }
        if requestSequence == sequence { loading = false }
    }

    private func openNew() {
        guard !writeNeedsReview, submittingID.isEmpty else { return }
        resetDraft()
        editing = ["Id": "0", "Version": 0, "ReviewStatus": 0, "ImageUrls": [String](), "Sessions": [[String: Any]](), "SignupFields": [[String: Any]]()]
        error = nil; notice = nil
    }

    @MainActor private func openEditor(id: String, expectedPrincipal: String? = nil, recoveryID: UUID? = nil) async {
        guard recoveryID.map({ writeState == .pending($0) && reviewedWriteID == $0 }) ?? !writeNeedsReview,
              submittingID.isEmpty, Self.activityID(id) != nil, let token = store.session?.accessToken,
              let requestedPrincipal = nativeTourismPrincipal(token), expectedPrincipal == nil || expectedPrincipal == requestedPrincipal else {
            error = "账号已变化，请返回工作台重新进入。"; return
        }
        if recoveryID != nil { error = nil }
        resetDraft()
        let requestedDraft = draftID
        do {
            guard let resource = try await MobileAPI(store: store).get(
                "/api/JHCTIActivity/GetMyMerchantActivity?merchantId=\(merchantID)&id=\(id)", authenticated: true,
                expectedPrincipal: requestedPrincipal
            ) as? [String: Any] else { throw MobileAPIError.unavailable("活动资料响应格式异常，请重试。") }
            guard draftID == requestedDraft, nativeTourismPrincipal(store.session?.accessToken) == requestedPrincipal else { return }
            guard Self.belongsToMerchant(resource, merchantID: merchantID), Self.activityID(resource["Id"] ?? resource["id"]) == id else {
                throw MobileAPIError.unavailable("活动详情与当前商户或活动编号不符，请重新读取。")
            }
            if let recoveryID, !acknowledgeReviewedWrite(recoveryID, principal: requestedPrincipal) { return }
            editing = resource; name = Self.text(resource["Name"] ?? resource["name"])
            description = Self.text(resource["Description"] ?? resource["description"])
            venue = Self.text(resource["Venue"] ?? resource["venue"]); organizer = Self.text(resource["Organizer"] ?? resource["organizer"])
            contactPhone = Self.text(resource["ContactPhone"] ?? resource["contactPhone"])
            imageURLs = Self.array(resource["ImageUrls"] ?? resource["imageUrls"]).compactMap { $0 as? String }
            signupStart = Self.businessInput(resource["SignupStartTime"] ?? resource["signupStartTime"])
            signupEnd = Self.businessInput(resource["SignupEndTime"] ?? resource["signupEndTime"])
            activityStart = Self.businessInput(resource["ActivityStartTime"] ?? resource["activityStartTime"])
            activityEnd = Self.businessInput(resource["ActivityEndTime"] ?? resource["activityEndTime"])
            capacity = String(Self.intValue(resource["Capacity"] ?? resource["capacity"], fallback: 100))
            error = nil; notice = nil
        } catch is CancellationError {
            // 关闭编辑页或切换账号时，忽略已取消的活动详情读取。
        } catch {
            guard draftID == requestedDraft, nativeTourismPrincipal(store.session?.accessToken) == requestedPrincipal else { return }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func saveDraft(resource: [String: Any]) async {
        guard !saving, !writeNeedsReview, imageUpload == nil, !isReadOnly, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let token = store.session?.accessToken,
              let requestedPrincipal = nativeTourismPrincipal(token), principal == requestedPrincipal else {
            error = "账号已变化或活动名称为空，未保存。"; return
        }
        let hasSessions = !Self.array(resource["Sessions"] ?? resource["sessions"]).isEmpty
        let imageList = imageURLs
        let phoneDigits = contactPhone.filter { $0 >= "0" && $0 <= "9" }.count
        guard imageList.count <= 20, imageList.allSatisfy(Self.isSafeImageURL) else {
            error = "活动图片最多 20 张，且仅支持 HTTPS 或站内相对地址。"; return
        }
        guard contactPhone.trimmingCharacters(in: .whitespaces).isEmpty ||
                (phoneDigits >= 7 && phoneDigits <= 20 && contactPhone.allSatisfy({ ($0 >= "0" && $0 <= "9") || "+- ()".contains($0) })) else {
            error = "联系电话格式无效，请检查数字和符号。"; return
        }
        guard let signupStartValue = Self.businessPayload(signupStart),
              let signupEndValue = Self.businessPayload(signupEnd),
              hasSessions || (Self.businessPayload(activityStart) != nil && Self.businessPayload(activityEnd) != nil) else {
            error = "请选择完整的报名和活动时间。"; return
        }
        let capacityValue = Int(capacity)
        guard hasSessions || (capacityValue.map { (1...1_000_000).contains($0) } == true) else {
            error = "活动名额须为 1 至 1000000 的整数。"; return
        }
        saving = true; error = nil; notice = nil
        var payload = resource
        payload["Name"] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        payload["Description"] = description; payload["Venue"] = venue; payload["Organizer"] = organizer
        payload["ContactPhone"] = contactPhone
        payload["ImageUrls"] = imageList
        payload["SignupStartTime"] = signupStartValue; payload["SignupEndTime"] = signupEndValue
        payload["ActivityStartTime"] = hasSessions ? NSNull() : Self.businessPayload(activityStart)
        payload["ActivityEndTime"] = hasSessions ? NSNull() : Self.businessPayload(activityEnd)
        payload["Capacity"] = hasSessions ? Self.intValue(resource["Capacity"] ?? resource["capacity"]) : (capacityValue ?? 0)
        guard let writeID = store.beginMerchantActivityWrite(principal: requestedPrincipal, merchantID: merchantID) else {
            saving = false; refreshWriteState(); error = "无法保存待核对记录，活动未发送。"; return
        }
        let originalID = Self.text(resource["Id"] ?? resource["id"])
        if originalID == "0" { payload["CreationRequestId"] = writeID.uuidString }
        refreshWriteState()
        var confirmed = false
        defer {
            store.finishMerchantActivityWrite(principal: requestedPrincipal, merchantID: merchantID, id: writeID, confirmed: confirmed)
            if principal == requestedPrincipal { saving = false; refreshWriteState() }
        }
        do {
            let result = try await MobileAPI(store: store).post(
                "/api/JHCTIActivity/SaveMyMerchantActivity?merchantId=\(merchantID)", body: payload, authenticated: true,
                expectedPrincipal: requestedPrincipal, requireExplicitResponse: true
            )
            guard let savedID = Self.activityID(result), originalID == "0" || savedID == originalID else {
                throw MobileAPIError.unavailable("活动保存回执编号不符。")
            }
            confirmed = true
            guard principal == requestedPrincipal else { return }
            editing = nil; resetDraft(); notice = "经营活动已保存为草稿"; revision += 1
        } catch is CancellationError {
            // 请求取消时保留原标记，重新打开列表后核对。
        } catch {
            confirmed = !Self.isUnconfirmedWrite(error)
            if confirmed && principal == requestedPrincipal { self.error = error.localizedDescription }
        }
    }

    @MainActor private func submit(id: String) async {
        guard !writeNeedsReview, Self.activityID(id) != nil, submittingID.isEmpty, let token = store.session?.accessToken,
              let requestedPrincipal = nativeTourismPrincipal(token), principal == requestedPrincipal else {
            error = "账号已变化，请返回工作台重新进入。"; return
        }
        guard let writeID = store.beginMerchantActivityWrite(principal: requestedPrincipal, merchantID: merchantID) else {
            refreshWriteState(); error = "无法保存待核对记录，提审未发送。"; return
        }
        draftID = UUID()
        submittingID = id; error = nil; notice = nil
        refreshWriteState()
        var confirmed = false
        defer {
            store.finishMerchantActivityWrite(principal: requestedPrincipal, merchantID: merchantID, id: writeID, confirmed: confirmed)
            if principal == requestedPrincipal { submittingID = ""; refreshWriteState() }
        }
        do {
            let result = try await MobileAPI(store: store).post(
                "/api/JHCTIActivity/SubmitMyMerchantActivityReview?merchantId=\(merchantID)&id=\(id)", body: [:], authenticated: true,
                expectedPrincipal: requestedPrincipal, requireExplicitResponse: true
            )
            guard Self.activityID(result) == id else { throw MobileAPIError.unavailable("活动提审回执编号不符。") }
            confirmed = true
            guard principal == requestedPrincipal else { return }
            notice = "已提交平台审核"; revision += 1
        } catch is CancellationError {
            // 请求取消时保留原标记，重新打开列表后核对。
        } catch {
            confirmed = !Self.isUnconfirmedWrite(error)
            if confirmed && principal == requestedPrincipal { self.error = error.localizedDescription }
        }
    }

    @MainActor private func startImageUpload(_ item: PhotosPickerItem) {
        guard imageUpload == nil, imageURLs.count < 20, editing != nil, !saving, !isReadOnly, let principal else { return }
        let expectedDraft = draftID
        imageError = nil
        imageUpload = Task {
            defer { if draftID == expectedDraft { imageUpload = nil; selectedPhoto = nil } }
            do {
                guard let original = try await item.loadTransferable(type: Data.self),
                      let source = CGImageSourceCreateWithData(original as CFData, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1920
                      ] as CFDictionary),
                      let photo = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.82),
                      photo.count <= 5 * 1024 * 1024 else {
                    throw MobileAPIError.unavailable("无法读取图片或图片过大，请重新选择。")
                }
                try Task.checkCancellation()
                guard draftID == expectedDraft, self.principal == principal else { return }
                let url = try await MobileAPI(store: store).uploadMerchantActivityImage(photo,
                    merchantID: merchantID, expectedPrincipal: principal)
                guard !Task.isCancelled, draftID == expectedDraft, self.principal == principal else { return }
                if !imageURLs.contains(url), imageURLs.count < 20 { imageURLs.append(url) }
            } catch {
                if !Task.isCancelled, draftID == expectedDraft { imageError = error.localizedDescription }
            }
        }
    }

    private func resetDraft() {
        draftID = UUID(); imageUpload?.cancel(); imageUpload = nil; selectedPhoto = nil; imageError = nil
        name = ""; description = ""; venue = ""; organizer = ""; contactPhone = ""; imageURLs = []
        signupStart = ""; signupEnd = ""; activityStart = ""; activityEnd = ""; capacity = "100"
    }

    private static func text(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        return value as? String ?? String(describing: value)
    }
    private static func activityID(_ value: Any?) -> String? {
        guard let id = value as? String, let number = Int64(id), number > 0, String(number) == id else { return nil }
        return id
    }
    private static func belongsToMerchant(_ resource: [String: Any], merchantID: String) -> Bool {
        activityID(resource["Id"] ?? resource["id"]) != nil
            && (resource["ExecutorType"] ?? resource["executorType"]) as? String == "Merchant"
            && activityID(resource["ExecutorId"] ?? resource["executorId"]) == merchantID
    }
    private static func isUnconfirmedWrite(_ error: Error) -> Bool {
        guard let status = (error as? MobileAPIError)?.httpStatusCode else { return true }
        return !(400...499).contains(status) || status == 408 || status == 429
    }
    private static func array(_ value: Any?) -> [Any] { value as? [Any] ?? [] }
    private static func isSafeImageURL(_ value: String) -> Bool {
        let url = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasPrefix("/"), !url.hasPrefix("//"), !url.contains("\\"),
           url.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) { return true }
        guard let components = URLComponents(string: url), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else { return false }
        return true
    }
    private static func intValue(_ value: Any?, fallback: Int = 0) -> Int {
        guard let value, !(value is NSNull) else { return fallback }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) ?? fallback }
        return fallback
    }
    private static func reviewLabel(_ status: Int) -> String {
        switch status { case 0: "草稿"; case 1: "待审核"; case 2: "已通过"; case 3: "已驳回"; default: "待确认" }
    }
    private static func businessInput(_ value: Any?) -> String {
        let raw = text(value)
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: raw) {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }
        return String(raw.replacingOccurrences(of: "T", with: " ").prefix(16))
    }
    private static func businessPayload(_ value: String) -> String? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "T")
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        formatter.isLenient = false
        guard let date = formatter.date(from: normalized), formatter.string(from: date) == normalized else { return nil }
        return "\(normalized):00"
    }
}

private struct MerchantActivityDateField: View {
    let label: String
    @Binding var value: String
    @State private var presented = false
    @State private var date = Date()
    private let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Button(value.isEmpty ? "选择时间" : value) {
                date = nativeBusinessDateTime(value) ?? Date()
                presented = true
            }.accessibilityLabel(label).accessibilityValue(value.isEmpty ? "尚未选择" : value)
        }
        .sheet(isPresented: $presented) {
            NavigationStack {
                DatePicker("北京时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.wheel).labelsHidden().environment(\.timeZone, zone)
                    .navigationTitle(label).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { presented = false } }
                        ToolbarItem(placement: .confirmationAction) { Button("确定") {
                            let formatter = DateFormatter()
                            formatter.locale = Locale(identifier: "en_US_POSIX")
                            formatter.timeZone = zone
                            formatter.dateFormat = "yyyy-MM-dd HH:mm"
                            value = formatter.string(from: date)
                            presented = false
                        } }
                    }
            }.presentationDetents([.medium, .large])
        }
    }
}
