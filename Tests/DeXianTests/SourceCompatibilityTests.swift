import XCTest
@testable import DeXian

final class SourceCompatibilityTests: XCTestCase {
    func testPurifierRemovesCommonAdsAndPromotions() {
        let purifier = ContentPurifier(sourceRule: nil)
        let input = """
        正文开始。
        请收藏本站 https://ad.example.com
        本章未完，请点击下一页继续阅读
        最新章节请访问 www.site.top
        正文结束。
        """
        let output = purifier.purify(input)
        XCTAssertFalse(output.contains("请收藏本站"))
        XCTAssertFalse(output.contains("本章未完"))
        XCTAssertFalse(output.contains("site.top"))
        XCTAssertTrue(output.contains("正文开始"))
        XCTAssertTrue(output.contains("正文结束"))
    }

    func testPurifierSupportsUserRegexAndPlainTextRules() {
        let json = """
        [{"name":"去广告","pattern":"内部推广链接","replacement":""},
         {"name":"标点","find":"。。。","replace":"。"},
         {"name":"单独","pattern":"单独正则"}]
        """
        let purifier = ContentPurifier(sourceRule: nil, userRulesJSON: json)
        let output = purifier.purify("正文。内部推广链接。。。单独正则文本")
        XCTAssertFalse(output.contains("内部推广"))
        XCTAssertFalse(output.contains("单独正则"))
        XCTAssertTrue(output.contains("正文。"))
        XCTAssertTrue(output.contains("文本"))
    }

    func testPurifierSupportsSingleRegexString() {
        let json = """
        "广告[0-9]+"
        """
        let purifier = ContentPurifier(sourceRule: nil, userRulesJSON: json)
        XCTAssertEqual(purifier.purify("正文广告123结束"), "正文结束")
    }

    func testCleanContentUsesBuiltInPurifier() {
        let source = SourceImporter.makeSource([
            "bookSourceName": "净化源",
            "bookSourceUrl": "https://clean.test",
            "ruleContent": ["content": "body"]
        ])!
        let engine = SourceEngine(source: source)
        let output = engine.cleanContent("""
        正文。
        请记住本站域名 example.com
        最新章节请访问 www.example.net
        本站最新网址 https://example.org/path
        最新章节请访问 www.ads.vip
        结束。
        """)
        XCTAssertTrue(output.contains("正文。"))
        XCTAssertFalse(output.contains("请记住本站域名"))
        XCTAssertTrue(output.contains("example.com"))
        XCTAssertTrue(output.contains("www.example.net"))
        XCTAssertTrue(output.contains("https://example.org/path"))
        XCTAssertFalse(output.contains("ads.vip"))
        XCTAssertTrue(output.contains("结束。"))
    }

    func testCleanContentAppliesSourceReplacementOnlyOnce() {
        let source = SourceImporter.makeSource([
            "bookSourceName": "单次替换源",
            "bookSourceUrl": "https://replace.test",
            "ruleContent": ["content": "body", "replaceRegex": "猫##小猫"]
        ])!
        let engine = SourceEngine(source: source)
        XCTAssertEqual(engine.cleanContent("猫"), "小猫")
    }

    func testCleanContentAppliesUserPurifierRules() {
        let source = SourceImporter.makeSource([
            "bookSourceName": "用户规则源",
            "bookSourceUrl": "https://user-rules.test",
            "ruleContent": ["content": "body"]
        ])!
        let engine = SourceEngine(source: source)
        engine.purifierRulesJSON = "[{\"pattern\":\"用户广告\"}]"
        XCTAssertEqual(engine.cleanContent("正文。用户广告结束。"), "正文。结束。")
    }

    func testTrailingCommaCleanupPreservesStringValues() {
        let json = """
        {
          "bookSourceName": "宽松 JSON",
          "bookSourceUrl": "https://trailing.test",
          "ruleContent": {
            "content": "keep,}",
            "replaceRegex": "keep,]",
          },
        }
        """
        guard let object = SourceImporter.parseJSON(json) as? [String: Any],
              let rule = object["ruleContent"] as? [String: Any] else {
            XCTFail("宽松 JSON 应能解析")
            return
        }
        XCTAssertEqual(rule["content"] as? String, "keep,}")
        XCTAssertEqual(rule["replaceRegex"] as? String, "keep,]")
    }

    func testImportTrimsUTF8BOM() {
        let json = """
        [{"bookSourceName":"BOM 源","bookSourceUrl":"https://bom.test"}]
        """
        let result = SourceImporter.parse(text: "\u{FEFF}" + json)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.name, "BOM 源")
    }

    func testImportUnwrapsNestedSourceContainers() {
        let json = """
        {"payload":{"bookSourceData":{"sourceList":[
          {"bookSourceName":"嵌套源","bookSourceUrl":"https://nested.test"}
        ]}}}
        """
        let result = SourceImporter.parse(text: json)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.url, "https://nested.test")
    }

    func testImportDecodesURLSafeBase64WithoutPadding() {
        let json = """
        [{"bookSourceName":"Base64 源","bookSourceUrl":"https://base64.test/?value=~~"}]
        """
        var encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        while encoded.hasSuffix("=") { encoded.removeLast() }
        encoded.insert("\n", at: encoded.index(encoded.startIndex, offsetBy: 12))
        let result = SourceImporter.parse(text: encoded)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.name, "Base64 源")
    }

    func testImportAcceptsSingleQuotedJSONAndEscapes() {
        let json = """
        {'bookSourceName':'It\\'s "引号"','bookSourceUrl':'https://quotes.test?a=1&b=2',
          'ruleContent':{'content':'line\\nnext',},}
        """
        let result = SourceImporter.parse(text: json)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.name, "It's \"引号\"")
        XCTAssertEqual(result.sources.first?.contentRule.content, "line\nnext")
    }

    func testImportRecursivelyExtractsNestedArraysAndStrings() {
        let json = """
        [[{"payload":[{"bookSourceName":"数组包装源","bookSourceUrl":"https://array-wrapper.test"}]}],
         "{'bookSourceName':'字符串源','bookSourceUrl':'https://array-string.test',}"]
        """
        let result = SourceImporter.parse(text: json)
        XCTAssertEqual(result.sources.count, 2)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(Set(result.sources.map(\.name)), ["数组包装源", "字符串源"])
    }

    func testImportPreservesMixedBookAndRssSourceWrappers() {
        let json = """
        {"bookSources":[{"bookSourceName":"混合书源","bookSourceUrl":"https://mixed-book.test"}],
         "rssSources":[{"sourceName":"混合订阅","sourceUrl":"https://mixed-rss.test"}]}
        """
        let result = SourceImporter.parse(text: json)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.rssSources.count, 1)
        XCTAssertEqual(result.rssSources.first?.name, "混合订阅")
        XCTAssertEqual(result.rssSources.first?.url, "https://mixed-rss.test")
    }

    func testImportRecognizesRulelessSubscriptionsInRssWrapper() {
        let json = """
        {"subscriptions":[{"name":"无规则订阅","url":"https://ruleless-rss.test"}]}
        """
        let result = SourceImporter.parse(text: json)
        XCTAssertTrue(result.sources.isEmpty)
        XCTAssertEqual(result.rssSources.count, 1)
        XCTAssertEqual(result.rssSources.first?.name, "无规则订阅")
    }

    func testShareLinkPayloadSupportsMainstreamSchemes() {
        let remote = "https://sources.example.com/list.json?group=a&order=1"
        let encoded = remote.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? remote

        let legado = SourceImporter.shareLinkPayload("legado://import/bookSource?src=\(encoded)")
        XCTAssertEqual(legado?.payload, remote)
        XCTAssertEqual(legado?.preferRss, false)

        let yuedu = SourceImporter.shareLinkPayload("yuedu://booksource/importonline?src=\(encoded)")
        XCTAssertEqual(yuedu?.payload, remote)

        let rss = SourceImporter.shareLinkPayload("legado://import/rssSource?src=\(encoded)")
        XCTAssertEqual(rss?.preferRss, true)

        XCTAssertNil(SourceImporter.shareLinkPayload(remote))
    }

    /// dexian 自有 scheme 也要能一键导入；src 里带 /rss/ 路径不能影响类型判定。
    func testShareLinkPayloadAcceptsDexianSchemeAndIgnoresSrcPath() {
        let remote = "https://sources.example.com/yuedu/rss/booklist.json"
        let encoded = remote.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? remote
        guard let share = SourceImporter.shareLinkPayload("dexian://import/bookSource?src=\(encoded)") else {
            XCTFail("应识别 dexian 分享链接")
            return
        }
        XCTAssertEqual(share.payload, remote)
        XCTAssertEqual(share.preferRss, false)

        let rss = SourceImporter.shareLinkPayload("yuedu://rsssource/importonline?src=\(encoded)")
        XCTAssertEqual(rss?.preferRss, true)
    }
    func testShareLinkPayloadDecodesBase64AndRawJSON() {
        let json = #"{"bookSourceName":"分享源","bookSourceUrl":"https://share.test"}"#
        let encoded = Data(json.utf8).base64EncodedString()
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let share = SourceImporter.shareLinkPayload("legado://import/auto?src=\(encoded)") else {
            XCTFail("应识别 legado 分享链接")
            return
        }
        let result = SourceImporter.parse(text: share.payload)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.name, "分享源")

        // 个别分享文本未对 src 做 URL 编码，也要能截取并解析。
        let raw = SourceImporter.shareLinkPayload("legado://import/bookSource?src=\(json)")
        XCTAssertEqual(raw?.payload, json)
    }

    func testAnalyzerSynchronizesJSBaseURL() {
        let js = JSEngine(host: JSEngine.Host())
        _ = SourceEngine.makeAnalyzer(
            content: nil,
            baseUrl: "https://books.example.com/chapter/1",
            js: js,
            bookInfo: [:],
            chapterInfo: [:]
        )
        XCTAssertEqual(js.evaluateString("String(baseUrl)"), "https://books.example.com/chapter/1")
    }

    func testProtocolRelativeMediaURLResolution() {
        let raw = "//cdn.example.com/audio/chapter.mp3?token=abc"
        XCTAssertTrue(SourceEngine.isDirectMediaURL(raw, extensions: "mp3|m4a"))
        XCTAssertEqual(
            RuleUtil.absoluteURL(raw, base: "http://books.example.com/chapter/1"),
            "http://cdn.example.com/audio/chapter.mp3?token=abc"
        )
    }

    func testSourceProbeRecognizesShortContentAsInvalid() {
        let state = SourceProbe.State.invalid(reason: SourceCompatibility.describe(.contentTooShort(12)))
        XCTAssertTrue(state.isRemovable)
        XCTAssertEqual(state.displayText, "正文过短（12 字）")
    }

    func testInvalidShortContentReasonIsClearable() {
        XCTAssertTrue(SourceCompatibility.isRemovableReason("正文过短（8 字）"))
        XCTAssertFalse(SourceCompatibility.isRemovableReason("请求超时"))
    }
}
