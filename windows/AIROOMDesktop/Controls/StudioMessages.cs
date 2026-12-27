using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>A quiet explanation the owner can read once; it never reports an error.</summary>
public sealed partial class StudioNotice : Control
{
    public static readonly DependencyProperty TextProperty = DependencyProperty.Register(
        nameof(Text), typeof(string), typeof(StudioNotice), new PropertyMetadata(""));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(
        nameof(Glyph), typeof(string), typeof(StudioNotice), new PropertyMetadata("\uE946"));

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
}

/// <summary>What a list shows when it has nothing: centered in the free space.</summary>
public sealed partial class StudioEmptyState : Control
{
    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(
        nameof(Title), typeof(string), typeof(StudioEmptyState), new PropertyMetadata(""));
    public static readonly DependencyProperty DescriptionProperty = DependencyProperty.Register(
        nameof(Description), typeof(string), typeof(StudioEmptyState), new PropertyMetadata(""));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(
        nameof(Glyph), typeof(string), typeof(StudioEmptyState), new PropertyMetadata("", OnContentChanged));
    public static readonly DependencyProperty ActionsProperty = DependencyProperty.Register(
        nameof(Actions), typeof(object), typeof(StudioEmptyState), new PropertyMetadata(null, OnContentChanged));

    public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string Description { get => (string)GetValue(DescriptionProperty); set => SetValue(DescriptionProperty, value); }
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public object? Actions { get => GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        ShowContent();
    }

    static void OnContentChanged(DependencyObject sender, DependencyPropertyChangedEventArgs args) =>
        ((StudioEmptyState)sender).ShowContent();

    void ShowContent()
    {
        if (GetTemplateChild("Illustration") is UIElement icon)
            icon.Visibility = string.IsNullOrEmpty(Glyph) ? Visibility.Collapsed : Visibility.Visible;
        if (GetTemplateChild("ActionsPresenter") is UIElement part)
            part.Visibility = Actions is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
