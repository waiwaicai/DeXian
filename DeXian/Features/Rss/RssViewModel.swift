import Foundation
import Combine

/// 订阅页状态：订阅源 -> 分类 -> 文章列表。
@MainActor
final class RssViewModel: ObservableObject {

    @Published var selectedSourceId: String?
    @Published var selectedCategoryId: String?
    @Published private(set) var sourceName = ""
    @Published private(set) var categories: [RssCategory] = []
    @Published private(set) var articles: [RssArticle] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// 已加载的页码，用于"加载更多"
    @Published private(set) var loadedPage = 0
    @Published private(set) var nextPageURL: String?

    private var engine: RssEngine?
    private var currentListURL = ""

    /// 切换订阅源
    func select(source: RssSource) async {
        selectedSourceId = source.id
        sourceName = source.name
        let engine = RssEngine(source: source)
        self.engine = engine
        // 分类可能来自脚本型 sortUrl（@js: / <js> 动态返回），而且脚本里常常要联网
        // （黄果短剧 Reload 远程 sortUrl.js、橙果短剧读 source.get('line')…）。
        // 在 MainActor 上同步跑会把整个界面卡住，切源时先卡几百毫秒到几秒；
        // 放到后台求值，拿到结果再回主线程更新 @Published 状态。
        let resolvedCategories = await Background.run { engine.resolveCategories() }
        categories = resolvedCategories.isEmpty ? source.categories : resolvedCategories
        selectedCategoryId = nil
        // 默认进入第一个分类，而不是 sourceUrl 首页：
        // 首页常常不是文章列表（或被 JS 网关拦住）；
        // 另一些源把 sourceUrl 当名称写（如“长佩书单”“Lofter”），拿它当请求地址必失败。
        if let first = categories.first {
            selectedCategoryId = first.id
            currentListURL = RssSource.resolvedListURL(category: first, source: source)
        } else {
            currentListURL = RssSource.resolvedListURL(category: nil, source: source)
        }
        if source.needsWebFallback {
            // 入口地址可能是模板 / 脚本（源仓库的 http@js:eval(cache…) 等），
            // 求值后再交给 WebView，否则拿到 "http@js:…" 直接 unsupported URL。
            let entry = await Background.run { engine.resolvedSourceURL() }
            articles = [RssArticle(
                title: "打开订阅网页",
                link: entry.isEmpty ? source.url : entry,
                pubDate: "",
                summary: source.comment,
                imageUrl: source.icon,
                origin: source.id,
                originName: source.name
            )]
            isLoading = false
            errorMessage = nil
            return
        }
        await reload()
    }

    /// 切换分类
    func select(category: RssCategory) async {
        guard let engine else { return }
        selectedCategoryId = category.id
        currentListURL = RssSource.resolvedListURL(category: category, source: engine.source)
        await reload()
    }

    func reload() async {
        await load(reset: true)
    }

    func loadMore() async {
        await load(reset: false)
    }

    var canLoadMore: Bool { nextPageURL != nil }

    private func load(reset: Bool) async {
        guard let engine else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // 翻页优先用上一页给出的"下一页"地址；没有时退回 {{page}} 模板
        let urlTemplate: String
        let page: Int
        if reset {
            urlTemplate = currentListURL
            page = 1
        } else if let next = nextPageURL {
            urlTemplate = next
            page = loadedPage + 1
        } else {
            urlTemplate = currentListURL
            page = loadedPage + 1
        }

        // 地址自带 {"webView":true}：这类页面必须用 WebView 打开，
        // 直接请求只会拿到空壳页。给出一个网页入口，而不是报错或空列表。
        if RssEngine.requiresWebView(urlTemplate) {
            let entry = RssEngine.plainURL(urlTemplate)
            articles = [RssArticle(
                title: "打开订阅网页",
                link: entry,
                pubDate: "",
                summary: engine.source.comment,
                imageUrl: engine.source.icon,
                origin: engine.source.id,
                originName: engine.source.name
            )]
            loadedPage = 1
            nextPageURL = nil
            return
        }

        do {
            let result = try await engine.articles(urlTemplate: urlTemplate, page: page)
            if reset {
                articles = result.articles
                loadedPage = 1
            } else if !result.articles.isEmpty {
                // 追加时按 link 去重，避免同一页被重复拉取
                let existing = Set(articles.map { $0.link })
                let fresh = result.articles.filter { !existing.contains($0.link) }
                guard !fresh.isEmpty else { nextPageURL = nil; return }
                articles.append(contentsOf: fresh)
                loadedPage = page
            }
            nextPageURL = result.nextPageURL
        } catch {
            if reset { articles = [] }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? SourceError.describe(error)
        }
    }
}

/// 订阅搜索
@MainActor
final class RssSearchViewModel: ObservableObject {
    @Published var keyword = ""
    @Published private(set) var results: [RssArticle] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var searchedKeyword = ""

    func search(sources: [RssSource]) async {
        let value = keyword.trimmed
        guard !value.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        searchedKeyword = value
        defer { isLoading = false }

        var collected: [RssArticle] = []
        var seen = Set<String>()
        var failures: [String] = []
        for source in sources where source.hasSearch {
            do {
                let engine = RssEngine(source: source)
                for article in try await engine.search(keyword: value) {
                    let key = article.link + "|" + article.title
                    if seen.contains(key) { continue }
                    seen.insert(key)
                    collected.append(article)
                }
            } catch {
                failures.append(source.name)
            }
        }
        results = collected
        if collected.isEmpty {
            errorMessage = failures.isEmpty
                ? "没有找到相关内容"
                : "以下订阅源搜索失败：" + failures.joined(separator: "、")
        }
    }
}
