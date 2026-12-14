import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

@main
struct ShanghanRecitationApp: App {
    @StateObject private var store = StudyStore()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Color(red: 0.31, green: 0.47, blue: 0.39))
        }
    }
}

struct Article: Codable, Identifiable, Hashable {
    let id: String
    let section: String
    let text: String
}

enum RecallLevel: String, Codable {
    case unseen, learning, fuzzy, mastered
}

struct StudyData: Codable {
    var tasksByDay: [String: [String]] = [:]
    var everAdded: Set<String> = []
    var levels: [String: RecallLevel] = [:]
    var favorites: Set<String> = []
    var wrongs: Set<String> = []
    var notes: [String: String] = [:]
    var dueDates: [String: Date] = [:]
    var studyDays: Set<String> = []
}

@MainActor
final class StudyStore: ObservableObject {
    @Published private(set) var articles: [Article] = []
    @Published var data = StudyData() { didSet { save() } }

    private let fileName = "shanghan-study-data.json"
    var todayKey: String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    var todayIDs: [String] { data.tasksByDay[todayKey] ?? [] }
    var todayArticles: [Article] { todayIDs.compactMap(article) }
    var masteredCount: Int { data.levels.values.filter { $0 == .mastered }.count }
    var dueArticles: [Article] {
        articles.filter { article in
            guard let due = data.dueDates[article.id] else { return false }
            return due <= Date()
        }
    }
    var recallPool: [Article] {
        let allowed = data.everAdded.union(data.levels.keys.filter { data.levels[$0] != .unseen })
        return articles.filter { allowed.contains($0.id) }
    }

    init() {
        if let url = Bundle.main.url(forResource: "records", withExtension: "json"),
           let raw = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Article].self, from: raw) {
            articles = decoded
        }
        load()
    }

    func article(_ id: String) -> Article? { articles.first { $0.id == id } }
    func isSelectedToday(_ id: String) -> Bool { todayIDs.contains(id) }

    func toggleToday(_ article: Article) {
        var ids = todayIDs
        if let index = ids.firstIndex(of: article.id) {
            ids.remove(at: index)
        } else {
            ids.append(article.id)
            data.everAdded.insert(article.id)
        }
        data.tasksByDay[todayKey] = ids
    }

    func setLevel(_ id: String, _ level: RecallLevel) {
        data.levels[id] = level
        if level == .fuzzy {
            data.wrongs.insert(id)
            data.dueDates[id] = Calendar.current.date(byAdding: .day, value: 1, to: Date())
        } else if level == .mastered {
            data.wrongs.remove(id)
            data.dueDates[id] = Calendar.current.date(byAdding: .day, value: 7, to: Date())
        } else if level == .learning {
            data.dueDates[id] = Calendar.current.date(byAdding: .day, value: 3, to: Date())
        }
    }

    func markWrong(_ id: String) {
        data.wrongs.insert(id)
        setLevel(id, .fuzzy)
    }

    func toggleFavorite(_ id: String) {
        if data.favorites.contains(id) { data.favorites.remove(id) }
        else { data.favorites.insert(id) }
    }

    func updateNote(_ id: String, _ note: String) {
        if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { data.notes.removeValue(forKey: id) }
        else { data.notes[id] = note }
    }

    func finishStudyDay() { data.studyDays.insert(todayKey) }

    func exportData() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("伤寒论日课备份.json")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(data).write(to: url, options: .atomic)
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
            let encoder = JSONEncoder()
            try encoder.encode(data).write(to: dataURL, options: .atomic)
        } catch { print("Local save failed: \(error)") }
    }
    private func load() {
        guard let raw = try? Data(contentsOf: dataURL),
              let decoded = try? JSONDecoder().decode(StudyData.self, from: raw) else { return }
        data = decoded
    }
}

struct RootView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var selectedTab = 0
    @State private var studyIDs: [String] = []
    @State private var showingStudy = false

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView(onStart: startToday).tabItem { Label("今日", systemImage: "sun.max") }.tag(0)
            ArticleLibraryView().tabItem { Label("条文", systemImage: "text.book.closed") }.tag(1)
            DrawView().tabItem { Label("抽背", systemImage: "shuffle") }.tag(2)
            ReviewView().tabItem { Label("复习", systemImage: "rectangle.stack") }.tag(3)
            ProfileView().tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(4)
        }
        .fullScreenCover(isPresented: $showingStudy) {
            FocusStudyView(ids: studyIDs) { showingStudy = false }
                .environmentObject(store)
        }
    }

    private func startToday() {
        guard !store.todayIDs.isEmpty else { return }
        studyIDs = store.todayIDs
        showingStudy = true
    }
}

struct PageBackground: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            LinearGradient(colors: [Color(red: 0.88, green: 0.93, blue: 0.89).opacity(0.55), .clear],
                           startPoint: .topLeading, endPoint: .center)
            .ignoresSafeArea()
        }
    }
}

struct SoftCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
        }.frame(maxWidth: .infinity).padding(.vertical, 30)
    }
}

struct TodayView: View {
    @EnvironmentObject private var store: StudyStore
    let onStart: () -> Void
    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("把经典读熟，把每一条记牢。").font(.subheadline).foregroundStyle(.secondary)
                            SoftCard {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("TODAY'S PRACTICE").font(.caption2.weight(.bold)).tracking(2).foregroundStyle(.green)
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Text("\(store.todayIDs.count)").font(.system(size: 42, weight: .semibold, design: .rounded))
                                        Text("条任务").foregroundStyle(.secondary)
                                    }
                                    ProgressView(value: Double(store.todayArticles.filter { store.data.levels[$0.id] == .mastered }.count),
                                                 total: Double(max(store.todayIDs.count, 1)))
                                    HStack {
                                        Label("已掌握 \(store.masteredCount)", systemImage: "checkmark.circle")
                                        Spacer()
                                        Text("待复习 \(store.dueArticles.count)").foregroundStyle(.secondary)
                                    }.font(.caption)
                                    Button(action: onStart) {
                                        Label("开始今日背诵", systemImage: "play.fill")
                                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                                    }
                                    .buttonStyle(.glassProminent).disabled(store.todayIDs.isEmpty)
                                }
                            }
                        }
                        HStack(spacing: 10) {
                            MetricTile(title: "总条文", value: "\(store.articles.count)")
                            MetricTile(title: "已掌握", value: "\(store.masteredCount)")
                            MetricTile(title: "连续学习", value: "\(streak)")
                        }
                        HStack {
                            Text("今日任务").font(.title3.bold())
                            Spacer()
                            NavigationLink("添加条文") { ArticleLibraryView() }
                                .font(.subheadline.weight(.semibold))
                        }
                        if store.todayArticles.isEmpty {
                            EmptyStateView(title: "今天还没有安排", symbol: "calendar.badge.plus", message: "去条文页选择今天要背的内容。")
                        } else {
                            ForEach(store.todayArticles) { article in
                                ArticleRow(article: article, compact: true)
                            }
                        }
                    }.padding()
                }
            }
            .navigationTitle("伤寒论 · 日课")
            .navigationBarTitleDisplayMode(.large)
        }
    }
    private var streak: Int {
        var count = 0
        var day = Date()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        while let key = Optional(f.string(from: day)), store.data.studyDays.contains(key) {
            count += 1
            guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var body: some View {
        SoftCard {
            VStack(alignment: .leading, spacing: 5) {
                Text(value).font(.title2.bold().monospacedDigit())
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ArticleLibraryView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var query = ""
    @State private var section = "全部"
    private var sections: [String] { ["全部"] + ((Array(NSOrderedSet(array: store.articles.map(\.section))) as? [String]) ?? []) }
    private var filtered: [Article] {
        store.articles.filter { article in
            (section == "全部" || article.section == section) &&
            (query.isEmpty || article.id.localizedCaseInsensitiveContains(query) ||
             article.text.localizedCaseInsensitiveContains(query) ||
             article.section.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    Section {
                        Picker("篇目", selection: $section) {
                            ForEach(sections, id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    Section("按原始顺序排列 · \(filtered.count) 条") {
                        ForEach(filtered) { article in
                            ArticleRow(article: article, compact: false)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .searchable(text: $query, prompt: "搜索编号、原文关键词")
            }
            .navigationTitle("条文")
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
                    if store.data.favorites.contains(article.id) {
                        Image(systemName: "bookmark.fill").foregroundStyle(.orange)
                    }
                    if store.data.levels[article.id] == .mastered {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                Text(article.text)
                    .font(.system(size: compact ? 14 : 15, design: .serif))
                    .lineSpacing(6).multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .lineLimit(compact ? 2 : 4)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showDetail) { ArticleDetailView(article: article) }
    }
}

struct ArticleDetailView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let article: Article
    @State private var note = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("\(article.id).").font(.largeTitle.bold().monospacedDigit())
                        Text(article.section).foregroundStyle(.secondary)
                    }
                    Text(article.text).font(.system(size: 19, design: .serif)).lineSpacing(10)
                    HStack {
                        Button { store.toggleFavorite(article.id) } label: {
                            Label(store.data.favorites.contains(article.id) ? "取消收藏" : "收藏",
                                  systemImage: store.data.favorites.contains(article.id) ? "bookmark.fill" : "bookmark")
                        }.buttonStyle(.glass)
                        Button { store.markWrong(article.id) } label: {
                            Label("加入错题", systemImage: "exclamationmark.circle")
                        }.buttonStyle(.glass)
                    }
                    Text("个人笔记").font(.headline)
                    TextEditor(text: $note).frame(minHeight: 120)
                        .padding(6).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onChange(of: note) { store.updateNote(article.id, note) }
                }.padding()
            }
            .navigationTitle("条文详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { dismiss() }, label: { Text("完成") })
                }
            })
            .onAppear { note = store.data.notes[article.id] ?? "" }
        }
    }
}

struct DrawView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var current: Article?
    @State private var revealed = false
    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                VStack(spacing: 18) {
                    Text("RANDOM RECALL").font(.caption2.bold()).tracking(2).foregroundStyle(.green)
                    if let article = current {
                        Text("\(article.id).").font(.system(size: 54, weight: .semibold, design: .rounded)).foregroundStyle(.green)
                        Text(article.section).font(.caption).foregroundStyle(.secondary)
                        if revealed {
                            ScrollView { Text(article.text).font(.system(size: 19, design: .serif)).lineSpacing(9).padding() }
                                .frame(maxHeight: 280)
                                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        } else {
                            Text("先根据编号和方剂线索回忆原文").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 150)
                        }
                        Button(revealed ? "隐藏原文" : "揭晓原文") { revealed.toggle() }
                            .buttonStyle(.glass)
                        HStack {
                            rateButton("不会", color: .red, level: .fuzzy)
                            rateButton("模糊", color: .orange, level: .fuzzy)
                            rateButton("会了", color: .green, level: .mastered)
                        }
                    } else {
                        EmptyStateView(title: "抽背范围尚未建立", symbol: "shuffle", message: "先在今日任务中加入条文，或完成一次背诵。抽背不会从全库无范围随机抽取。")
                    }
                    Button { drawNext() } label: {
                        Label("抽一条", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 5)
                    }.buttonStyle(.glassProminent)
                    Spacer()
                }.padding(22)
            }
            .navigationTitle("抽背")
            .onAppear { if current == nil { drawNext() } }
        }
    }
    private func rateButton(_ title: String, color: Color, level: RecallLevel) -> some View {
        Button(title) {
            guard let current else { return }
            store.setLevel(current.id, level)
            drawNext()
        }.buttonStyle(.glass).tint(color)
    }
    private func drawNext() {
        let pool = store.recallPool
        current = pool.randomElement()
        revealed = false
    }
}

struct ReviewView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var current: Article?
    @State private var revealed = false
    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                VStack(spacing: 16) {
                    Text("到期优先 · 间隔复习").font(.subheadline).foregroundStyle(.secondary)
                    if let article = current ?? store.dueArticles.first {
                        Text("\(article.id).").font(.system(size: 52, weight: .semibold, design: .rounded)).foregroundStyle(.green)
                        Text(article.section).font(.caption).foregroundStyle(.secondary)
                        Text(revealed ? article.text : "回忆这条原文，再揭晓答案")
                            .font(.system(size: 19, design: .serif)).lineSpacing(9)
                            .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
                            .padding().glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        Button(revealed ? "隐藏原文" : "揭晓原文") { revealed.toggle() }.buttonStyle(.glass)
                        HStack {
                            Button("再复习") { store.setLevel(article.id, .fuzzy); next() }.tint(.orange)
                            Button("记住了") { store.setLevel(article.id, .mastered); next() }.tint(.green)
                        }.buttonStyle(.glassProminent)
                    } else {
                        EmptyStateView(title: "暂无到期条文", symbol: "checkmark.circle", message: "今天的复习任务已经完成。")
                    }
                    Spacer()
                }.padding()
            }
            .navigationTitle("复习")
        }
    }
    private func next() { current = store.dueArticles.first; revealed = false }
}

struct FocusStudyView: View {
    @EnvironmentObject private var store: StudyStore
    let ids: [String]
    let onExit: () -> Void
    @State private var index = 0
    @State private var revealed = false
    @Namespace private var glassNS
    private var article: Article? { index < ids.count ? store.article(ids[index]) : nil }
    var body: some View {
        ZStack {
            PageBackground()
            VStack(spacing: 18) {
                HStack {
                    Button("‹ 返回今日", action: onExit).buttonStyle(.glass)
                    Spacer()
                    Text("专注背诵").font(.caption.weight(.semibold)).tracking(1)
                    Spacer()
                    Text("\(min(index + 1, ids.count))/\(ids.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                ProgressView(value: Double(index), total: Double(max(ids.count, 1)))
                Spacer()
                if let article {
                    Text(article.section.uppercased()).font(.caption2.bold()).tracking(2).foregroundStyle(.secondary)
                    Text("\(article.id).").font(.system(size: 66, weight: .semibold, design: .rounded)).foregroundStyle(.green)
                    Text(revealed ? article.text : "先独立背诵，再揭晓原文")
                        .font(.system(size: 21, design: .serif)).lineSpacing(11)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 220)
                        .padding(22)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    Button(revealed ? "隐藏原文" : "揭晓原文") { revealed.toggle() }
                        .buttonStyle(.glassProminent).controlSize(.large)
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            rating("不会", .red, .fuzzy)
                            rating("模糊", .orange, .learning)
                            rating("掌握", .green, .mastered)
                        }
                    }
                } else {
                    EmptyStateView(title: "今日背诵完成", symbol: "checkmark.seal", message: "本轮任务已经结束。")
                    Button("完成并返回") { store.finishStudyDay(); onExit() }.buttonStyle(.glassProminent)
                }
                Spacer()
                HStack {
                    Button("上一条") { index = max(0, index - 1); revealed = false }.disabled(index == 0)
                    Spacer()
                    Button("下一条") { advance() }.disabled(index >= ids.count)
                }.buttonStyle(.glass)
            }.padding()
        }
        .preferredColorScheme(nil)
    }
    private func rating(_ title: String, _ color: Color, _ level: RecallLevel) -> some View {
        Button {
            if let article { store.setLevel(article.id, level) }
            advance()
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(color).interactive(), in: Capsule())
        .glassEffectID(title, in: glassNS)
    }
    private func advance() {
        if index < ids.count { index += 1 }
        revealed = false
        if index >= ids.count { store.finishStudyDay() }
    }
}

struct ProfileView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var exportURL: URL?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var showFavorites = false
    @State private var showWrongs = false
    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    Section("学习概览") {
                        LabeledContent("条文总数", value: "\(store.articles.count)")
                        LabeledContent("已掌握", value: "\(store.masteredCount)")
                        LabeledContent("收藏", value: "\(store.data.favorites.count)")
                        LabeledContent("错题", value: "\(store.data.wrongs.count)")
                        LabeledContent("笔记", value: "\(store.data.notes.count)")
                    }
                    Section("个人资料") {
                        NavigationLink("我的收藏") { SavedArticleList(ids: store.data.favorites) }
                        NavigationLink("错题本") { SavedArticleList(ids: store.data.wrongs) }
                    }
                    Section("数据管理") {
                        Button { exportURL = store.exportData(); showingExporter = exportURL != nil } label: {
                            Label("导出学习记录 JSON", systemImage: "square.and.arrow.up")
                        }
                        Button { showingImporter = true } label: {
                            Label("导入学习记录 JSON", systemImage: "square.and.arrow.down")
                        }
                    }
                    Section {
                        Text("条文数据来自你此前提供的《伤寒论日课_灵动专注版.html》。本版本保留其 239 条记录的现有顺序和编号；正式使用前建议与原始资料逐条校对。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.scrollContentBackground(.hidden)
            }
            .navigationTitle("我的")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let access = url.startAccessingSecurityScopedResource()
                    store.importData(from: url)
                    if access { url.stopAccessingSecurityScopedResource() }
                }
            }
            .sheet(isPresented: $showingExporter) {
                if let exportURL { ShareLink(item: exportURL) { Label("分享备份文件", systemImage: "square.and.arrow.up") }.padding(30) }
            }
        }
    }
}

struct SavedArticleList: View {
    @EnvironmentObject private var store: StudyStore
    let ids: Set<String>
    var body: some View {
        List {
            ForEach(store.articles.filter { ids.contains($0.id) }) { article in
                ArticleRow(article: article, compact: false)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }.scrollContentBackground(.hidden).navigationTitle("条文清单")
    }
}
