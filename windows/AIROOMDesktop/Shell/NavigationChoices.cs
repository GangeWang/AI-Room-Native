namespace AIROOM.Desktop.Shell;

/// <summary>A suggestion names one destination. Display captions are not keys:
/// a member, a project and a built-in page may all have the same name.</summary>
internal sealed class NavigationChoices
{
    internal sealed class Item(string label, SidebarTarget target, string caption)
    {
        public string Label { get; } = label;
        public SidebarTarget Target { get; } = target;
        public string Caption { get; } = caption;
        public override string ToString() => Caption;
    }

    Item[] items = [];
    bool english;
    string? outdated;

    public bool Update(IEnumerable<(string Label, SidebarTarget Target)> choices, string query)
    {
        var rows = choices.ToArray();
        if (english == T.English && items.Select(item => (item.Label, item.Target)).SequenceEqual(rows)) return false;
        english = T.English;
        var previous = items.ToDictionary(item => item.Target);
        var before = ByText(query);
        var captions = new Dictionary<SidebarTarget, string>();
        foreach (var group in rows.GroupBy(row => row.Label, StringComparer.CurrentCultureIgnoreCase).Where(group => group.Count() > 1))
        {
            foreach (var kind in group.GroupBy(row => Kind(row.Target)))
            {
                var index = 0;
                foreach (var row in kind)
                {
                    var number = kind.Count() > 1 ? $" {++index}" : "";
                    captions[row.Target] = $"{kind.Key}{number} · {row.Label}";
                }
            }
        }
        items = [.. rows.Select(row =>
        {
            var caption = captions.GetValueOrDefault(row.Target, row.Label);
            // An unrelated change need not invalidate the user's selection.
            if (previous.TryGetValue(row.Target, out var old) && old.Label == row.Label && old.Caption == caption) return old;
            return new Item(row.Label, row.Target, caption);
        })];
        // Enter on an unchanged query must not silently acquire another recipient.
        if (previous.Count > 0 && query.Length != 0 && before != ByText(query)) outdated = query;
        return true;
    }

    static string Kind(SidebarTarget target) => target switch
    {
        SidebarTarget.Member => T.Of("成員", "Member"),
        SidebarTarget.Project => T.Of("專案", "Project"),
        _ => T.Of("頁面", "Page"),
    };

    public void Edited() => outdated = null;
    public Item[] Matches(string query) =>
        [.. items.Where(item => item.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase))];

    public SidebarTarget? Resolve(object? selected, string query)
    {
        if (selected is not null) return selected is Item item && items.Contains(item) ? item.Target : null;
        return query == outdated ? null : ByText(query);
    }

    SidebarTarget? ByText(string query)
    {
        if (query.Length == 0) return null;
        var exact = items.Where(item => item.Label.Equals(query, StringComparison.CurrentCultureIgnoreCase)).Take(2).ToArray();
        if (exact.Length > 0) return exact.Length == 1 ? exact[0].Target : null;
        var matches = Matches(query);
        return matches.Length == 1 ? matches[0].Target : null;
    }
}
