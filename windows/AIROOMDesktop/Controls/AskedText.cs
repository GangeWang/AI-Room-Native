using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>A line that opens a long text below it. The text is asked for when it is opened, and
/// again when it changed since, so that a page with many of them stays light.</summary>
public sealed partial class AskedText : StackPanel
{
    readonly StudioDisclosure line = new();
    readonly TextBlock text = new() { Style = (Style)Application.Current.Resources["StudioBody"], IsTextSelectionEnabled = true, Margin = new Thickness(18, 0, 0, 4) };
    readonly ScrollViewer scroller;
    Func<Task<string?>>? ask;
    object? version, shown;

    public AskedText()
    {
        Spacing = 4;
        scroller = new ScrollViewer { Content = text, Visibility = Visibility.Collapsed };
        Children.Add(line);
        Children.Add(scroller);
        line.Toggled += Update;
    }

    /// <summary>What to say when there is no text.</summary>
    public string Nothing { get; set; } = "";
    public double MaxTextHeight { set => scroller.MaxHeight = value; }
    /// <summary>As it was written, instead of the light Markdown members use.</summary>
    public bool IsPlain { get; set; }

    /// <param name="version">Another value means another text.</param>
    public void Show(string title, object version, Func<Task<string?>> ask)
    {
        if (line.Text != title) line.Text = title;
        (this.version, this.ask) = (version, ask);
        if (line.IsOpen) Update();
    }

    public void Open()
    {
        line.IsOpen = true;
        Update();
    }

    async void Update()
    {
        scroller.Visibility = line.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        if (!line.IsOpen || ask is null || Equals(shown, version)) return;
        var mine = shown = version;
        var answer = await ask();
        if (!Equals(mine, shown)) return;
        // Asked again the next time it is opened.
        if (answer is null) { shown = null; return; }
        text.Inlines.Clear();
        var words = answer.Length > 0 ? answer : Nothing;
        text.Inlines.Add(IsPlain ? new Microsoft.UI.Xaml.Documents.Run { Text = words } : RichText.Render(words));
    }
}
