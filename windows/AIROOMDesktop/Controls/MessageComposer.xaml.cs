using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>Where the owner writes. Enter makes a new line; sending belongs to the page, which asks
/// <see cref="IsComposing"/> first: while an input method is choosing characters nothing may be sent.</summary>
public sealed partial class MessageComposer : UserControl
{
    /// <summary>The text the page knows. The text box reports a change only after a while, its own and ours alike.</summary>
    string known = "";

    public MessageComposer()
    {
        InitializeComponent();
        Editor.BeforeTextChanging += (_, args) =>
        {
            if (!isReplacing && AcceptEdit?.Invoke(args.NewText) == false) args.Cancel = true;
        };
    }

    bool isReplacing;
    /// <summary>Refuse an unsavable edit before it replaces the owner's current text.</summary>
    public Func<string, bool>? AcceptEdit { get; set; }

    /// <summary>The owner changed the text.</summary>
    public event Action<string>? Typed;
    /// <summary>An input method began or finished.</summary>
    public event Action? ComposingChanged;
    /// <summary>Files or a picture were pasted. The files may be deleted once the task has ended.</summary>
    public event Func<IReadOnlyList<string>, Task>? FilesPasted;

    public bool IsComposing { get; private set; }
    public bool IsReadOnly { get => Editor.IsReadOnly; set => Editor.IsReadOnly = value; }
    /// <summary>Files can be taken right now.</summary>
    public bool TakesFiles { get; set; }

    /// <summary>With `\n` between lines. A text box writes `\r`.</summary>
    public string Text => Editor.Text.Replace("\r\n", "\n").Replace('\r', '\n');

    /// <summary>What a screen reader calls the field.</summary>
    public string Label { set => AutomationProperties.SetName(Editor, value); }
    public string Placeholder { set => Editor.PlaceholderText = value; }
    /// <summary>How low the field is while there is little in it.</summary>
    public double LeastHeight { set => Editor.MinHeight = value; }

    public bool HasKeyboard => Editor.FocusState != FocusState.Unfocused;
    public void TakeKeyboard() => Editor.Focus(FocusState.Programmatic);

    /// <summary>Another text takes the place of this one: another topic, or a message that was sent.
    /// What came before cannot be brought back with Ctrl+Z, because it belongs elsewhere.</summary>
    public void Replace(string text)
    {
        known = text;
        isReplacing = true;
        try { Editor.Text = text; }
        finally { isReplacing = false; }
        Editor.ClearUndoRedoHistory();
        Editor.Select(text.Length, 0);
        // An input method that was still open ends here; its last word went with the text.
        SetComposing(false);
    }

    public void ShowDrop(bool isOver, Windows.UI.Color color)
    {
        DropFrame.BorderBrush = new SolidColorBrush(color);
        DropFrame.Visibility = isOver ? Visibility.Visible : Visibility.Collapsed;
    }

    void SetComposing(bool now)
    {
        if (IsComposing == now) return;
        IsComposing = now;
        ComposingChanged?.Invoke();
    }

    void OnCompositionStarted(TextBox sender, TextCompositionStartedEventArgs args) => SetComposing(true);
    void OnCompositionEnded(TextBox sender, TextCompositionEndedEventArgs args) => SetComposing(false);

    void OnTextChanged(object sender, TextChangedEventArgs args)
    {
        var text = Text;
        if (text == known) return;
        known = text;
        Typed?.Invoke(text);
    }

    async void OnPaste(object sender, TextControlPasteEventArgs args)
    {
        if (FilesPasted is not { } take || !PastedFiles.Any()) return;
        args.Handled = true;
        if (!TakesFiles) return;
        using var files = await PastedFiles.Read();
        if (files.Paths.Count > 0) await take(files.Paths);
    }
}
