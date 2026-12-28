using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Live;

/// <summary>Device lists can change as a model loads. A missing choice is never silently replaced.</summary>
internal sealed class StageChoice
{
    readonly ComboBox box;
    IReadOnlyList<StudioOption> current = [];
    string selected = "";
    bool loading;

    public StageChoice(ComboBox box, Action<string> take)
    {
        this.box = box;
        box.SelectionChanged += (_, _) =>
        {
            if (loading || !box.IsEnabled || box.SelectedItem is not ComboBoxItem { Tag: string picked } || picked == selected) return;
            take(picked);
        };
    }

    public void Show(string label, string empty, string chosen, IEnumerable<StudioOption> items, bool editable, string? absent = null)
    {
        AutomationProperties.SetName(box, label);
        var list = new List<StudioOption> { new("", empty) };
        list.AddRange(items.Where(x => x.Id.Length != 0).DistinctBy(x => x.Id));
        var missing = list.All(x => x.Id != chosen);
        if (missing)
        {
            var name = string.IsNullOrWhiteSpace(absent) ? T.Of("原本的選擇", "Previous selection") : absent;
            list.Add(new(chosen, T.Of($"{name}（目前無法使用）", $"{name} (unavailable)")));
        }
        loading = true;
        if (!current.SequenceEqual(list))
        {
            box.Items.Clear();
            foreach (var option in list)
            {
                var row = new ComboBoxItem { Content = option.Name, Tag = option.Id, IsEnabled = !missing || option.Id != chosen };
                box.Items.Add(row);
            }
            current = list;
        }
        selected = chosen;
        var index = list.FindIndex(x => x.Id == chosen);
        if (box.SelectedIndex != index) box.SelectedIndex = index;
        box.IsEnabled = editable;
        loading = false;
    }
}
