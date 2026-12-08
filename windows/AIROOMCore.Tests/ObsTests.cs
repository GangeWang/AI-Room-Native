using System.Text.Json;
using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class ObsTests
{
    [Theory]
    [InlineData(8001, "Live2D Camera NDI5")]
    [InlineData(8002, "Live2D Camera NDI5 2")]
    [InlineData(8005, "Live2D Camera NDI5 5")]
    public void NdiSourceUsesTheLocalHostAndPort(int port, string name)
    {
        Assert.Equal(name, ObsProtocol.VtsNdiName(port));
        Assert.Equal($"my-pc ({name})", ObsProtocol.NdiSource(port, [$"OTHER ({name})", $"my-pc ({name})"], "MY-PC"));
        Assert.Equal($"MY-PC ({name})", ObsProtocol.NdiSource(port, [$"OTHER ({name})"], "MY-PC"));
    }

    [Fact]
    public void CaptionStopsAtAWholeUnicodeCharacter()
    {
        Assert.Equal("GPT：👩‍💻…", ObsProtocol.CaptionLine("GPT", "👩‍💻好！", maxCharacters: 2));
        Assert.Empty(ObsProtocol.CaptionLine("GPT", " \r\n "));
    }

    [Fact]
    public async Task AuthenticatesAndStopsOnlyOutputsStartedByThisShow()
    {
        var wire = new ObsTransport { Recording = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        Assert.Equal("32.0.1", await client.ConnectAsync(new ObsSettings { Password = "password" }));
        Assert.Equal("zTM5ki6L2vVvBQiTG9ckH1Lh64AbnCf6XZ226UmnkIA=", wire.Authentication);
        var scene = new ObsScene(client, "");
        await scene.StartAsync("測試", ObsOutput.StreamAndRecord);
        Assert.True(scene.OwnsOutput);
        await scene.FinishAsync();
        Assert.False(scene.OwnsOutput);
        Assert.True(wire.Recording);
        Assert.False(wire.Streaming);
        Assert.Contains("StartStream", wire.Requests);
        Assert.Contains("StopStream", wire.Requests);
        Assert.DoesNotContain("StartRecord", wire.Requests);
        Assert.DoesNotContain("StopRecord", wire.Requests);
        Assert.DoesNotContain("SetCurrentProgramScene", wire.Requests);
    }

    [Fact]
    public async Task StopsItsOwnRecordingAfterStreamingFailsToStart()
    {
        var wire = new ObsTransport { RejectedRequest = "StartStream" };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await Assert.ThrowsAsync<ObsRequestException>(() => scene.StartAsync("測試", ObsOutput.StreamAndRecord));
        Assert.True(wire.Recording);
        Assert.True(scene.OwnsOutput);
        await scene.FinishAsync();
        Assert.False(wire.Recording);
        Assert.DoesNotContain("StopStream", wire.Requests);
    }

    [Fact]
    public async Task NeverStreamsAnUnrelatedSceneWhileObsIsRecordingIt()
    {
        var wire = new ObsTransport { Recording = true, ProgramScene = "使用者的原有場景" };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await scene.StartAsync("測試", ObsOutput.StreamAndRecord);
        await scene.FinishAsync();
        Assert.True(wire.Recording);
        Assert.DoesNotContain("SetCurrentProgramScene", wire.Requests);
        Assert.DoesNotContain("StartStream", wire.Requests);
        Assert.DoesNotContain("StopRecord", wire.Requests);
    }

    [Fact]
    public async Task RefusesToStartWhenTheCurrentOutputStatusIsUnknown()
    {
        var wire = new ObsTransport { RejectedRequest = "GetRecordStatus" };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await Assert.ThrowsAsync<ObsRequestException>(() => scene.StartAsync("測試", ObsOutput.StreamAndRecord));
        Assert.False(scene.OwnsOutput);
        Assert.DoesNotContain("StartRecord", wire.Requests);
        Assert.DoesNotContain("StartStream", wire.Requests);
    }

    [Fact]
    public async Task AcceptedStartWithoutAnActiveOutputIsReportedAsFailure()
    {
        var wire = new ObsTransport { IgnoreRecordingStart = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "", TimeSpan.FromMilliseconds(20));
        var error = await Assert.ThrowsAsync<IOException>(() => scene.StartAsync("測試", ObsOutput.Record));
        Assert.Contains("尚未確認開始錄影", error.Message);
        Assert.True(scene.OwnsOutput);
        await Assert.ThrowsAsync<IOException>(scene.FinishAsync);
        Assert.True(scene.OwnsOutput);
        Assert.DoesNotContain("StopRecord", wire.Requests);

        // OBS may report inactive for both polls and only then start the output.
        wire.StartRecording();
        Assert.Equal("收播時已停止 OBS 錄影。", await scene.FinishAsync());
        Assert.Contains("StopRecord", wire.Requests);
        Assert.False(scene.OwnsOutput);
    }

    [Fact]
    public async Task FinishWaitsWhenStopReplyPrecedesTheRecordingEvents()
    {
        var wire = new ObsTransport { DelayRecordingStopEvents = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await scene.StartAsync("測試", ObsOutput.Record);

        Assert.Equal("收播時已停止 OBS 錄影。", await scene.FinishAsync());
        Assert.False(wire.Recording);
        Assert.False(scene.OwnsOutput);
        Assert.Equal("StopRecord", Assert.Single(wire.Requests.Where(request => request == "StopRecord")));
    }

    [Fact]
    public async Task StatusFailureRetainsTheRecordingForAnotherStopAttempt()
    {
        var wire = new ObsTransport { RejectFirstRecordingConfirmation = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await scene.StartAsync("測試", ObsOutput.Record);
        await Assert.ThrowsAsync<IOException>(scene.FinishAsync);
        Assert.True(scene.OwnsOutput);
        Assert.DoesNotContain("StopRecord", wire.Requests);
        Assert.Equal("收播時已停止 OBS 錄影。", await scene.FinishAsync());
        Assert.False(wire.Recording);
    }

    [Fact]
    public async Task ReconnectKeepsUnansweredStartPendingAndLeavesOtherOutputsAlone()
    {
        var first = new ObsTransport { LoseStartResponse = true };
        var second = new ObsTransport { Recording = true, Streaming = true };
        var connections = new Queue<ObsTransport>([first, second]);
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(connections.Dequeue()));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await Assert.ThrowsAsync<IOException>(() => scene.StartAsync("測試", ObsOutput.Record));
        Assert.True(scene.OwnsOutput);
        Assert.False(client.Connected);

        await client.ConnectAsync(new ObsSettings());
        await Assert.ThrowsAsync<IOException>(scene.FinishAsync);
        Assert.True(scene.OwnsOutput);
        Assert.True(second.Recording);
        Assert.True(second.Streaming);
        Assert.DoesNotContain("StopRecord", second.Requests);
        Assert.DoesNotContain("StopStream", second.Requests);
    }

    [Fact]
    public async Task UserRestartedRecordingIsNotStopped()
    {
        var wire = new ObsTransport();
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await scene.StartAsync("測試", ObsOutput.Record);
        wire.StopRecording();
        wire.StartRecording();

        await scene.FinishAsync();
        Assert.True(wire.Recording);
        Assert.DoesNotContain("StopRecord", wire.Requests);
    }

    [Fact]
    public async Task AStartedEventWithoutTheOriginalStartingEventStaysUnconfirmed()
    {
        var wire = new ObsTransport { IgnoreRecordingStart = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "", TimeSpan.FromMilliseconds(40));
        await Assert.ThrowsAsync<IOException>(() => scene.StartAsync("測試", ObsOutput.Record));
        wire.ReportUnattributedRecording();

        await Assert.ThrowsAsync<IOException>(scene.FinishAsync);
        Assert.True(wire.Recording);
        Assert.DoesNotContain("StopRecord", wire.Requests);
    }

    [Fact]
    public async Task LateReplyMustBelongToTheOriginalStart()
    {
        var wire = new ObsTransport { DelayStartResponse = true };
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "", TimeSpan.FromMilliseconds(40), TimeSpan.FromMilliseconds(60));
        await Assert.ThrowsAsync<IOException>(() => scene.StartAsync("測試", ObsOutput.Record));
        Assert.True(client.Connected);
        await Assert.ThrowsAsync<IOException>(scene.FinishAsync);
        Assert.DoesNotContain("StopRecord", wire.Requests);
        wire.ReleaseStartResponse();
        await scene.FinishAsync();
        Assert.Contains("StopRecord", wire.Requests);
        Assert.False(scene.OwnsOutput);
    }

    [Fact]
    public async Task ChatUsesVisibleRowsAndKeepsLatinWordsTogether()
    {
        var wire = new ObsTransport();
        var log = new List<string>();
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire), log: log.Add);
        await client.ConnectAsync(new ObsSettings { Password = "test-only-secret" });
        var scene = new ObsScene(client, "");
        await scene.StartAsync("", ObsOutput.None);
        await scene.NoteAsync("最早", new string('舊', 90));
        for (var i = 0; i < 7; i++) await scene.NoteAsync("主持人", new string('中', 36));
        await scene.NoteAsync("最新", new string('甲', 10) + "ChatGPT 然後回覆");

        var panel = wire.Text[ObsProtocol.Chat];
        Assert.Equal(ObsProtocol.Scene, wire.Text[ObsProtocol.Topic]);
        Assert.DoesNotContain("最早", panel);
        Assert.Contains("最新：" + new string('甲', 10) + "\nChatGPT", panel);
        Assert.InRange(panel.Split('\n').Length, 1, 20);
        Assert.DoesNotContain(log, entry => entry.Contains("test-only-secret") || entry.Contains("ChatGPT"));
    }

    [Fact]
    public async Task LongSceneTopicIsClippedToOneLineWithAnEllipsis()
    {
        var wire = new ObsTransport();
        using var client = new ObsClient((_, _) => Task.FromResult<IVTSTransport>(wire));
        await client.ConnectAsync(new ObsSettings());
        var scene = new ObsScene(client, "");
        await scene.StartAsync(new string('字', 80), ObsOutput.None);
        var title = wire.Text[ObsProtocol.Topic];
        Assert.DoesNotContain("\n", title);
        Assert.EndsWith("…", title);
    }

    [Fact]
    public void OlderStageDataDefaultsToManualOutputAndPortableImportsClearLocalCredentials()
    {
        var stage = JsonSerializer.Deserialize<LiveStageSettings>("{}")!;
        Assert.False(stage.Obs.Enabled);
        Assert.Equal(4455, stage.Obs.Port);
        Assert.Equal(ObsOutput.None, stage.Obs.Output);
        var saved = new SavedState { LiveStage = stage };
        stage.Obs = new ObsSettings { Enabled = true, Password = "local", Output = ObsOutput.Stream, Notes = false };
        Assert.Contains("\"output\":\"stream\"", JsonSerializer.Serialize(stage));
        saved.ClearMachineSettings();
        Assert.False(stage.Obs.Enabled);
        Assert.Empty(stage.Obs.Password);
        Assert.Equal(ObsOutput.None, stage.Obs.Output);
        Assert.False(stage.Obs.Notes);
    }

    sealed class ObsTransport : IVTSTransport
    {
        readonly System.Threading.Channels.Channel<string> messages = System.Threading.Channels.Channel.CreateUnbounded<string>();
        string? lateStartResponse;
        bool recordingStopPending;

        public List<string> Requests { get; } = [];
        public string? RejectedRequest { get; init; }
        public bool IgnoreRecordingStart { get; init; }
        public bool LoseStartResponse { get; init; }
        public bool DelayStartResponse { get; init; }
        public bool DelayRecordingStopEvents { get; init; }
        public bool RejectFirstRecordingConfirmation { get; set; }
        public Dictionary<string, string> Text { get; } = [];
        public string ProgramScene { get; init; } = ObsProtocol.Scene;
        public string? Authentication { get; private set; }
        public bool Recording { get; set; }
        public bool Streaming { get; set; }

        public ObsTransport() => Enqueue("""{"op":0,"d":{"rpcVersion":1,"authentication":{"salt":"salt","challenge":"challenge"}}}""");

        public void StartRecording()
        {
            Event("Record", "STARTING");
            Recording = true;
            Event("Record", "STARTED");
        }

        public void StopRecording()
        {
            Event("Record", "STOPPING");
            Recording = false;
            Event("Record", "STOPPED");
        }

        public void ReleaseStartResponse() => Enqueue(lateStartResponse ?? throw new InvalidOperationException());

        public void ReportUnattributedRecording()
        {
            Recording = true;
            Event("Record", "STARTED");
        }

        void Event(string kind, string state) => Enqueue(JsonSerializer.Serialize(new
        {
            op = 5, d = new { eventType = kind + "StateChanged", eventData = new { outputState = "OBS_WEBSOCKET_OUTPUT_" + state } },
        }));

        void Enqueue(string message) => messages.Writer.TryWrite(message);

        public Task SendAsync(string text, CancellationToken token = default)
        {
            using var document = JsonDocument.Parse(text);
            var data = document.RootElement.GetProperty("d");
            if (document.RootElement.GetProperty("op").GetInt32() == 1)
            {
                Authentication = data.GetProperty("authentication").GetString();
                Enqueue("""{"op":2,"d":{"negotiatedRpcVersion":1}}""");
                return Task.CompletedTask;
            }

            var request = data.GetProperty("requestType").GetString()!;
            Requests.Add(request);
            var success = request != RejectedRequest;
            object? response = null;
            if (success)
            {
                switch (request)
                {
                    case "GetVersion":
                        response = new { obsVersion = "32.0.1" };
                        break;
                    case "GetSceneItemList":
                        response = new
                        {
                            sceneItems = new[] { ObsProtocol.Background, ObsProtocol.Topic, ObsProtocol.Caption, ObsProtocol.Chat }
                                .Select(sourceName => new { sourceName }),
                        };
                        break;
                    case "GetRecordStatus":
                        if (recordingStopPending)
                        {
                            recordingStopPending = false;
                            StopRecording();
                        }
                        if (Recording && RejectFirstRecordingConfirmation)
                        {
                            RejectFirstRecordingConfirmation = false;
                            success = false;
                        }
                        response = new { outputActive = Recording };
                        break;
                    case "GetCurrentProgramScene":
                        response = new { sceneName = ProgramScene };
                        break;
                    case "GetStreamStatus":
                        response = new { outputActive = Streaming };
                        break;
                    case "StartRecord":
                        if (!IgnoreRecordingStart) StartRecording();
                        if (LoseStartResponse) throw new IOException("OBS disconnected after accepting the request");
                        break;
                    case "StopRecord":
                        if (DelayRecordingStopEvents) recordingStopPending = true;
                        else StopRecording();
                        break;
                    case "StartStream":
                        Event("Stream", "STARTING");
                        Streaming = true;
                        Event("Stream", "STARTED");
                        break;
                    case "StopStream":
                        Event("Stream", "STOPPING");
                        Streaming = false;
                        Event("Stream", "STOPPED");
                        break;
                    case "SetInputSettings":
                        var update = data.GetProperty("requestData");
                        Text[update.GetProperty("inputName").GetString()!] =
                            update.GetProperty("inputSettings").GetProperty("text").GetString()!;
                        break;
                }
            }
            var reply = JsonSerializer.Serialize(new
            {
                op = 7, d = new
                {
                    requestId = data.GetProperty("requestId").GetString(),
                    requestStatus = new { result = success, code = success ? 100 : 500 },
                    responseData = response,
                },
            });
            if (request == "StartRecord" && DelayStartResponse) lateStartResponse = reply;
            else Enqueue(reply);
            return Task.CompletedTask;
        }

        public Task<string> ReceiveAsync(CancellationToken token = default) => messages.Reader.ReadAsync(token).AsTask();
        public void Close() => messages.Writer.TryComplete();
        public void Dispose() => Close();
    }
}
