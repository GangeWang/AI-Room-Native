using System.Text.Json;
using System.Text.Json.Nodes;
using AIROOMCore;
using Xunit;

// Ported from macOS LiveBodyTests / LiveAgentSessionTests (PR #47).

public class LiveBodyToolTests
{
    static JsonObject Args(params (string Key, object Value)[] pairs)
    {
        var arguments = new JsonObject();
        foreach (var (key, value) in pairs)
        {
            arguments[key] = value switch
            {
                string text => JsonValue.Create(text),
                double number => JsonValue.Create(number),
                int number => JsonValue.Create((double)number),
                bool flag => JsonValue.Create(flag),
                _ => JsonValue.Create(value.ToString()),
            };
        }
        return arguments;
    }

    [Fact]
    public void SayTrimsClampsAndRejectsEmpty()
    {
        var (command, error) = LiveBodyTools.Command("say", Args(("text", "  大家好！  ")));
        Assert.Null(error);
        Assert.Equal("大家好！", command!.Text);
        (command, error) = LiveBodyTools.Command("say", Args(("text", "   ")));
        Assert.Null(command);
        Assert.Equal("text is empty", error);
    }

    [Fact]
    public void PoseParsesTheToolNamesAndClamps()
    {
        var (command, error) = LiveBodyTools.Command("pose", Args(
            ("head_turn", -99.0), ("gaze_x", 0.5), ("eyes", 1), ("smile", 0.9),
            ("arm_left", 0.8), ("elbow_right", 1), ("brow_angle", -1), ("seconds", 2)));
        Assert.Null(error);
        var pose = command!.Pose!;
        Assert.Equal(-30, pose.HeadX); // clamped from -99
        Assert.Equal(0.5, pose.GazeX);
        Assert.Equal(1, pose.Eyes);
        Assert.Equal(0.9, pose.Smile);
        Assert.Equal(0.8, pose.ArmL);
        Assert.Equal(1, pose.ElbowR);
        Assert.Equal(-1, pose.BrowAngle);
        Assert.Equal(2, pose.Duration);
        // Nothing usable fails with a reason.
        (command, error) = LiveBodyTools.Command("pose", Args(("seconds", 1)));
        Assert.Null(command);
        Assert.Equal("no pose keys given", error);
    }

    [Fact]
    public void ExpressionAndMotionParseTheirFlags()
    {
        var (command, error) = LiveBodyTools.Command("expression", Args(("name", " happy "), ("on", true)));
        Assert.Null(error);
        Assert.Equal(LiveBodyCommandKind.Expression, command!.Kind);
        Assert.Equal("happy", command.Name);
        Assert.True(command.On);
        (command, error) = LiveBodyTools.Command("expression", Args(("name", "happy"), ("on", false)));
        Assert.False(command!.On);
        (command, error) = LiveBodyTools.Command("motion", Args(("name", "wave"), ("seconds", 99)));
        Assert.Equal(10, command!.Seconds); // clamped from 99
        (command, error) = LiveBodyTools.Command("describe_body", Args());
        Assert.Equal(LiveBodyCommandKind.Describe, command!.Kind);
        (command, error) = LiveBodyTools.Command("fly", Args());
        Assert.Null(command);
        Assert.Null(error); // unknown: the caller reports the name
    }

    [Fact]
    public void HotkeysMatchByNameOrIdThenPartially()
    {
        var hotkeys = new List<VTSHotkey>
        {
            new("hk-wave", "WAVE gesture", "TriggerAnimation"),
            new("hk-nod", "nod", "TriggerAnimation"),
            new("hk-smile", "Happy face", "ToggleExpression", "happy.exp3.json"),
        };
        Assert.Equal("hk-wave", LiveBodyTools.Hotkey("wave", hotkeys)!.Id);      // partial, case-insensitive
        Assert.Equal("hk-nod", LiveBodyTools.Hotkey("hk-nod", hotkeys)!.Id);     // exact id
        Assert.Null(LiveBodyTools.Hotkey("shrug", hotkeys));
        var motion = LiveBodyTools.Motion("wave", hotkeys);
        Assert.NotNull(motion); // only animation hotkeys qualify
        Assert.Null(LiveBodyTools.Motion("happy face", hotkeys)); // an expression is not a motion
    }

    [Fact]
    public void ExpressionsMatchByNameFileOrTheHotkeyBehindThem()
    {
        var expressions = new List<VTSExpression> { new("AIROOM_smile", "AIROOM_smile.exp3.json", false) };
        var hotkeys = new List<VTSHotkey> { new("hk1", "開心 happy", "ToggleExpression", "joy.exp3.json") };
        var all = new List<VTSExpression> { expressions[0], new("joy", "joy.exp3.json", false) };
        Assert.Equal("AIROOM_smile.exp3.json", LiveBodyTools.Expression("smile", all, hotkeys)!.File);   // file stem
        Assert.Equal("AIROOM_smile.exp3.json", LiveBodyTools.Expression("AIROOM_smile", all, hotkeys)!.File);
        Assert.Equal("joy.exp3.json", LiveBodyTools.Expression("開心", all, hotkeys)!.File);             // via the hotkey
        Assert.Null(LiveBodyTools.Expression("frown", all, hotkeys));
    }

    [Fact]
    public void MessagesRoundTripThroughTheLineFormat()
    {
        var message = new LiveBodyMessage
        {
            Kind = LiveBodyMessage.KindConfig,
            Config = new LiveBodyConfig("codex", "GPT 娘", 8001, "token", "AIROOM Native (codex)",
                "MouthOpen", "", 0.5, 1.0, false, ["AIROOMcodexArmL"]),
        };
        var parsed = LiveBodyMessage.Parse(message.Line().TrimEnd('\n'));
        Assert.NotNull(parsed);
        Assert.Equal(LiveBodyMessage.KindConfig, parsed!.Kind);
        Assert.Equal(8001, parsed.Config!.Port);
        Assert.Equal("AIROOM Native (codex)", parsed.Config.Plugin);
        Assert.Null(LiveBodyMessage.Parse("not json"));
        Assert.Null(LiveBodyMessage.Parse("{}"));
    }
}

public class LiveAgentPlanTests
{
    [Fact]
    public void ClaudeArgumentsAllowOnlyTheBodyTool()
    {
        var launch = new LiveBodyLaunch("C:\\app\\airoom-body.exe", ["--member", "codex", "--pipe", "airoom-body-x"], "airoom-body-x")
        {
            EnvironmentOverrides = new Dictionary<string, string> { ["AIROOM_BODY_SECRET"] = "s3cret" },
        };
        var arguments = LiveAgentPlan.ClaudeArguments(launch, "", "");
        Assert.Contains("--strict-mcp-config", arguments);
        Assert.Contains("--allowedTools", arguments);
        Assert.Equal("mcp__body", arguments[arguments.IndexOf("--allowedTools") + 1]);
        var config = arguments[arguments.IndexOf("--mcp-config") + 1];
        Assert.Contains("airoom-body.exe", config);
        Assert.Contains("AIROOM_BODY_SECRET", config);
        Assert.Contains("--tools", arguments); // no built-in tools at all
        Assert.Equal("", arguments[arguments.IndexOf("--tools") + 1]);
        Assert.DoesNotContain("--model", arguments);
    }

    [Fact]
    public void CodexThreadConfigDisablesEverythingButTheBody()
    {
        var launch = new LiveBodyLaunch("airoom-body.exe", ["--pipe", "p"], "p");
        var config = LiveAgentPlan.CodexThreadConfig(launch, ["user-server", "body"]).ToJsonString();
        Assert.Contains("\"features.shell_tool\":false", config);
        Assert.Contains("\"mcp_servers.user-server.enabled\":false", config);
        Assert.Contains("\"mcp_servers.body.command\":\"airoom-body.exe\"", config);
        Assert.DoesNotContain("mcp_servers.body.enabled", config); // ours stays on
        Assert.Contains("tool_timeout_sec", config);
    }

    [Fact]
    public void EnabledCodexServersReadsTheList()
    {
        var list = "[{\"name\":\"a\",\"enabled\":true},{\"name\":\"b\"},{\"name\":\"c\",\"enabled\":false}]";
        Assert.Equal(["a", "b"], LiveAgentPlan.EnabledCodexServers(list));
        Assert.Empty(LiveAgentPlan.EnabledCodexServers("junk"));
    }

    [Fact]
    public void ClaudeUserMessageCarriesTheText()
    {
        var line = LiveAgentPlan.ClaudeUserMessage("你好");
        var element = JsonSerializer.Deserialize<JsonObject>(line.TrimEnd('\n'))!;
        Assert.Equal("user", element["type"]!.GetValue<string>());
        Assert.Equal("你好", element["message"]!["content"]!.GetValue<string>());
        Assert.EndsWith("\n", line);
    }
}

public class LiveBodyPromptTests
{
    [Fact]
    public void SoloAndGroupBriefsDifferAndNameTheHostLabel()
    {
        var solo = LiveBodyPrompt.Brief("Claude", "主題", Array.Empty<string>(), "紀錄", "", english: false);
        var group = LiveBodyPrompt.Brief("Claude", "主題", ["GPT 娘"], "紀錄", "", english: false);
        Assert.NotEqual(solo, group);
        Assert.Contains("獨自主持", solo);
        Assert.Contains("GPT 娘", group);
        Assert.Contains(LiveShowPolicy.HostLabel, solo);
        Assert.Contains("describe_body", solo); // the first instruction
        var english = LiveBodyPrompt.Brief("Claude", "topic", Array.Empty<string>(), "log", "", english: true);
        Assert.Contains("You host alone", english);
    }

    [Fact]
    public void TurnAndHeardMessagesUseTheLabels()
    {
        Assert.Contains("[發言權]", LiveBodyPrompt.YourTurn(english: false));
        Assert.Contains("[floor]", LiveBodyPrompt.YourTurn(english: true));
        Assert.Equal("[GPT 娘 說] 哈囉", LiveBodyPrompt.Heard("GPT 娘", "哈囉", english: false));
        Assert.Equal("[主持人] 聽我的", LiveBodyPrompt.Host(LiveShowPolicy.HostLabel, "聽我的"));
        Assert.Equal("[觀眾] 讚", LiveBodyPrompt.Audience("觀眾", "讚"));
        Assert.Equal("a\nb", LiveBodyPrompt.Batch(["a", "b"]));
    }
}
