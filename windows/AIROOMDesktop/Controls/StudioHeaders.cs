using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>The top of every page: its name, one line about it, and page actions on the right.</summary>
public sealed partial class StudioPageHeader : Control
{
    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(
        nameof(Title), typeof(string), typeof(StudioPageHeader), new PropertyMetadata(""));
    public static readonly DependencyProperty DescriptionProperty = DependencyProperty.Register(
        nameof(Description), typeof(string), typeof(StudioPageHeader), new PropertyMetadata("", OnDescriptionChanged));
    public static readonly DependencyProperty ActionsProperty = DependencyProperty.Register(
        nameof(Actions), typeof(object), typeof(StudioPageHeader), new PropertyMetadata(null));

    public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string Description { get => (string)GetValue(DescriptionProperty); set => SetValue(DescriptionProperty, value); }
    public object? Actions { get => GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        ShowDescription();
    }

    static void OnDescriptionChanged(DependencyObject sender, DependencyPropertyChangedEventArgs args) =>
        ((StudioPageHeader)sender).ShowDescription();

    void ShowDescription()
    {
        if (GetTemplateChild("Description") is UIElement part)
            part.Visibility = string.IsNullOrEmpty(Description) ? Visibility.Collapsed : Visibility.Visible;
    }
}

/// <summary>The title of a card, with a small orange icon and optional actions.</summary>
public sealed partial class StudioSectionHeader : Control
{
    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(
        nameof(Title), typeof(string), typeof(StudioSectionHeader), new PropertyMetadata(""));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(
        nameof(Glyph), typeof(string), typeof(StudioSectionHeader), new PropertyMetadata("", OnGlyphChanged));
    public static readonly DependencyProperty ActionsProperty = DependencyProperty.Register(
        nameof(Actions), typeof(object), typeof(StudioSectionHeader), new PropertyMetadata(null));

    public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public object? Actions { get => GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        ShowIcon();
    }

    static void OnGlyphChanged(DependencyObject sender, DependencyPropertyChangedEventArgs args) =>
        ((StudioSectionHeader)sender).ShowIcon();

    void ShowIcon()
    {
        if (GetTemplateChild("Icon") is UIElement part)
            part.Visibility = string.IsNullOrEmpty(Glyph) ? Visibility.Collapsed : Visibility.Visible;
    }
}
