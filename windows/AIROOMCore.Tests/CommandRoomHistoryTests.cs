using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class CommandRoomHistoryTests
{
    const string Password = "portable-test-only";
    const int Rounds = 10_000;

    const string Rooms = """
        [
          {
            "id": "00000000-0000-4000-8000-000000000101", "title": "Fixture room",
            "goal": "Compare review results.", "folder": "/fixture/command", "branch": "command-room/review",
            "commander": "Codex", "status": "paused", "updatedAt": 800000001,
            "budget": {"limit": 12, "used": 3},
            "entries": [
              {"kind": "commander", "author": "Codex", "body": "請核對結果。", "at": 800000000,
               "taskID": "00000000-0000-4000-8000-000000000102"}
            ],
            "tasks": [
              {"id": "00000000-0000-4000-8000-000000000102", "member": "Claude Code",
               "instruction": "Review brief.", "result": "Looks good.", "status": "done",
               "declaredFiles": ["brief.txt"], "commits": ["1234abcd"], "finishedAt": 800000001},
              {"id": "00000000-0000-4000-8000-000000000102", "member": "Codex",
               "instruction": "Review notes.", "status": "waitingQuota"}
            ],
            "approvals": [
              {"action": {"openPullRequest": {"branch": "command-room/review"}},
               "reason": "remote", "decision": "approved", "decidedAt": 800000001},
              {"action": {"spend": {"calls": 1}}, "reason": "budgetExhausted", "requestedAt": 800000000}
            ],
            "delivery": {"branch": "command-room/review", "head": "1234abcd", "pushed": true,
                         "pullRequestURL": "https://example.invalid/pull/1", "at": 800000001},
            "futureField": {"unfamiliar": ["keep", 1]}
          },
          {"id": 1, "folder": "/fixture/future", "future": [1, 2]},
          null
        ]
        """;

    const string QuotaWaits = """
        [{"member": "Claude Code", "executor": "Claude Code", "resetAt": 800000010, "futureData": true}]
        """;

    [Fact]
    public void ImportSaveBackupRestoreAndReExportKeepMacCommandRoomData()
    {
        var root = Path.Combine(Path.GetTempPath(), "airoom-command-history-" + Guid.NewGuid().ToString("N"));
        using var cleanup = new TestDirectory(root);
        var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
        var fixture = MacFixture();
        fixture["commandRooms"] = JsonNode.Parse(Rooms);
        fixture["commandQuotaWaits"] = JsonNode.Parse(QuotaWaits);
        var incoming = OpenMacExport(fixture);

        Assert.Contains("/fixture/command", incoming.State.ReferencedFolders());
        Assert.Contains("/fixture/future", incoming.State.ReferencedFolders());
        Assert.Equal("Pending fixture draft", Assert.Single(incoming.State.Conversations).Draft);
        Assert.NotEmpty(incoming.State.ProjectFlows!);
        var imported = store.ImportPortable(incoming);
        Assert.True(imported.SchedulesPaused);
        Assert.Equal("", imported.Settings.WorkspacePath);
        Assert.False(imported.LiveStage!.Obs.Enabled);
        var saved = store.Load();
        saved.Settings.UserName = "Windows owner";
        store.Save(saved);
        var backup = store.Backup();
        store.Save(new SavedState());
        _ = store.Restore(backup);

        var outgoing = PortableExportCodec.Open(store.ExportPortable(Password, Rounds), Password);
        Assert.Equal("Windows owner", outgoing.State.Settings.UserName);
        Assert.True(JsonElement.DeepEquals(incoming.State.CommandRooms!.Value, outgoing.State.CommandRooms!.Value));
        Assert.True(JsonElement.DeepEquals(incoming.State.CommandQuotaWaits!.Value, outgoing.State.CommandQuotaWaits!.Value));
    }

    [Fact]
    public void HistoryReadsSwiftDatesTasksAndApprovalsWithoutChangingSavedRecords()
    {
        var state = CoreJson.Deserialize<SavedState>($$"""{"commandRooms":{{Rooms}}}""");
        var (rooms, unreadable) = CommandRoomHistory.Read(state.CommandRooms);
        var room = Assert.Single(rooms);
        Assert.Equal(2, unreadable);
        Assert.Equal("Fixture room", room.Title);
        Assert.Equal(new DateTimeOffset(2001, 1, 1, 0, 0, 0, TimeSpan.Zero).AddSeconds(800000001), room.UpdatedAt);
        Assert.Equal((3, 12), (room.BudgetUsed, room.BudgetLimit));
        Assert.Equal("請核對結果。", Assert.Single(room.Entries).Body);
        Assert.Collection(room.Tasks, task =>
        {
            Assert.True(task.IsFinished);
            Assert.Equal("Looks good.", task.Result);
            Assert.Equal("1234abcd", Assert.Single(task.Commits));
        }, task =>
        {
            Assert.False(task.IsFinished);
            Assert.Equal("waitingQuota", task.Status);
        });
        Assert.Equal("command-room/review", room.Approvals[0].Target);
        Assert.Equal("approved", room.Approvals[0].Decision);
        Assert.Null(room.Approvals[1].Decision);
        Assert.True(room.Delivery!.Pushed);
        Assert.Equal("https://example.invalid/pull/1", room.Delivery.PullRequestUrl);
        Assert.Contains("futureField", CoreJson.Serialize(state));
    }

    [Fact]
    public void OlderMacExportStillOpensWithNoRoomHistory()
    {
        var state = OpenMacExport(MacFixture()).State;
        var (rooms, unreadable) = CommandRoomHistory.Read(state.CommandRooms);
        Assert.Empty(rooms);
        Assert.Equal(0, unreadable);
        Assert.Null(state.CommandQuotaWaits);
    }

    [Fact]
    public void OldWindowsNumericMessageRolesStillImport()
    {
        var fixture = MacFixture();
        fixture["conversations"]![0]!["messages"]![0]!["role"] = 0;
        var state = OpenMacExport(fixture).State;
        Assert.Equal(MessageRole.User, Assert.Single(state.Conversations).Messages[0].Role);
    }

    [Fact]
    public void UnrecognizedRoomSectionDoesNotPreventOpeningState()
    {
        var state = CoreJson.Deserialize<SavedState>("""{"commandRooms":{"schema":2}}""");
        var (rooms, unreadable) = CommandRoomHistory.Read(state.CommandRooms);
        Assert.Empty(rooms);
        Assert.Equal(1, unreadable);
        Assert.Contains("\"commandRooms\":{\"schema\":2}", CoreJson.Serialize(state));
    }

    static JsonNode MacFixture() =>
        JsonNode.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Fixtures", "state-0.4.0.json")))!;

    static PortableExport OpenMacExport(JsonNode state)
    {
        // Build the same authenticated envelope as Swift around its JSON without a C# model re-encode.
        var payload = new JsonObject
        {
            ["version"] = 1,
            ["createdAt"] = 800000000,
            ["state"] = state,
            ["attachments"] = new JsonObject(),
        };
        var plaintext = Encoding.UTF8.GetBytes(payload.ToJsonString());
        var magic = "AIROOMX1\n"u8;
        var header = new byte[magic.Length + 16 + sizeof(uint)];
        magic.CopyTo(header);
        var salt = header.AsSpan(magic.Length, 16);
        RandomNumberGenerator.Fill(salt);
        BinaryPrimitives.WriteUInt32BigEndian(header.AsSpan(magic.Length + salt.Length), Rounds);
        var key = Rfc2898DeriveBytes.Pbkdf2(Password, salt, Rounds, HashAlgorithmName.SHA256, 32);
        using var aes = new AesGcm(key, 16);
        var nonce = RandomNumberGenerator.GetBytes(12);
        var ciphertext = new byte[plaintext.Length];
        var tag = new byte[16];
        aes.Encrypt(nonce, plaintext, ciphertext, tag, header);
        return PortableExportCodec.Open([.. header, .. nonce, .. ciphertext, .. tag], Password);
    }

    sealed class TestDirectory(string path) : IDisposable
    {
        public void Dispose()
        {
            if (Directory.Exists(path)) Directory.Delete(path, recursive: true);
        }
    }
}
