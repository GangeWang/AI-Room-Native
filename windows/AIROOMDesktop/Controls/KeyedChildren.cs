using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>One control for each entry of a list, kept for as long as the entry is there, so that
/// text being typed and the keyboard focus survive a change elsewhere in the list.</summary>
internal sealed class KeyedChildren<TControl>(Panel panel, Func<string, TControl> make) where TControl : UIElement
{
    readonly Dictionary<string, TControl> known = [];

    public void Show(IReadOnlyList<string> ids, Action<string, TControl> update)
    {
        foreach (var gone in known.Keys.Except(ids).ToArray())
        {
            panel.Children.Remove(known[gone]);
            known.Remove(gone);
        }
        for (var index = 0; index < ids.Count; index++)
        {
            var id = ids[index];
            if (!known.TryGetValue(id, out var control)) known[id] = control = make(id);
            if (index >= panel.Children.Count || !ReferenceEquals(panel.Children[index], control))
            {
                panel.Children.Remove(control);
                panel.Children.Insert(index, control);
            }
            update(id, control);
        }
    }
}
