using System.Globalization;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;

namespace KeyBox.Core;

public sealed record TestResult(bool Ok, string Message);

/// <summary>Read-only, explicit tests. Keep the same destination policy in KeyTester.swift.</summary>
public static class KeyTester
{
    const int MaxResponseBytes = 2 * 1024 * 1024;
    static readonly HttpClient Http = CreateClient(useProxy: true);
    static readonly HttpClient Loopback = CreateClient(useProxy: false);

    static HttpClient CreateClient(bool useProxy)
    {
        var client = new HttpClient(new HttpClientHandler
        {
            AllowAutoRedirect = false, UseCookies = false, UseProxy = useProxy,
        }) { Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = MaxResponseBytes };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("KeyBox/" + (typeof(KeyTester).Assembly.GetName().Version?.ToString(2) ?? "1"));
        client.DefaultRequestHeaders.CacheControl = new() { NoCache = true, NoStore = true };
        return client;
    }

    sealed record Destination(TestKind Kind, string BaseUrl, string? Confirmation, bool CheckBalance, HttpClient Client);

    public static bool CanTest(ApiEntry e) => UnavailableReason(e) is null;
    public static string? UnavailableReason(ApiEntry e) => Resolve(e, out _);

    /// <summary>Ask the user to approve this exact origin before calling TestAsync. Never persist approval.</summary>
    public static string? ConfirmationTarget(ApiEntry e)
    {
        Resolve(e, out var dest);
        return dest?.Confirmation;
    }

    static string? Resolve(ApiEntry e, out Destination? dest)
    {
        dest = null;
        var preset = Providers.Find(e.Provider);
        var kind = preset?.Test ?? TestKind.OpenAiModels;
        var url = (e.BaseUrl.Length > 0 ? e.BaseUrl : preset?.BaseUrl ?? "").TrimEnd('/');
        if (kind == TestKind.None || url.Length == 0)
            return "此服务商没有内置测试，或缺少 Base URL。";
        if (!Snippets.IsKey(e.Key))
            return "测试只接受单行、无空格的 ASCII Key（最多 16 KiB）。";

        // Keep a single, unambiguous ASCII authority. No user info, queries, percent escapes,
        // fragments, alternate IPv4 spellings, backslashes or silent path normalization.
        if (url.Length > 2048 || url.Any(c => !char.IsAsciiLetterOrDigit(c) && !".-_~:/[]".Contains(c))
            || !Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme is not ("https" or "http")
            || uri.HostNameType is not (UriHostNameType.Dns or UriHostNameType.IPv4 or UriHostNameType.IPv6)
            || uri.Port == 0 || url.Split('/').Any(segment => segment is "." or ".."))
            return "请使用完整的 HTTPS Base URL，去掉账号、查询参数和片段。";

        var origin = uri.GetLeftPart(UriPartial.Authority);
        var authority = url.Split('/', 4);
        if (authority.Length < 3 || authority[1].Length != 0) return "请使用完整的 HTTPS Base URL。";
        var rawOrigin = $"{authority[0]}//{authority[2]}";
        if (!rawOrigin.Equals(origin, StringComparison.OrdinalIgnoreCase)
            && !(uri.IsDefaultPort && rawOrigin.Equals($"{origin}:{uri.Port}", StringComparison.OrdinalIgnoreCase)))
            return "请使用标准的主机名和端口。";
        var local = uri.Host is "localhost" or "127.0.0.1" or "[::1]";
        if (uri.Scheme != "https" && !local)
            return "测试只允许 HTTPS，HTTP 仅限 localhost、127.0.0.1 或 [::1]。";

        bool needsConfirmation = preset is null || url != preset.BaseUrl.TrimEnd('/')
            || (Providers.GuessFromKey(e.Key) is { } detected && detected.Name != preset.Name)
            || (Providers.GuessFromEnvVar(e.EnvVar) is { } hinted && hinted.Name != preset.Name);
        dest = new(kind, url, needsConfirmation ? origin : null, preset?.Name == "DeepSeek", local ? Loopback : Http);
        return null;
    }

    public static async Task<TestResult> TestAsync(ApiEntry entry, CancellationToken ct = default, string? confirmedOrigin = null)
    {
        ct.ThrowIfCancellationRequested();
        var reason = Resolve(entry, out var dest);
        if (dest is null) return new(false, reason!);
        if (dest.Confirmation != confirmedOrigin) return new(false, "请先确认本次测试的目标地址。");

        var key = entry.Key;
        var baseUrl = dest.BaseUrl;
        using var request = dest.Kind switch
        {
            TestKind.Anthropic => Get($"{baseUrl}/v1/models", ("x-api-key", key), ("anthropic-version", "2023-06-01")),
            TestKind.Gemini => Get($"{baseUrl}/models", ("x-goog-api-key", key)),
            TestKind.OpenRouter => Bearer($"{baseUrl}/key", key),
            TestKind.HuggingFace => Bearer($"{baseUrl}/api/whoami-v2", key),
            TestKind.GitHub => Bearer($"{baseUrl}/user", key),
            TestKind.Stripe => Bearer($"{baseUrl}/balance", key),
            TestKind.Cloudflare => Bearer($"{baseUrl}/user/tokens/verify", key),
            _ => Bearer($"{baseUrl}/models", key),
        };

        using var balanceCts = dest.CheckBalance ? CancellationTokenSource.CreateLinkedTokenSource(ct) : null;
        var balanceTask = balanceCts is null ? null : DeepSeekBalance(dest, key, balanceCts.Token);
        var balanceAwaited = false;

        try
        {
            // Default ResponseContentRead respects MaxResponseContentBufferSize and the timeout.
            using var response = await dest.Client.SendAsync(request, ct);
            var code = (int)response.StatusCode;
            if (!response.IsSuccessStatusCode)
                return new(false, code switch
                {
                    401 or 403 => $"Key 被拒绝或权限不足（HTTP {code}）",
                    429 => "当前被限流，无法判断 Key 是否有效（HTTP 429）",
                    >= 300 and < 400 => $"已阻止重定向（HTTP {code}）",
                    _ => $"请求失败（HTTP {code}）",
                });

            using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct));
            var detail = Describe(dest.Kind, doc.RootElement);
            if (detail is null) return new(false, "响应格式不符合预期，无法判断 Key 是否有效。");
            if (balanceTask is not null)
            {
                balanceAwaited = true;
                detail += await balanceTask;
            }
            return new(true, "接口响应正常 · " + detail);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return new(false, "请求超时（15 秒）");
        }
        catch (HttpRequestException ex) when (ex.HttpRequestError == HttpRequestError.ConfigurationLimitExceeded)
        {
            return new(false, "响应过大，已停止测试。");
        }
        catch (HttpRequestException) { return new(false, "网络连接失败，请检查地址、证书和网络。"); }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException)
        {
            return new(false, "响应格式不符合预期，无法判断 Key 是否有效。");
        }
        finally
        {
            if (balanceTask is not null && !balanceAwaited)
            {
                balanceCts!.Cancel();
                _ = balanceTask.ContinueWith(
                    static t => _ = t.Exception,
                    CancellationToken.None,
                    TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                    TaskScheduler.Default);
            }
        }
    }

    static HttpRequestMessage Get(string url, params (string Name, string Value)[] headers)
    {
        var req = new HttpRequestMessage(HttpMethod.Get, url);
        foreach (var (name, value) in headers) req.Headers.Add(name, value);
        return req;
    }

    static HttpRequestMessage Bearer(string url, string key)
    {
        var req = new HttpRequestMessage(HttpMethod.Get, url);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        return req;
    }

    // Never pass server text through to the UI (even a success body can echo the request).
    static string? Describe(TestKind kind, JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || root.TryGetProperty("error", out _)) return null;
        switch (kind)
        {
            case TestKind.OpenAiModels or TestKind.Anthropic when root.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Array:
                return $"可用模型 {data.GetArrayLength()} 个";
            case TestKind.Gemini when root.TryGetProperty("models", out var models) && models.ValueKind == JsonValueKind.Array:
                return $"可用模型 {models.GetArrayLength()} 个";
            case TestKind.HuggingFace or TestKind.GitHub:
                return root.TryGetProperty(kind == TestKind.GitHub ? "login" : "name", out var who)
                    && who.ValueKind == JsonValueKind.String ? "已读取账号信息" : null;
            case TestKind.OpenRouter when root.TryGetProperty("data", out var info) && info.ValueKind == JsonValueKind.Object:
                if (info.TryGetProperty("usage", out var usage) && usage.ValueKind == JsonValueKind.Number && usage.TryGetDecimal(out var amount))
                    return $"已用 ${amount:0.##}"
                        + (info.TryGetProperty("limit", out var limit) && limit.ValueKind == JsonValueKind.Number && limit.TryGetDecimal(out var cap) ? $" / 上限 ${cap:0.##}" : "");
                break;
            case TestKind.Stripe when root.TryGetProperty("livemode", out var live):
                return live.ValueKind switch { JsonValueKind.True => "正式环境（live）", JsonValueKind.False => "测试环境（test）", _ => null };
            case TestKind.Cloudflare when root.TryGetProperty("result", out var result) && result.ValueKind == JsonValueKind.Object:
                return result.TryGetProperty("status", out var status) && status.ValueEquals("active") ? "状态正常" : null;
        }
        return null;
    }

    static async Task<string> DeepSeekBalance(Destination dest, string key, CancellationToken ct)
    {
        try
        {
            ct.ThrowIfCancellationRequested();
            using var request = Bearer($"{dest.BaseUrl}/user/balance", key);
            using var response = await dest.Client.SendAsync(request, ct);
            if (!response.IsSuccessStatusCode) return "";
            using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct));
            if (!doc.RootElement.TryGetProperty("balance_infos", out var infos)) return "";
            var parts = new List<string>();
            foreach (var item in infos.EnumerateArray().Take(4))
            {
                if (!item.TryGetProperty("currency", out var c) || !item.TryGetProperty("total_balance", out var t)
                    || !decimal.TryParse(t.GetString(), NumberStyles.AllowDecimalPoint | NumberStyles.AllowLeadingSign,
                                         CultureInfo.InvariantCulture, out var balance)) continue;
                var symbol = c.GetString() switch { "CNY" => "¥", "USD" => "$", _ => null };
                if (symbol is not null) parts.Add(symbol + balance.ToString("0.00########", CultureInfo.InvariantCulture));
            }
            return parts.Count == 0 ? "" : " · 余额 " + string.Join(" / ", parts);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { return ""; }
        catch (Exception ex) when (ex is HttpRequestException or JsonException or InvalidOperationException) { return ""; }
    }
}
