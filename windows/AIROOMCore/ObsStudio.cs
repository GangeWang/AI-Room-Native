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
internal enum ObsOutputKind { Record, Stream }

internal sealed class ObsOutputAttempt(ObsOutputKind kind, Guid connection)
{
    internal enum Phase { Requested, Starting, Started, Stopping, Stopped, Uncertain }

    internal ObsOutputKind Kind { get; } = kind;
    internal Guid Connection { get; } = connection;
    internal Phase State { get; private set; }
    internal bool Accepted { get; set; }
    internal bool Rejected { get; set; }

    internal void StopAccepted()
    {
        if (State == Phase.Started) State = Phase.Stopping;
    }

    internal void Observe(string? state)
    {
        if (State is Phase.Stopped or Phase.Uncertain) return;
        State = (State, state) switch
        {
            (Phase.Requested or Phase.Starting, "OBS_WEBSOCKET_OUTPUT_STARTING") => Phase.Starting,
            (_, "OBS_WEBSOCKET_OUTPUT_STARTING") => Phase.Uncertain,
            (Phase.Starting or Phase.Started, "OBS_WEBSOCKET_OUTPUT_STARTED") => Phase.Started,
            (_, "OBS_WEBSOCKET_OUTPUT_STARTED") => Phase.Uncertain,
            (Phase.Starting or Phase.Started or Phase.Stopping, "OBS_WEBSOCKET_OUTPUT_STOPPING") when Accepted => Phase.Stopping,
            (Phase.Starting or Phase.Started or Phase.Stopping, "OBS_WEBSOCKET_OUTPUT_STOPPED") when Accepted => Phase.Stopped,
            (_, "OBS_WEBSOCKET_OUTPUT_STOPPING" or "OBS_WEBSOCKET_OUTPUT_STOPPED") => Phase.Uncertain,
            _ => State,
        };
    }
}

public sealed class ObsClient : IDisposable
{
    readonly SemaphoreSlim gate = new(1, 1);
    readonly Func<int, CancellationToken, Task<IVTSTransport>> openTransport;
    readonly TimeSpan timeout;
    readonly Action<string>? log;
    IVTSTransport? transport;
    Task<string>? pendingRead;
    Guid connection;
    readonly Dictionary<ObsOutputKind, ObsOutputAttempt> outputs = [];
    readonly Dictionary<string, ObsOutputAttempt> starts = [];
    readonly Dictionary<ObsOutputKind, string> states = [];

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
            connection = Guid.NewGuid();
            var greeting = await ReadAsync(deadline.Token).ConfigureAwait(false);
            if (greeting.Number("op", -1) != 0) throw new IOException("OBS 沒有傳回 WebSocket 5 握手。");
            var identity = new Dictionary<string, object> { ["rpcVersion"] = 1, ["eventSubscriptions"] = 1 << 6 };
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
        catch (OperationCanceledException) { throw; }
        catch
        {
            log?.Invoke($"{request}：連線中斷或請求逾時");
            Close();
            throw;
        }
        finally { gate.Release(); }
    }

    internal async Task StartOutputAsync(ObsOutputKind kind, Action<ObsOutputAttempt> track,
        TimeSpan requestTimeout, CancellationToken cancellation)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            using var statusDeadline = TimedToken(cancellation);
            var status = await RequestCoreAsync($"Get{kind}Status", null, statusDeadline.Token).ConfigureAwait(false);
            await DrainAvailableFramesAsync(statusDeadline.Token).ConfigureAwait(false);
            if (OutputActive(status) || states.GetValueOrDefault(kind) is "OBS_WEBSOCKET_OUTPUT_STARTING"
                or "OBS_WEBSOCKET_OUTPUT_STARTED" or "OBS_WEBSOCKET_OUTPUT_STOPPING") return;

            cancellation.ThrowIfCancellationRequested();
            var attempt = new ObsOutputAttempt(kind, connection);
            var id = Guid.NewGuid().ToString("N");
            foreach (var stale in starts.Where(item => item.Value.Kind == kind).Select(item => item.Key).ToList())
                starts.Remove(stale);
            outputs[kind] = attempt;
            starts[id] = attempt;
            track(attempt);
            using var deadline = TimedToken(CancellationToken.None, requestTimeout);
            await RequestCoreAsync($"Start{kind}", null, deadline.Token, id).ConfigureAwait(false);
        }
        finally { gate.Release(); }
    }

    // Observe changes and verify the original lifecycle again immediately before sending Stop.
    internal async Task<bool> StopTrackedOutputAsync(ObsOutputAttempt attempt, TimeSpan requestTimeout,
        CancellationToken cancellation)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            if (!Connected || attempt.Connection != connection) return false;
            using var deadline = TimedToken(cancellation, requestTimeout);
            var status = await RequestCoreAsync($"Get{attempt.Kind}Status", null, deadline.Token).ConfigureAwait(false);
            await DrainAvailableFramesAsync(deadline.Token).ConfigureAwait(false);
            if (attempt.Rejected || attempt.State == ObsOutputAttempt.Phase.Stopped) return true;
            if (!attempt.Accepted || attempt.State != ObsOutputAttempt.Phase.Started || !OutputActive(status)) return false;
            try
            {
                await RequestCoreAsync($"Stop{attempt.Kind}", null, deadline.Token).ConfigureAwait(false);
                // OBS can acknowledge Stop while the encoder is still finalizing the file.
                attempt.StopAccepted();
            }
            catch (ObsRequestException error) when (error.Code == 501) { }
            return attempt.State == ObsOutputAttempt.Phase.Stopped;
        }
        finally { gate.Release(); }
    }

    async Task DrainAvailableFramesAsync(CancellationToken token)
    {
        while (pendingRead?.IsCompleted == true) HandleFrame(await ReadAsync(token).ConfigureAwait(false));
    }

    internal bool IsSameConnection(ObsOutputAttempt attempt) => Connected && attempt.Connection == connection;

    internal static bool OutputActive(JsonElement response) => response.Value("outputActive").ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        _ => throw new IOException("OBS 未傳回目前輸出狀態。"),
    };

    async Task<JsonElement> RequestCoreAsync(string request, object? data, CancellationToken token, string? requestId = null)
    {
        if (transport is not { } link) throw new IOException("OBS 尚未連線。");
        var id = requestId ?? Guid.NewGuid().ToString("N");
        var payload = new Dictionary<string, object> { ["requestType"] = request, ["requestId"] = id };
        if (data is not null) payload["requestData"] = data;
        log?.Invoke($"送出 {request}");
        try { await link.SendAsync(JsonSerializer.Serialize(new { op = 6, d = payload }), token).ConfigureAwait(false); }
        catch { Close(); throw; }
        while (true)
        {
            var message = await ReadAsync(token).ConfigureAwait(false);
            HandleFrame(message);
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

    void HandleFrame(JsonElement message)
    {
        var payload = message.Value("d");
        if (message.Number("op", -1) == 5)
        {
            var kind = payload.Text("eventType") switch
            {
                "RecordStateChanged" => (ObsOutputKind?)ObsOutputKind.Record,
                "StreamStateChanged" => ObsOutputKind.Stream,
                _ => null,
            };
            if (kind is { } output && payload.Value("eventData").Text("outputState") is { } state)
            {
                states[output] = state;
                if (outputs.TryGetValue(output, out var attempt)) attempt.Observe(state);
            }
        }
        else if (message.Number("op", -1) == 7 && payload.Text("requestId") is { } id && starts.Remove(id, out var start))
        {
            var result = payload.Value("requestStatus").Value("result").ValueKind;
            start.Accepted = result == JsonValueKind.True;
            start.Rejected = result == JsonValueKind.False;
        }
    }

    async Task<JsonElement> ReadAsync(CancellationToken cancellation)
    {
        if (transport is not { } link) throw new IOException("OBS 尚未連線。");
        pendingRead ??= link.ReceiveAsync();
        try
        {
            // A request deadline leaves the socket read in place for the late reply.
            var message = await pendingRead.WaitAsync(cancellation).ConfigureAwait(false);
            pendingRead = link.ReceiveAsync();
            using var document = JsonDocument.Parse(message);
            return document.RootElement.Clone();
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { throw; }
        catch { Close(); throw; }
    }

    CancellationTokenSource TimedToken(CancellationToken cancellation, TimeSpan? requestTimeout = null)
    {
        var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(requestTimeout ?? timeout);
        return deadline;
    }

    void Close()
    {
        var read = pendingRead;
        pendingRead = null;
        outputs.Clear();
        starts.Clear();
        states.Clear();
        Interlocked.Exchange(ref transport, null)?.Dispose();
        if (read is not null)
            _ = read.ContinueWith(static completed => _ = completed.Exception, CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
    }

    public async Task DisconnectAsync()
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try { Close(); }
        finally { gate.Release(); }
    }

    public void Dispose() => Close();
}
