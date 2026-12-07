using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOMCore;

public sealed record CommandRoomDraft(string Title, string Goal, MemberID Commander,
    IReadOnlyList<MemberID> Members, int BudgetLimit)
{
    public const int MaximumTitleLength = 100;
    public const int MaximumGoalLength = 30_000;

    public static bool CanCommand(Executor executor) => executor is Executor.Claude or Executor.Codex;
}

public sealed record CommandRoomRepository(string Root, string Commit);
public sealed record CommandRoomCheckout(string Branch, string Folder, string GitDirectory)
{
    public const string WorkArea = ".airoom-wip";
}

public interface ICommandRoomWorkspace
{
    Task<CommandRoomRepository> InspectAsync(string folder, CancellationToken cancellation = default);
    Task PrepareAsync(CommandRoomRepository repository, CommandRoomCheckout checkout, CancellationToken cancellation);
}

public interface ICommandRoomInitializer
{
    Task<CommandRoomRepository> InitializeAsync(string folder, CancellationToken cancellation);
}

public sealed record CommandRoomSetupResult(Guid Id, string Workspace, string? Error);

/// <summary>Checkpoints the room before Git changes and records the result after preparation.</summary>
public sealed class CommandRoomSetup(ICommandRoomWorkspace workspace, string gitStorage, TimeProvider? clock = null)
{
    readonly TimeProvider time = clock ?? TimeProvider.System;
    public Task<CommandRoomRepository> InspectAsync(string folder, CancellationToken cancellation = default) =>
        workspace.InspectAsync(folder, cancellation);

    public async Task<CommandRoomSetupResult> CreateAsync(CommandRoomDraft draft, CommandRoomRepository repository,
        Action<CommandRoomSetupRecord, bool> checkpoint, CancellationToken cancellation = default)
    {
        var goal = draft.Goal.Trim();
        var title = draft.Title.Trim();
        if (title.Length == 0 || title.Length > CommandRoomDraft.MaximumTitleLength)
            throw new ArgumentException("請填寫指揮室名稱。");
        if (goal.Length == 0 || goal.Length > CommandRoomDraft.MaximumGoalLength)
            throw new ArgumentException("請填寫指揮室目標。");
        var members = draft.Members.Distinct().ToArray();
        if (string.IsNullOrWhiteSpace(draft.Commander.RawValue) || !members.Contains(draft.Commander)
            || members.Any(member => string.IsNullOrWhiteSpace(member.RawValue)))
            throw new ArgumentException("請將指揮官加入參與成員。");
        if (draft.BudgetLimit < 0) throw new ArgumentException("預算必須是 0 或正整數。");

        cancellation.ThrowIfCancellationRequested();
        var id = Guid.NewGuid();
        var now = time.GetLocalNow();
        var slug = new string(title.ToLowerInvariant().Where(c => c is >= 'a' and <= 'z' or >= '0' and <= '9')
            .Take(24).ToArray());
        var name = $"{now.ToString("yyyyMMdd", CultureInfo.InvariantCulture)}-{(slug.Length == 0 ? "room" : slug)}-{id:N}";
        var checkout = new CommandRoomCheckout($"command-room/{name}",
            Path.Combine(repository.Root, CommandRoomCheckout.WorkArea, name),
            Path.Combine(gitStorage, $"{id:N}.git"));
        var room = new CommandRoomSetupRecord(id, title, goal, repository.Root, checkout.Branch, draft.Commander,
            members, new(draft.BudgetLimit, 0), "preparing", [], [], [], now, now, null);
        checkpoint(room, false);

        string? error = null;
        try
        {
            cancellation.ThrowIfCancellationRequested();
            if (repository.Commit.Length == 0)
            {
                if (workspace is not ICommandRoomInitializer initializer)
                    throw new IOException("目前無法初始化 Git 專案。");
                repository = await initializer.InitializeAsync(repository.Root, cancellation).ConfigureAwait(false);
            }
            await workspace.PrepareAsync(repository, checkout, cancellation).ConfigureAwait(false);
            cancellation.ThrowIfCancellationRequested();
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            error = "已取消準備工作區。已建立的檔案會保留。";
        }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException)
        {
            error = $"無法準備工作區。{failure.Message}";
        }

        now = time.GetLocalNow();
        var result = room with
        {
            Status = error is null ? "paused" : "stopped",
            Head = error is null ? repository.Commit : null,
            BaseHead = error is null ? repository.Commit : null,
            UpdatedAt = now,
            Entries = [new(Guid.NewGuid(), "system", error ?? "Git 工作區已準備完成。", now)],
        };
        checkpoint(result, true);
        return new(id, checkout.Folder, error);
    }
}

/// <summary>The fields required by macOS to read a newly prepared command room.</summary>
public sealed record CommandRoomSetupRecord(Guid Id, string Title, string Goal, string Folder, string Branch,
    MemberID Commander, IReadOnlyList<MemberID> Members, CommandRoomSetupBudget Budget, string Status,
    IReadOnlyList<CommandRoomSetupEntry> Entries, IReadOnlyList<JsonElement> Tasks, IReadOnlyList<JsonElement> Approvals,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset CreatedAt,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset UpdatedAt, string? Head)
{
    public CommandRoomDeliveryRecord? Delivery { get; init; }
    public Guid? Project { get; init; }
    public string? BaseHead { get; init; }
}

public sealed record CommandRoomSetupBudget(int Limit, int Used);

public sealed record CommandRoomSetupEntry(Guid Id, string Kind, string Body,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset At)
{
    public MemberID? Author { get; init; }
    public Guid? TaskID { get; init; }
}

/// <summary>Merges one room into the wire document without decoding foreign records.</summary>
public static class CommandRoomArchive
{
    public static CommandRoomSetupRecord? Read(JsonElement? previous, Guid id)
    {
        if (previous is not { ValueKind: JsonValueKind.Array } list) return null;
        var matches = list.EnumerateArray().Where(item => Matches(item, id)).Take(2).ToArray();
        if (matches.Length != 1) return null;
        try { return matches[0].Deserialize<CommandRoomSetupRecord>(CoreJson.Default); }
        catch (JsonException) { return null; }
    }

    public static JsonElement Checkpoint(JsonElement? previous, CommandRoomSetupRecord room, bool replace)
    {
        if (previous is not null and not { ValueKind: JsonValueKind.Array or JsonValueKind.Null })
            throw new IOException("目前的指揮室資料格式無法安全更新。");
        var rooms = previous is { ValueKind: JsonValueKind.Array } array ? array.EnumerateArray().ToList() : [];
        var index = rooms.FindIndex(item => Matches(item, room.Id));
        if (replace != (index >= 0) || (replace && rooms.Count(item => Matches(item, room.Id)) != 1))
            throw new IOException("指揮室紀錄已變更，請重新開啟頁面。");

        var record = JsonSerializer.SerializeToElement(room, CoreJson.Default);
        if (replace) rooms[index] = record;
        else rooms.Add(record);
        return JsonSerializer.SerializeToElement(rooms, CoreJson.Default);
    }

    static bool Matches(JsonElement item, Guid id) => item.ValueKind == JsonValueKind.Object
        && item.TryGetProperty("id", out var value) && value.ValueKind == JsonValueKind.String
        && value.TryGetGuid(out var parsed) && parsed == id;
}
