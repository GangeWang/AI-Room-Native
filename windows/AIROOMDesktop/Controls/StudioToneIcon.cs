using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>An icon on a round tint of its tone, at the start of a list row. It only repeats
/// what the row says in words, so screen readers skip it.</summary>
public sealed partial class StudioToneIcon : Control
{
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(
        nameof(Glyph), typeof(string), typeof(StudioToneIcon), new PropertyMetadata(""));
    public static readonly DependencyProperty ToneProperty = DependencyProperty.Register(
        nameof(Tone), typeof(StudioTone), typeof(StudioToneIcon), new PropertyMetadata(StudioTone.Neutral, OnToneChanged));

    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public StudioTone Tone { get => (StudioTone)GetValue(ToneProperty); set => SetValue(ToneProperty, value); }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        ShowTone();
    }

    static void OnToneChanged(DependencyObject sender, DependencyPropertyChangedEventArgs args) => ((StudioToneIcon)sender).ShowTone();

    void ShowTone() => VisualStateManager.GoToState(this, Tone.ToString(), useTransitions: false);
}
