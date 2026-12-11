using System.Text.Json;

namespace AIROOMCore;

public sealed record CommandRoomHistory(
    Guid Id, string Title, string Goal, string Folder, string Branch, string Commander, string Status,
    int BudgetUsed, int BudgetLimit, DateTimeOffset? UpdatedAt,
    IReadOnlyList<CommandHistoryEntry> Entries, IReadOnlyList<CommandHistoryTask> Tasks,
    IReadOnlyList<CommandHistoryApproval> Approvals, CommandHistoryDelivery? Delivery)
{
    static readonly DateTimeOffset AppleEpoch = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);

    public static (IReadOnlyList<CommandRoomHistory> Rooms, int Unreadable) Read(JsonElement? saved)
    {
        if (saved is null or { ValueKind: JsonValueKind.Null }) return ([], 0);
        if (saved.Value.ValueKind != JsonValueKind.Array) return ([], 1);

        var rooms = new List<CommandRoomHistory>();
        var unreadable = 0;
        foreach (var room in saved.Value.EnumerateArray())
        {
            if (!Guid.TryParse(String(room, "id"), out var id) || string.IsNullOrWhiteSpace(String(room, "title")))
            {
                unreadable++;
                continue;
            }
            rooms.Add(ReadRoom(id, room));
        }
        return (rooms.OrderByDescending(room => room.UpdatedAt).ToArray(), unreadable);
    }

    internal static IEnumerable<string> ReferencedFolders(JsonElement? saved) =>
        saved is { ValueKind: JsonValueKind.Array } array
            ? array.EnumerateArray().Select(room => String(room, "folder"))
            : [];

    static CommandRoomHistory ReadRoom(Guid id, JsonElement room)
    {
        var budget = Field(room, "budget");
        var entries = Objects(room, "entries")
            .Select(entry => new CommandHistoryEntry(String(entry, "kind"), String(entry, "author"),
                String(entry, "body"), Date(entry, "at"))).ToArray();
        var tasks = Objects(room, "tasks")
            .Select(task => new CommandHistoryTask(String(task, "member"), String(task, "status"),
                String(task, "instruction"), String(task, "result"), Strings(task, "declaredFiles"),
                Strings(task, "commits"), Strings(task, "unclaimedChanges"),
                Date(task, "finishedAt") ?? Date(task, "createdAt"))).ToArray();
        var approvals = Objects(room, "approvals").Select(ReadApproval).ToArray();
        return new(id, String(room, "title"), String(room, "goal"), String(room, "folder"),
            String(room, "branch"), String(room, "commander"), String(room, "status"),
            Number(budget, "used"), Number(budget, "limit"), Date(room, "updatedAt"), entries, tasks,
            approvals, ReadDelivery(Field(room, "delivery")));
    }

    static CommandHistoryApproval ReadApproval(JsonElement approval)
    {
        var action = Field(approval, "action");
        var operation = action.ValueKind == JsonValueKind.Object ? action.EnumerateObject().FirstOrDefault() : default;
        var target = operation.Value.ValueKind == JsonValueKind.Object
            ? String(operation.Value, "path") + String(operation.Value, "branch") : "";
        var decision = Field(approval, "decision");
        return new(operation.Value.ValueKind == JsonValueKind.Undefined ? "" : operation.Name,
            target, String(approval, "reason"), decision.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined
                ? null : String(approval, "decision"), String(approval, "message"),
            Date(approval, "decidedAt") ?? Date(approval, "requestedAt"));
    }

    static CommandHistoryDelivery? ReadDelivery(JsonElement delivery) => delivery.ValueKind == JsonValueKind.Object
        ? new(String(delivery, "branch"), String(delivery, "head"),
            Field(delivery, "pushed").ValueKind == JsonValueKind.True, String(delivery, "pullRequestURL"),
            Strings(delivery, "problems"), Date(delivery, "at"), String(delivery, "compareURL"),
            String(delivery, "retainedFolder"))
        : null;

    static JsonElement Field(JsonElement item, string name) =>
        item.ValueKind == JsonValueKind.Object && item.TryGetProperty(name, out var value) ? value : default;

    static string String(JsonElement item, string name) =>
        Field(item, name) is { ValueKind: JsonValueKind.String } value ? value.GetString()! : "";

    static int Number(JsonElement item, string name) =>
        Field(item, name) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt32(out var number)
            ? Math.Max(0, number) : 0;

    static DateTimeOffset? Date(JsonElement item, string name)
    {
        var value = Field(item, name);
        if (value.ValueKind == JsonValueKind.String && value.TryGetDateTimeOffset(out var date)) return date;
        if (value.ValueKind != JsonValueKind.Number || !value.TryGetDouble(out var seconds)) return null;
        try { return AppleEpoch.AddSeconds(seconds); }
        catch (ArgumentOutOfRangeException) { return null; }
    }

    static IEnumerable<JsonElement> Objects(JsonElement item, string name) =>
        Field(item, name) is { ValueKind: JsonValueKind.Array } value
            ? value.EnumerateArray().Where(element => element.ValueKind == JsonValueKind.Object) : [];

    static string[] Strings(JsonElement item, string name) =>
        Field(item, name) is { ValueKind: JsonValueKind.Array } value
            ? value.EnumerateArray().Where(element => element.ValueKind == JsonValueKind.String)
                .Select(element => element.GetString()!).ToArray()
            : [];
}

public sealed record CommandHistoryEntry(string Kind, string Author, string Body, DateTimeOffset? At);

public sealed record CommandHistoryTask(string Member, string Status, string Instruction, string Result,
    IReadOnlyList<string> DeclaredFiles, IReadOnlyList<string> Commits, IReadOnlyList<string> UnclaimedChanges,
    DateTimeOffset? At)
{
    public bool IsFinished => Status is "done" or "failed" or "cancelled" or "interrupted";
}

public sealed record CommandHistoryApproval(string Action, string Target, string Reason, string? Decision, string Message,
    DateTimeOffset? At);

public sealed record CommandHistoryDelivery(string Branch, string Head, bool Pushed, string PullRequestUrl,
    IReadOnlyList<string> Problems, DateTimeOffset? At, string CompareUrl, string RetainedFolder);
