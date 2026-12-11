using System.Collections.Concurrent;
using AIROOMApp.Services;
using AIROOMCore;

namespace AIROOMApp.ViewModels;

/// <summary>
/// The body-driven live show (ported from macOS #47): each member's own agent
/// runs for the whole show with a `body` MCP server (airoom-body.exe) as its
/// only tool. AI Room is the floor manager — it picks who speaks, and the
/// agent uses say/pose/expression/motion to speak and move its own Live2D
/// body. The transcript only ever carries what a body said.
/// </summary>
public sealed partial class WorkbenchModel
{
    LiveBodyHub? liveBodyHub;
    readonly ConcurrentDictionary<MemberID, LiveAgentSession> liveSessions = new();
    readonly Dictionary<MemberID, string> liveBodyNotes = [];
    (MemberID Member, Guid EntryID)? liveBodyEntry;
    readonly HashSet<MemberID> stageHandedOver = [];

    public string? LiveBodyNote(MemberID agent) => liveBodyNotes.GetValueOrDefault(agent);

    /// <summary>The body executable sits next to the app; a show without it
    /// falls back to the AI Room-driven loop.</summary>
    string BodyExecutable => Path.Combine(AppContext.BaseDirectory, "airoom-body.exe");

    bool ShouldUseBodies(IReadOnlyList<MemberID> hosts) =>
        (Archive.LiveStage?.AgentBodies ?? true) && hosts.Count > 0
        && hosts.All(agent => ExecutorOf(agent) is Executor.Claude or Executor.Codex)
        && File.Exists(BodyExecutable);

    async Task LiveBodyLoopAsync(Guid roomID, DateTimeOffset started, LiveShowSettings config, CancellationToken token)
    {
        var settings = CloneSettingsWithWorkspace("");
        var english = Archive.Settings.Language == InterfaceLanguage.English;
        List<MemberID> members;
        lock (Archive)
        {
            var room = FindRoom(roomID);
            if (room is null) return;
            var present = PresentMembers(room);
            members = [];
            foreach (var agent in room.Participants)
            {
                if (present.Any(card => card.Agent == agent && card.Enabled) && !members.Contains(agent)) members.Add(agent);
            }
        }
        if (!File.Exists(BodyExecutable))
        {
            RunOnDispatcher(() => StatusMessage = "找不到身體程式（airoom-body.exe），改用 AI Room 代演。");
            await LiveLoopAsync(roomID, started, config, token);
            return;
        }
        var stage = StageSettings();
        var bodyConfigs = new Dictionary<MemberID, LiveBodyConfig>();
        foreach (var agent in members)
        {
            var character = stage.Character(agent);
            var avatar = stage.VtsEnabled && character.DrivesAvatar;
            bodyConfigs[agent] = new LiveBodyConfig(
                agent.RawValue, MemberName(agent),
                avatar ? character.VtsPort : 0, character.VtsToken, VTSProtocol.PluginName(agent),
                character.MouthParameter, character.VoiceIdentifier, character.SpeechRate, character.Pitch,
                english, new LivePoseAnimator.ArmInputs(agent).All);
        }
        var cwd = Path.Combine(Path.GetTempPath(), "airoom-live-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(cwd);
        var hub = new LiveBodyHub(bodyConfigs);
        liveBodyHub = hub;
        lock (Archive) liveBodyNotes.Clear();
        hub.OnSpeech = (member, text, done) => BodySpoke(roomID, member, text, done);
        hub.OnToken = (member, token) => UpdateStageCharacter(member, character => character.VtsToken = token);
        hub.OnStatus = (member, text) =>
        {
            liveBodyNotes[member] = text;
            BumpStage();
        };
        foreach (var agent in members)
        {
            // The body owns this member's voice and rig for the show.
            if (stageHandedOver.Add(agent)) StopStageRig(agent);
        }
        try
        {
            foreach (var agent in members)
            {
                var executor = ExecutorOf(agent);
                var binary = CommandPlan.ResolveExecutable(executor, Archive.Settings);
                if (binary is null)
                {
                    StatusMessage = $"{MemberName(agent)} 的 agent 無法啟動：找不到 {executor.ShortName()} 的執行檔。";
                    return;
                }
                var card = Card(agent);
                var launch = new LiveBodyLaunch(BodyExecutable,
                    ["--member", agent.RawValue, "--pipe", hub.PipeName, .. (english ? new[] { "--english" } : Array.Empty<string>())],
                    hub.PipeName)
                {
                    EnvironmentOverrides = new Dictionary<string, string>
                    {
                        ["AIROOM_BODY_SECRET"] = hub.Secret,
                        // The body runs framework-dependent next to the app's own
                        // self-contained runtime, so point it at those DLLs.
                        ["DOTNET_ROOT"] = AppContext.BaseDirectory,
                    },
                };
                var session = new LiveAgentSession(executor == Executor.Codex ? LiveAgentSession.Kind.Codex : LiveAgentSession.Kind.Claude,
                    binary, cwd, launch, card?.DefaultModel ?? "", card?.DefaultEffort ?? "");
                var name = MemberName(agent);
                session.OnExit = reason => RunOnDispatcher(() => liveBodyNotes[agent] = $"{name} 的 agent 已結束：{reason}");
                session.OnNote = note => RunOnDispatcher(() => liveBodyNotes[agent] = note);
                session.Start();
                liveSessions[agent] = session;
            }
            // Everyone gets the show so far and meets their body before the first line.
            string transcript;
            lock (Archive)
            {
                transcript = RoomPromptBuilder.Snapshot(FindRoom(roomID) ?? new TeamRoom(), maxCharacters: 18_000,
                    language: Archive.Settings.Language).Transcript;
            }
            foreach (var agent in members)
            {
                liveSessions.GetValueOrDefault(agent)?.Send(LiveBodyPrompt.Brief(
                    MemberName(agent), config.Topic,
                    members.Where(other => other != agent).Select(MemberName).ToList(),
                    transcript, config.Summary, english));
            }

            MemberID? last = null;
            while (!liveStopRequested && !token.IsCancellationRequested)
            {
                lock (Archive) if (FindRoom(roomID) is null) return;
                var speaker = NextLiveSpeaker(roomID, started, config, last, token);
                if (speaker is not { } who) break;
                var session = liveSessions.GetValueOrDefault(who);
                if (session is null) break;
                liveBodyEntry = null;
                hub.SetFloor(who);
                var ended = await session.SendAndWaitAsync(LiveBodyPrompt.YourTurn(english), 240, token);
                hub.SetFloor(null);
                if (liveStopRequested || token.IsCancellationRequested) break;
                if (!ended)
                {
                    StatusMessage = $"{MemberName(who)} 這一輪沒有在 4 分鐘內結束，直播已停止。";
                    break;
                }
                if (liveBodyEntry is null)
                {
                    liveBodyNotes[who] = "這一輪沒有開口。";
                    BumpStage();
                }
                liveBodyEntry = null;
                last = who;
                liveLastSpeaker = who;
                liveTurns += 1;
                Persist();
                BumpRooms();
                if (config.TurnDelaySeconds > 0)
                {
                    try { await Task.Delay(TimeSpan.FromSeconds(config.TurnDelaySeconds), token); }
                    catch (OperationCanceledException) { break; }
                }
            }
        }
        finally
        {
            hub.Stop();
            foreach (var session in liveSessions.Values) session.Stop();
            liveSessions.Clear();
            liveBodyHub = null;
            liveBodyEntry = null;
            foreach (var agent in members)
            {
                if (stageHandedOver.Remove(agent) && StageConnected(agent)
                    && StageSettings().Character(agent).AiRig)
                {
                    StartStageRig(agent);
                }
            }
        }
    }

    /// <summary>A body started (or finished) a line. Only the floor holder's
    /// lines count; each say call appends one line to the member's entry.</summary>
    void BodySpoke(Guid roomID, MemberID member, string text, bool done)
    {
        if (done || liveBodyHub?.Floor != member) return;
        lock (Archive)
        {
            if (FindRoom(roomID) is not { } room) return;
            var line = text.Length > LiveBodyTools.MaxLine ? text[..LiveBodyTools.MaxLine] : text;
            if (liveBodyEntry is { } current && current.Member == member
                && room.Entries.FirstOrDefault(entry => entry.Id == current.EntryID) is { } existing)
            {
                existing.Body += "\n" + line;
            }
            else
            {
                var entry = new RoomEntry
                {
                    Speaker = Speaker.Assistant, Agent = member,
                    DisplayName = MemberName(member), Body = line, Delivery = RoomDelivery.Completed,
                };
                room.Entries.Add(entry);
                liveBodyEntry = (member, entry.Id);
            }
            room.UpdatedAt = DateTimeOffset.Now;
        }
        RunOnDispatcher(() =>
        {
            stageSubtitle = text;
            BumpRooms();
            BumpStage();
        });
        Persist();
        ShowObsCaption(MemberName(member), text);
        var heard = LiveBodyPrompt.Heard(MemberName(member), text, Archive.Settings.Language == InterfaceLanguage.English);
        LiveBroadcast(heard, except: member);
    }

    /// <summary>Tells every agent in a body-driven show what just happened in the room.</summary>
    void LiveBroadcast(string text, MemberID? except = null)
    {
        foreach (var pair in liveSessions)
        {
            if (except is { } skip && pair.Key == skip) continue;
            pair.Value.Send(text);
        }
    }
}
