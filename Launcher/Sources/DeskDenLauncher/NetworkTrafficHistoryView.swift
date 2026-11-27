import LauncherCore
import SwiftUI

enum NetworkHistoryColumn: String, CaseIterable {
    case date = "日期", received = "下载", sent = "上传", total = "合计", coverage = "有效采集"

    var width: CGFloat? { switch self { case .date: nil; case .coverage: 105; default: 76 } }
    func order(_ a: NetworkTrafficBucket, _ b: NetworkTrafficBucket) -> ComparisonResult {
        func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending }
        switch self {
        case .date: return compare(a.id,b.id)
        case .received: return compare(a.value.received,b.value.received)
        case .sent: return compare(a.value.sent,b.value.sent)
        case .total: return compare(a.value.totalBytes,b.value.totalBytes)
        case .coverage: return compare(a.value.coveredSeconds,b.value.coveredSeconds)
        }
    }
}

struct NetworkHistoryPageState {
    var period: NetworkTrafficPeriod = .recent
    var range: DateInterval?
    var detail: NetworkTrafficGrain?
    var mode: NetworkTrafficActivityMode = .day
    var grain: NetworkTrafficGrain = .day
    var sort: NetworkHistoryColumn = .date
    var descending = true
    var page = 0
}

extension DeviceStatusModel {
    func navigateBackFromNetworkHistory() {
        if let previous = networkHistoryParents.popLast() { networkHistoryPage = previous }
        else { showingNetworkHistory = false }
    }
}

struct NetworkRecordsPage: View {
    @ObservedObject var model: DeviceStatusModel
    let dismiss: () -> Void
    @Environment(\.workbenchPalette) private var palette
    @State private var scope: DeviceTrafficScope
    private let pageSize = 6
    private var state: NetworkHistoryPageState { model.networkHistoryPage }

    init(model: DeviceStatusModel, dismiss: @escaping () -> Void) {
        self.model = model; self.dismiss = dismiss
        _scope = State(initialValue: model.budget.scope)
    }

    private func periodLabel(_ period: NetworkTrafficPeriod, _ calendar: Calendar) -> String {
        switch period {
        case .recent: return "近 12 个月"
        case .year(let date): return "\(calendar.component(.year,from:date))年"
        case .month(let date): return WorkbenchDateText.yearMonth(date,calendar:calendar)
        }
    }
    private func label(_ span: DateInterval,grain: NetworkTrafficGrain,calendar: Calendar) -> String {
        switch grain {
        case .day: return WorkbenchDateText.full(span.start,calendar:calendar)
        case .week: return WorkbenchDateText.range(span.start,span.end.addingTimeInterval(-1),calendar:calendar)
        case .month: return WorkbenchDateText.yearMonth(span.start,calendar:calendar)
        case .year: return "\(calendar.component(.year,from:span.start))年"
        }
    }
    private func open(_ grain: NetworkTrafficGrain, _ span: DateInterval) {
        guard state.detail != grain || state.range != span else { return }
        model.networkHistoryParents.append(state)
        var next = NetworkHistoryPageState()
        next.period = state.period; next.range = span; next.detail = grain
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: model.trafficSummary.timeZoneIdentifier) ?? .current
        if grain == .year { next.period = .year(calendar.dateInterval(of:.year,for:span.start)!.start); next.grain = .month }
        if grain == .month { next.period = .month(calendar.dateInterval(of:.month,for:span.start)!.start) }
        model.networkHistoryPage = next
    }
    private func back() {
        if model.networkHistoryParents.isEmpty { dismiss() } else { model.navigateBackFromNetworkHistory() }
    }

    var body: some View {
        let detail = state.detail == .day || state.detail == .week
        let h = model.networkTrafficHistory(scope: scope, period: state.period, within: state.range, includesMonthlyArchives: !detail)
        let title = state.detail == .day ? "每日流量" : state.detail == .week ? "每周流量" : "流量历史"
        let subtitle = WorkbenchDateText.range(h.range.start,max(h.range.start,h.range.end.addingTimeInterval(-1)),calendar:h.calendar)
        ScrollViewReader { reader in
            WorkbenchScrollView {
                VStack(alignment:.leading,spacing:0) {
                    WBPageHeader(title:title, subtitle:subtitle, back:.init(title:model.networkHistoryParents.isEmpty ? "网络监控":"流量历史",
                                      identifier:"fc.network.history.back",escapes:true,action:back)) {
                        WBSelect("统计范围",selection:$scope,options:DeviceTrafficScope.allCases.map { ($0,$0.title) })
                            .frame(width:112).accessibilityIdentifier("fc.network.history.scope")
                        if !detail {
                            let periods = h.periods.contains(state.period) ? h.periods : h.periods + [state.period]
                            WBSelect("查看期间",selection:Binding(get:{state.period},set:{ period in
                                model.networkHistoryParents = []
                                var next = NetworkHistoryPageState(); next.period = period
                                if case .year = period { next.grain = .month }
                                model.networkHistoryPage = next
                            }),options:periods.map { ($0,periodLabel($0,h.calendar)) })
                                .frame(width:134).accessibilityIdentifier("fc.network.history.period")
                        }
                    }.id("network-history-top")
                    VStack(alignment:.leading,spacing:12) {
                        WBCard {
                            HStack(alignment:.center,spacing:16) {
                                summary(h).frame(width:154)
                                Rectangle().fill(palette.line).frame(width:1)
                                if state.detail == .day { coverage(h) }
                                else if state.detail == .week { weekStrip(h) }
                                else { activity(h) }
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }.zIndex(1)
                        if state.detail != .day { table(h) }
                        WBPageNote {
                            VStack(alignment:.leading,spacing:3) {
                                if let message = model.lastError { Text(message).foregroundStyle(palette.warning) }
                                if h.olderHistoryExpired { Text("此范围的部分旧记录已超出保留期限。") }
                                if h.containsArchive { Text("总量含月度归档。完整归档在最后一个归档日结束后计入后续累计值，日、周明细只显示仍保留的日记录。") }
                                if detail && h.hasArchivedDates { Text("此期间含已归档日期，仅统计仍保留的日记录。") }
                                if h.omitsPartialArchive { Text("部分归档跨出所选期间，无法拆分，该部分未计入。") }
                                Text("保留最近 \(DeviceNetworkLedger.maximumDailyRecords) 个记录日，较早记录按月汇总，最多保留 \(DeviceNetworkLedger.maximumArchivedMonths) 个月。记录时区 · \(h.calendar.timeZone.identifier)")
                            }.fixedSize(horizontal:false,vertical:true)
                        }.accessibilityIdentifier("network-records-coverage")
                    }
                }.workbenchPageCanvas()
            }.onChange(of:state.range) { _,_ in reader.scrollTo("network-history-top",anchor:.top) }
        }.accessibilityElement(children:.contain).accessibilityIdentifier("fc.page.network.history")
            .onChange(of:scope) { _,_ in model.networkHistoryPage.page = 0 }
    }

    private func summary(_ h: NetworkTrafficHistoryWindow) -> some View {
        let v = h.total, known = v.coveredSeconds > 0
        return VStack(alignment:.leading,spacing:9) {
            Text("本期已记录流量").font(.system(size:12,weight:.medium)).foregroundStyle(palette.secondary)
            DeviceReading(value:known ? DeviceTrafficDisplay.adaptive(v.totalBytes) : "—",size:30)
            GeometryReader { g in
                HStack(spacing:0) {
                    if v.totalBytes > 0 {
                        palette.download.frame(width:g.size.width * CGFloat(Double(v.received)/(Double(v.received)+Double(v.sent))))
                        palette.upload
                    } else { palette.line }
                }.clipShape(Capsule())
            }.frame(height:5)
            HStack(alignment:.top) {
                transfer("下载",v.received,known,palette.download); Spacer(minLength:6)
                transfer("上传",v.sent,known,palette.upload)
            }
            Divider()
            HStack { Text("有效采集");Spacer();Text(known ? DeviceFormat.duration(v.coveredSeconds):"—") }
            if state.detail != .day { HStack {Text("有记录天数");Spacer();Text("\(h.recordedDays) 天")} }
        }.font(.system(size:11)).foregroundStyle(palette.secondary)
    }
    private func transfer(_ name: String,_ bytes: UInt64,_ known: Bool,_ color: Color) -> some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:4) { RoundedRectangle(cornerRadius:1.5).fill(color).frame(width:6,height:6);Text(name) }
            Text(known ? DeviceTrafficDisplay.adaptive(bytes):"—").font(.system(size:13,weight:.medium)).foregroundStyle(palette.text)
        }
    }
    private func activity(_ h: NetworkTrafficHistoryWindow) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("流量活动").font(.system(size:13,weight:.medium));Spacer(minLength:4)
                ForEach(NetworkTrafficActivityMode.allCases,id:\.self) { mode in
                    Button(mode.rawValue) {
                        model.networkHistoryPage.mode = mode
                        model.networkHistoryPage.grain = mode == .week ? .week:.day
                        model.networkHistoryPage.page = 0
                    }.buttonStyle(.plain).clickableCursor().font(.system(size:12,weight:state.mode == mode ? .semibold:.regular))
                        .foregroundStyle(state.mode == mode ? palette.text:palette.secondary)
                        .accessibilityValue(state.mode == mode ? "已选择":"")
                        .accessibilityIdentifier("fc.network.history.mode." + (mode == .day ? "day":mode == .week ? "week":"cumulative"))
                }
            }
            NetworkTrafficActivityGrid(history:h,mode:state.mode,open:open)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func coverage(_ h: NetworkTrafficHistoryWindow) -> some View {
        let seconds = h.calendar.dateInterval(of:.day,for:h.range.start)?.duration ?? h.range.duration
        return VStack(alignment:.leading,spacing:10) {
            Text("采集覆盖").font(.system(size:13,weight:.medium))
            Text(WorkbenchDateText.monthDayWeekday(h.range.start,calendar:h.calendar)).font(.system(size:24))
            ProgressView(value:min(h.total.coveredSeconds,seconds),total:max(1,seconds)).tint(palette.download)
            Text("当日 \(DeviceFormat.duration(seconds)) · 仅统计有效采集时段").foregroundStyle(palette.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func weekStrip(_ h: NetworkTrafficHistoryWindow) -> some View {
        let maximum = max(1,h.days.compactMap { $0.value?.totalBytes }.max() ?? 0)
        return VStack(alignment:.leading,spacing:10) {
            Text("该周每日流量").font(.system(size:13,weight:.medium))
            HStack(alignment:.bottom,spacing:4) {
                ForEach(h.days) { day in
                    Button {
                        open(.day,h.clippedRange(.day,at:day.id))
                    } label: {
                        VStack(spacing:5) {
                            Text(WorkbenchDateText.axis(day.id,calendar:h.calendar))
                            ZStack(alignment:.bottom) {
                                RoundedRectangle(cornerRadius:2).fill(palette.line)
                                if let reading = day.value {
                                    RoundedRectangle(cornerRadius:2).fill(palette.download)
                                        .frame(height:56 * CGFloat(Double(reading.totalBytes)/Double(maximum)))
                                }
                            }.frame(width:10,height:56)
                            Text(day.value.map { DeviceTrafficDisplay.adaptive($0.totalBytes) } ?? "未采集")
                        }.font(.system(size:10)).frame(maxWidth:.infinity)
                    }.buttonStyle(.plain).disabled(day.value == nil)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func granularityChoices() -> [NetworkTrafficGrain] {
        if state.detail == .week { return [.day] }
        switch state.period {
        case .recent: return [.day,.week,.month,.year]
        case .year: return [.day,.week,.month]
        case .month: return [.day,.week]
        }
    }
    private func table(_ h: NetworkTrafficHistoryWindow) -> some View {
        let rows = (h.rows[state.grain] ?? []).sorted { a,b in
            let order = state.sort.order(a,b)
            if order == .orderedSame { return a.id > b.id }
            return order == (state.descending ? .orderedDescending:.orderedAscending)
        }
        let pages = max(1,(rows.count+pageSize-1)/pageSize), current = min(state.page,pages-1)
        let start = current*pageSize, end = min(rows.count,start+pageSize)
        let titles: [NetworkTrafficGrain:String] = [.day:"逐日记录",.week:"逐周记录",.month:"逐月汇总",.year:"逐年汇总"]
        return WBCard(spacing:0) {
            HStack {
                if state.detail == .week { Text("逐日记录").font(.system(size:13,weight:.medium)) }
                else {
                    WBSelect("明细粒度",selection:Binding(get:{state.grain},set:{ model.networkHistoryPage.grain=$0;model.networkHistoryPage.page=0 }),
                             options:granularityChoices().map { ($0,titles[$0]!) }).frame(width:116)
                        .accessibilityIdentifier("fc.network.history.granularity")
                }
                Spacer(); Text("\(rows.count) 条记录").font(.system(size:11)).foregroundStyle(palette.secondary)
            }.padding(.bottom,7)
            HStack(spacing:10) {
                ForEach(NetworkHistoryColumn.allCases,id:\.self) { col in
                    Button {
                        model.networkHistoryPage.descending = state.sort == col ? !state.descending:true
                        model.networkHistoryPage.sort = col; model.networkHistoryPage.page = 0
                    } label: {
                        HStack(spacing:3) { Text(col.rawValue); if state.sort == col { Image(systemName:state.descending ? "chevron.down":"chevron.up") } }
                            .frame(maxWidth:.infinity,alignment:col == .date ? .leading:.trailing)
                    }.buttonStyle(.plain).clickableCursor().frame(width:col.width)
                        .accessibilityLabel("按" + col.rawValue + "排序").accessibilityValue(state.sort == col ? (state.descending ? "降序":"升序"):"")
                }
            }.font(.system(size:11)).foregroundStyle(palette.secondary).frame(height:26)
            if rows.isEmpty {
                Text(h.containsArchive && (state.grain == .day || state.grain == .week) ? "此期间仅保留月度汇总":"此期间暂无有效采集记录")
                    .font(.system(size:12)).foregroundStyle(palette.muted).frame(maxWidth:.infinity).padding(.vertical,20)
            } else {
                ForEach(rows[start..<end]) { row in recordRow(row,h) }
            }
            if pages > 1 {
                HStack(spacing:9) {
                    Text("第 \(start+1)–\(end) 条，共 \(rows.count) 条"); Spacer()
                    Button { model.networkHistoryPage.page=current-1 } label: { Image(systemName:"chevron.left") }
                        .buttonStyle(WBButtonStyle(compact:true)).disabled(current == 0).accessibilityLabel("上一页").accessibilityIdentifier("fc.network.history.previous")
                    Text("\(current+1) / \(pages)")
                    Button { model.networkHistoryPage.page=current+1 } label: { Image(systemName:"chevron.right") }
                        .buttonStyle(WBButtonStyle(compact:true)).disabled(current+1 >= pages).accessibilityLabel("下一页").accessibilityIdentifier("fc.network.history.next")
                }.font(.system(size:11)).foregroundStyle(palette.secondary).padding(.top,6)
            }
        }
    }
    private func recordRow(_ row: NetworkTrafficBucket,_ h: NetworkTrafficHistoryWindow) -> some View {
        let grain = state.grain
        let name = label(row.span,grain:grain,calendar:h.calendar)
        let dateKey = DeviceNetworkLedger.dayKey(row.id,calendar:h.calendar)
        let id = String(dateKey.prefix(grain == .year ? 4:grain == .month ? 7:10))
        return HStack(spacing:10) {
            Button { open(grain,row.span) } label: {
                HStack(spacing:4) { Text(name); Image(systemName:"chevron.right").font(.system(size:9)) }
            }.buttonStyle(.plain).clickableCursor().frame(maxWidth:.infinity,alignment:.leading)
                .accessibilityLabel("查看"+name).accessibilityIdentifier("fc.network.history.record."+id)
            Text(DeviceTrafficDisplay.adaptive(row.value.received)).frame(width:NetworkHistoryColumn.received.width,alignment:.trailing)
                .accessibilityIdentifier("network-records-received-"+id)
            Text(DeviceTrafficDisplay.adaptive(row.value.sent)).frame(width:NetworkHistoryColumn.sent.width,alignment:.trailing)
            Text(DeviceTrafficDisplay.adaptive(row.value.totalBytes)).frame(width:NetworkHistoryColumn.total.width,alignment:.trailing)
            Text(DeviceFormat.duration(row.value.coveredSeconds)).frame(width:NetworkHistoryColumn.coverage.width,alignment:.trailing)
        }.font(.system(size:12)).monospacedDigit().frame(height:36)
            .contentShape(Rectangle()).onTapGesture { open(grain,row.span) }
            .help(row.containsArchive ? "含月度归档":"已采集时段")
            .overlay(alignment:.bottom) { palette.line.frame(height:1) }
            .accessibilityElement(children:.contain)
    }
}
