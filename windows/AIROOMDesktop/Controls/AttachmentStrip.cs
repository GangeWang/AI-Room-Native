using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>Files as small cards that wrap onto the next line. With <see cref="Removed"/> handled each can be taken off.</summary>
public sealed partial class AttachmentStrip : UserControl
{
    readonly StudioWrapPanel panel = new();
    IReadOnlyList<AttachmentInfo> shown = [];

    public AttachmentStrip()
    {
        Content = panel;
        IsTabStop = false;
    }

    /// <summary>The owner takes a file off the message.</summary>
    public event Action<AttachmentInfo>? Removed;

    public void Show(IReadOnlyList<AttachmentInfo> files, Thumbnails? pictures)
    {
        if (files.SequenceEqual(shown)) return;
        shown = files;
        panel.Children.Clear();
        foreach (var file in files) panel.Children.Add(new AttachmentChip(file, pictures, Removed is null ? null : () => Removed?.Invoke(file)));
    }
}

/// <summary>A file's name and size, with a thumbnail for a picture.</summary>
public sealed partial class AttachmentChip : UserControl
{
    const double PictureSize = 34;

    public AttachmentChip(AttachmentInfo file, Thumbnails? pictures, Action? remove)
    {
        IsTabStop = false;
        var resources = Application.Current.Resources;
        var icon = new FontIcon { Glyph = file.Glyph, FontSize = 16, Width = 22 };
        var mark = new Border { Child = icon, VerticalAlignment = VerticalAlignment.Center };
        var name = new TextBlock { Text = file.FileName, Style = (Style)resources["StudioCaption"], TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
        var size = new TextBlock { Text = file.Size, Style = (Style)resources["StudioCaption"], TextWrapping = TextWrapping.NoWrap };
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { name, size } };
        var row = new Grid
        {
            ColumnSpacing = 8,
            ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto } },
            Children = { mark, words },
        };
        Grid.SetColumn(words, 1);
        if (remove is not null)
        {
            var button = new Button { Style = (Style)resources["StudioIconButton"], Width = 24, Height = 24, MinHeight = 0, Content = new FontIcon { Glyph = "\uE711", FontSize = 10 } };
            var label = T.Of($"移除「{file.FileName}」", $"Remove “{file.FileName}”");
            AutomationProperties.SetName(button, label);
            ToolTipService.SetToolTip(button, label);
            button.Click += (_, _) => remove();
            Grid.SetColumn(button, 2);
            row.Children.Add(button);
        }
        var face = new Border { CornerRadius = new CornerRadius(9), Padding = new Thickness(8, 5, remove is null ? 10 : 4, 5), MinHeight = PictureSize + 10, MaxWidth = 240, Child = row };
        Content = face;
        ToolTipService.SetToolTip(face, file.FileName);
        AutomationProperties.SetName(this, $"{file.FileName}, {file.Size}");

        void Paint()
        {
            face.Background = StudioTheme.Brush(this, "StudioWellBrush");
            name.Foreground = StudioTheme.Brush(this, "StudioInkBrush");
            icon.Foreground = size.Foreground = StudioTheme.Brush(this, "StudioMutedBrush");
        }
        Loaded += (_, _) => Paint();
        ActualThemeChanged += (_, _) => Paint();
        if (file.IsImage && pictures is not null) ShowPicture();

        async void ShowPicture()
        {
            if (await pictures.Of(file.Id) is not { } picture) return;
            mark.Child = null;
            mark.Width = mark.Height = PictureSize;
            mark.CornerRadius = new CornerRadius(6);
            mark.Background = new ImageBrush { ImageSource = picture, Stretch = Stretch.UniformToFill };
        }
    }
}
