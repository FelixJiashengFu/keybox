import Foundation

public enum TestKind: Sendable {
    case none
    /// GET {base}/models with "Authorization: Bearer".
    case openAIModels
    case anthropic, gemini, openRouter, huggingFace, gitHub, stripe, cloudflare
}

public struct ProviderPreset: Hashable, Sendable {
    public let name: String
    public let color: String
    public let baseUrl: String
    public let envVar: String
    public let consoleUrl: String
    public let test: TestKind
    let envHints: [String]
    let keyPrefixes: [String]
}

/// Preset rows generated from src/KeyBox/Core/Providers.cs by tools/sync-providers.py.
public enum Providers {
    public static let all: [ProviderPreset] = [
        .init(name: "OpenAI", color: "#10A37F", baseUrl: "https://api.openai.com/v1", envVar: "OPENAI_API_KEY", consoleUrl: "https://platform.openai.com/api-keys", test: .openAIModels, envHints: ["OPENAI"], keyPrefixes: ["sk-proj-", "sk-svcacct-", "sk-admin-"]),
        .init(name: "Anthropic", color: "#D97757", baseUrl: "https://api.anthropic.com", envVar: "ANTHROPIC_API_KEY", consoleUrl: "https://console.anthropic.com/settings/keys", test: .anthropic, envHints: ["ANTHROPIC", "CLAUDE"], keyPrefixes: ["sk-ant-"]),
        .init(name: "DeepSeek", color: "#4D6BFE", baseUrl: "https://api.deepseek.com", envVar: "DEEPSEEK_API_KEY", consoleUrl: "https://platform.deepseek.com/api_keys", test: .openAIModels, envHints: ["DEEPSEEK"], keyPrefixes: []),
        .init(name: "Google Gemini", color: "#1A73E8", baseUrl: "https://generativelanguage.googleapis.com/v1beta", envVar: "GEMINI_API_KEY", consoleUrl: "https://aistudio.google.com/apikey", test: .gemini, envHints: ["GEMINI", "GOOGLE_API", "GOOGLE_GENAI"], keyPrefixes: ["AIza"]),
        .init(name: "OpenRouter", color: "#6467F2", baseUrl: "https://openrouter.ai/api/v1", envVar: "OPENROUTER_API_KEY", consoleUrl: "https://openrouter.ai/settings/keys", test: .openRouter, envHints: ["OPENROUTER"], keyPrefixes: ["sk-or-"]),
        .init(name: "Kimi（月之暗面）", color: "#2F3A4A", baseUrl: "https://api.moonshot.cn/v1", envVar: "MOONSHOT_API_KEY", consoleUrl: "https://platform.moonshot.cn/console/api-keys", test: .openAIModels, envHints: ["MOONSHOT", "KIMI"], keyPrefixes: []),
        .init(name: "通义千问（百炼）", color: "#615CED", baseUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1", envVar: "DASHSCOPE_API_KEY", consoleUrl: "https://bailian.console.aliyun.com/", test: .openAIModels, envHints: ["DASHSCOPE", "QWEN", "BAILIAN"], keyPrefixes: []),
        .init(name: "智谱 GLM", color: "#3859FF", baseUrl: "https://open.bigmodel.cn/api/paas/v4", envVar: "ZHIPUAI_API_KEY", consoleUrl: "https://open.bigmodel.cn/usercenter/apikeys", test: .openAIModels, envHints: ["ZHIPUAI", "ZHIPU", "BIGMODEL", "GLM"], keyPrefixes: []),
        .init(name: "硅基流动", color: "#7C3AED", baseUrl: "https://api.siliconflow.cn/v1", envVar: "SILICONFLOW_API_KEY", consoleUrl: "https://cloud.siliconflow.cn/account/ak", test: .openAIModels, envHints: ["SILICONFLOW"], keyPrefixes: []),
        .init(name: "xAI Grok", color: "#374151", baseUrl: "https://api.x.ai/v1", envVar: "XAI_API_KEY", consoleUrl: "https://console.x.ai", test: .openAIModels, envHints: ["XAI", "GROK"], keyPrefixes: ["xai-"]),
        .init(name: "Mistral", color: "#FA520F", baseUrl: "https://api.mistral.ai/v1", envVar: "MISTRAL_API_KEY", consoleUrl: "https://console.mistral.ai/api-keys", test: .openAIModels, envHints: ["MISTRAL"], keyPrefixes: []),
        .init(name: "Groq", color: "#F55036", baseUrl: "https://api.groq.com/openai/v1", envVar: "GROQ_API_KEY", consoleUrl: "https://console.groq.com/keys", test: .openAIModels, envHints: ["GROQ"], keyPrefixes: ["gsk_"]),
        .init(name: "Hugging Face", color: "#D99A00", baseUrl: "https://huggingface.co", envVar: "HF_TOKEN", consoleUrl: "https://huggingface.co/settings/tokens", test: .huggingFace, envHints: ["HF_", "HUGGINGFACE", "HUGGING_FACE"], keyPrefixes: ["hf_"]),
        .init(name: "GitHub", color: "#57606A", baseUrl: "https://api.github.com", envVar: "GITHUB_TOKEN", consoleUrl: "https://github.com/settings/tokens", test: .gitHub, envHints: ["GITHUB", "GH_"], keyPrefixes: ["github_pat_", "ghp_", "gho_", "ghu_", "ghs_"]),
        .init(name: "Stripe", color: "#635BFF", baseUrl: "https://api.stripe.com/v1", envVar: "STRIPE_SECRET_KEY", consoleUrl: "https://dashboard.stripe.com/apikeys", test: .stripe, envHints: ["STRIPE"], keyPrefixes: ["sk_live_", "sk_test_", "rk_live_", "rk_test_"]),
        .init(name: "Cloudflare", color: "#F38020", baseUrl: "https://api.cloudflare.com/client/v4", envVar: "CLOUDFLARE_API_TOKEN", consoleUrl: "https://dash.cloudflare.com/profile/api-tokens", test: .cloudflare, envHints: ["CLOUDFLARE", "CF_"], keyPrefixes: []),
        .init(name: "Azure OpenAI", color: "#0078D4", baseUrl: "", envVar: "AZURE_OPENAI_API_KEY", consoleUrl: "https://ai.azure.com/", test: .none, envHints: ["AZURE_OPENAI", "AZUREOPENAI", "AOAI"], keyPrefixes: []),
        .init(name: "Kimi 国际版", color: "#2F3A4A", baseUrl: "https://api.moonshot.ai/v1", envVar: "MOONSHOT_INTL_API_KEY", consoleUrl: "https://platform.kimi.ai/", test: .none, envHints: ["MOONSHOT_INTL", "KIMI_INTL"], keyPrefixes: []),
        .init(name: "通义千问（新加坡）", color: "#615CED", baseUrl: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", envVar: "DASHSCOPE_INTL_API_KEY", consoleUrl: "https://modelstudio.console.alibabacloud.com/", test: .none, envHints: ["DASHSCOPE_INTL", "QWEN_INTL"], keyPrefixes: []),
        .init(name: "Z.AI", color: "#3859FF", baseUrl: "https://api.z.ai/api/paas/v4", envVar: "ZAI_API_KEY", consoleUrl: "https://z.ai/manage-apikey/apikey-list", test: .none, envHints: ["ZAI", "Z_AI"], keyPrefixes: []),
        .init(name: "MiniMax", color: "#D53164", baseUrl: "https://api.minimax.io/v1", envVar: "MINIMAX_API_KEY", consoleUrl: "https://platform.minimax.io/", test: .none, envHints: ["MINIMAX"], keyPrefixes: []),
        .init(name: "火山方舟（豆包）", color: "#1664FF", baseUrl: "https://ark.cn-beijing.volces.com/api/v3", envVar: "ARK_API_KEY", consoleUrl: "https://ark.volcengine.com/region:cn-beijing/apikey", test: .none, envHints: ["ARK_", "DOUBAO", "VOLCENGINE_ARK"], keyPrefixes: []),
        .init(name: "腾讯混元", color: "#1165CD", baseUrl: "https://api.hunyuan.cloud.tencent.com/v1", envVar: "HUNYUAN_API_KEY", consoleUrl: "https://console.cloud.tencent.com/hunyuan/", test: .none, envHints: ["HUNYUAN"], keyPrefixes: []),
        .init(name: "NVIDIA NIM", color: "#548500", baseUrl: "https://integrate.api.nvidia.com/v1", envVar: "NVIDIA_API_KEY", consoleUrl: "https://build.nvidia.com/", test: .none, envHints: ["NVIDIA", "NIM_"], keyPrefixes: ["nvapi-"]),
        .init(name: "Cerebras", color: "#E85018", baseUrl: "https://api.cerebras.ai/v1", envVar: "CEREBRAS_API_KEY", consoleUrl: "https://cloud.cerebras.ai/", test: .openAIModels, envHints: ["CEREBRAS"], keyPrefixes: ["csk-"]),
        .init(name: "Together AI", color: "#2355BE", baseUrl: "https://api.together.ai/v1", envVar: "TOGETHER_API_KEY", consoleUrl: "https://api.together.ai/settings/api-keys", test: .none, envHints: ["TOGETHER", "TOGETHERAI"], keyPrefixes: []),
        .init(name: "Fireworks AI", color: "#784DEF", baseUrl: "https://api.fireworks.ai/inference/v1", envVar: "FIREWORKS_API_KEY", consoleUrl: "https://fireworks.ai/account/api-keys", test: .none, envHints: ["FIREWORKS", "FIREWORKSAI"], keyPrefixes: ["fw_"]),
        .init(name: "Perplexity", color: "#20808D", baseUrl: "https://api.perplexity.ai/v1", envVar: "PERPLEXITY_API_KEY", consoleUrl: "https://www.perplexity.ai/account/api/keys", test: .none, envHints: ["PERPLEXITY", "PPLX"], keyPrefixes: ["pplx-"]),
        .init(name: "Cohere", color: "#256955", baseUrl: "https://api.cohere.ai/compatibility/v1", envVar: "COHERE_API_KEY", consoleUrl: "https://dashboard.cohere.com/api-keys", test: .none, envHints: ["COHERE"], keyPrefixes: []),
        .init(name: "DeepInfra", color: "#3157CB", baseUrl: "https://api.deepinfra.com/v1/openai", envVar: "DEEPINFRA_API_KEY", consoleUrl: "https://deepinfra.com/dash/api_keys", test: .none, envHints: ["DEEPINFRA"], keyPrefixes: []),
        .init(name: "Voyage AI", color: "#156979", baseUrl: "https://api.voyageai.com/v1", envVar: "VOYAGE_API_KEY", consoleUrl: "https://dash.voyageai.com/", test: .none, envHints: ["VOYAGE", "VOYAGEAI"], keyPrefixes: []),
        .init(name: "Replicate", color: "#313439", baseUrl: "https://api.replicate.com/v1", envVar: "REPLICATE_API_TOKEN", consoleUrl: "https://replicate.com/account/api-tokens", test: .none, envHints: ["REPLICATE"], keyPrefixes: ["r8_"]),
        .init(name: "ElevenLabs", color: "#404040", baseUrl: "https://api.elevenlabs.io/v1", envVar: "ELEVENLABS_API_KEY", consoleUrl: "https://elevenlabs.io/app/settings/api-keys", test: .none, envHints: ["ELEVENLABS", "ELEVEN_LABS"], keyPrefixes: []),
        .init(name: "Deepgram", color: "#086B65", baseUrl: "https://api.deepgram.com/v1", envVar: "DEEPGRAM_API_KEY", consoleUrl: "https://console.deepgram.com/", test: .none, envHints: ["DEEPGRAM"], keyPrefixes: []),
        .init(name: "Tavily", color: "#2964DA", baseUrl: "https://api.tavily.com", envVar: "TAVILY_API_KEY", consoleUrl: "https://app.tavily.com/", test: .none, envHints: ["TAVILY"], keyPrefixes: ["tvly-"]),
        .init(name: "Exa", color: "#1143D7", baseUrl: "https://api.exa.ai", envVar: "EXA_API_KEY", consoleUrl: "https://dashboard.exa.ai/api-keys", test: .none, envHints: ["EXA_"], keyPrefixes: []),
        .init(name: "Firecrawl", color: "#DC5A0B", baseUrl: "https://api.firecrawl.dev/v2", envVar: "FIRECRAWL_API_KEY", consoleUrl: "https://www.firecrawl.dev/app/api-keys", test: .none, envHints: ["FIRECRAWL"], keyPrefixes: ["fc-"]),
        .init(name: "Pinecone", color: "#1D666E", baseUrl: "https://api.pinecone.io", envVar: "PINECONE_API_KEY", consoleUrl: "https://app.pinecone.io/", test: .none, envHints: ["PINECONE"], keyPrefixes: ["pcsk_"]),
        .init(name: "GitLab", color: "#E24329", baseUrl: "https://gitlab.com/api/v4", envVar: "GITLAB_TOKEN", consoleUrl: "https://gitlab.com/-/user_settings/personal_access_tokens", test: .none, envHints: ["GITLAB", "GLAB_"], keyPrefixes: ["glpat-"]),
        .init(name: "Linear", color: "#565FB9", baseUrl: "https://api.linear.app/graphql", envVar: "LINEAR_API_KEY", consoleUrl: "https://linear.app/settings/account/security", test: .none, envHints: ["LINEAR"], keyPrefixes: ["lin_api_"]),
        .init(name: "Vercel", color: "#333333", baseUrl: "https://api.vercel.com", envVar: "VERCEL_TOKEN", consoleUrl: "https://vercel.com/account/tokens", test: .none, envHints: ["VERCEL"], keyPrefixes: ["vcp_"]),
        .init(name: "Netlify", color: "#067A7D", baseUrl: "https://api.netlify.com/api/v1", envVar: "NETLIFY_AUTH_TOKEN", consoleUrl: "https://app.netlify.com/user/applications", test: .none, envHints: ["NETLIFY"], keyPrefixes: ["nfp_"]),
        .init(name: "DigitalOcean", color: "#0069FF", baseUrl: "https://api.digitalocean.com/v2", envVar: "DIGITALOCEAN_TOKEN", consoleUrl: "https://cloud.digitalocean.com/account/api/tokens", test: .none, envHints: ["DIGITALOCEAN", "DIGITAL_OCEAN"], keyPrefixes: ["dop_v1_"]),
        .init(name: "Supabase", color: "#13825D", baseUrl: "https://api.supabase.com/v1", envVar: "SUPABASE_ACCESS_TOKEN", consoleUrl: "https://supabase.com/dashboard/account/tokens", test: .none, envHints: ["SUPABASE_ACCESS", "SUPABASE_PAT"], keyPrefixes: ["sbp_"]),
        .init(name: "Sentry", color: "#5C3679", baseUrl: "https://sentry.io/api/0", envVar: "SENTRY_AUTH_TOKEN", consoleUrl: "https://sentry.io/settings/account/api/auth-tokens/", test: .none, envHints: ["SENTRY"], keyPrefixes: ["sntrys_", "sntryu_"]),
        .init(name: "Docker Hub", color: "#1D63ED", baseUrl: "https://hub.docker.com/v2", envVar: "DOCKER_TOKEN", consoleUrl: "https://app.docker.com/settings/personal-access-tokens", test: .none, envHints: ["DOCKER", "DOCKERHUB"], keyPrefixes: ["dckr_pat_"]),
        .init(name: "npm", color: "#CB3837", baseUrl: "https://registry.npmjs.org", envVar: "NPM_TOKEN", consoleUrl: "https://www.npmjs.com/", test: .none, envHints: ["NPM", "NPMJS"], keyPrefixes: ["npm_"]),
        .init(name: "PyPI", color: "#3472A4", baseUrl: "https://upload.pypi.org/legacy/", envVar: "PYPI_TOKEN", consoleUrl: "https://pypi.org/manage/account/token/", test: .none, envHints: ["PYPI"], keyPrefixes: ["pypi-"]),
        .init(name: "Notion", color: "#363636", baseUrl: "https://api.notion.com/v1", envVar: "NOTION_TOKEN", consoleUrl: "https://www.notion.so/my-integrations", test: .none, envHints: ["NOTION"], keyPrefixes: ["ntn_"]),
        .init(name: "Slack", color: "#611F69", baseUrl: "https://slack.com/api", envVar: "SLACK_TOKEN", consoleUrl: "https://api.slack.com/apps", test: .none, envHints: ["SLACK"], keyPrefixes: ["xoxb-", "xoxp-", "xapp-"]),
        .init(name: "Resend", color: "#373737", baseUrl: "https://api.resend.com", envVar: "RESEND_API_KEY", consoleUrl: "https://resend.com/api-keys", test: .none, envHints: ["RESEND"], keyPrefixes: ["re_"]),
        .init(name: "SendGrid", color: "#0864C8", baseUrl: "https://api.sendgrid.com/v3", envVar: "SENDGRID_API_KEY", consoleUrl: "https://app.sendgrid.com/settings/api_keys", test: .none, envHints: ["SENDGRID"], keyPrefixes: ["SG."]),
    ]

    static let palette = ["#0F766E", "#B45309", "#7C3AED", "#BE185D", "#1D4ED8", "#15803D", "#9333EA", "#C2410C"]

    // Index only the public catalog. Never retain a user's key or their guesses.
    private static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    private static let byVariable = Dictionary(uniqueKeysWithValues: all.map { ($0.envVar, $0) })
    private static let keyPrefixes = all
        .flatMap { p in p.keyPrefixes.map { (preset: p, prefix: $0) } }
        .sorted { $0.prefix.count > $1.prefix.count }

    public static func find(_ name: String?) -> ProviderPreset? {
        guard let n = name?.trimmed, !n.isEmpty else { return nil }
        return byName[n] ?? all.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }
    }

    /// FNV-1a over the UTF-16 code units of the upper-cased name — identical to the Windows version,
    /// so a custom provider gets the same avatar colour on both.
    public static func color(for provider: String, fallbackSeed: String) -> String {
        if let p = find(provider) { return p.color }
        let seed = provider.trimmed.isEmpty ? fallbackSeed : provider.trimmed
        var h: UInt32 = 2_166_136_261
        for unit in seed.uppercased().utf16 { h = (h ^ UInt32(unit)) &* 16_777_619 }
        return palette[Int(h % UInt32(palette.count))]
    }

    /// Guess the provider from a key's well-known prefix (sk-ant-, ghp_, AIza…).
    public static func guess(fromKey key: String) -> ProviderPreset? {
        let k = key.trimmed
        return keyPrefixes.first { k.hasPrefix($0.prefix) }?.preset
    }

    // Short hints ending in _ only match at the start. Consume compound hints first.
    private static let envHints: [(ProviderPreset, String)] = all
        .flatMap { p in p.envHints.map { (p, $0) } }
        .sorted { $0.1.count > $1.1.count }

    public static func guess(fromEnvVar name: String) -> ProviderPreset? {
        let name = name.trimmed
        guard Snippets.isValidName(name) else { return nil }
        let upper = name.uppercased()
        if let exact = byVariable[upper] { return exact }

        var remaining = "_" + upper + "_"
        var result: ProviderPreset?
        for (preset, hint) in envHints {
            let anchored = hint.hasSuffix("_")
            let token = "_" + hint + (anchored ? "" : "_")
            guard (anchored ? upper.hasPrefix(hint) : remaining.contains(token)) else { continue }
            if let result, result != preset { return nil }
            result = preset
            remaining = remaining.replacingOccurrences(of: token, with: "_")
        }
        return result
    }

    private static let byHost = Dictionary(grouping: all) { URL(string: $0.baseUrl)?.host ?? "" }

    /// Match only an unambiguous literal HTTPS host. This is not authorization for a request.
    public static func guess(fromBaseUrl url: String) -> ProviderPreset? {
        let value = url.trimmed
        guard value.utf8.count <= 2048, value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
            || (97...122).contains($0) || "./:_~-".utf8.contains($0) }),
              value.lowercased().hasPrefix("https://") else { return nil }
        let parts = value.dropFirst(8).split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains("."), !parts.contains(".."), var host = parts.first?.lowercased() else { return nil }
        if host.hasSuffix(":443") { host.removeLast(4) }
        guard !host.isEmpty, let matches = byHost[host], matches.count == 1 else { return nil }
        return matches.first
    }
}
