using System.Text.Json;

namespace AIROOMCore;

public sealed record ObsHost(string Name, int? VtsPort);

public sealed class ObsScene(ObsClient client, string backdropDirectory, TimeSpan? outputTransitionTimeout = null)
{
    const double TopicWidth = .618, TopicSize = .042;
    const double ChatWidth = .213, ChatHeight = .766, ChatSize = .028;
    const double CaptionWidth = .549, CaptionSize = .041;
    static readonly TimeSpan OutputRequestTimeout = TimeSpan.FromSeconds(30);
    readonly List<string> notes = [];
    double topicColumns, chatColumns, captionColumns;
    int chatRows;
    enum OutputState { None, Requested, Active }

    OutputState recordingState;
    OutputState streamingState;
    bool showOpen;

    public bool OwnsOutput => recordingState != OutputState.None || streamingState != OutputState.None;
    public bool ShowOpen => showOpen;

    public async Task<string> BuildAsync(string topic, IReadOnlyList<ObsHost> hosts, CancellationToken cancellation = default)
    {
        var video = await client.RequestAsync("GetVideoSettings", cancellation: cancellation);
        var width = video.Number("baseWidth", 1920);
        var height = video.Number("baseHeight", 1080);
        SetTextLayout(width, height);
        var kinds = (await client.RequestAsync("GetInputKindList", cancellation: cancellation))
            .Array("inputKinds").Select(value => value.GetString()).ToHashSet();
        var textKind = kinds.Contains("text_gdiplus_v3") ? "text_gdiplus_v3" : "text_gdiplus";
        if (!kinds.Contains(textKind) || !kinds.Contains("image_source"))
            throw new IOException("OBS 缺少 Windows 文字或圖片來源。");
        var avatarHosts = hosts.Where(host => host.VtsPort.HasValue).DistinctBy(host => host.Name).ToList();
        var hasNdi = kinds.Contains(ObsProtocol.NdiKind);
        var file = ObsBackdrop.Create(backdropDirectory, width, height, hasNdi ? avatarHosts.Count : 0);

        var scenes = await client.RequestAsync("GetSceneList", cancellation: cancellation);
        if (!scenes.Array("scenes").Any(scene => scene.Text("sceneName") == ObsProtocol.Scene))
            await client.RequestAsync("CreateScene", new { sceneName = ObsProtocol.Scene }, cancellation);

        var sceneItems = (await client.RequestAsync("GetSceneItemList", new { sceneName = ObsProtocol.Scene }, cancellation))
            .Array("sceneItems").GroupBy(item => item.Text("sourceName") ?? "")
            .ToDictionary(group => group.Key, group => group.First().Number("sceneItemId"));
        var inputs = (await client.RequestAsync("GetInputList", cancellation: cancellation))
            .Array("inputs").ToDictionary(input => input.Text("inputName") ?? "", input => input.Text("inputKind"));
        var readyNames = new HashSet<string>();
        var absentNdi = new List<string>();

        async Task<int> Ensure(string name, string kind, object settings, object transform)
        {
            if (inputs.TryGetValue(name, out var existingKind) && existingKind != kind)
                throw new IOException($"OBS 來源「{name}」的類型與 AI Room 場景設定不同。");
            if (!sceneItems.TryGetValue(name, out var itemId))
            {
                if (inputs.ContainsKey(name))
                    throw new IOException($"OBS 已有同名來源「{name}」。請先在 OBS 中確認這個來源。");
                var created = await client.RequestAsync("CreateInput",
                    new { sceneName = ObsProtocol.Scene, inputName = name, inputKind = kind, inputSettings = settings, sceneItemEnabled = true },
                    cancellation);
                itemId = created.Number("sceneItemId");
            }
            else
            {
                await client.RequestAsync("SetInputSettings", new { inputName = name, inputSettings = settings }, cancellation);
            }

            await client.RequestAsync("SetSceneItemTransform",
                new { sceneName = ObsProtocol.Scene, sceneItemId = itemId, sceneItemTransform = transform }, cancellation);
            readyNames.Add(name);
            return itemId;
        }

        var backgroundId = await Ensure(ObsProtocol.Background, "image_source", new { file },
            new { positionX = 0, positionY = 0, alignment = 5, scaleX = 1, scaleY = 1, boundsType = "OBS_BOUNDS_NONE" });
        await client.RequestAsync("SetSceneItemIndex",
            new { sceneName = ObsProtocol.Scene, sceneItemId = backgroundId, sceneItemIndex = 0 }, cancellation);

        if (hasNdi)
        {
            for (var index = 0; index < avatarHosts.Count; index++)
            {
                var host = avatarHosts[index];
                var port = host.VtsPort!.Value;
                var input = ObsProtocol.HostPrefix + host.Name;
                var expected = ObsProtocol.NdiSource(port, [], Environment.MachineName);
                await Ensure(input, ObsProtocol.NdiKind, new { ndi_source_name = expected, ndi_sync = 1 },
                    new
                    {
                        positionX = width * ObsBackdrop.SeatCenter(index, avatarHosts.Count), positionY = height * .752,
                        alignment = 8, boundsAlignment = 8, boundsType = "OBS_BOUNDS_SCALE_INNER",
                        boundsWidth = width * ObsBackdrop.SeatWidth(avatarHosts.Count) * 1.12, boundsHeight = height * .68,
                    });
                var detected = (await client.RequestAsync("GetInputPropertiesListPropertyItems",
                    new { inputName = input, propertyName = ObsProtocol.NdiNameProperty }, cancellation))
                    .Array("propertyItems").Select(item => item.Text("itemValue") ?? item.Text("itemName") ?? "").ToList();
                var source = ObsProtocol.NdiSource(port, detected, Environment.MachineName);
                if (!detected.Contains(source, StringComparer.OrdinalIgnoreCase))
                    absentNdi.Add($"{host.Name}（{ObsProtocol.VtsNdiName(port)}）");
                else if (source != expected)
                    await client.RequestAsync("SetInputSettings",
                        new { inputName = input, inputSettings = new { ndi_source_name = source, ndi_sync = 1 } }, cancellation);
            }
        }

        async Task PlaceText(string name, string text, double x, double y, double size, double w, double h,
            bool bold = false, uint color = 0xFFFFFF, string align = "left", string valign = "top")
        {
            await Ensure(name, textKind, TextSettings(text, height * size, width * w, height * h, align, valign, bold, color),
                new { positionX = width * x, positionY = height * y, alignment = 5 });
        }

        await PlaceText("AI Room 台標", "AI ROOM", .051, .061, .021, .22, .036, bold: true, color: 0x80B8F4);
        await PlaceText(ObsProtocol.Topic, FormatTopic(topic), .051, .099, TopicSize, TopicWidth, .070, bold: true);
        await PlaceText("AI Room 留言標題", "聊天室", .736, .075, .032, .214, .058, bold: true, color: 0xE2E8BA);
        await PlaceText(ObsProtocol.Chat, "", .736, .166, ChatSize, ChatWidth, ChatHeight);
        await PlaceText("AI Room 字幕標籤", "字幕", .033, .851, .025, .072, .078,
            bold: true, color: 0xADD5F2, align: "center", valign: "center");
        await PlaceText(ObsProtocol.Caption, "", .123, .844, CaptionSize, CaptionWidth, .098, valign: "center");

        if (hasNdi)
        {
            for (var index = 0; index < avatarHosts.Count; index++)
            {
                var host = avatarHosts[index];
                var labelWidth = ObsBackdrop.NameplateWidth(avatarHosts.Count);
                var left = ObsBackdrop.SeatCenter(index, avatarHosts.Count) - labelWidth / 2;
                await PlaceText(ObsProtocol.NameplatePrefix + host.Name, host.Name, left, .748, .028, labelWidth, .051,
                    bold: true, align: "center", valign: "center");
            }
        }

        foreach (var (name, id) in sceneItems)
        {
            if (readyNames.Contains(name)) continue;
            if (!name.StartsWith(ObsProtocol.HostPrefix, StringComparison.Ordinal)
                && !name.StartsWith(ObsProtocol.NameplatePrefix, StringComparison.Ordinal)
                && name is not ("AI Room 背景" or "AI Room 留言"))
                continue;
            if (!kinds.Contains(ObsProtocol.NdiKind) && name.StartsWith(ObsProtocol.HostPrefix, StringComparison.Ordinal))
                continue;
            await client.RequestAsync("RemoveSceneItem", new { sceneName = ObsProtocol.Scene, sceneItemId = id }, cancellation);
        }

        if (avatarHosts.Count != 0 && !hasNdi)
            return "場景已建立。OBS 未載入 DistroAV，主播畫面需要 NDI 來源。";
        return absentNdi.Count == 0 ? "場景已建立。" : $"場景已建立，等待 NDI 畫面：{string.Join("、", absentNdi)}。";
    }

    static object TextSettings(string text, double size, double width, double height,
        string align, string valign, bool bold, uint color) =>
        new
        {
            text, font = new { face = "Microsoft JhengHei", size = FontSize(size), flags = bold ? 1 : 0, style = bold ? "Bold" : "Regular" },
            color, opacity = 100, align, valign, outline = false,
            extents = true, extents_wrap = false, extents_cx = (int)Math.Round(width), extents_cy = (int)Math.Round(height),
        };

    static int FontSize(double size) => Math.Max(1, (int)Math.Round(size));

    void SetTextLayout(int width, int height)
    {
        topicColumns = ObsProtocol.TextColumns(width * TopicWidth, FontSize(height * TopicSize));
        captionColumns = ObsProtocol.TextColumns(width * CaptionWidth, FontSize(height * CaptionSize));
        var chatFont = FontSize(height * ChatSize);
        chatColumns = ObsProtocol.TextColumns(width * ChatWidth, chatFont);
        chatRows = Math.Max(1, (int)(height * ChatHeight / (chatFont * 1.35)));
    }

    string FormatTopic(string topic)
    {
        var title = string.IsNullOrWhiteSpace(topic) ? ObsProtocol.Scene : topic.Trim();
        var firstLine = ObsProtocol.Wrap(title, topicColumns);
        if (!firstLine.Contains('\n')) return firstLine;
        return ObsProtocol.Wrap(title, Math.Max(1, topicColumns - 1)).Split('\n', 2)[0].TrimEnd() + "…";
    }

    public async Task<string> StartAsync(string topic, ObsOutput output, CancellationToken cancellation = default)
    {
        if (OwnsOutput) throw new IOException("上一場 OBS 輸出仍待確認。");
        notes.Clear();
        var scene = await client.RequestAsync("GetSceneItemList", new { sceneName = ObsProtocol.Scene }, cancellation);
        var sources = scene.Array("sceneItems").Select(item => item.Text("sourceName")).ToHashSet();
        if (new[] { ObsProtocol.Background, ObsProtocol.Topic, ObsProtocol.Caption, ObsProtocol.Chat }.Any(name => !sources.Contains(name)))
            throw new IOException("OBS 場景尚未備妥，請先按「建立直播場景」。");

        var video = await client.RequestAsync("GetVideoSettings", cancellation: cancellation);
        SetTextLayout(video.Number("baseWidth", 1920), video.Number("baseHeight", 1080));
        var recording = await IsActive("GetRecordStatus", cancellation);
        var streaming = await IsActive("GetStreamStatus", cancellation);
        var activeOutput = recording || streaming;
        var isProgramScene = !activeOutput;
        if (!recording && !streaming)
            await client.RequestAsync("SetCurrentProgramScene", new { sceneName = ObsProtocol.Scene }, cancellation);
        else
        {
            var current = await client.RequestAsync("GetCurrentProgramScene", cancellation: cancellation);
            isProgramScene = current.Text("sceneName") == ObsProtocol.Scene;
        }
        await SetTextAsync(ObsProtocol.Topic, FormatTopic(topic), cancellation);
        await SetTextAsync(ObsProtocol.Caption, "", cancellation);
        await SetTextAsync(ObsProtocol.Chat, "", cancellation);
        showOpen = true;
        if (!isProgramScene)
            return "OBS 正在輸出其他場景，已保留原有輸出。AI Room 只會更新自己的場景。";

        if (!recording && output is ObsOutput.Record or ObsOutput.StreamAndRecord)
        {
            await StartOutputAsync("StartRecord", "GetRecordStatus",
                "OBS 尚未確認開始錄影。請檢查 OBS 的輸出設定與視窗提示。", value => recordingState = value, cancellation);
        }
        if (!streaming && output is ObsOutput.Stream or ObsOutput.StreamAndRecord)
        {
            await StartOutputAsync("StartStream", "GetStreamStatus",
                "OBS 尚未確認開始推流。請檢查推流設定與連線。", value => streamingState = value, cancellation);
        }

        if (OwnsOutput)
            return $"OBS {OutputNames(streamingState == OutputState.Active, recordingState == OutputState.Active)}中。"
                + (activeOutput ? "原有輸出已保留。" : "");
        return activeOutput
            ? "OBS 已有執行中的輸出，已保留目前場景及原有輸出。"
            : "OBS 直播場景已就緒。";
    }

    public async Task CaptionAsync(string speaker, string text)
    {
        if (!showOpen) return;
        await SetTextAsync(ObsProtocol.Caption, ObsProtocol.Wrap(ObsProtocol.CaptionLine(speaker, text), captionColumns));
    }

    public async Task NoteAsync(string speaker, string text)
    {
        if (!showOpen) return;
        var line = ObsProtocol.CaptionLine(speaker, text, 180);
        if (line.Length == 0) return;
        notes.Add(line);
        if (notes.Count > 40) notes.RemoveAt(0);
        await SetTextAsync(ObsProtocol.Chat, ObsProtocol.FitChat(notes, chatColumns, chatRows));
    }

    public async Task<string?> FinishAsync()
    {
        var wasOpen = showOpen;
        var stream = streamingState != OutputState.None;
        var record = recordingState != OutputState.None;
        showOpen = false;
        notes.Clear();
        try
        {
            if (stream)
            {
                await StopOutputAsync("GetStreamStatus", "StopStream", "推流", streamingState,
                    () => streamingState = OutputState.Active);
                streamingState = OutputState.None;
            }
        }
        finally
        {
            if (record)
            {
                await StopOutputAsync("GetRecordStatus", "StopRecord", "錄影", recordingState,
                    () => recordingState = OutputState.Active);
                recordingState = OutputState.None;
            }
            if (wasOpen && client.Connected)
                await SetTextAsync(ObsProtocol.Caption, "");
        }
        return stream || record ? $"收播時已停止 OBS {OutputNames(stream, record)}。" : null;
    }

    public void ForgetOutputs()
    {
        if (showOpen) throw new InvalidOperationException("直播仍在進行。");
        recordingState = streamingState = OutputState.None;
    }

    static string OutputNames(bool stream, bool record) =>
        stream && record ? "推流與錄影" : stream ? "推流" : "錄影";

    async Task<bool> IsActive(string request, CancellationToken cancellation = default)
    {
        var result = (await client.RequestAsync(request, cancellation: cancellation)).Value("outputActive");
        return result.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => throw new IOException("OBS 未傳回目前輸出狀態。"),
        };
    }

    async Task<bool> WaitForOutputAsync(string status, bool active)
    {
        using var timeout = new CancellationTokenSource(outputTransitionTimeout ?? TimeSpan.FromSeconds(8));
        try
        {
            while (await IsActive(status, timeout.Token) != active) await Task.Delay(150, timeout.Token);
            return true;
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested) { return false; }
    }

    async Task StartOutputAsync(string start, string status, string timeoutMessage, Action<OutputState> setState,
        CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        setState(OutputState.Requested);
        try { await client.RequestAsync(start, requestTimeout: OutputRequestTimeout); }
        catch (ObsRequestException)
        {
            setState(OutputState.None);
            throw;
        }
        if (!await WaitForOutputAsync(status, active: true)) throw new IOException(timeoutMessage);
        setState(OutputState.Active);
    }

    async Task StopOutputAsync(string status, string stop, string label, OutputState state, Action onActive)
    {
        if (!await IsActive(status))
        {
            if (state == OutputState.Active) return;
            if (!await WaitForOutputAsync(status, active: true))
                throw new IOException($"OBS {label}啟動結果仍待確認。請重試停止或在 OBS 確認。");
        }
        onActive();
        try { await client.RequestAsync(stop, requestTimeout: OutputRequestTimeout); }
        catch (ObsRequestException error) when (error.Code == 501) { } // The output ended between status and stop.
        if (!await WaitForOutputAsync(status, active: false)) throw new IOException($"OBS 尚未停止{label}。");
    }

    async Task SetTextAsync(string inputName, string text, CancellationToken cancellation = default) =>
        await client.RequestAsync("SetInputSettings", new { inputName, inputSettings = new { text } }, cancellation);
}
