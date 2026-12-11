using AIROOMCore;

namespace AIROOMApp.ViewModels;

public sealed partial class WorkbenchModel
{
    readonly ObsClient obsClient = new(log: message => Program.Log($"OBS {message}"));
    readonly SemaphoreSlim obsOperations = new(1, 1);
    ObsScene? obsScene;
    ObsSettings? activeObsSettings;
    volatile bool obsShowReady;
    volatile bool obsMayOwnOutput;
    int obsConnectionPort;
    string? obsVersion;

    public string ObsStatus { get; private set; } = "OBS 尚未連線。";
    public bool ObsConnected => obsClient.Connected;
    public bool ObsMayOwnOutput => obsMayOwnOutput;
    ObsSettings ObsConfig => StageSettings().Obs ?? new();

    void SetObsStatus(string status) => RunOnDispatcher(() =>
    {
        ObsStatus = status;
        OnPropertyChanged(nameof(ObsStatus));
    });

    public void UpdateObsSettings(ObsSettings settings)
    {
        if (LiveActive || !StorageAvailable || ObsConfig == settings) return;
        var previous = ObsConfig;
        UpdateStage(stage => stage.Obs = settings);
        if (!settings.Enabled || previous.Port != settings.Port || previous.Password != settings.Password)
            _ = DisconnectObsAsync();
    }

    async Task RunObsAsync(Func<Task> operation)
    {
        await obsOperations.WaitAsync();
        try { await operation(); }
        catch (OperationCanceledException)
        {
            SetObsStatus("OBS 連線或操作已中止。");
        }
        catch (Exception error)
        {
            SetObsStatus(error is ObsRequestException or IOException
                ? error.Message
                : "OBS 操作失敗。請確認 OBS Studio 已啟動，以及 WebSocket 伺服器的連接埠與密碼。");
        }
        finally { obsOperations.Release(); }
    }

    public Task ConnectObsAsync() => RunObsAsync(async () =>
    {
        if (LiveActive || !ObsConfig.Enabled) return;
        SetObsStatus("正在連線 OBS……");
        await EnsureObsConnectionAsync(ObsConfig, reconnect: true);
        SetObsStatus($"已連線 OBS Studio {obsVersion}。");
    });

    public Task DisconnectObsAsync() => RunObsAsync(async () =>
    {
        if (LiveActive || obsScene?.OwnsOutput == true) return;
        await obsClient.DisconnectAsync();
        SetObsStatus("OBS 尚未連線。");
    });

    async Task EnsureObsConnectionAsync(ObsSettings settings, bool reconnect = false, CancellationToken cancellation = default)
    {
        if (reconnect || !obsClient.Connected || obsConnectionPort != settings.Port)
        {
            obsVersion = await obsClient.ConnectAsync(settings, cancellation);
            obsConnectionPort = settings.Port;
        }
    }

    ObsScene SceneForObs() => obsScene ??= new ObsScene(obsClient, Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AIROOMNative", "obs"));

    public Task BuildObsSceneAsync(string topic) => RunObsAsync(async () =>
    {
        if (LiveActive || !ObsConfig.Enabled) return;
        var stage = StageSettings();
        await EnsureObsConnectionAsync(ObsConfig);
        SetObsStatus("正在建立 OBS 場景……");
        var enabled = EnabledMemberIDs.ToHashSet();
        var hosts = (LiveRoomSnapshot()?.Participants ?? [.. enabled]).Where(enabled.Contains).Distinct()
            .Select(agent =>
            {
                var character = stage.Character(agent);
                return new ObsHost(MemberName(agent), stage.VtsEnabled && character.DrivesAvatar ? character.VtsPort : null);
            }).ToList();
        SetObsStatus(await SceneForObs().BuildAsync(topic.Trim(), hosts));
    });

    Task StartObsShowAsync(string topic, CancellationToken cancellation)
    {
        if (activeObsSettings is not { } settings) return Task.CompletedTask;
        return RunObsAsync(async () =>
        {
            cancellation.ThrowIfCancellationRequested();
            await EnsureObsConnectionAsync(settings, cancellation: cancellation);
            var scene = SceneForObs();
            try { SetObsStatus(await scene.StartAsync(topic, settings.Output, cancellation)); }
            finally { obsShowReady = scene.ShowOpen; }
        });
    }

    Task FinishObsShowAsync() => RunObsAsync(async () =>
    {
        obsShowReady = false;
        if (activeObsSettings is not { } settings) return;
        try
        {
            if (obsScene is { } scene)
            {
                if (scene.OwnsOutput && !obsClient.Connected)
                    await EnsureObsConnectionAsync(settings);
                if (await scene.FinishAsync() is { } stopped) SetObsStatus(stopped);
            }
        }
        finally
        {
            obsMayOwnOutput = obsScene?.OwnsOutput == true;
            if (!obsMayOwnOutput) activeObsSettings = null;
        }
    });

    public async Task StopObsForExitAsync()
    {
        StopLiveShow();
        await FinishObsShowAsync();
    }

    public Task ConfirmObsOutputsStoppedAsync() => RunObsAsync(() =>
    {
        if (LiveActive || !ObsMayOwnOutput || obsScene is not { } scene) return Task.CompletedTask;
        scene.ForgetOutputs();
        activeObsSettings = null;
        obsMayOwnOutput = false;
        SetObsStatus("已清除上一場輸出的追蹤。");
        return Task.CompletedTask;
    });

    void ShowObsCaption(string speaker, string text)
    {
        if (!obsShowReady || activeObsSettings is not { } settings || obsScene is not { } scene) return;
        _ = RunObsAsync(async () =>
        {
            if (settings.Captions) await scene.CaptionAsync(speaker, text);
            if (settings.Notes) await scene.NoteAsync(speaker, text);
        });
    }

    void ShowObsNote(string speaker, string text)
    {
        if (activeObsSettings is not { Notes: true } settings) return;
        // The show start already holds the OBS gate. Notes sent before OBS
        // confirms its outputs wait there instead of being discarded.
        _ = RunObsAsync(() => obsShowReady && ReferenceEquals(activeObsSettings, settings) && obsScene is { } scene
            ? scene.NoteAsync(speaker, text)
            : Task.CompletedTask);
    }
}
