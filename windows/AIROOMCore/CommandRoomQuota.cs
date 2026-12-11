using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOMCore;

public sealed record CommandRoomQuotaWait(Guid Id, MemberID Agent, Executor? Executor, string Stage,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset Since,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset? ResetAt, bool Ready, string Message)
{
    public bool Recovered(AccountQuota? sample) => Ready || QuotaSignal.Recovered(
        new FlowQuotaWait(Agent, Stage, ResetAt, Message) { Since = Since }, sample);
}

public static class CommandRoomQuota
{
    static readonly JsonElement EmptyArray = JsonSerializer.SerializeToElement<object[]>([]);
    public static CommandRoomQuotaWait? Get(JsonElement? current, Executor executor) =>
        Items(current).Select(Read).LastOrDefault(wait => wait?.Executor == executor);

    public static JsonElement Update(JsonElement? current, Executor executor, CommandRoomQuotaWait? wait)
    {
        if (current is not null and not { ValueKind: JsonValueKind.Array or JsonValueKind.Null })
            throw new IOException("指揮室額度紀錄的格式無法安全更新。");
        var entries = Items(current).Where(item => Read(item)?.Executor != executor).ToList();
        if (wait is not null) entries.Add(CommandRoomProtocol.ToRecord(wait));
        return CommandRoomProtocol.ToRecord(entries);
    }

    static JsonElement.ArrayEnumerator Items(JsonElement? current) =>
        (current is { ValueKind: JsonValueKind.Array } items ? items : EmptyArray).EnumerateArray();

    static CommandRoomQuotaWait? Read(JsonElement item)
    {
        try { return item.ValueKind == JsonValueKind.Object ? item.Deserialize<CommandRoomQuotaWait>(CoreJson.Default) : null; }
        catch (JsonException) { return null; }
    }
}
