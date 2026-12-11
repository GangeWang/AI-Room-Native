using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOMCore;

public sealed record CommandRoomDispatch(MemberID Member, string Instruction, IReadOnlyList<string> Files);
public sealed record CommandRoomPlan(string Reply, IReadOnlyList<CommandRoomDispatch> Tasks, bool Done, bool WaitForOwner,
    IReadOnlyList<Guid> CancelTasks);
public sealed record CommandRoomEdit(string Path, string? Content, string Message);
public sealed record CommandRoomFileReview(CommandRoomEdit Edit, string BeforeHash, string? Before, string? Risk, string? AppliedHash = null);
public sealed record CommandRoomWorkerReply(string Summary, IReadOnlyList<CommandRoomEdit> Changes);

public sealed record CommandRoomTask(Guid Id, MemberID Member, string Instruction, IReadOnlyList<string> DeclaredFiles,
    string Status, string Result, IReadOnlyList<string> Commits, IReadOnlyList<string> UnclaimedChanges,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset CreatedAt,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset? FinishedAt = null,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? DispatchRequestId = null);

public sealed record CommandRoomApproval(Guid Id, JsonElement Action, string Reason, Guid? TaskID,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset RequestedAt,
    string? Decision = null, [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset? DecidedAt = null,
    string? Message = null, CommandRoomFileReview? WindowsReview = null);

public static class CommandRoomProtocol
{
    static readonly JsonElement EmptyArray = JsonSerializer.SerializeToElement<object[]>([]);
    public static CommandRoomPlan Plan(string reply, IReadOnlyList<MemberID> members)
    {
        var parsed = LoungeEngine.JsonObject(reply);
        if (parsed is not { } value || !value.TryGetProperty("reply", out var response)
            || response.ValueKind != JsonValueKind.String)
            return new(Text(reply, 8000), [], false, true, []);
        var tasks = Array(value, "tasks").Take(9).Select(task =>
        {
            if (task.ValueKind != JsonValueKind.Object) throw new IOException("指揮官的任務格式有誤。");
            var member = new MemberID(String(task, "member"));
            var instruction = String(task, "instruction").Trim();
            if (!members.Contains(member) || instruction.Length is 0 or > 4000)
                throw new IOException("派工必須指定在房間內的成員與任務說明。");
            var files = Array(task, "files").Select(file => file.ValueKind == JsonValueKind.String
                ? CommandRoomPath.Normalize(file.GetString()!) : throw new IOException("無效的任務路徑。"))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            if (files.Length > 24) throw new IOException("每項任務最多可指定 24 個檔案。");
            return new CommandRoomDispatch(member, instruction, files);
        }).ToArray();
        if (tasks.Length > 8) throw new IOException("每輪最多可派 8 項任務。");
        var cancel = Array(value, "cancel").Where(item => item.ValueKind == JsonValueKind.String)
            .Select(item => item.TryGetGuid(out var id) ? id : Guid.Empty).Where(id => id != Guid.Empty).ToArray();
        return new(Text(response.GetString()!, 8000), tasks, Bool(value, "done"), Bool(value, "waitForOwner"), cancel);
    }

    public static CommandRoomWorkerReply Worker(string answer)
    {
        if (LoungeEngine.JsonObject(answer) is not { } value) return new(Text(answer, 8000), []);
        var changes = Array(value, "changes").Take(25).Select(change =>
        {
            if (change.ValueKind != JsonValueKind.Object || !change.TryGetProperty("content", out var content)
                || content.ValueKind is not (JsonValueKind.String or JsonValueKind.Null))
                throw new IOException("成員的檔案提案格式有誤。");
            var text = content.GetString();
            if (text is { Length: > 65_536 } || text?.Contains('\0') == true
                || (text is not null && PrivacyGuard.ContainsSecrets(text)))
                throw new IOException("檔案提案超過限制或包含敏感內容。");
            return new CommandRoomEdit(CommandRoomPath.Normalize(String(change, "path")), text,
                Text(String(change, "message"), 200).Replace('\n', ' ').Replace('\r', ' '));
        }).ToArray();
        if (changes.Length > 24 || changes.DistinctBy(change => change.Path, StringComparer.OrdinalIgnoreCase).Count() != changes.Length)
            throw new IOException("檔案提案重複或超過 24 個。");
        return new(Text(String(value, "summary"), 8000), changes);
    }

    public static string CommanderPrompt(CommandRoomSetupRecord room)
    {
        var tasks = room.Tasks.TakeLast(16).Select(RuntimeRecord<CommandRoomTask>).Select(task =>
            new { task.Id, member = task.Member.RawValue, task.Status, result = Text(task.Result, 350) });
        var history = room.Entries.TakeLast(12).Select(entry => new { entry.Kind, body = Text(entry.Body, 500) });
        return $"你是指揮官。房間目標：{Text(room.Goal, 4000)}\n"
            + "回傳 JSON。reply 為給擁有者的文字，tasks 列任務，member 用名單的識別碼。"
            + "files 列出允許改動的文字檔相對路徑，唯讀任務留空。cancel 是要取消的任務 ID。"
            + "需等待擁有者時設 waitForOwner，目標完成時設 done。\n"
            + """{"reply":"","tasks":[{"member":"","instruction":"","files":[]}],"cancel":[],"done":false,"waitForOwner":false}"""
            + "\n成員：" + string.Join("、", room.Members.Select(member => member.RawValue))
            + "\n任務：" + CoreJson.Serialize(tasks) + "\n對話：" + CoreJson.Serialize(history);
    }

    public static string WorkerPrompt(CommandRoomSetupRecord room, CommandRoomTask task) =>
        $"房間目標：{Text(room.Goal, 4000)}\n任務：{task.Instruction}\n"
        + "你可讀取工作區。以 JSON 回報成果與必要的完整文字檔內容。content 為 null 表示刪除。"
        + "只提案宣告的路徑。若沒有檔案要改，changes 留空。\n宣告路徑：" + string.Join("、", task.DeclaredFiles)
        + "\n" + """{"summary":"","changes":[{"path":"","content":"","message":""}]}""";

    public static T RuntimeRecord<T>(JsonElement item) => item.Deserialize<T>(CoreJson.Default)
        ?? throw new IOException("指揮室紀錄不完整。");
    public static JsonElement ToRecord<T>(T item) => JsonSerializer.SerializeToElement(item, CoreJson.Default);
    public static string Text(string text, int max) => PrivacyGuard.Redact(text.Length > max ? text[..max] : text);
    static JsonElement.ArrayEnumerator Array(JsonElement item, string name) =>
        (item.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Array ? value : EmptyArray).EnumerateArray();
    static string String(JsonElement item, string name) => item.TryGetProperty(name, out var value)
        && value.ValueKind == JsonValueKind.String ? value.GetString()! : "";
    static bool Bool(JsonElement item, string name) => item.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;
}

public static class CommandRoomPath
{
    static readonly HashSet<string> RiskNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ".github", ".circleci", ".gitlab", ".buildkite", ".husky", ".gitlab-ci.yml", ".travis.yml",
        "azure-pipelines.yml", "Jenkinsfile", ".gitignore", ".gitattributes", ".gitmodules", "AGENTS.md",
        "CLAUDE.md", "CLAUDE.local.md", "GEMINI.md",
    };

    public static string Normalize(string value)
    {
        var path = value.Replace('\\', '/');
        if (path.Length is 0 or > 240 || PrivacyGuard.BlockedRelativePath(path)
            || path.Split('/').Any(part => part.Length == 0 || part.EndsWith('.') || part.EndsWith(' ')
                || part.Any(c => char.IsControl(c) || "<>:\"|?*".Contains(c))
                || IsDevice(part) || part.Equals(CommandRoomCheckout.WorkArea, StringComparison.OrdinalIgnoreCase)))
            throw new IOException($"不可使用的指揮室路徑：{CommandRoomProtocol.Text(value, 240)}");
        return path;
    }

    static bool IsDevice(string part)
    {
        var stem = part.Split('.')[0].ToUpperInvariant();
        return stem is "CON" or "NUL" or "PRN" or "AUX" or "CONIN$" or "CONOUT$"
            || (stem.Length == 4 && (stem.StartsWith("LPT", StringComparison.Ordinal)
                || stem.StartsWith("COM", StringComparison.Ordinal)) && "123456789¹²³".Contains(stem[3]));
    }

    public static string? Risk(CommandRoomEdit edit, string? before)
    {
        if (edit.Content is null) return "deletesFile";
        if (edit.Path.Split('/').Any(RiskNames.Contains) || edit.Path.EndsWith(".entitlements", StringComparison.OrdinalIgnoreCase))
            return "sensitivePath";
        if (before is null) return null;
        var counts = before.Split('\n').GroupBy(line => line.TrimEnd('\r')).ToDictionary(group => group.Key, group => group.Count());
        var original = counts.Values.Sum();
        foreach (var line in edit.Content.Split('\n').Select(line => line.TrimEnd('\r')))
            if (counts.TryGetValue(line, out var count) && count > 0) counts[line] = count - 1;
        return counts.Values.Sum() > original / 2.0 ? "largeRemoval" : null;
    }
}
