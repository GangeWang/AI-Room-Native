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
    object? preview;
    readonly NavigationChoices results = new();
    readonly Func<IEnumerable<(string Label, SidebarTarget Target)>> choices;

    public event Action<SidebarTarget>? Chosen;

    public QuickNavigation(AutoSuggestBox box, Func<IEnumerable<(string Label, SidebarTarget Target)>> choices)
    {
        this.box = box;
        this.choices = choices;
        box.DisplayMemberPath = box.TextMemberPath = nameof(NavigationChoices.Item.Caption);
        box.TextChanged += (_, args) =>
        {
            if (args.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
            preview = null;
            results.Edited();
            if (!isComposing) Suggest(box.Text.Trim());
        };
        box.GotFocus += (_, _) => { if (!isComposing) Suggest(box.Text.Trim()); };
        box.SuggestionChosen += (_, args) => preview = args.SelectedItem;
        box.QuerySubmitted += (_, args) => Submit(args.ChosenSuggestion, args.QueryText.Trim());
        // The inner editor can restore its previous query when dismissing a
        // suggestion. Consume Escape before it does so, except during IME input.
        box.PreviewKeyDown += OnKeyDown;
        box.Loaded += (_, _) => NameEditor();
        box.Unloaded += (_, _) => DetachEditor();
    }

    public void NameEditor()
    {
        var name = T.Of("快速導覽", "Quick navigation");
        AutomationProperties.SetName(box, name);
        if (FindEditor(box) is not { } text) { DetachEditor(); return; }
        AutomationProperties.SetName(text, name);
        if (ReferenceEquals(text, editor)) return;
        DetachEditor();
        editor = text;
        text.TextCompositionStarted += OnComposing;
        text.TextCompositionEnded += OnComposed;
    }

    void DetachEditor()
    {
        if (editor is null) return;
        editor.TextCompositionStarted -= OnComposing;
        editor.TextCompositionEnded -= OnComposed;
        editor = null;
        isComposing = false;
    }

    void OnComposing(object sender, object args)
    {
        if (ReferenceEquals(sender, editor)) isComposing = true;
    }

    void OnComposed(object sender, object args)
    {
        if (!ReferenceEquals(sender, editor)) return;
        isComposing = false;
        if (box.IsSuggestionListOpen || editor?.FocusState is not FocusState.Unfocused)
            Suggest(box.Text.Trim());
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
        if (editor is not { IsLoaded: true }) NameEditor();
        if (editor is null || !editor.Focus(FocusState.Keyboard)) box.Focus(FocusState.Keyboard);
        if (isComposing) return;
        editor?.SelectAll();
        // Escape can leave the text editor focused with its popup dismissed.
        // Ctrl+K must work even when that means GotFocus does not fire again.
        Suggest(box.Text.Trim());
        box.IsSuggestionListOpen = box.Items.Count > 0;
    }

    public void UpdateChoices()
    {
        if (box.ItemsSource is null) return;
        var query = box.Text.Trim();
        if (!results.Update(choices(), query) || isComposing) return;
        var open = box.IsSuggestionListOpen;
        box.ItemsSource = results.Matches(query);
        box.IsSuggestionListOpen = open && box.Items.Count > 0;
    }

    void Suggest(string query)
    {
        results.Update(choices(), query);
        box.ItemsSource = results.Matches(query);
    }

    internal void Submit(object? selected, string query)
    {
        if (isComposing) return;
        results.Update(choices(), query);
        // A dismissed preview can outlive its query (notably after IME cancellation).
        if (selected is null && preview is NavigationChoices.Item row && row.Caption.Trim() != query) return;
        if (results.Resolve(selected ?? preview, query) is not { } target) return;
        Close();
        Chosen?.Invoke(target);
    }

    void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (isComposing || args.Key != Windows.System.VirtualKey.Escape) return;
        Close();
        args.Handled = true;
    }

    void Close()
    {
        preview = null;
        results.Edited();
        // The pointer submission can return focus to the editor after the
        // chosen page opens. Don't let it reopen the previous suggestions.
        box.ItemsSource = null;
        box.Text = "";
        box.IsSuggestionListOpen = false;
    }
}
