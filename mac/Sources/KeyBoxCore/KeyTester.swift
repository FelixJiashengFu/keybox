import Foundation

public struct TestResult: Equatable, Sendable {
    public let ok: Bool
    public let message: String
}

/// Read-only, explicit tests. Keep the same destination policy in KeyTester.cs.
public enum KeyTester {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let userAgent = "KeyBox/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1")
    private static let maxResponseBytes = 2 * 1024 * 1024
    private static let http = makeSession(loopback: false)
    private static let loopback = makeSession(loopback: true)

    private static func makeSession(loopback: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if loopback { config.connectionProxyDictionary = [:] }
        return URLSession(configuration: config)
    }

    private struct Destination {
        let kind: TestKind
        let base: String
        let confirmation: String?
        let checkBalance: Bool
        let local: Bool
    }

    public struct Eligibility: Equatable, Sendable {
        public let canTest: Bool
        public let unavailableReason: String?
        public let confirmationTarget: String?

        public init(canTest: Bool, unavailableReason: String?, confirmationTarget: String?) {
            self.canTest = canTest
            self.unavailableReason = unavailableReason
            self.confirmationTarget = confirmationTarget
        }
    }

    public static func eligibility(_ e: ApiEntry) -> Eligibility {
        let resolved = resolve(e)
        return Eligibility(
            canTest: resolved.dest != nil,
            unavailableReason: resolved.reason,
            confirmationTarget: resolved.dest?.confirmation
        )
    }

    public static func canTest(_ e: ApiEntry) -> Bool { eligibility(e).canTest }
    public static func unavailableReason(_ e: ApiEntry) -> String? { eligibility(e).unavailableReason }

    /// Ask the user to approve this exact origin before calling test. Never persist approval.
    public static func confirmationTarget(_ e: ApiEntry) -> String? { eligibility(e).confirmationTarget }

    private static func resolve(_ e: ApiEntry) -> (dest: Destination?, reason: String?) {
        let preset = Providers.find(e.provider)
        let kind = preset?.test ?? .openAIModels
        var base = e.baseUrl.isEmpty ? (preset?.baseUrl ?? "") : e.baseUrl
        while base.hasSuffix("/") { base.removeLast() }
        guard kind != .none, !base.isEmpty else { return (nil, "此服务商没有内置测试，或缺少 Base URL。") }
        guard Snippets.isKey(e.key) else {
            return (nil, "测试只接受单行、无空格的 ASCII Key（最多 16 KiB）。")
        }

        // Only a literal ASCII authority and a plain path. Do not silently reinterpret a URL.
        guard base.utf8.count <= 2048,
              base.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_~:/[]".contains($0)) }),
              let components = URLComponents(string: base), components.url != nil,
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = components.host?.lowercased(), !host.isEmpty,
              !base.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            return (nil, "请使用完整的 HTTPS Base URL，去掉账号、查询参数和片段。")
        }
        if host.contains(":") && !host.hasPrefix("[") { host = "[" + host + "]" }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port ?? defaultPort
        let origin = "\(scheme)://\(host)" + (port == defaultPort ? "" : ":\(port)")
        let rawOrigin = base.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
            .prefix(3).joined(separator: "/").lowercased()
        guard (1...65535).contains(port),
              rawOrigin == origin || (port == defaultPort && rawOrigin == "\(origin):\(port)") else {
            return (nil, "请使用标准的主机名和端口。")
        }
        let local = ["localhost", "127.0.0.1", "[::1]"].contains(host)
        guard scheme == "https" || local else {
            return (nil, "测试只允许 HTTPS，HTTP 仅限 localhost、127.0.0.1 或 [::1]。")
        }

        let detected = Providers.guess(fromKey: e.key)?.name
        let hinted = Providers.guess(fromEnvVar: e.envVar)?.name
        let needsConfirmation = preset == nil || base != preset?.baseUrl
            || (detected != nil && detected != preset?.name) || (hinted != nil && hinted != preset?.name)
        return (Destination(kind: kind, base: base, confirmation: needsConfirmation ? origin : nil,
                            checkBalance: preset?.name == "DeepSeek", local: local), nil)
    }

    public static func test(_ entry: ApiEntry, confirmedOrigin: String? = nil) async -> TestResult {
        await test(entry, session: nil, confirmedOrigin: confirmedOrigin)
    }

    // Only tests inject a session backed by a mock URLProtocol.
    static func test(_ entry: ApiEntry, session: URLSession?, confirmedOrigin: String? = nil) async -> TestResult {
        let resolved = resolve(entry)
        guard let dest = resolved.dest else {
            return TestResult(ok: false, message: resolved.reason ?? "无法测试此 Key。")
        }
        guard dest.confirmation == confirmedOrigin else {
            return TestResult(ok: false, message: "请先确认本次测试的目标地址。")
        }

        let key = entry.key, base = dest.base
        let request: URLRequest?
        switch dest.kind {
        case .anthropic: request = get("\(base)/v1/models", ["x-api-key": key, "anthropic-version": "2023-06-01"])
        case .gemini: request = get("\(base)/models", ["x-goog-api-key": key])
        case .openRouter: request = bearer("\(base)/key", key)
        case .huggingFace: request = bearer("\(base)/api/whoami-v2", key)
        case .gitHub: request = bearer("\(base)/user", key)
        case .stripe: request = bearer("\(base)/balance", key)
        case .cloudflare: request = bearer("\(base)/user/tokens/verify", key)
        case .openAIModels, .none: request = bearer("\(base)/models", key)
        }
        guard let request else { return TestResult(ok: false, message: "Base URL 不是有效的网址") }
        let client = session ?? (dest.local ? loopback : http)
        do {
            async let balance: String = dest.checkBalance ? deepSeekBalance(base, key, client) : ""
            let (data, code) = try await send(request, client)
            switch code {
            case 401, 403: return TestResult(ok: false, message: "Key 被拒绝或权限不足（HTTP \(code)）")
            case 429: return TestResult(ok: false, message: "当前被限流，无法判断 Key 是否有效（HTTP 429）")
            case 300..<400: return TestResult(ok: false, message: "已阻止重定向（HTTP \(code)）")
            case 200..<300: break
            default: return TestResult(ok: false, message: "请求失败（HTTP \(code)）")
            }
            guard var detail = describe(dest.kind, data) else {
                return TestResult(ok: false, message: "响应格式不符合预期，无法判断 Key 是否有效。")
            }
            detail += await balance
            try Task.checkCancellation()
            return TestResult(ok: true, message: "接口响应正常 · " + detail)
        } catch let error as URLError where error.code == .timedOut {
            return TestResult(ok: false, message: "请求超时（15 秒）")
        } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
            return TestResult(ok: false, message: "响应过大，已停止测试。")
        } catch {
            return TestResult(ok: false, message: Task.isCancelled ? "测试已取消。" : "网络连接失败，请检查地址、证书和网络。")
        }
    }

    private static func get(_ url: String, _ headers: [String: String]) -> URLRequest? {
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u)
        r.httpShouldHandleCookies = false
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("no-store, no-cache", forHTTPHeaderField: "Cache-Control")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    private static func bearer(_ url: String, _ key: String) -> URLRequest? { get(url, ["Authorization": "Bearer " + key]) }

    private static func send(_ request: URLRequest, _ session: URLSession) async throws -> (Data, Int) {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
        defer { bytes.task.cancel() }
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(code) else { return (Data(), code) }
        guard response.expectedContentLength <= Int64(maxResponseBytes) else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, code)
    }

    private static func json(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    // Never display server text (even a success response might echo the request).
    private static func describe(_ kind: TestKind, _ data: Data) -> String? {
        guard let root = json(data), root["error"] == nil else { return nil }
        switch kind {
        case .openAIModels, .anthropic:
            if let list = root["data"] as? [Any] { return "可用模型 \(list.count) 个" }
        case .gemini:
            if let list = root["models"] as? [Any] { return "可用模型 \(list.count) 个" }
        case .huggingFace, .gitHub:
            if root[kind == .gitHub ? "login" : "name"] is String { return "已读取账号信息" }
        case .openRouter:
            if let info = root["data"] as? [String: Any], let usage = info["usage"] as? Double, usage.isFinite {
                var s = "已用 $" + money(usage)
                if let limit = info["limit"] as? Double, limit.isFinite { s += " / 上限 $" + money(limit) }
                return s
            }
        case .stripe:
            if let live = root["livemode"] as? Bool { return live ? "正式环境（live）" : "测试环境（test）" }
        case .cloudflare:
            if let result = root["result"] as? [String: Any], result["status"] as? String == "active" { return "状态正常" }
        case .none: break
        }
        return nil
    }

    private static func money(_ v: Double, minDigits: Int = 0, maxDigits: Int = 2) -> String {
        let f = NumberFormatter()
        f.minimumFractionDigits = minDigits
        f.maximumFractionDigits = maxDigits
        f.decimalSeparator = "."
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    private static func deepSeekBalance(_ base: String, _ key: String, _ session: URLSession) async -> String {
        guard let request = bearer("\(base)/user/balance", key),
              let (data, code) = try? await send(request, session), (200..<300).contains(code),
              let infos = json(data)?["balance_infos"] as? [[String: Any]]
        else { return "" }
        let parts = infos.prefix(4).compactMap { b -> String? in
            guard let currency = b["currency"] as? String, ["CNY", "USD"].contains(currency),
                  let text = b["total_balance"] as? String, let value = Double(text), value.isFinite else { return nil }
            return (currency == "CNY" ? "¥" : "$") + money(value, minDigits: 2, maxDigits: 10)
        }
        return parts.isEmpty ? "" : " · 余额 " + parts.joined(separator: " / ")
    }
}
