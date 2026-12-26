using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Shell;

/// <summary>The search field in the title bar: type part of a page's or member's name to go there.</summary>
internal sealed class QuickNavigation
{
    readonly AutoSuggestBox box;
    TextBox? editor;
    bool isComposing;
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
        // The inner editor can restore its previous query when dismissing a
        // suggestion. Consume Escape before it does so, except during IME input.
        box.PreviewKeyDown += OnKeyDown;
        box.Loaded += (_, _) => NameEditor();
    }

    public void NameEditor()
    {
        var name = T.Of("快速導覽", "Quick navigation");
        AutomationProperties.SetName(box, name);
        if (FindEditor(box) is not { } text) return;
        AutomationProperties.SetName(text, name);
        if (ReferenceEquals(text, editor)) return;
        editor = text;
        text.TextCompositionStarted += (_, _) => isComposing = true;
        text.TextCompositionEnded += (_, _) => isComposing = false;
    }

    static TextBox? FindEditor(DependencyObject parent)
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if ((child as TextBox ?? FindEditor(child)) is { } text) return text;
        }
        return null;
    }

    public void Focus()
    {
        if (editor is null) NameEditor();
        if (editor is null || !editor.Focus(FocusState.Keyboard)) box.Focus(FocusState.Keyboard);
        if (isComposing) return;
        editor?.SelectAll();
        // Escape can leave the text editor focused with its popup dismissed.
        // Ctrl+K must work even when that means GotFocus does not fire again.
        Suggest(box.Text.Trim());
        box.IsSuggestionListOpen = box.Items.Count > 0;
    }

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
        if (isComposing || args.Key != Windows.System.VirtualKey.Escape) return;
        Close();
        args.Handled = true;
    }

    void Close()
    {
        box.IsSuggestionListOpen = false;
        box.Text = "";
    }
}
