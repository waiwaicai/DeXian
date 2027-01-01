import Foundation

enum BookType: Int, Codable {
    case text = 0
    case audio = 1
    case image = 2
    case file = 3
    case video = 4

    var displayName: String {
        switch self {
        case .text: return "小说"
        case .audio: return "有声"
        case .image: return "漫画"
        case .file: return "文件"
        case .video: return "影视"
        }
    }
}

/// 漫画 / 影视 / 听书源能否在没有章节目录的情况下直接进入。
///
/// 这三类书源绝大多数不提供目录：漫画整本就是一个阅读页，影视与听书
/// 多数只有单个播放页，目录规则留空。旧版详情页用 chapters.isEmpty
/// 判断按钮可用性，于是它们永远停在「目录获取失败」而且按钮是灰的 ——
/// 用户点不进去，只能看着报错，反复重试又叠加网络请求，最后崩掉。
///
/// 这里单独抽出判断，既能让详情页放行，也能被单元测试覆盖。
/// 小说源不享受这条兜底：目录失败时进去只会看到空白，反而更糟。
enum ReaderEntryPolicy {
    static func canOpenWithoutToc(type: BookType, tocUrl: String?, bookUrl: String) -> Bool {
        // 漫画、影视、听书三类源都普遍没有目录：漫画整本一个阅读页，
        // 影视与听书多数只有单个播放页。都放行，进去由各自的解析器兜底。
        guard type == .image || type == .video || type == .audio else { return false }
        let toc = (tocUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !toc.isEmpty { return true }
        return !bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 搜索 / 发现得到的书籍条目
struct SearchBook: Codable, Hashable, Identifiable {
    /// 列表展示用的稳定 id。
    ///
    /// 不能只用「书源 + 地址」：书源规则写得松时会有多本书拿到空地址，
    /// 这些书 id 全部相同，SwiftUI 的 ForEach 遇到重复 id 会直接
    /// fatalError 崩溃（列表滚动到重复项时必崩）。这里把书名与作者一起纳入，
    /// 空地址也不再撞车；书架条目另有自己的 id，不受影响。
    var id: String { origin + "|" + bookUrl + "|" + name + "|" + author }
    var name: String
    var author: String
    var kind: String?
    var wordCount: String?
    var lastChapter: String?
    var intro: String?
    var coverUrl: String?
    var bookUrl: String
    var origin: String
    var originName: String
    var type: BookType

    /// 搜索 / 发现求值该书时落地的书源变量（@put / java.put）。
    /// 旧实现只在引擎里留一份共享变量，列表最后一本书的值会覆盖前面所有书，
    /// 打开第一本书时 @get:{book} 拿到的是最后一本的 id，目录 / 播放地址全算错。
    /// 这里按书快照，入架时带进 ShelfBook.variable（对齐 Legado book.variable）。
    var variable: [String: String] = [:]

    var displayAuthor: String {
        let value = author.trimmed
        return value.isEmpty ? "佚名" : value
    }
}

/// 章节
struct BookChapter: Codable, Hashable, Identifiable {
    var id: String { "\(index)|\(url)" }
    var url: String
    var title: String
    var index: Int
    var isVip: Bool = false
    var updateTime: String?
    var tag: String?
    var start: Int?
    var end: Int?
    var variable: String?

    var displayTitle: String {
        let value = title.trimmed
        return value.isEmpty ? "第\(index + 1)章" : value
    }
}

/// 书籍详情
struct BookInfo: Codable, Hashable {
    var name: String = ""
    var author: String = ""
    var kind: String?
    var wordCount: String?
    var lastChapter: String?
    var intro: String?
    var coverUrl: String?
    var tocUrl: String?

    /// 把详情合并进搜索得到的书本信息，空字段不覆盖。
    func merged(over fallback: BookInfo) -> BookInfo {
        BookInfo(
            name: name.isBlank ? fallback.name : name,
            author: author.isBlank ? fallback.author : author,
            kind: kind?.nilIfBlank ?? fallback.kind,
            wordCount: wordCount?.nilIfBlank ?? fallback.wordCount,
            lastChapter: lastChapter?.nilIfBlank ?? fallback.lastChapter,
            intro: intro?.nilIfBlank ?? fallback.intro,
            coverUrl: coverUrl?.nilIfBlank ?? fallback.coverUrl,
            tocUrl: tocUrl?.nilIfBlank ?? fallback.tocUrl
        )
    }
}

/// 书架书籍（本地持久化）
struct ShelfBook: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var author: String
    var coverUrl: String?
    var intro: String?
    var kind: String?
    var bookUrl: String
    var tocUrl: String?
    var origin: String
    var originName: String
    var type: BookType
    var groupId: String?

    var latestChapterTitle: String?
    var totalChapterCount: Int
    var lastReadChapterIndex: Int
    var lastReadChapterTitle: String?
    var lastReadOffset: Int
    var lastReadTime: Date?
    var addedTime: Date
    var canUpdate: Bool
    /// 书源级变量，用于缓存 bookId 等（对应 Legado 的 book.variable）
    var variable: [String: String]
    /// 缓存的目录
    var chapters: [BookChapter]

    /// 书架条目的稳定标识。
    ///
    /// 常规情况是「书源 + 书籍地址」。但 api 型书源的搜索结果是空地址
    /// （详情靠接口/规则给出），此时所有书都会算出同一个 id，
    /// SwiftUI 的 ForEach 碰到重复 id 会直接 fatalError 崩溃，
    /// 书架里也永远只存得下一本。空了就补上书名与作者。
    static func identifier(origin: String, bookUrl: String, name: String, author: String) -> String {
        let base = origin + "|" + bookUrl
        return bookUrl.trimmed.isEmpty ? base + "|" + name + "|" + author : base
    }

    init(search: SearchBook, info: BookInfo?, tocUrl: String?, groupId: String? = nil) {
        let resolvedName = (info?.name.nilIfBlank) ?? search.name
        let resolvedAuthor = (info?.author.nilIfBlank) ?? search.author
        id = ShelfBook.identifier(
            origin: search.origin,
            bookUrl: search.bookUrl,
            name: resolvedName,
            author: resolvedAuthor
        )
        name = resolvedName
        author = resolvedAuthor
        coverUrl = info?.coverUrl?.nilIfBlank ?? search.coverUrl
        intro = info?.intro?.nilIfBlank ?? search.intro
        kind = info?.kind?.nilIfBlank ?? search.kind
        bookUrl = search.bookUrl
        self.tocUrl = tocUrl
        origin = search.origin
        originName = search.originName
        type = search.type
        self.groupId = groupId
        latestChapterTitle = info?.lastChapter?.nilIfBlank ?? search.lastChapter
        totalChapterCount = 0
        lastReadChapterIndex = 0
        lastReadChapterTitle = nil
        lastReadOffset = 0
        lastReadTime = nil
        addedTime = Date()
        canUpdate = true
        variable = search.variable
        chapters = []
    }

    init(fromSearch search: SearchBook) {
        self.init(search: search, info: nil, tocUrl: nil, groupId: nil)
    }
}

/// 书架分组
struct ShelfGroup: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var order: Int
}

/// 阅读进度
struct ReadProgress: Codable, Hashable {
    var bookId: String
    var chapterIndex: Int
    var chapterTitle: String
    var offset: Int
    var updatedAt: Date
}
