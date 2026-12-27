namespace KeyBox.Core;

public enum TestKind
{
    None,
    /// <summary>GET {base}/models with "Authorization: Bearer".</summary>
    OpenAiModels,
    Anthropic,
    Gemini,
    OpenRouter,
    HuggingFace,
    GitHub,
    Stripe,
    Cloudflare,
}

public sealed record ProviderPreset(
    string Name,
    string Color,
    string BaseUrl,
    string EnvVar,
    string ConsoleUrl,
    TestKind Test,
    string[] EnvHints,
    string[] KeyPrefixes);

public static class Providers
{
    // Source of truth for both apps. Run python tools/sync-providers.py after edits.
    public static readonly ProviderPreset[] All =
    [
        new("OpenAI", "#10A37F", "https://api.openai.com/v1", "OPENAI_API_KEY", "https://platform.openai.com/api-keys", TestKind.OpenAiModels, ["OPENAI"], ["sk-proj-", "sk-svcacct-", "sk-admin-"]),
        new("Anthropic", "#D97757", "https://api.anthropic.com", "ANTHROPIC_API_KEY", "https://console.anthropic.com/settings/keys", TestKind.Anthropic, ["ANTHROPIC", "CLAUDE"], ["sk-ant-"]),
        new("DeepSeek", "#4D6BFE", "https://api.deepseek.com", "DEEPSEEK_API_KEY", "https://platform.deepseek.com/api_keys", TestKind.OpenAiModels, ["DEEPSEEK"], []),
        new("Google Gemini", "#1A73E8", "https://generativelanguage.googleapis.com/v1beta", "GEMINI_API_KEY", "https://aistudio.google.com/apikey", TestKind.Gemini, ["GEMINI", "GOOGLE_API", "GOOGLE_GENAI"], ["AIza"]),
        new("OpenRouter", "#6467F2", "https://openrouter.ai/api/v1", "OPENROUTER_API_KEY", "https://openrouter.ai/settings/keys", TestKind.OpenRouter, ["OPENROUTER"], ["sk-or-"]),
        new("Kimi（月之暗面）", "#2F3A4A", "https://api.moonshot.cn/v1", "MOONSHOT_API_KEY", "https://platform.moonshot.cn/console/api-keys", TestKind.OpenAiModels, ["MOONSHOT", "KIMI"], []),
        new("通义千问（百炼）", "#615CED", "https://dashscope.aliyuncs.com/compatible-mode/v1", "DASHSCOPE_API_KEY", "https://bailian.console.aliyun.com/", TestKind.OpenAiModels, ["DASHSCOPE", "QWEN", "BAILIAN"], []),
        new("智谱 GLM", "#3859FF", "https://open.bigmodel.cn/api/paas/v4", "ZHIPUAI_API_KEY", "https://open.bigmodel.cn/usercenter/apikeys", TestKind.OpenAiModels, ["ZHIPUAI", "ZHIPU", "BIGMODEL", "GLM"], []),
        new("硅基流动", "#7C3AED", "https://api.siliconflow.cn/v1", "SILICONFLOW_API_KEY", "https://cloud.siliconflow.cn/account/ak", TestKind.OpenAiModels, ["SILICONFLOW"], []),
        new("xAI Grok", "#374151", "https://api.x.ai/v1", "XAI_API_KEY", "https://console.x.ai", TestKind.OpenAiModels, ["XAI", "GROK"], ["xai-"]),
        new("Mistral", "#FA520F", "https://api.mistral.ai/v1", "MISTRAL_API_KEY", "https://console.mistral.ai/api-keys", TestKind.OpenAiModels, ["MISTRAL"], []),
        new("Groq", "#F55036", "https://api.groq.com/openai/v1", "GROQ_API_KEY", "https://console.groq.com/keys", TestKind.OpenAiModels, ["GROQ"], ["gsk_"]),
        new("Hugging Face", "#D99A00", "https://huggingface.co", "HF_TOKEN", "https://huggingface.co/settings/tokens", TestKind.HuggingFace, ["HF_", "HUGGINGFACE", "HUGGING_FACE"], ["hf_"]),
        new("GitHub", "#57606A", "https://api.github.com", "GITHUB_TOKEN", "https://github.com/settings/tokens", TestKind.GitHub, ["GITHUB", "GH_"], ["github_pat_", "ghp_", "gho_", "ghu_", "ghs_"]),
        new("Stripe", "#635BFF", "https://api.stripe.com/v1", "STRIPE_SECRET_KEY", "https://dashboard.stripe.com/apikeys", TestKind.Stripe, ["STRIPE"], ["sk_live_", "sk_test_", "rk_live_", "rk_test_"]),
        new("Cloudflare", "#F38020", "https://api.cloudflare.com/client/v4", "CLOUDFLARE_API_TOKEN", "https://dash.cloudflare.com/profile/api-tokens", TestKind.Cloudflare, ["CLOUDFLARE", "CF_"], []),
        new("Azure OpenAI", "#0078D4", "", "AZURE_OPENAI_API_KEY", "https://ai.azure.com/", TestKind.None, ["AZURE_OPENAI", "AZUREOPENAI", "AOAI"], []),
        new("Kimi 国际版", "#2F3A4A", "https://api.moonshot.ai/v1", "MOONSHOT_INTL_API_KEY", "https://platform.kimi.ai/", TestKind.None, ["MOONSHOT_INTL", "KIMI_INTL"], []),
        new("通义千问（新加坡）", "#615CED", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", "DASHSCOPE_INTL_API_KEY", "https://modelstudio.console.alibabacloud.com/", TestKind.None, ["DASHSCOPE_INTL", "QWEN_INTL"], []),
        new("Z.AI", "#3859FF", "https://api.z.ai/api/paas/v4", "ZAI_API_KEY", "https://z.ai/manage-apikey/apikey-list", TestKind.None, ["ZAI", "Z_AI"], []),
        new("MiniMax", "#D53164", "https://api.minimax.io/v1", "MINIMAX_API_KEY", "https://platform.minimax.io/", TestKind.None, ["MINIMAX"], []),
        new("火山方舟（豆包）", "#1664FF", "https://ark.cn-beijing.volces.com/api/v3", "ARK_API_KEY", "https://ark.volcengine.com/region:cn-beijing/apikey", TestKind.None, ["ARK_", "DOUBAO", "VOLCENGINE_ARK"], []),
        new("腾讯混元", "#1165CD", "https://api.hunyuan.cloud.tencent.com/v1", "HUNYUAN_API_KEY", "https://console.cloud.tencent.com/hunyuan/", TestKind.None, ["HUNYUAN"], []),
        new("NVIDIA NIM", "#548500", "https://integrate.api.nvidia.com/v1", "NVIDIA_API_KEY", "https://build.nvidia.com/", TestKind.None, ["NVIDIA", "NIM_"], ["nvapi-"]),
        new("Cerebras", "#E85018", "https://api.cerebras.ai/v1", "CEREBRAS_API_KEY", "https://cloud.cerebras.ai/", TestKind.OpenAiModels, ["CEREBRAS"], ["csk-"]),
        new("Together AI", "#2355BE", "https://api.together.ai/v1", "TOGETHER_API_KEY", "https://api.together.ai/settings/api-keys", TestKind.None, ["TOGETHER", "TOGETHERAI"], []),
        new("Fireworks AI", "#784DEF", "https://api.fireworks.ai/inference/v1", "FIREWORKS_API_KEY", "https://fireworks.ai/account/api-keys", TestKind.None, ["FIREWORKS", "FIREWORKSAI"], ["fw_"]),
        new("Perplexity", "#20808D", "https://api.perplexity.ai/v1", "PERPLEXITY_API_KEY", "https://www.perplexity.ai/account/api/keys", TestKind.None, ["PERPLEXITY", "PPLX"], ["pplx-"]),
        new("Cohere", "#256955", "https://api.cohere.ai/compatibility/v1", "COHERE_API_KEY", "https://dashboard.cohere.com/api-keys", TestKind.None, ["COHERE"], []),
        new("DeepInfra", "#3157CB", "https://api.deepinfra.com/v1/openai", "DEEPINFRA_API_KEY", "https://deepinfra.com/dash/api_keys", TestKind.None, ["DEEPINFRA"], []),
        new("Voyage AI", "#156979", "https://api.voyageai.com/v1", "VOYAGE_API_KEY", "https://dash.voyageai.com/", TestKind.None, ["VOYAGE", "VOYAGEAI"], []),
        new("Replicate", "#313439", "https://api.replicate.com/v1", "REPLICATE_API_TOKEN", "https://replicate.com/account/api-tokens", TestKind.None, ["REPLICATE"], ["r8_"]),
        new("ElevenLabs", "#404040", "https://api.elevenlabs.io/v1", "ELEVENLABS_API_KEY", "https://elevenlabs.io/app/settings/api-keys", TestKind.None, ["ELEVENLABS", "ELEVEN_LABS"], []),
        new("Deepgram", "#086B65", "https://api.deepgram.com/v1", "DEEPGRAM_API_KEY", "https://console.deepgram.com/", TestKind.None, ["DEEPGRAM"], []),
        new("Tavily", "#2964DA", "https://api.tavily.com", "TAVILY_API_KEY", "https://app.tavily.com/", TestKind.None, ["TAVILY"], ["tvly-"]),
        new("Exa", "#1143D7", "https://api.exa.ai", "EXA_API_KEY", "https://dashboard.exa.ai/api-keys", TestKind.None, ["EXA_"], []),
        new("Firecrawl", "#DC5A0B", "https://api.firecrawl.dev/v2", "FIRECRAWL_API_KEY", "https://www.firecrawl.dev/app/api-keys", TestKind.None, ["FIRECRAWL"], ["fc-"]),
        new("Pinecone", "#1D666E", "https://api.pinecone.io", "PINECONE_API_KEY", "https://app.pinecone.io/", TestKind.None, ["PINECONE"], ["pcsk_"]),
        new("GitLab", "#E24329", "https://gitlab.com/api/v4", "GITLAB_TOKEN", "https://gitlab.com/-/user_settings/personal_access_tokens", TestKind.None, ["GITLAB", "GLAB_"], ["glpat-"]),
        new("Linear", "#565FB9", "https://api.linear.app/graphql", "LINEAR_API_KEY", "https://linear.app/settings/account/security", TestKind.None, ["LINEAR"], ["lin_api_"]),
        new("Vercel", "#333333", "https://api.vercel.com", "VERCEL_TOKEN", "https://vercel.com/account/tokens", TestKind.None, ["VERCEL"], ["vcp_"]),
        new("Netlify", "#067A7D", "https://api.netlify.com/api/v1", "NETLIFY_AUTH_TOKEN", "https://app.netlify.com/user/applications", TestKind.None, ["NETLIFY"], ["nfp_"]),
        new("DigitalOcean", "#0069FF", "https://api.digitalocean.com/v2", "DIGITALOCEAN_TOKEN", "https://cloud.digitalocean.com/account/api/tokens", TestKind.None, ["DIGITALOCEAN", "DIGITAL_OCEAN"], ["dop_v1_"]),
        new("Supabase", "#13825D", "https://api.supabase.com/v1", "SUPABASE_ACCESS_TOKEN", "https://supabase.com/dashboard/account/tokens", TestKind.None, ["SUPABASE_ACCESS", "SUPABASE_PAT"], ["sbp_"]),
        new("Sentry", "#5C3679", "https://sentry.io/api/0", "SENTRY_AUTH_TOKEN", "https://sentry.io/settings/account/api/auth-tokens/", TestKind.None, ["SENTRY"], ["sntrys_", "sntryu_"]),
        new("Docker Hub", "#1D63ED", "https://hub.docker.com/v2", "DOCKER_TOKEN", "https://app.docker.com/settings/personal-access-tokens", TestKind.None, ["DOCKER", "DOCKERHUB"], ["dckr_pat_"]),
        new("npm", "#CB3837", "https://registry.npmjs.org", "NPM_TOKEN", "https://www.npmjs.com/", TestKind.None, ["NPM", "NPMJS"], ["npm_"]),
        new("PyPI", "#3472A4", "https://upload.pypi.org/legacy/", "PYPI_TOKEN", "https://pypi.org/manage/account/token/", TestKind.None, ["PYPI"], ["pypi-"]),
        new("Notion", "#363636", "https://api.notion.com/v1", "NOTION_TOKEN", "https://www.notion.so/my-integrations", TestKind.None, ["NOTION"], ["ntn_"]),
        new("Slack", "#611F69", "https://slack.com/api", "SLACK_TOKEN", "https://api.slack.com/apps", TestKind.None, ["SLACK"], ["xoxb-", "xoxp-", "xapp-"]),
        new("Resend", "#373737", "https://api.resend.com", "RESEND_API_KEY", "https://resend.com/api-keys", TestKind.None, ["RESEND"], ["re_"]),
        new("SendGrid", "#0864C8", "https://api.sendgrid.com/v3", "SENDGRID_API_KEY", "https://app.sendgrid.com/settings/api_keys", TestKind.None, ["SENDGRID"], ["SG."]),
    ];

    static readonly string[] Palette = ["#0F766E", "#B45309", "#7C3AED", "#BE185D", "#1D4ED8", "#15803D", "#9333EA", "#C2410C"];

    // Only public preset data is indexed. Keys and guesses never enter these tables.
    static readonly Dictionary<string, ProviderPreset> ByName =
        All.ToDictionary(p => p.Name, StringComparer.OrdinalIgnoreCase);
    static readonly Dictionary<string, ProviderPreset> ByVariable =
        All.ToDictionary(p => p.EnvVar, StringComparer.Ordinal);
    static readonly (ProviderPreset Preset, string Prefix)[] KeyPrefixes = All
        .SelectMany(p => p.KeyPrefixes.Select(prefix => (Preset: p, Prefix: prefix)))
        .OrderByDescending(x => x.Prefix.Length).ToArray();

    public static ProviderPreset? Find(string? name) =>
        string.IsNullOrWhiteSpace(name) ? null : ByName.GetValueOrDefault(name.Trim());

    public static string ColorFor(string provider, string fallbackSeed)
    {
        if (Find(provider) is { } p) return p.Color;
        var seed = provider.Trim().Length > 0 ? provider.Trim() : fallbackSeed;
        uint h = 2166136261;
        foreach (var c in seed.ToUpperInvariant()) h = (h ^ c) * 16777619;
        return Palette[h % (uint)Palette.Length];
    }

    /// <summary>Guess the provider from a key's well-known prefix (e.g. sk-ant-, ghp_, AIza).</summary>
    public static ProviderPreset? GuessFromKey(string key)
    {
        key = key.Trim();
        foreach (var (preset, prefix) in KeyPrefixes)
            if (key.StartsWith(prefix, StringComparison.Ordinal)) return preset;
        return null;
    }

    // An underscore at the end anchors short aliases (GH_, HF_, …) to the start.
    // Consume compound names first so AZURE_OPENAI cannot fall back to OPENAI.
    static readonly (ProviderPreset Preset, string Hint, string Token)[] EnvHints = All
        .SelectMany(p => p.EnvHints.Select(h => (Preset: p, Hint: h)))
        .OrderByDescending(x => x.Hint.Length)
        .Select(x => (x.Preset, x.Hint, "_" + x.Hint.TrimEnd('_') + "_")).ToArray();

    public static ProviderPreset? GuessFromEnvVar(string name)
    {
        name = name.Trim();
        if (!Snippets.IsValidName(name)) return null;
        var upper = name.ToUpperInvariant();
        if (ByVariable.TryGetValue(upper, out var exact)) return exact;

        var remaining = "_" + upper + "_";
        ProviderPreset? result = null;
        foreach (var (preset, hint, token) in EnvHints)
        {
            bool anchored = hint.EndsWith('_');
            if (!(anchored ? upper.StartsWith(hint, StringComparison.Ordinal) : remaining.Contains(token, StringComparison.Ordinal))) continue;
            if (result != null && result != preset) return null; // conflicting vendors
            result = preset;
            remaining = remaining.Replace(token, "_", StringComparison.Ordinal);
        }
        return result;
    }

    static readonly ILookup<string, ProviderPreset> ByHost = All.Where(p => p.BaseUrl.Length > 0)
        .ToLookup(p => new Uri(p.BaseUrl).Host);

    // Metadata inference only. A preset match never grants permission to send a key.
    // Match the literal authority, not a suffix, a redirect, or a normalized lookalike.
    public static ProviderPreset? GuessFromBaseUrl(string url)
    {
        var value = url.Trim();
        if (value.Length > 2048 || !value.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
            || value.Any(c => !char.IsAsciiLetterOrDigit(c) && !"./:_~-".Contains(c))) return null;
        var parts = value[8..].Split('/');
        if (parts.Any(s => s is "." or "..")) return null;
        var host = parts[0].ToLowerInvariant();
        if (host.EndsWith(":443", StringComparison.Ordinal)) host = host[..^4];
        if (host.Length == 0) return null;
        var matches = ByHost[host];
        return matches.Count() == 1 ? matches.First() : null;
    }
}
