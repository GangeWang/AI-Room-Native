using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>Names on the left, what they are on the right, in two aligned columns.</summary>
public sealed partial class FactList : Grid
{
    IReadOnlyList<(string Name, string Value)> facts = [];

    public FactList()
    {
        (ColumnSpacing, RowSpacing) = (16, 4);
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition());
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
    }

    /// <summary>One of the text styles, for both columns.</summary>
    public string TextStyle { get; set; } = "StudioCaption";

    public void Show(IReadOnlyList<(string Name, string Value)> facts)
    {
        this.facts = facts;
        Draw();
    }

    void Draw()
    {
        Children.Clear();
        RowDefinitions.Clear();
        foreach (var (name, value) in facts)
        {
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Add(name, 0, "StudioMutedBrush");
            var text = Add(value, 1, "StudioInkBrush");
            text.IsTextSelectionEnabled = true;
            AutomationProperties.SetName(text, T.Of($"{name}：{value}", $"{name}: {value}"));
        }
    }

    TextBlock Add(string text, int column, string brush)
    {
        var block = new TextBlock { Text = text, Style = (Style)Application.Current.Resources[TextStyle], Foreground = StudioTheme.Brush(this, brush) };
        SetColumn(block, column);
        SetRow(block, RowDefinitions.Count - 1);
        Children.Add(block);
        return block;
    }
}
