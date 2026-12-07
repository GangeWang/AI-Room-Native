using System.Text;
using System.Text.Json.Nodes;

namespace AIROOMCore;

public interface ICommandRoomWorktree
{
    Task<CommandRoomFileReview?> WriteInPlaceAsync(CommandRoomSetupRecord room, CommandRoomEdit edit,
        CommandRoomFileReview? previous, CancellationToken cancellation);
}

internal static class CommandRoomWorktreeTools
{
    const int PageSize = 65_536;

    public static JsonObject Read(string root, JsonObject arguments)
    {
        var path = CommandRoomPath.Normalize(CommandRoomMcpArguments.Required(arguments, "path", 240));
        var offset = CommandRoomMcpArguments.Integer(arguments, "offset", 0, 0, int.MaxValue);
        var file = WorkspaceFileTransaction.ExistingFile(root, path) ?? throw new IOException("工作區沒有這個檔案。");
        using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        if (offset > stream.Length) throw new IOException("讀取位置超出檔案。");
        stream.Position = offset;
        var bytes = new byte[(int)Math.Min(stream.Length - offset, PageSize + 1)];
        stream.ReadExactly(bytes);
        var count = Math.Min(bytes.Length, PageSize);
        if (bytes.Length > PageSize)
        {
            // The next page starts at a UTF-8 code point, even if it straddles the page limit.
            while (count > 0 && (bytes[count] & 0xc0) == 0x80) count--;
        }
        if (bytes.AsSpan(0, count).Contains((byte)0)) throw new IOException("工作區工具只會讀取 UTF-8 文字檔。");
        var content = CommandRoomMcp.Utf8.GetString(bytes, 0, count);
        if (PrivacyGuard.ContainsSecrets(content)) throw new IOException("檔案可能含有機密。");
        return MCPWire.ToolResult(CoreJson.Serialize(new
        {
            path,
            content,
            nextOffset = offset + (long)count < stream.Length ? (long?)(offset + (long)count) : null,
        }));
    }

    public static JsonObject List(string root, JsonObject arguments)
    {
        var relative = CommandRoomMcpArguments.Text(arguments, "path", 240);
        var folder = relative is "" or "." ? root : Path.Combine(root, CommandRoomPath.Normalize(relative));
        var after = CommandRoomMcpArguments.Text(arguments, "after", 260);
        WorkspaceFileTransaction.RequirePlainDirectory(folder);
        var entries = new List<(string Name, bool Directory)>();
        foreach (var item in Directory.EnumerateFileSystemEntries(folder))
        {
            var name = Path.GetFileName(item);
            if (string.CompareOrdinal(name, after) <= 0) continue;
            try { _ = CommandRoomPath.Normalize(name); }
            catch (IOException) { continue; }
            var attributes = File.GetAttributes(item);
            if ((attributes & FileAttributes.ReparsePoint) == 0)
                entries.Add((name, (attributes & FileAttributes.Directory) != 0));
        }
        var page = entries.OrderBy(entry => entry.Name, StringComparer.Ordinal).Take(201).ToArray();
        return MCPWire.ToolResult(CoreJson.Serialize(new
        {
            entries = page.Take(200).Select(entry => new { name = entry.Name, type = entry.Directory ? "directory" : "file" }),
            nextAfter = page.Length == 201 ? page[199].Name : null,
        }));
    }
}

internal static class CommandRoomMcpArguments
{
    public static string Text(JsonObject args, string key, int maximum)
    {
        if (args[key] is null) return "";
        if (args[key] is not JsonValue data || !data.TryGetValue<string>(out var value) || value.Length > maximum)
            throw new IOException($"工具參數 {key} 格式錯誤或超過長度限制。");
        return value;
    }

    public static string Required(JsonObject args, string key, int maximum)
    {
        var value = Text(args, key, maximum);
        if (string.IsNullOrWhiteSpace(value)) throw new IOException($"工具缺少參數 {key}。");
        return value;
    }

    public static string[] List(JsonObject args, string key)
    {
        if (args[key] is null) return [];
        if (args[key] is not JsonArray items || items.Count > 50)
            throw new IOException($"工具參數 {key} 最多 50 筆。");
        return items.Select(item => item is JsonValue value && value.TryGetValue<string>(out var text)
            ? text : throw new IOException($"工具參數 {key} 必須是字串。")).ToArray();
    }

    public static int Integer(JsonObject args, string key, int fallback, int minimum, int maximum)
    {
        if (args[key] is null) return fallback;
        if (args[key] is not JsonValue data || !data.TryGetValue<int>(out var value) || value < minimum || value > maximum)
            throw new IOException($"工具參數 {key} 超出範圍。");
        return value;
    }
}
