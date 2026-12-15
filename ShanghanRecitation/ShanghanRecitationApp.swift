import SwiftUI
import CoreText

// 护眼柔和蓝：长按圈选后隐藏文字的底色
let hideBlueHex = "#5B8FF9"

@main
struct ShanghanRecitationApp: App {
    @StateObject private var store = StudyStore()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Color(red: 0.24, green: 0.48, blue: 0.35))
        }
    }
}

// MARK: - 日期工具
func ymdString(_ d: Date) -> String {
    let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}
func dateFromYMD(_ str: String) -> Date? {
    let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.date(from: str)
}
func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

// MARK: - 颜色工具
func colorFromHex(_ hex: String) -> UIColor {
    var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if h.hasPrefix("#") { h.removeFirst() }
    var rgb: UInt64 = 0
    Scanner(string: h).scanHexInt64(&rgb)
    return UIColor(red: CGFloat((rgb >> 16) & 0xFF)/255,
                   green: CGFloat((rgb >> 8) & 0xFF)/255,
                   blue: CGFloat(rgb & 0xFF)/255, alpha: 1)
}

/// 隐藏标记：按原文字符位置(UTF-16)定位，长按圈选后蓝色遮挡，轻点揭开
struct HideMark: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var articleID: String = ""
    var loc: Int = 0
    var length: Int = 0
    var revealed: Bool = false
    var ts: Int64 = 0
    enum CodingKeys: String, CodingKey { case id, articleID, loc, length, revealed, ts }
    init() {}
    init(articleID: String, loc: Int, length: Int) {
        self.id = UUID(); self.articleID = articleID; self.loc = loc; self.length = length
        self.ts = nowMs()
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        articleID = try c.decodeIfPresent(String.self, forKey: .articleID) ?? ""
        loc = try c.decodeIfPresent(Int.self, forKey: .loc) ?? 0
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? 0
        revealed = try c.decodeIfPresent(Bool.self, forKey: .revealed) ?? false
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }
}

// MARK: - Model

struct Article: Codable, Identifiable, Hashable {
    let id: String
    let section: String
    let text: String
    let formulas: [String]

    /// 复习时的线索：有方剂名则显示方剂名，否则显示编号+篇目
    var hint: String {
        formulas.isEmpty ? "第 \(id) 条 · \(section)" : formulas.joined(separator: "、")
    }

    /// 搜索用的合并文本（已包含方剂名）
    var searchableText: String {
        ([id, section, text] + formulas).joined(separator: " ")
    }
}

struct StudyData: Codable {
    // 沿用旧字段名，兼容此前备份
    var tasksByDay: [String: [String]] = [:]
    // 挖空复习：条文 id -> 被挖空的短句片段
    var clozes: [String: [String]] = [:]
    // 长按圈选的蓝色隐藏标记：mark id -> HideMark
    var hides: [String: HideMark] = [:]

    enum CodingKeys: String, CodingKey { case tasksByDay, clozes, hides }
    init() { tasksByDay = [:]; clozes = [:]; hides = [:] }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasksByDay = try c.decodeIfPresent([String: [String]].self, forKey: .tasksByDay) ?? [:]
        clozes = try c.decodeIfPresent([String: [String]].self, forKey: .clozes) ?? [:]
        hides = try c.decodeIfPresent([String: HideMark].self, forKey: .hides) ?? [:]
    }
}

/// 把原文按标点断成短句（标点留在前一句尾），供用户点选挖空
func splitFragments(_ text: String) -> [String] {
    let punct: [Character] = ["，", "。", "；", "、", "：", ",", ";", ":", "？", "！", "?", "!"]
    var result: [String] = []
    var cur = ""
    for ch in text {
        cur.append(ch)
        if punct.contains(ch) {
            if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(cur) }
            cur = ""
        }
    }
    if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(cur) }
    return result
}

@MainActor
final class StudyStore: ObservableObject {
    @Published private(set) var articles: [Article] = []
    @Published var data = StudyData() { didSet { save() } }

    private let fileName = "shanghan-study-data.json"

    var todayKey: String { ymdString(Date()) }

    /// 当前操作日期（今日页切换的日期）；在此日期上添加/移除条文
    @Published var activeDayKey: String = "" {
        didSet { UserDefaults.standard.set(activeDayKey, forKey: "shanghan.activeDay") }
    }
    var activeIDs: [String] { data.tasksByDay[activeDayKey] ?? [] }
    var activeArticles: [Article] { activeIDs.compactMap(article) }

    // 兼容旧调用：todayIDs/todayArticles 指向当前操作日期
    var todayIDs: [String] { activeIDs }
    var todayArticles: [Article] { activeArticles }

    /// 所有曾被勾选过的条文 id（按日期顺序去重），随机复习的范围
    var allPlannedIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for key in data.tasksByDay.keys.sorted() {
            for id in data.tasksByDay[key] ?? [] where seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    /// 有记录的天数（倒序）
    var recordedDays: [String] { Array(data.tasksByDay.keys.sorted().reversed()) }

    init() {
        if let url = Bundle.main.url(forResource: "records", withExtension: "json"),
           let raw = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Article].self, from: raw) {
            articles = decoded
        }
        load()
        let saved = UserDefaults.standard.string(forKey: "shanghan.activeDay") ?? ""
        activeDayKey = dateFromYMD(saved) != nil ? saved : todayKey
    }

    func article(_ id: String) -> Article? { articles.first { $0.id == id } }
    func isSelectedToday(_ id: String) -> Bool { activeIDs.contains(id) }
    func isSelectedOnDay(_ id: String, _ key: String) -> Bool { (data.tasksByDay[key] ?? []).contains(id) }
    func idsOnDay(_ key: String) -> [String] { data.tasksByDay[key] ?? [] }

    func setActiveDay(_ key: String) { if dateFromYMD(key) != nil { activeDayKey = key } }

    // MARK: 长按隐藏标记
    func hides(for id: String) -> [HideMark] {
        data.hides.values.filter { $0.articleID == id }.sorted { $0.loc < $1.loc }
    }
    func addHide(_ mark: HideMark) {
        var m = mark; m.ts = nowMs(); data.hides[m.id.uuidString] = m
    }
    func toggleHide(_ key: String) {
        guard var m = data.hides[key] else { return }
        m.revealed.toggle(); m.ts = nowMs(); data.hides[key] = m
    }
    func clearHides(for id: String) {
        for (k, m) in data.hides where m.articleID == id { data.hides.removeValue(forKey: k) }
    }

    // MARK: 挖空复习
    func clozeFragments(_ id: String) -> [String] { data.clozes[id] ?? [] }
    func setCloze(_ id: String, fragments: [String]) {
        if fragments.isEmpty { data.clozes.removeValue(forKey: id) }
        else { data.clozes[id] = fragments }
    }
    func isCloze(_ id: String, _ fragment: String) -> Bool { clozeFragments(id).contains(fragment) }
    /// 所有设过挖空的条文 id（按原文顺序）
    var clozeArticleIDs: [String] {
        articles.filter { !clozeFragments($0.id).isEmpty }.map(\.id)
    }
    /// 生成遮挡后的文本：挖空片段替换为等长下划线
    func maskedText(_ article: Article) -> String {
        var out = article.text
        for frag in clozeFragments(article.id) {
            let mask = String(repeating: "_", count: max(4, min(frag.count, 14)))
            out = out.replacingOccurrences(of: frag, with: mask)
        }
        return out
    }
    /// 揭晓文本：给挖空片段加【】高亮
    func revealedText(_ article: Article) -> String {
        var out = article.text
        for frag in clozeFragments(article.id) {
            out = out.replacingOccurrences(of: frag, with: "【\(frag)】")
        }
        return out
    }

    func toggleToday(_ article: Article) { toggleOnDay(article, activeDayKey) }
    /// 把条文加入/移出指定日期（今日页切换日期后，添加归属到那个日期）
    func toggleOnDay(_ article: Article, _ key: String) {
        var ids = data.tasksByDay[key] ?? []
        if let i = ids.firstIndex(of: article.id) {
            ids.remove(at: i)
        } else {
            ids.append(article.id)
        }
        if ids.isEmpty {
            data.tasksByDay.removeValue(forKey: key)
        } else {
            data.tasksByDay[key] = ids
        }
    }

    /// 指定日期范围（含端点）内勾选过的条文 id，按日期顺序去重
    func ids(from start: Date, to end: Date) -> [String] {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let lo = min(f.string(from: start), f.string(from: end))
        let hi = max(f.string(from: start), f.string(from: end))
        var seen = Set<String>()
        var result: [String] = []
        for key in data.tasksByDay.keys.sorted() where key >= lo && key <= hi {
            for id in data.tasksByDay[key] ?? [] where seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    /// 搜索：方剂名 / 编号 / 篇目 / 原文
    func search(_ query: String) -> [Article] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return articles }
        return articles.filter { $0.searchableText.localizedCaseInsensitiveContains(q) }
    }

    // MARK: 备份与恢复
    func exportData() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("伤寒论日课备份.json")
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(data).write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }

    func importData(from url: URL) {
        guard let raw = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StudyData.self, from: raw) else { return }
        data = decoded
    }

    private var dataURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }
    private func save() {
        do {
            let folder = dataURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(data).write(to: dataURL, options: .atomic)
        } catch { print("save failed: \(error)") }
    }
    private func load() {
        guard let raw = try? Data(contentsOf: dataURL),
              let decoded = try? JSONDecoder().decode(StudyData.self, from: raw) else { return }
        data = decoded
    }
}

// MARK: - Root

struct RootView: View {
    var body: some View {
        // 标准 TabView：iOS 26 系统自动为底部标签栏应用 Liquid Glass
        TabView {
            TodayView()
                .tabItem { Label("今日", systemImage: "sun.max") }
                .tag(0)
            LibraryView()
                .tabItem { Label("条文", systemImage: "text.book.closed") }
                .tag(1)
            ReviewView()
                .tabItem { Label("复习", systemImage: "rectangle.stack") }
                .tag(2)
            HistoryView()
                .tabItem { Label("记录", systemImage: "calendar") }
                .tag(3)
        }
    }
}

// 正文背景：普通材质，不使用液态玻璃，保证文字可读
struct PageBackground: View {
    var body: some View {
        Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
    }
}

struct SoftCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
    }
}

struct EmptyStateView: View {
    let title: String
    let symbol: String
    let message: String
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
    }
}

// MARK: - 今日

struct TodayView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var showingStudy = false
    @State private var selectedDate = Date()

    private var selectedKey: String { ymdString(selectedDate) }
    private var selectedIDs: [String] { store.idsOnDay(selectedKey) }
    private var selectedArticles: [Article] { selectedIDs.compactMap { store.article($0) } }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("背诵日期").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.green)
                                DatePicker("日期", selection: $selectedDate, displayedComponents: .date)
                                    .datePickerStyle(.compact)
                                    .onChange(of: selectedDate) { _, new in store.setActiveDay(ymdString(new)) }
                                    .onAppear { if let d = dateFromYMD(store.activeDayKey) { selectedDate = d } }
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text("\(selectedIDs.count)")
                                        .font(.system(size: 42, weight: .semibold, design: .rounded))
                                    Text("条已选 · \(selectedKey == store.todayKey ? "今天" : "其他日期")")
                                        .foregroundStyle(.secondary)
                                }
                                Text("在「条文」页点 + 将加入上方所选日期")
                                    .font(.caption2).foregroundStyle(.secondary)
                                Button {
                                    showingStudy = true
                                } label: {
                                    Label("开始背诵", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(selectedArticles.isEmpty)
                                if selectedKey != store.todayKey {
                                    Button("回到今天") { selectedDate = Date(); store.setActiveDay(store.todayKey) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }

                        HStack {
                            Text("当日清单").font(.title3.bold())
                            Spacer()
                            NavigationLink("去添加") { LibraryView() }
                                .font(.subheadline.weight(.semibold))
                        }

                        if selectedArticles.isEmpty {
                            EmptyStateView(
                                title: "这天还没有安排",
                                symbol: "calendar.badge.plus",
                                message: "去「条文」页勾选要背的内容（加入上方所选日期）。"
                            )
                        } else {
                            ForEach(selectedArticles) { article in
                                ArticleRow(article: article, compact: true)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("伤寒论 · 日课")
            .navigationBarTitleDisplayMode(.large)
            .fullScreenCover(isPresented: $showingStudy) {
                StudyView(ids: selectedIDs, dayKey: selectedKey) { showingStudy = false }
                    .environmentObject(store)
            }
        }
    }
}

// MARK: - 条文库（搜索）

struct LibraryView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var query = ""
    @State private var section = "全部"

    private var sections: [String] {
        let raw = Array(NSOrderedSet(array: store.articles.map(\.section)))
        return ["全部"] + (raw as? [String] ?? [])
    }

    private var filtered: [Article] {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return store.search(query)   // 搜索时跨篇目，支持方剂名
        }
        return store.articles.filter { section == "全部" || $0.section == section }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    if query.isEmpty {
                        Section {
                            Picker("篇目", selection: $section) {
                                ForEach(sections, id: \.self) { Text($0).tag($0) }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    Section("\(filtered.count) 条 · 点 + 加入 \(store.activeDayKey)") {
                        ForEach(filtered) { article in
                            HStack(spacing: 10) {
                                ArticleRow(article: article, compact: true)
                                Button {
                                    store.toggleToday(article)
                                } label: {
                                    Image(systemName: store.isSelectedToday(article.id)
                                          ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(store.isSelectedToday(article.id) ? .green : .secondary)
                                        .imageScale(.large)
                                }
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("条文")
            .searchable(text: $query, prompt: "搜方剂名、编号、原文")
        }
    }
}

struct ArticleRow: View {
    @EnvironmentObject private var store: StudyStore
    let article: Article
    var compact: Bool
    @State private var showDetail = false

    var body: some View {
        Button { showDetail = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(article.id).")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.green.opacity(0.10), in: Capsule())
                    Text(article.section).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !article.formulas.isEmpty {
                        Text(article.formulas.first!)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Text(article.text)
                    .font(.system(size: compact ? 14 : 15, design: .serif))
                    .lineSpacing(6)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .lineLimit(compact ? 2 : 4)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showDetail) { ArticleDetailView(article: article) }
    }
}

struct ArticleDetailView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let article: Article
    @State private var showingCloze = false

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("\(article.id).")
                                .font(.largeTitle.bold().monospacedDigit())
                                .foregroundStyle(.green)
                            Text(article.section).foregroundStyle(.secondary)
                        }
                        if !article.formulas.isEmpty {
                            Text("方剂：" + article.formulas.joined(separator: "、"))
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        }
                        Text(article.text)
                            .font(.system(size: 19, design: .serif)).lineSpacing(10)
                            .textSelection(.enabled)

                        Button {
                            store.toggleToday(article)
                        } label: {
                            Label(
                                store.isSelectedToday(article.id) ? "移出当日" : "加入当日背诵",
                                systemImage: store.isSelectedToday(article.id) ? "minus.circle" : "plus.circle"
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            showingCloze = true
                        } label: {
                            Label(
                                store.clozeFragments(article.id).isEmpty
                                    ? "设置挖空（自选要遮住的短句）"
                                    : "编辑挖空（已选 \(store.clozeFragments(article.id).count) 处）",
                                systemImage: "text.badge.minus"
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                }
            }
            .sheet(isPresented: $showingCloze) {
                ClozeEditorView(article: article)
                    .environmentObject(store)
            }
            .navigationTitle("条文详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }.buttonStyle(.bordered)
                }
            }
        }
    }
}

// MARK: - 挖空编辑器

struct ClozeEditorView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let article: Article
    @State private var selected: Set<String> = []

    private var fragments: [String] { splitFragments(article.text) }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("点选要遮住的短句，复习时这些地方会变成空格让你回忆。可多选。")
                            .font(.subheadline).foregroundStyle(.secondary)

                        HStack {
                            Text("已选 \(selected.count) 处").font(.caption.weight(.semibold)).foregroundStyle(.green)
                            Spacer()
                            Button("全选") { selected = Set(fragments) }.buttonStyle(.bordered)
                            Button("清空") { selected.removeAll() }.buttonStyle(.bordered)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(fragments, id: \.self) { frag in
                                Button {
                                    if selected.contains(frag) { selected.remove(frag) }
                                    else { selected.insert(frag) }
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Image(systemName: selected.contains(frag) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(selected.contains(frag) ? .green : .secondary)
                                        Text(frag)
                                            .font(.system(size: 16, design: .serif))
                                            .foregroundStyle(selected.contains(frag) ? .primary : .secondary)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("设置挖空")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        store.setCloze(article.id, fragments: fragments.filter { selected.contains($0) })
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .onAppear { selected = Set(store.clozeFragments(article.id)) }
        }
    }
}

// MARK: - 复习

struct ReviewView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var mode = 0                 // 0=随机复习  1=日期范围
    @State private var pool: [Article] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var endDate = Date()

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        Picker("模式", selection: $mode) {
                            Text("随机").tag(0)
                            Text("日期范围").tag(1)
                            Text("挖空").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: mode) { rebuild() }

                        if mode == 1 { rangePicker }

                        if pool.isEmpty {
                            EmptyStateView(
                                title: emptyTitle,
                                symbol: mode == 2 ? "text.badge.minus" : "rectangle.stack",
                                message: emptyMessage
                            )
                        } else {
                            reviewCard
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("复习")
            .onAppear { rebuild() }
        }
    }

    private var rangePicker: some View {
        SoftCard {
            VStack(spacing: 10) {
                DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, displayedComponents: .date)
                Button("按此范围抽背") { rebuild() }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var reviewCard: some View {
        let a = pool[index]
        return VStack(spacing: 16) {
            Text("第 \(index + 1) / \(pool.count) 条")
                .font(.caption).foregroundStyle(.secondary)

            SoftCard {
                VStack(spacing: 14) {
                    if mode == 2 {
                        Text("回忆空格处的内容")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(revealed ? store.revealedText(a) : store.maskedText(a))
                            .font(.system(size: 18, design: .serif))
                            .lineSpacing(9)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("根据下面的线索回忆原文")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(a.hint)
                            .font(.system(size: 26, weight: .semibold, design: .serif))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        if revealed {
                            Divider()
                            Text(a.text)
                                .font(.system(size: 18, design: .serif))
                                .lineSpacing(8)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            Button(revealed ? (mode == 2 ? "隐藏答案" : "隐藏原文")
                            : (mode == 2 ? "揭晓答案" : "揭晓原文")) { revealed.toggle() }
                .buttonStyle(.borderedProminent)

            HStack {
                Button("上一条") { move(-1) }.buttonStyle(.bordered).disabled(index == 0)
                Button("下一条") { move(1) }.buttonStyle(.bordered).disabled(index >= pool.count - 1)
                Button("换一批") { reshuffle() }.buttonStyle(.bordered)
            }
        }
    }

    private var emptyTitle: String {
        mode == 2 ? "还没有挖空条文" : "暂无可复习的条文"
    }
    private var emptyMessage: String {
        switch mode {
        case 2: return "去「条文」页打开任意条文，点「设置挖空」自选要遮住的短句。"
        case 1: return "所选日期范围内没有勾选记录。"
        default: return "先在「条文」页勾选过条文，再来随机复习。"
        }
    }

    private func rebuild() {
        let ids: [String]
        switch mode {
        case 2:
            ids = store.clozeArticleIDs
        case 1:
            ids = store.ids(from: startDate, to: endDate)
        default:
            ids = store.allPlannedIDs
        }
        pool = ids.compactMap { store.article($0) }.shuffled()
        index = 0
        revealed = false
    }

    private func move(_ delta: Int) {
        index = max(0, min(pool.count - 1, index + delta))
        revealed = false
    }

    private func reshuffle() {
        pool.shuffle()
        index = 0
        revealed = false
    }
}

// MARK: - 隐藏画布（CoreText 字符定位：长按圈选蓝色遮挡 + 轻点揭开）
struct HideArticleView: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let marks: [HideMark]
    let articleID: String
    let onAdd: (HideMark) -> Void
    let onToggle: (String) -> Void

    func makeUIView(context: Context) -> HideArticleCore { HideArticleCore() }
    func updateUIView(_ v: HideArticleCore, context: Context) {
        v.text = text; v.fontSize = fontSize; v.marks = marks
        v.articleID = articleID
        v.onAdd = onAdd; v.onToggle = onToggle
    }
}

final class HideArticleCore: UIView {
    var text: String = "" { didSet { relayout() } }
    var fontSize: CGFloat = 20 { didSet { relayout() } }
    var marks: [HideMark] = [] { didSet { setNeedsDisplay() } }
    var articleID: String = ""
    var onAdd: ((HideMark) -> Void)?
    var onToggle: ((String) -> Void)?

    private var ctFrame: CTFrame?
    private var lineOrigins: [CGPoint] = []
    private var lineRanges: [NSRange] = []
    private var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    private var dragStart: CGPoint?

    override init(frame: CGRect) { super.init(frame: frame); commonInit() }
    required init?(coder: NSCoder) { super.init(coder: coder); commonInit() }
    private func commonInit() {
        backgroundColor = .clear; isOpaque = false
        isUserInteractionEnabled = true; isMultipleTouchEnabled = false
    }
    override func layoutSubviews() { super.layoutSubviews(); relayout() }

    private func relayout() {
        guard bounds.width > 1, !text.isEmpty else { ctFrame = nil; setNeedsDisplay(); return }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 10; para.lineBreakMode = .byCharWrapping
        let baseFont = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let font = UIFont(descriptor: baseFont.fontDescriptor.withDesign(UIFontDescriptor.SystemDesign.serif) ?? baseFont.fontDescriptor, size: fontSize)
        ascent = font.ascender; descent = font.descender; leading = font.leading
        let attr = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: para])
        let setter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: attr.length),
                                             CGPath(rect: bounds, transform: nil), nil)
        ctFrame = frame
        let lines = CTFrameGetLines(frame) as! [CTLine]
        lineOrigins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &lineOrigins)
        lineRanges = lines.map { let r = CTLineGetStringRange($0); return NSRange(location: r.location, length: r.length) }
        setNeedsDisplay()
    }

    private func rects(for range: NSRange) -> [CGRect] {
        guard let frame = ctFrame else { return [] }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let h = ascent - descent + 6
        var out: [CGRect] = []
        for (i, line) in lines.enumerated() {
            let lr = lineRanges[i]
            let a = max(range.location, lr.location)
            let b = min(range.location + range.length, lr.location + lr.length)
            if a >= b { continue }
            let x1 = CTLineGetOffsetForStringIndex(line, a, nil)
            let x2 = CTLineGetOffsetForStringIndex(line, b, nil)
            let o = lineOrigins[i]
            out.append(CGRect(x: o.x + x1, y: o.y + descent - 3,
                              width: max(2, x2 - x1), height: h))
        }
        return out
    }

    private func charIndex(at p: CGPoint) -> Int? {
        guard let frame = ctFrame else { return nil }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let ctY = bounds.height - p.y
        for (i, lr) in lineRanges.enumerated() where i < lines.count {
            let o = lineOrigins[i]
            if ctY >= o.y + descent - 8 && ctY <= o.y + ascent + 8 {
                let idx = CTLineGetStringIndexForPosition(lines[i], CGPoint(x: p.x - o.x, y: ctY - o.y))
                if idx >= 0 && idx <= text.utf16.count { return idx }
                return lr.location
            }
        }
        return nil
    }

    private func markHit(at p: CGPoint) -> HideMark? {
        guard let idx = charIndex(at: p) else { return nil }
        return marks.first { idx >= $0.loc && idx < $0.loc + $0.length }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)
        let blue = colorFromHex(hideBlueHex)
        for m in marks {
            let rs = rects(for: NSRange(location: m.loc, length: m.length))
            if rs.isEmpty { continue }
            if m.revealed {
                // 已揭开：文字下方蓝色虚线，提示这里曾隐藏
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.setStrokeColor(blue.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1.5)
                for r in rs {
                    let y = r.minY + r.height - 1
                    ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y)); ctx.strokePath()
                }
                ctx.setLineDash(phase: 0, lengths: [])
            } else {
                // 未揭开：柔和蓝色遮挡块
                ctx.setFillColor(blue.withAlphaComponent(0.92).cgColor)
                for r in rs { ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)) }
                ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self) else { return }
        dragStart = p
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { /* 圈选预览由松手后生成遮挡 */ }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let st = dragStart, let p = touches.first?.location(in: self) else { dragStart = nil; return }
        let moved = hypot(p.x - st.x, p.y - st.y)
        if moved < 12 {
            // 轻点：揭开/盖回
            if let m = markHit(at: p) { onToggle?(m.id.uuidString) }
        } else if let a = charIndex(at: st), let b = charIndex(at: p) {
            // 长按拖动圈选：隐藏为蓝色
            let lo = min(a, b), hi = max(a, b)
            onAdd?(HideMark(articleID: articleID, loc: lo, length: max(1, hi - lo + 1)))
        }
        dragStart = nil
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { dragStart = nil }
}

// MARK: - 今日背诵（逐条翻看）

struct StudyView: View {
    @EnvironmentObject private var store: StudyStore
    let ids: [String]
    let dayKey: String
    let onExit: () -> Void
    @State private var index = 0
    @State private var showClearConfirm = false

    private var article: Article? { index < ids.count ? store.article(ids[index]) : nil }

    var body: some View {
        ZStack {
            PageBackground()
            VStack(spacing: 16) {
                HStack {
                    Button("‹ 返回") { onExit() }.buttonStyle(.bordered)
                    Spacer()
                    Text("今日背诵").font(.caption.weight(.semibold)).tracking(1)
                    Spacer()
                    HStack(spacing: 10) {
                        Text("\(min(index + 1, ids.count))/\(ids.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if let a = article, !store.hides(for: a.id).isEmpty {
                            Button { showSettings() } label: { Image(systemName: "eye.slash") }
                                .buttonStyle(.bordered)
                        }
                    }
                }

                if let article {
                    ScrollView {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(article.section.uppercased())
                                    .font(.caption2.bold()).tracking(2).foregroundStyle(.secondary)
                                Text("\(article.id).")
                                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.green)
                                if !article.formulas.isEmpty {
                                    Text("方剂：" + article.formulas.joined(separator: "、"))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                                }
                                Text("长按拖动圈选文字 → 蓝色隐藏 · 轻点蓝色处显示原文")
                                    .font(.caption2).foregroundStyle(.secondary)
                                ZStack(alignment: .topLeading) {
                                    Text(article.text)
                                        .font(.system(size: 20, design: .serif)).lineSpacing(10)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    HideArticleView(
                                        text: article.text,
                                        fontSize: 20,
                                        marks: store.hides(for: article.id),
                                        articleID: article.id,
                                        onAdd: { store.addHide($0) },
                                        onToggle: { store.toggleHide($0) }
                                    )
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .scrollBounceBehavior(.basedOnSize)

                    HStack {
                        Button("上一条") { index = max(0, index - 1) }
                            .buttonStyle(.bordered).disabled(index == 0)
                        Spacer()
                        Button("下一条") { if index < ids.count { index += 1 } }
                            .buttonStyle(.bordered).disabled(index >= ids.count - 1)
                    }
                } else {
                    Spacer()
                    EmptyStateView(title: "今日背诵完成", symbol: "checkmark.seal", message: "本轮任务已结束。")
                    Button("返回") { onExit() }.buttonStyle(.borderedProminent)
                    Spacer()
                }
            }
            .padding()
        }
        .alert("清除本篇隐藏", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { if let a = article { store.clearHides(for: a.id) } }
        } message: {
            Text("将移除本篇所有蓝色隐藏标记。")
        }
    }

    private func showSettings() { showClearConfirm = true }
}

// MARK: - 记录（账本式）

struct HistoryView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var exportURL: URL?
    @State private var showingExporter = false
    @State private var showingImporter = false

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    Section("累计") {
                        LabeledContent("记录天数", value: "\(store.recordedDays.count)")
                        LabeledContent("累计条文", value: "\(store.allPlannedIDs.count)")
                    }
                    Section("每日记录") {
                        if store.recordedDays.isEmpty {
                            EmptyStateView(
                                title: "还没有记录",
                                symbol: "calendar",
                                message: "每天勾选的背诵内容会自动记录在这里。"
                            )
                        } else {
                            ForEach(store.recordedDays, id: \.self) { key in
                                DayRecordRow(key: key)
                            }
                        }
                    }
                    Section("备份") {
                        Button {
                            exportURL = store.exportData()
                            showingExporter = exportURL != nil
                        } label: {
                            Label("导出记录", systemImage: "square.and.arrow.up")
                        }
                        Button { showingImporter = true } label: {
                            Label("导入记录", systemImage: "square.and.arrow.down")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("记录")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let access = url.startAccessingSecurityScopedResource()
                    store.importData(from: url)
                    if access { url.stopAccessingSecurityScopedResource() }
                }
            }
            .sheet(isPresented: $showingExporter) {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("分享备份文件", systemImage: "square.and.arrow.up")
                    }
                    .padding(30)
                }
            }
        }
    }
}

struct DayRecordRow: View {
    @EnvironmentObject private var store: StudyStore
    let key: String

    private var displayDate: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: key) else { return key }
        let g = DateFormatter()
        g.locale = Locale(identifier: "zh_CN")
        g.dateFormat = "M月d日"
        let w = DateFormatter()
        w.locale = Locale(identifier: "zh_CN")
        w.dateFormat = "EEEE"
        return "\(g.string(from: d)) · \(w.string(from: d))"
    }

    var body: some View {
        let ids = store.idsOnDay(key)
        let articles = ids.compactMap { store.article($0) }
        DisclosureGroup {
            if articles.isEmpty {
                Text("该日记录暂无对应条文").font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(articles) { article in
                        NavigationLink {
                            ArticleDetailView(article: article)
                        } label: {
                            DayRecordRowArticle(article: article)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(displayDate).font(.headline)
                    Spacer()
                    Text("\(ids.count) 条").font(.caption).foregroundStyle(.secondary)
                }
                Text(articles.map(\.hint).joined(separator: "、"))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// 记录页展开后的单条：编号 + 方剂名 + 原文全文（普通材质，可点进详情）
struct DayRecordRowArticle: View {
    let article: Article
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(article.id).")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.green)
                if !article.formulas.isEmpty {
                    Text(article.formulas.joined(separator: "、"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Spacer()
                Text(article.section).font(.caption2).foregroundStyle(.secondary)
            }
            Text(article.text)
                .font(.system(size: 14, design: .serif))
                .lineSpacing(6)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}
