import XCTest
@testable import Harbor

@MainActor
final class R01BehaviorRestoreTests: XCTestCase {

    override func setUp() {
        super.setUp()
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: "R01_\(name)"))
    }

    override func tearDown() {
        AppStorageEnvironment.reset()
        super.tearDown()
    }

    func testInterestTokensStripHTMLAndPreserveOrder() {
        let tokens = InterestCoordinator.interestTokens(from: "<p>Hello World</p> 人工智能系统")
        XCTAssertFalse(tokens.contains(where: { $0.contains("<") }))
        // 英文小写、有序前缀
        XCTAssertEqual(tokens.first, "hello")
        XCTAssertTrue(tokens.contains("world"))
        // 中文双字保留出现顺序（人工、工智、智能、能系、系统）
        let hans = tokens.filter { $0.count == 2 && $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }
        XCTAssertFalse(hans.isEmpty)
        // 非 Set 随机：同一输入多次结果相同
        let t2 = InterestCoordinator.interestTokens(from: "<p>Hello World</p> 人工智能系统")
        XCTAssertEqual(tokens, t2)
    }

    func testScoreInterestFormulaAndMiss() {
        let store = AppStore()
        store.interestWeights = ["hello": 1.0]
        let coord = store.interestCoordinator!
        var article = Article(feedID: UUID(), feedTitle: "f", title: "hello world", link: "https://ex.com/1", summary: "", content: "")
        let s = coord.scoreInterest(for: article)
        // 0.5 + 1.0 * 0.5 = 1.0
        XCTAssertEqual(s, 1.0, accuracy: 0.001)

        article = Article(feedID: UUID(), feedTitle: "f", title: "zzzz", link: "https://ex.com/2", summary: "", content: "")
        let miss = coord.scoreInterest(for: article)
        XCTAssertEqual(miss, 0.45, accuracy: 0.001)
    }

    func testKeyFailureKindDoesNotMatchGenerateOrInvalidResponse() {
        enum E: LocalizedError {
            case rateGen, invalidResp, rateLimit, invalidKey
            var errorDescription: String? {
                switch self {
                case .rateGen: return "Failed to generate response"
                case .invalidResp: return "invalid response from server"
                case .rateLimit: return "429 rate limit exceeded"
                case .invalidKey: return "invalid api key"
                }
            }
        }
        XCTAssertEqual(APIKeyCoordinator.keyFailureKind(E.rateGen), .other)
        XCTAssertEqual(APIKeyCoordinator.keyFailureKind(E.invalidResp), .other)
        XCTAssertEqual(APIKeyCoordinator.keyFailureKind(E.rateLimit), .limited)
        XCTAssertEqual(APIKeyCoordinator.keyFailureKind(E.invalidKey), .invalid)
    }

    func testArticleBlacklistReasonQuotesAndCap() {
        let store = AppStore()
        store.articleBlacklistTerms = ["alpha", "beta", "gamma", "delta", "epsilon"]
        let coord = store.contentPolicyCoordinator!
        var article = Article(
            feedID: UUID(), feedTitle: "f",
            title: "alpha beta gamma delta epsilon news",
            link: "https://ex.com/bl", summary: "", content: "", publishedDate: Date()
        )
        article.isRead = true
        let reason = coord.articleBlacklistReason(for: article)
        XCTAssertNotNil(reason)
        XCTAssertTrue(reason!.contains("「"), "应使用引号格式：\(reason!)")
        XCTAssertTrue(reason!.contains("已自动标已读"))
        // 最多 4 项
        let quoteCount = reason!.filter { $0 == "「" }.count
        XCTAssertLessThanOrEqual(quoteCount, 4)
    }
}
