using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOMCore;

[JsonConverter(typeof(JsonStringEnumConverter<ObsOutput>))]
public enum ObsOutput
{
    [JsonStringEnumMemberName("none")] None,
    [JsonStringEnumMemberName("record")] Record,
    [JsonStringEnumMemberName("stream")] Stream,
    [JsonStringEnumMemberName("streamAndRecord")] StreamAndRecord,
}

public sealed record ObsSettings
{
    int port = 4455;
    string password = "";

    [JsonPropertyName("enabled")] public bool Enabled { get; init; }
    [JsonPropertyName("port")] public int Port { get => port; init => port = Math.Clamp(value, 1024, 65535); }
    [JsonPropertyName("password")] public string Password { get => password; init => password = (value ?? "")[..Math.Min(value?.Length ?? 0, 256)]; }
    [JsonPropertyName("output")] public ObsOutput Output { get; init; }
    [JsonPropertyName("captions")] public bool Captions { get; init; } = true;
    [JsonPropertyName("notes")] public bool Notes { get; init; } = true;
}

public sealed class ObsRequestException(string request, int code) : IOException($"OBS 拒絕了 {request}（代碼 {code}）。")
{
    public int Code { get; } = code;
}

public static class ObsProtocol
{
    public const string Scene = "AI Room 直播";
    public const string Background = "AI Room 背景圖";
    public const string Topic = "AI Room 主題";
    public const string Caption = "AI Room 字幕";
    public const string Chat = "AI Room 聊天室";
    public const string HostPrefix = "AI Room · ";
    internal const string NameplatePrefix = "AI Room 主播牌 · ";
    public const string NdiKind = "ndi_source";
    public const string NdiNameProperty = "ndi_source_name";
    public const double StageFraction = 0.655;

    public static string Authentication(string password, string salt, string challenge)
    {
        static string Hash(string value) => Convert.ToBase64String(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
        return Hash(Hash(password + salt) + challenge);
    }

    public static string VtsNdiName(int port) =>
        port <= 8001 ? "Live2D Camera NDI5" : $"Live2D Camera NDI5 {port - 8000}";

    public static string NdiSource(int port, IEnumerable<string> names, string host)
    {
        var localHost = host.Split('.')[0].ToUpperInvariant();
        var expected = $"{localHost} ({VtsNdiName(port)})";
        return names.FirstOrDefault(name => name.Equals(expected, StringComparison.OrdinalIgnoreCase)) ?? expected;
    }

    public static string CaptionLine(string speaker, string line, int maxCharacters = 140)
    {
        var text = line.Replace('\r', ' ').Replace('\n', ' ').Trim();
        if (text.Length == 0) return "";
        var info = new StringInfo(text);
        if (info.LengthInTextElements > maxCharacters)
            text = info.SubstringByTextElements(0, maxCharacters - 1) + "…";
        return $"{speaker}：{text}";
    }

    internal static double TextColumns(double pixels, int fontSize) => Math.Max(2, pixels / fontSize - .5);

    internal static string Wrap(string text, double columns)
    {
        var result = new StringBuilder(text.Length);
        var lineWidth = 0.0;
        for (var i = 0; i < text.Length;)
        {
            var length = StringInfo.GetNextTextElementLength(text.AsSpan(i));
            var ch = text[i];
            if (ch is '\r' or '\n')
            {
                result.Append('\n');
                lineWidth = 0;
                i += length;
                continue;
            }

            var width = ch <= 127 && length == 1 ? .55 : 1;
            if (length == 1 && WordCharacter(ch))
            {
                var end = i + 1;
                while (end < text.Length && WordCharacter(text[end])) end++;
                length = Math.Min(end - i, Math.Max(1, (int)(columns / width)));
                width *= length;
            }
            if (lineWidth > 0 && lineWidth + width > columns)
            {
                result.Append('\n');
                lineWidth = 0;
            }
            if (lineWidth > 0 || !char.IsWhiteSpace(ch))
            {
                result.Append(text, i, length);
                lineWidth += width;
            }
            i += length;
        }
        return result.ToString();
    }

    static bool WordCharacter(char c) => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or '_';

    internal static string FitChat(IEnumerable<string> entries, double columns, int maxRows)
    {
        var lines = string.Join("\n\n", entries.Select(entry => Wrap(entry, columns))).Split('\n');
        return string.Join('\n', lines.TakeLast(maxRows)).TrimStart('\n');
    }

    internal static JsonElement Value(this JsonElement value, string key) =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(key, out var child) ? child : default;
    internal static string? Text(this JsonElement value, string key) =>
        value.Value(key) is { ValueKind: JsonValueKind.String } child ? child.GetString() : null;
    internal static int Number(this JsonElement value, string key, int fallback = 0) =>
        value.Value(key) is { ValueKind: JsonValueKind.Number } child && child.TryGetInt32(out var number) ? number : fallback;
    internal static IEnumerable<JsonElement> Array(this JsonElement value, string key) =>
        value.Value(key) is { ValueKind: JsonValueKind.Array } child ? child.EnumerateArray() : [];
}

/// <summary>Local obs-websocket v5 connection. Requests are serialized to preserve output order.</summary>
public sealed class ObsClient : IDisposable
{
    readonly SemaphoreSlim gate = new(1, 1);
    readonly Func<int, CancellationToken, Task<IVTSTransport>> openTransport;
    readonly TimeSpan timeout;
    readonly Action<string>? log;
    IVTSTransport? transport;

    public ObsClient(Func<int, CancellationToken, Task<IVTSTransport>>? openTransport = null, TimeSpan? timeout = null,
        Action<string>? log = null)
    {
        this.openTransport = openTransport ?? WebSocketVTSTransport.OpenLoopbackAsync;
        this.timeout = timeout ?? TimeSpan.FromSeconds(6);
        this.log = log;
    }

    public bool Connected => Volatile.Read(ref transport) is not null;

    public async Task<string> ConnectAsync(ObsSettings settings, CancellationToken cancellation = default)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            Close();
            using var deadline = TimedToken(cancellation);
            transport = await openTransport(settings.Port, deadline.Token).ConfigureAwait(false);
            var greeting = await ReadAsync(deadline.Token).ConfigureAwait(false);
            if (greeting.Number("op", -1) != 0) throw new IOException("OBS 沒有傳回 WebSocket 5 握手。");
            var identity = new Dictionary<string, object> { ["rpcVersion"] = 1, ["eventSubscriptions"] = 0 };
            var auth = greeting.Value("d").Value("authentication");
            if (auth.ValueKind != JsonValueKind.Undefined)
            {
                if (auth.Text("salt") is not { } salt || auth.Text("challenge") is not { } challenge)
                    throw new IOException("OBS 認證資料格式不正確。");
                identity["authentication"] = ObsProtocol.Authentication(settings.Password, salt, challenge);
            }
            await transport.SendAsync(JsonSerializer.Serialize(new { op = 1, d = identity }), deadline.Token).ConfigureAwait(false);
            JsonElement reply;
            try { reply = await ReadAsync(deadline.Token).ConfigureAwait(false); }
            catch (IOException) when (identity.ContainsKey("authentication"))
            {
                throw new IOException("OBS 拒絕 WebSocket 認證。請確認舞台設定的密碼。");
            }
            if (reply.Number("op", -1) != 2)
                throw new IOException("OBS 拒絕 WebSocket 認證。請確認舞台設定的密碼。");
            var version = await RequestCoreAsync("GetVersion", null, deadline.Token).ConfigureAwait(false);
            return version.Text("obsVersion") ?? "";
        }
        catch
        {
            Close();
            throw;
        }
        finally { gate.Release(); }
    }

    public async Task<JsonElement> RequestAsync(string request, object? data = null, CancellationToken cancellation = default,
        TimeSpan? requestTimeout = null)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            using var deadline = TimedToken(cancellation, requestTimeout);
            return await RequestCoreAsync(request, data, deadline.Token).ConfigureAwait(false);
        }
        catch (ObsRequestException) { throw; }
        catch
        {
            log?.Invoke($"{request}：連線中斷或請求逾時");
            Close();
            throw;
        }
        finally { gate.Release(); }
    }

    async Task<JsonElement> RequestCoreAsync(string request, object? data, CancellationToken token)
    {
        if (transport is not { } link) throw new IOException("OBS 尚未連線。");
        var id = Guid.NewGuid().ToString("N");
        var payload = new Dictionary<string, object> { ["requestType"] = request, ["requestId"] = id };
        if (data is not null) payload["requestData"] = data;
        log?.Invoke($"送出 {request}");
        await link.SendAsync(JsonSerializer.Serialize(new { op = 6, d = payload }), token).ConfigureAwait(false);
        while (true)
        {
            var message = await ReadAsync(token).ConfigureAwait(false);
            var result = message.Value("d");
            if (message.Number("op", -1) != 7 || result.Text("requestId") != id) continue;
            var status = result.Value("requestStatus");
            var success = status.Value("result").ValueKind == JsonValueKind.True;
            var code = status.Number("code");
            log?.Invoke($"{request}：{(success ? "成功" : "失敗")}（代碼 {code}）");
            if (!success) throw new ObsRequestException(request, code);
            return result.Value("responseData");
        }
    }

    async Task<JsonElement> ReadAsync(CancellationToken cancellation)
    {
        using var document = JsonDocument.Parse(await transport!.ReceiveAsync(cancellation).ConfigureAwait(false));
        return document.RootElement.Clone();
    }

    CancellationTokenSource TimedToken(CancellationToken cancellation, TimeSpan? requestTimeout = null)
    {
        var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(requestTimeout ?? timeout);
        return deadline;
    }

    void Close() => Interlocked.Exchange(ref transport, null)?.Dispose();

    public async Task DisconnectAsync()
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try { Close(); }
        finally { gate.Release(); }
    }

    public void Dispose() => Close();
}
