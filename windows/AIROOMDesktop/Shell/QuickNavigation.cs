using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Shell;

/// <summary>The search field in the title bar: type part of a page's or member's name to go there.</summary>
internal sealed class QuickNavigation
{
    readonly AutoSuggestBox box;
    readonly Func<IEnumerable<(string Label, SidebarTarget Target)>> choices;

    public event Action<SidebarTarget>? Chosen;

    public QuickNavigation(AutoSuggestBox box, Func<IEnumerable<(string Label, SidebarTarget Target)>> choices)
    {
        this.box = box;
        this.choices = choices;
        box.TextChanged += (_, args) =>
        {
            if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput) Suggest(box.Text.Trim());
        };
        box.GotFocus += (_, _) => Suggest(box.Text.Trim());
        box.QuerySubmitted += (_, args) => Submit(args.ChosenSuggestion as string ?? args.QueryText.Trim());
        box.KeyDown += OnKeyDown;
    }

    public void Focus() => box.Focus(FocusState.Keyboard);

    void Suggest(string query) => box.ItemsSource = choices().Select(choice => choice.Label)
        .Where(label => label.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToArray();

    void Submit(string query)
    {
        if (query.Length == 0) return;
        var all = choices().ToArray();
        var hit = all.FirstOrDefault(choice => choice.Label.Equals(query, StringComparison.CurrentCultureIgnoreCase));
        if (hit.Target is null)
            hit = all.FirstOrDefault(choice => choice.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase));
        if (hit.Target is null) return;
        Close();
        Chosen?.Invoke(hit.Target);
    }

    void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != Windows.System.VirtualKey.Escape) return;
        Close();
        args.Handled = true;
    }

    void Close()
    {
        box.IsSuggestionListOpen = false;
        box.Text = "";
    }
}
