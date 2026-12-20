import SwiftUI
import UIKit

struct CopyOrderNumber: View {
    let number: String
    var prefix = "订单号 "
    var suffix = ""
    var compact = false
    @State private var copied = false

    init(_ number: String, prefix: String = "订单号 ", suffix: String = "", compact: Bool = false) {
        self.compact = compact
        self.number = number
        self.prefix = prefix
        self.suffix = suffix
    }

    var body: some View {
        if number.isEmpty || ["—", "订单号未知"].contains(number) {
            Text(prefix + "—" + suffix)
        } else {
            Text("\(prefix)\(Text(number).foregroundColor(Brand.primary))\(suffix)")
                .font(.system(size: NativeTypography.size(compact ? 12 : 14)))
                .lineLimit(compact ? 1 : nil)
                .truncationMode(.middle)
                .foregroundStyle(Brand.muted)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .highPriorityGesture(TapGesture().onEnded { copyNumber() })
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(compact ? "复制完整号码" : "复制订单号")
                .accessibilityAction { copyNumber() }
                .overlay(alignment: .top) {
                    if copied {
                        Text("已复制").font(.caption).padding(4).background(.regularMaterial, in: Capsule())
                            .offset(y: -18).allowsHitTesting(false)
                    }
                }
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled { copied = false }
                }
        }
    }

    private func copyNumber() {
        UIPasteboard.general.string = number
        copied = true
    }
}

private struct BillPage: Decodable {
    let Total: Int
    let Spent, Returned, Net: Decimal
    let Items: [BillEntry]
}

private struct BillEntry: Decodable {
    let Kind, State, Title, Merchant, OrderNo, Provider, TransactionNo, RefundNo, Time, PaidTime, RefundTime: String
    let Gross, Discount, Amount: Decimal
    let Paid, Refund: Decimal?
}

private let billKinds = [("", "全部类型"), ("Coupon", "消费券"), ("Trade", "商城购物"), ("Ticket", "门票"),
                         ("Hotel", "酒店"), ("Route", "线路"), ("Dining", "餐饮套餐")]
private let billStates = [("", "全部状态"), ("Paid", "已付款"), ("Refunding", "退款中"), ("Refunded", "已退款"),
                          ("PendingPayment", "待付款"), ("Closed", "已关闭")]

private func billMoney(_ value: Decimal) -> String {
    value.formatted(.currency(code: "CNY").locale(Locale(identifier: "zh_CN")).precision(.fractionLength(2)))
}

struct NativeBillsView: View {
    @ObservedObject var store: SessionStore
    var onsite = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var offset = 0
    @State private var kind = ""
    @State private var state = ""
    @State private var page = 1
    @State private var retry = 0
    @State private var result: BillPage?
    @State private var failed = false
    @State private var loadedKey = ""

    private var month: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(byAdding: .month, value: offset, to: Date()) ?? Date()
        return String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }
    private var path: String { "/api/JHCTIBill/GetMine?month=\(month)&kind=\(kind)&state=\(state)&onsite=\(onsite)&page=\(page)" }
    private var principal: String? { nativeTourismPrincipal(store.session?.accessToken) }
    private var key: String { "\(principal ?? "")|\(path)|\(retry)|\(phase)" }

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    Button("‹ 上月") { offset -= 1; page = 1 }
                    Spacer()
                    Text(month)
                    Spacer()
                    Button("下月 ›") { offset += 1; page = 1 }.disabled(offset == 0)
                }.buttonStyle(.borderless)
                if !onsite {
                    Picker("交易类型", selection: $kind) {
                        ForEach(billKinds, id: \.0) { Text($0.1).tag($0.0) }
                    }.onChange(of: kind) { _, _ in page = 1 }
                }
                Picker("状态", selection: $state) {
                    ForEach(billStates.filter { onsite || !["PendingPayment", "Closed"].contains($0.0) }, id: \.0) {
                        Text($0.1).tag($0.0)
                    }
                }.onChange(of: state) { _, _ in page = 1 }
                if principal == nil { Text("请先登录文旅账号") }
                else if key != loadedKey { ProgressView("正在读取…") }
                else if failed { Button("读取失败，点击重试") { retry += 1 } }
                else if let result {
                    if !onsite {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("本月净支出 \(billMoney(result.Net))").font(.headline)
                            Text("支出 \(billMoney(result.Spent))　退款 \(billMoney(result.Returned))")
                        }.foregroundStyle(.white).listRowBackground(Brand.primary)
                    }
                    if result.Items.isEmpty { Text("本月暂无符合条件的记录") }
                    ForEach(result.Items.indices, id: \.self) { index in
                        BillCard(store: store, row: result.Items[index], onsite: onsite, owner: principal).id("\(key)-\(index)")
                    }
                    HStack {
                        Button("上一页") { page -= 1 }.disabled(page == 1)
                        Spacer()
                        Text("第 \(page) 页 · 共 \(result.Total) 笔").font(.subheadline)
                        Spacer()
                        Button("下一页") { page += 1 }.disabled(page * 20 >= result.Total)
                    }.buttonStyle(.borderless)
                }
            }
            .navigationTitle(onsite ? "消费券现场订单" : "我的账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .task(id: key) { await load() }
        }
    }

    @MainActor private func load() async {
        let requested = key
        result = nil
        failed = false
        loadedKey = ""
        guard let principal, phase == .active else { return }
        do {
            let value = try await MobileAPI(store: store).get(path, authenticated: true, expectedPrincipal: principal, noStore: true)
            guard !Task.isCancelled, key == requested else { return }
            result = try JSONDecoder().decode(BillPage.self, from: JSONSerialization.data(withJSONObject: value))
        } catch {
            guard !Task.isCancelled, key == requested else { return }
            failed = true
        }
        loadedKey = requested
    }
}

private struct BillConsultations: View {
    @ObservedObject var store: SessionStore
    let owner: String?
    let number: String
    let summary: String
    private struct Destination: Identifiable { let id: String }
    private struct Ticket: Decodable {
        let Id, UserId, UserIdentityType, Title, Status, CreateTime: String
        var active: Bool { Status != "Closed" && Status != "Resolved" }
    }
    private let labels = ["Open": "待处理", "Assigned": "处理中", "PendingUser": "待回复", "Resolved": "已解决", "Closed": "已关闭"]
    @State private var destination: Destination?
    @State private var records: [Ticket]?
    @State private var expanded = false
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        Section {
            if failed {
                Button("咨询记录加载失败，点击重试") { revision += 1 }
            } else if let records {
                if records.isEmpty {
                    Button("咨询客服") { destination = Destination(id: "") }
                } else if records.count == 1, let ticket = records.first, ticket.active {
                    Button("继续咨询") { destination = Destination(id: ticket.Id) }
                } else if expanded {
                    ForEach(records, id: \.Id) { ticket in
                        Button { destination = Destination(id: ticket.Id) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(ticket.Title)
                                Text(String(ticket.CreateTime.prefix(16)).replacingOccurrences(of: "T", with: " ")
                                    + " · " + (labels[ticket.Status] ?? "") + (ticket.active ? "　继续咨询 ›" : "　查看详情 ›"))
                                    .font(.caption).foregroundStyle(Brand.muted)
                            }
                        }
                    }
                    if !records.contains(where: \.active) {
                        Button("发起新咨询") { destination = Destination(id: "") }
                    }
                } else {
                    Button("查看咨询记录") { expanded = true }
                }
            } else {
                ProgressView("正在查询咨询记录…")
            }
        }
        .task(id: revision) { await load() }
        .sheet(item: $destination, onDismiss: { revision += 1 }) { target in
            NativeSupportTicketsView(store: store, orderOwner: owner, orderNumber: number, orderSummary: summary,
                initialTicketId: target.id.isEmpty ? nil : target.id)
        }
    }

    @MainActor private func load() async {
        records = nil
        failed = false
        guard let owner, let encoded = number.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { failed = true; return }
        do {
            let data = try await MobileAPI(store: store).get("/api/JHCTISupportTicket/GetMyOrderTickets?orderNo=" + encoded,
                authenticated: true, expectedPrincipal: owner, noStore: true)
            let rows = try JSONDecoder().decode([Ticket].self, from: JSONSerialization.data(withJSONObject: data))
            guard !Task.isCancelled, nativeTourismPrincipal(store.session?.accessToken) == owner else { return }
            guard rows.allSatisfy({ $0.UserIdentityType == "Tourism" && $0.UserId == owner.components(separatedBy: ":").first
                && (Int64($0.Id) ?? 0) > 0 && labels[$0.Status] != nil }) else { failed = true; return }
            records = rows
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct BillCard: View {
    @ObservedObject var store: SessionStore
    let row: BillEntry
    let onsite: Bool
    let owner: String?

    private var provider: String {
        ["wechat": "微信支付", "alipay": "支付宝"][row.Provider.lowercased()] ?? row.Provider
    }

    private func summary(_ kind: String, _ status: String) -> String {
        var lines = ["关联订单号 " + row.OrderNo, "\(kind) · \(status)　\(row.Title)"]
        if !row.Merchant.isEmpty { lines.append("商户 " + row.Merchant) }
        lines.append("消费 \(billMoney(row.Gross))　抵扣 \(billMoney(row.Discount))")
        if let paid = row.Paid { lines.append("实付 \(billMoney(paid))　\(row.PaidTime)") }
        if !provider.isEmpty { lines.append("支付方式 " + provider) }
        if let refund = row.Refund { lines.append("退款 \(billMoney(refund))　\(row.RefundTime)") }
        return String(lines.joined(separator: "\n").prefix(800))
    }
    private var sign: String {
        if onsite || row.Amount == 0 { return "" }
        return row.State == "Paid" ? "−" : row.State == "Refunded" ? "+" : ""
    }

    var body: some View {
        let kind = billKinds.first { $0.0 == row.Kind }?.1 ?? row.Kind
        let status = billStates.first { $0.0 == row.State }?.1 ?? row.State
        NavigationLink {
            List {
                Section {
                    Text(row.Title.isEmpty ? kind : row.Title).font(.headline)
                    Text("\(kind) · \(status)　\(row.Time.prefix(16))").foregroundStyle(Brand.muted)
                }
                Section {
                    if !row.Merchant.isEmpty { LabeledContent("商户", value: row.Merchant) }
                    LabeledContent("订单号") { CopyOrderNumber(row.OrderNo, prefix: "") }
                    LabeledContent("消费金额", value: billMoney(row.Gross))
                    if row.Discount > 0 { LabeledContent("优惠抵扣", value: "−" + billMoney(row.Discount)) }
                    if let paid = row.Paid { LabeledContent("实付金额", value: billMoney(paid)).bold() }
                    if !row.PaidTime.isEmpty { LabeledContent("付款时间", value: row.PaidTime) }
                    if !provider.isEmpty { LabeledContent("支付方式", value: provider) }
                    if !row.TransactionNo.isEmpty {
                        LabeledContent("支付交易号") { CopyOrderNumber(row.TransactionNo, prefix: "", compact: true) }.font(.caption)
                    }
                }.font(.subheadline)
                if let refund = row.Refund {
                    Section {
                        LabeledContent("退款金额", value: billMoney(refund)).bold()
                        if !row.RefundTime.isEmpty { LabeledContent(row.State == "Refunding" ? "申请时间" : "退款完成", value: row.RefundTime) }
                        if !row.RefundNo.isEmpty {
                            LabeledContent("退款单号") { CopyOrderNumber(row.RefundNo, prefix: "", compact: true) }.font(.caption)
                        }
                    }.font(.subheadline)
                }
                BillConsultations(store: store, owner: owner, number: row.OrderNo, summary: summary(kind, status))
            }
            .navigationTitle("关联订单详情")
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(row.Title.isEmpty ? kind : row.Title)　\(sign)\(billMoney(row.Amount))").font(.headline)
                Text("\(kind) · \(status)　\(row.Time.prefix(16))").font(.subheadline).foregroundStyle(Brand.muted)
            }
        }
    }
}
