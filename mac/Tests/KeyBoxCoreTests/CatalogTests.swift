import Foundation
import XCTest
@testable import KeyBoxCore

final class CatalogTests: XCTestCase {
    func testCatalogRoundTrip() {
        let all = Providers.all
        XCTAssertGreaterThanOrEqual(all.count, 50)
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertEqual(Set(all.map(\.envVar)).count, all.count)
        for preset in all {
            XCTAssertEqual(Providers.find(preset.name), preset)
            XCTAssertTrue(Snippets.isValidName(preset.envVar))
            XCTAssertEqual(Providers.guess(fromEnvVar: preset.envVar.lowercased()), preset)
            XCTAssertEqual(URL(string: preset.consoleUrl)?.scheme, "https")
            if preset.baseUrl.isEmpty {
                XCTAssertEqual(preset.test, .none)
            } else {
                XCTAssertEqual(Providers.guess(fromBaseUrl: preset.baseUrl), preset)
            }
            for prefix in preset.keyPrefixes {
                XCTAssertGreaterThanOrEqual(prefix.count, 3)
                XCTAssertEqual(Providers.guess(fromKey: prefix + "sample"), preset)
            }
        }
    }

    func testAliasBoundaries() {
        XCTAssertEqual(Providers.guess(fromEnvVar: "MY_AZURE_OPENAI_KEY")?.name, "Azure OpenAI")
        XCTAssertEqual(Providers.guess(fromEnvVar: "KIMI_INTL_TOKEN")?.baseUrl, "https://api.moonshot.ai/v1")
        for name in ["NOTOPENAI_KEY", "GITHUB_GITLAB_TOKEN", "OPENAI;TOKEN", "SOMETHING_GH_TOKEN"] {
            XCTAssertNil(Providers.guess(fromEnvVar: name), name)
        }
    }

    func testExactHTTPSHost() {
        XCTAssertEqual(Providers.guess(fromBaseUrl: "HTTPS://API.OpenAI.Com:443/v1/")?.name, "OpenAI")
        for url in [
            "http://api.openai.com", "https://api.openai.com.example", "https://api.openai.com:8443",
            "https://api.openai.com@other.example", "https://other.example@api.openai.com",
            "https://api.openai.com./", "https://api.openai.com?token=sample", "https://api.openai.com/#test",
            "https://api.openai.com\\other.example", "https://api.openai.com/../v1", "https://api.openai.com/%2f",
            "https://api.openаi.com", // Cyrillic 'a'
        ] {
            XCTAssertNil(Providers.guess(fromBaseUrl: url), url)
        }
    }
}
