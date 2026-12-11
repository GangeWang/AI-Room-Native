using AIROOMCore;
using System.Text.Json;
using Xunit;

public class RoundtableTests
{
    static readonly MemberCard Claude = new(MemberID.Claude, name: "克勞蒂亞");
    static readonly MemberCard Codex = new(MemberID.Codex, name: "GPT娘");
    static readonly Dictionary<string, string> Names = new()
    {
        [MemberID.Claude.RawValue] = "克勞蒂亞",
        [MemberID.Codex.RawValue] = "GPT娘",
    };

    static RoundtableTopic Topic()
    {
        var topic = new RoundtableTopic("第一集", RoundtableKind.Proposals, "直播第一集要做什麼？",
            null, [MemberID.Claude, MemberID.Codex], MemberID.Claude);
        topic.Submissions =
        [
            new RoundtableSubmission(MemberID.Claude, "CLAUDE_PLAN"),
            new RoundtableSubmission(MemberID.Codex, "CODEX_PLAN"),
        ];
        return topic;
    }

    [Fact]
    public void PreparationIsIndependent()
    {
        var draft = Topic();
        draft.Submissions = [new RoundtableSubmission(MemberID.Claude, "CLAUDE_PLAN")];
        var prompt = RoundtableFlow.PreparePrompt(draft, Codex, "小明");
        Assert.DoesNotContain("CLAUDE_PLAN", prompt);
        Assert.Contains("直播第一集要做什麼？", prompt);
        Assert.Contains("看不到", prompt);
    }

    [Fact]
    public void PeerReviewShowsOnlyTheOthers()
    {
        var prompt = RoundtableFlow.PeerReviewPrompt(Topic(), Claude, Names);
        Assert.Contains("CODEX_PLAN", prompt);
        Assert.DoesNotContain("CLAUDE_PLAN", prompt);
    }

    [Fact]
    public void FindingsAndBriefingCarryEveryVersion()
    {
        var topic = Topic();
        topic.PeerReviews = [new RoundtableSubmission(MemberID.Codex, "REVIEW_X")];
        var findings = RoundtableFlow.FindingsPrompt(topic, Claude, Names);
        Assert.Contains("CLAUDE_PLAN", findings);
        Assert.Contains("CODEX_PLAN", findings);
        Assert.Contains("REVIEW_X", findings);
        topic.Findings = "- 高：時間太緊（GPT娘）\n- 低：缺少片頭\n說明文字\n2. 第三個問題";
        Assert.Equal(3, topic.FindingCount);
        var brief = RoundtableFlow.Briefing(topic, Names);
        Assert.Contains("【問題清單】", brief);
        var room = new TeamRoom
        {
            Entries = [new RoomEntry { Speaker = Speaker.User, DisplayName = "你", Body = "請審議" }],
            Briefing = brief,
        };
        var prompt = LoungeEngine.TurnPrompt(room, Codex, [Claude, Codex],
            new LoungeState { Style = LoungeStyle.Meeting }, "小明", InterfaceLanguage.ZhTW);
        Assert.Contains("CLAUDE_PLAN", prompt); // deliberation sees the revealed versions
    }

    [Fact]
    public void FailedSubmissionsDoNotCountAndStatesDecode()
    {
        var topic = Topic();
        topic.Submissions[1] = new RoundtableSubmission(MemberID.Codex, error: "timeout");
        Assert.Equal(1, topic.Completed);
        Assert.True(topic.AllPrepared);
        Assert.DoesNotContain("timeout", RoundtableFlow.Briefing(topic, Names));
        var restored = CoreJson.Deserialize<RoundtableTopic>(CoreJson.Serialize(topic))!;
        Assert.Equal(topic.Status, restored.Status);
        Assert.Equal(topic.Completed, restored.Completed);
        var minimal = CoreJson.Deserialize<RoundtableTopic>(
            """{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"舊"}""")!;
        Assert.Equal(RoundtableKind.Proposals, minimal.Kind);
        Assert.Equal(RoundtableStatus.Preparing, minimal.Status);
        Assert.Empty(minimal.Folder);
    }

    [Fact]
    public void WorkingFolderReachesOnlyPreparationReviewAndDeliberationPrompts()
    {
        var topic = Topic();
        topic.Folder = @"C:\Projects\AI Room";
        var restored = CoreJson.Deserialize<RoundtableTopic>(CoreJson.Serialize(topic))!;
        Assert.Equal(topic.Folder, restored.Folder);
        Assert.Contains(topic.Folder, new SavedState { RoundtableTopics = [restored] }.ReferencedFolders());

        Assert.Contains("暫存副本", RoundtableFlow.PreparePrompt(restored, Codex, "小明"));
        Assert.Contains("執行建置與測試", RoundtableFlow.PreparePrompt(restored, Codex, "小明"));
        Assert.Contains("暫存副本", RoundtableFlow.PeerReviewPrompt(restored, Claude, Names));
        Assert.DoesNotContain("執行建置與測試", RoundtableFlow.PeerReviewPrompt(restored, Claude, Names));
        Assert.Contains("不要使用工具", RoundtableFlow.FindingsPrompt(restored, Claude, Names));
        var roundtable = new TeamRoom { RoundtableID = topic.Id, ReadFolder = topic.Folder };
        var project = new TeamRoom { ProjectID = Guid.NewGuid(), ReadFolder = topic.Folder };
        Assert.Contains("暫存副本", LoungeEngine.TurnPrompt(roundtable, Codex, [Claude, Codex],
            new LoungeState(), "小明", InterfaceLanguage.ZhTW));
        Assert.Contains("不要修改任何檔案", LoungeEngine.TurnPrompt(project, Codex, [Claude, Codex],
            new LoungeState(), "小明", InterfaceLanguage.ZhTW));
    }

    [Fact]
    public void OffersWindowsFolderPathsFromMaterial()
    {
        var paths = RoundtableFlow.MentionedFolders(
            "看C:\\Repos\\airoom的版本，再看 \"D:\\我的專案\\AI Room\" 跟 ~/projects/app. 參考 https://example.test/c:/a");
        Assert.Equal([@"C:\Repos\airoom", @"D:\我的專案\AI Room", "~/projects/app"], paths);
    }

    [Fact]
    public void ScratchArgumentsUseExecutorSpecificLimits()
    {
        var args = CommandPlan.Arguments(Executor.Claude, ExecutionAccess.Scratch, sourceFolder: @"C:\Project [one]");
        Assert.Equal("Read,Edit,Write,Glob,Grep", args[args.IndexOf("--tools") + 1]);
        Assert.Contains("--strict-mcp-config", args);
        using var settings = JsonDocument.Parse(args[args.IndexOf("--settings") + 1]);
        var permissions = settings.RootElement.GetProperty("permissions");
        Assert.True(permissions.GetProperty("blockReadsOutsideWorkingDirectories").GetBoolean());
        Assert.Contains(@"Read(//c/Project \[one\]/**)",
            permissions.GetProperty("deny").EnumerateArray().Select(rule => rule.GetString()));
        var codex = CommandPlan.Arguments(Executor.Codex, ExecutionAccess.Scratch);
        Assert.Contains("workspace-write", codex);
        Assert.Contains("sandbox_workspace_write.network_access=false", codex);
        Assert.Contains("never", codex);
        Assert.Contains("accept-edits", CommandPlan.Arguments(Executor.Antigravity, ExecutionAccess.Scratch));
        Assert.Equal("build", ZCode.ModeFor(ExecutionAccess.Scratch));
    }

    [Fact]
    public async Task EachScratchCallGetsAFreshFilteredCopyWhichIsDiscarded()
    {
        var root = Directory.CreateTempSubdirectory("airoom-scratch-test-").FullName;
        try
        {
            var source = Directory.CreateDirectory(Path.Combine(root, "project [one]")).FullName;
            var original = Path.Combine(source, "source.txt");
            File.WriteAllText(original, "original");
            File.WriteAllText(Path.Combine(source, ".env"), "private test fixture");
            foreach (var folder in new[] { ".git", ".build", ".vs", "dist" })
            {
                Directory.CreateDirectory(Path.Combine(source, folder));
                File.WriteAllText(Path.Combine(source, folder, "example.txt"), "example");
            }
            var fake = Path.Combine(root, "fake-claude.cmd");
            File.WriteAllLines(fake,
            [
                "@echo off",
                "more >nul",
                "if not exist source.txt exit /b 1",
                "if not exist dist\\example.txt exit /b 2",
                "if exist .env exit /b 3",
                "if exist .git exit /b 4",
                "if exist .build exit /b 5",
                "if exist .vs exit /b 6",
                "if exist changed.txt exit /b 7",
                "echo changed> source.txt",
                "echo changed> changed.txt",
                "cd > \"%~dpn0.txt\"",
                """echo {"type":"result","is_error":false,"result":"verified"}""",
                "exit /b 0",
            ]);
            var other = Path.Combine(root, "fake-other.cmd");
            File.Copy(fake, other);
            var runner = new CliProcessRunner();
            async Task<string> Run(MemberID member, string executable)
            {
                runner.SetDefaults(member, Executor.Claude, "", "");
                var settings = new NativeSettings { ClaudePath = executable, WorkspacePath = source };
                return await runner.RunAsync(agent: member, prompt: "check the local copy",
                    settings: settings, access: ExecutionAccess.Scratch);
            }
            Assert.Equal(["verified", "verified"], await Task.WhenAll(Run(MemberID.Claude, fake), Run(MemberID.Codex, other)));
            string[] copies = [File.ReadAllText(Path.ChangeExtension(fake, ".txt")).Trim(),
                File.ReadAllText(Path.ChangeExtension(other, ".txt")).Trim()];
            Assert.NotEqual(copies[0], copies[1], StringComparer.OrdinalIgnoreCase);
            Assert.All(copies, copy => Assert.False(Directory.Exists(copy)));
            Assert.Equal("original", File.ReadAllText(original));
            Assert.False(File.Exists(Path.Combine(source, "changed.txt")));
        }
        finally { Directory.Delete(root, recursive: true); }
    }

    [Fact]
    public void LegacyFailedFindingsDecodeIntoTheErrorField()
    {
        var topic = Topic();
        topic.Findings = RoundtableTopic.LegacyFindingsPrefix + "逾時";
        topic.FindingsError = null;
        RoundtableTopic.MigrateLegacyFindings([topic]);
        Assert.Equal("逾時", topic.FindingsError);
        Assert.Equal("", topic.Findings);
        // A topic that already has an error (or a real list) is left alone.
        var clean = Topic();
        clean.Findings = "- 高：時間太緊";
        RoundtableTopic.MigrateLegacyFindings([clean]);
        Assert.Null(clean.FindingsError);
        Assert.Equal("- 高：時間太緊", clean.Findings);
    }

    [Fact]
    public void HandoffCarriesConclusionAndAdoptedVersion()
    {
        var topic = Topic();
        topic.Conclusion = "結論：先做小需求";
        topic.Adopted = MemberID.Codex;
        var text = RoundtableFlow.Handoff(topic, Names);
        Assert.Contains("結論：先做小需求", text);
        Assert.Contains("採用的候選（GPT娘）", text);
        Assert.Contains("CODEX_PLAN", text);
        Assert.False(RoundtableKind.Review.HasCandidates());
        Assert.True(RoundtableKind.Candidates.HasCandidates());
    }

    [Fact]
    public void AttentionRoutesToTheRoundtable()
    {
        var state = new SavedState();
        var topic = Topic();
        topic.Status = RoundtableStatus.Conclusion;
        var room = new TeamRoom { RoundtableID = topic.Id, Lounge = new LoungeState { Phase = LoungePhase.AwaitingHost } };
        state.Rooms = [room];
        state.RoundtableTopics = [topic];
        var items = AttentionBuilder.Items(state, new Dictionary<Executor, string>());
        Assert.Contains(items, item => item.Target.Roundtable == topic.Id && item.Kind == AttentionKind.Acceptance);
        Assert.Contains(items, item => item.Target.Roundtable == topic.Id && item.Kind == AttentionKind.Decision);
    }
}
