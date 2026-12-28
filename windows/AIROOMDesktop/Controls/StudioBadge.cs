using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

public enum StudioTone { Neutral, Amber, Orange, Violet, Moss, Warning, Danger }

/// <summary>A small status capsule: a colored dot (or an icon) and a short text.
/// The text always names the state, so color is never the only sign.</summary>
public sealed partial class StudioBadge : Control
{
    public static readonly DependencyProperty TextProperty = DependencyProperty.Register(
        nameof(Text), typeof(string), typeof(StudioBadge), new PropertyMetadata(""));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(
        nameof(Glyph), typeof(string), typeof(StudioBadge), new PropertyMetadata("", OnLookChanged));
    public static readonly DependencyProperty ToneProperty = DependencyProperty.Register(
        nameof(Tone), typeof(StudioTone), typeof(StudioBadge), new PropertyMetadata(StudioTone.Neutral, OnLookChanged));

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    /// <summary>Replaces the dot when set.</summary>
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public StudioTone Tone { get => (StudioTone)GetValue(ToneProperty); set => SetValue(ToneProperty, value); }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        ApplyLook();
    }

    static void OnLookChanged(DependencyObject sender, DependencyPropertyChangedEventArgs args) => ((StudioBadge)sender).ApplyLook();

    void ApplyLook()
    {
        VisualStateManager.GoToState(this, Tone.ToString(), useTransitions: false);
        VisualStateManager.GoToState(this, string.IsNullOrEmpty(Glyph) ? "DotMark" : "IconMark", useTransitions: false);
    }
}
