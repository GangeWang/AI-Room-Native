using System.Text.Json;

namespace AIROOMCore;

public sealed record ObsHost(string Name, int? VtsPort);

public sealed class ObsScene(ObsClient client, string backdropDirectory, TimeSpan? outputTransitionTimeout = null,
    TimeSpan? outputRequestTimeout = null)
{
    const double TopicWidth = .618, TopicSize = .042;
    const double ChatWidth = .213, ChatHeight = .766, ChatSize = .028;
    const double CaptionWidth = .549, CaptionSize = .041;
    readonly List<string> notes = [];
    double topicColumns, chatColumns, captionColumns;
    int chatRows;
    readonly Dictionary<ObsOutputKind, ObsOutputAttempt> outputs = [];
    bool showOpen;

    public bool OwnsOutput => outputs.Count > 0;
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

        Exception? startError = null;
        foreach (var kind in new[] { ObsOutputKind.Record, ObsOutputKind.Stream })
        {
            var shouldStart = kind == ObsOutputKind.Record
                ? !recording && output is ObsOutput.Record or ObsOutput.StreamAndRecord
                : !streaming && output is ObsOutput.Stream or ObsOutput.StreamAndRecord;
            if (!shouldStart) continue;
            try { await StartOutputAsync(kind, cancellation); }
            catch (Exception error) when (!cancellation.IsCancellationRequested && error is IOException or OperationCanceledException)
            {
                startError ??= error is OperationCanceledException
                    ? new IOException($"OBS 尚未確認開始{OutputName(kind)}。", error)
                    : error;
            }
        }
        if (startError is not null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(startError);
        if (OwnsOutput)
            return $"OBS {OutputNames(outputs.ContainsKey(ObsOutputKind.Stream), outputs.ContainsKey(ObsOutputKind.Record))}中。"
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
        showOpen = false;
        notes.Clear();
        var stopped = new HashSet<ObsOutputKind>();
        Exception? stopError = null;
        foreach (var (kind, attempt) in outputs.ToArray())
        {
            try
            {
                if (await FinalizeOutputAsync(attempt))
                {
                    outputs.Remove(kind);
                    if (!attempt.Rejected) stopped.Add(kind);
                }
            }
            catch (Exception error) when (error is IOException or OperationCanceledException)
            {
                stopError ??= error;
            }
        }
        if (wasOpen && client.Connected) await SetTextAsync(ObsProtocol.Caption, "");
        if (OwnsOutput)
            throw new IOException("OBS 停止待確認。請重試停止或到 OBS 確認" + string.Join("、", outputs.Keys.Select(OutputName)) + "。", stopError);
        return stopped.Count > 0
            ? $"收播時已停止 OBS {OutputNames(stopped.Contains(ObsOutputKind.Stream), stopped.Contains(ObsOutputKind.Record))}。"
            : null;
    }

    public void ForgetOutputs()
    {
        if (showOpen) throw new InvalidOperationException("直播仍在進行。");
        outputs.Clear();
    }

    static string OutputNames(bool stream, bool record) =>
        stream && record ? "推流與錄影" : stream ? "推流" : "錄影";

    static string OutputName(ObsOutputKind kind) => kind == ObsOutputKind.Record ? "錄影" : "推流";

    async Task<bool> IsActive(string request, CancellationToken cancellation = default) =>
        ObsClient.OutputActive(await client.RequestAsync(request, cancellation: cancellation));

    async Task WaitForOutputAsync(ObsOutputAttempt attempt, Func<bool> wait, CancellationToken cancellation = default)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(outputTransitionTimeout ?? TimeSpan.FromSeconds(8));
        try
        {
            while (client.IsSameConnection(attempt) && !attempt.Rejected && wait())
            {
                _ = await IsActive($"Get{attempt.Kind}Status", timeout.Token);
                if (wait()) await Task.Delay(100, timeout.Token);
            }
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested && !cancellation.IsCancellationRequested) { }
    }

    async Task StartOutputAsync(ObsOutputKind kind, CancellationToken cancellation)
    {
        try
        {
            await client.StartOutputAsync(kind, attempt => outputs.Add(kind, attempt),
                outputRequestTimeout ?? TimeSpan.FromSeconds(30), cancellation);
        }
        catch (ObsRequestException)
        {
            if (outputs.TryGetValue(kind, out var rejected) && rejected.Rejected) outputs.Remove(kind);
            throw;
        }
        if (!outputs.TryGetValue(kind, out var attempt)) return;
        await WaitForOutputAsync(attempt, () => attempt.State is ObsOutputAttempt.Phase.Requested or ObsOutputAttempt.Phase.Starting,
            cancellation);
        if (!attempt.Accepted || attempt.State != ObsOutputAttempt.Phase.Started)
            throw new IOException($"OBS 尚未確認開始{OutputName(kind)}。");
    }

    async Task<bool> FinalizeOutputAsync(ObsOutputAttempt attempt)
    {
        bool Finalized() => attempt.Rejected || attempt.State == ObsOutputAttempt.Phase.Stopped;
        if (Finalized()) return true;
        if (!client.IsSameConnection(attempt) || attempt.State == ObsOutputAttempt.Phase.Uncertain) return false;
        await WaitForOutputAsync(attempt, () => attempt.State is ObsOutputAttempt.Phase.Requested or ObsOutputAttempt.Phase.Starting
            || (attempt.State == ObsOutputAttempt.Phase.Started && !attempt.Accepted));
        if (Finalized()) return true;
        if (await client.StopTrackedOutputAsync(attempt, outputRequestTimeout ?? TimeSpan.FromSeconds(30), CancellationToken.None))
            return true;
        await WaitForOutputAsync(attempt, () => attempt.State == ObsOutputAttempt.Phase.Stopping);
        return Finalized();
    }

    async Task SetTextAsync(string inputName, string text, CancellationToken cancellation = default) =>
        await client.RequestAsync("SetInputSettings", new { inputName, inputSettings = new { text } }, cancellation);
}
