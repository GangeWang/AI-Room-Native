using System.Text.Json;

namespace AIROOM.Client;

/// <summary>What the host last said about one page. Read it on the thread that <see cref="Changed"/> comes on.</summary>
public sealed class HostView(string name, string key)
{
    private readonly Dictionary<string, JsonElement> values = [];
    private readonly Dictionary<string, List> lists = [];

    private sealed class List
    {
        public List<string> Order = [];
        public readonly Dictionary<string, JsonElement> Items = [];
    }

    public string Name { get; } = name;
    public string Key { get; } = key;
    /// <summary>False until the host has answered, and again while it is being restarted.</summary>
    public bool IsCurrent { get; private set; }
    /// <summary>The thing this page is about no longer exists.</summary>
    public bool IsGone { get; private set; }

    /// <summary>Carries the names of the parts that changed; empty when only <see cref="IsCurrent"/> did.</summary>
    public event Action<IReadOnlySet<string>>? Changed;

    public T? Value<T>(string part) => values.TryGetValue(part, out var value) ? value.Deserialize<T>(HostWire.Options) : default;

    /// <summary>Every entry in order. An entry that did not change is the same <see cref="JsonElement"/> as before.</summary>
    public IReadOnlyList<KeyValuePair<string, JsonElement>> Entries(string part) =>
        lists.TryGetValue(part, out var list) ? [.. list.Order.Select(id => KeyValuePair.Create(id, list.Items[id]))] : [];

    public IReadOnlyList<T> Entries<T>(string part) => [.. Entries(part).Select(entry => entry.Value.Deserialize<T>(HostWire.Options)!)];

    /// <summary>One of <see cref="Entries(string)"/> as its type, for a page that reads only those that changed.</summary>
    public static T Read<T>(JsonElement entry) => entry.Deserialize<T>(HostWire.Options)!;

    internal void Apply(JsonElement line)
    {
        var changed = new HashSet<string>();
        var reset = line.TryGetProperty("reset", out _);
        var gone = line.TryGetProperty("gone", out _);
        // A delta queued before Close belongs to the previous instance with this name and key.
        if (!IsCurrent && !reset && !gone) return;
        IsGone = gone;
        if (IsGone || reset)
        {
            changed.UnionWith(values.Keys);
            changed.UnionWith(lists.Keys);
            values.Clear();
            lists.Clear();
        }
        foreach (var part in line.GetProperty("set").EnumerateObject())
        {
            values[part.Name] = part.Value;
            changed.Add(part.Name);
        }
        foreach (var part in line.GetProperty("lists").EnumerateObject())
        {
            if (!lists.TryGetValue(part.Name, out var list)) lists[part.Name] = list = new List();
            foreach (var item in part.Value.GetProperty("put").EnumerateObject()) list.Items[item.Name] = item.Value;
            if (part.Value.TryGetProperty("order", out var order))
            {
                list.Order = [.. order.EnumerateArray().Select(id => id.GetString()!)];
                foreach (var id in list.Items.Keys.Except(list.Order).ToArray()) list.Items.Remove(id);
            }
            changed.Add(part.Name);
        }
        IsCurrent = true;
        Changed?.Invoke(changed);
    }

    /// <summary>The host is gone. What was shown may stay on the screen until it is back.</summary>
    internal void Outdate()
    {
        if (!IsCurrent) return;
        IsCurrent = false;
        Changed?.Invoke(new HashSet<string>());
    }
}
