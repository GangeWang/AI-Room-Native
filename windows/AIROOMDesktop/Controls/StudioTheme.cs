using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>Colors for code that draws. `Application.Current.Resources` answers for the system's
/// theme, not for the one the owner chose for this window, so ask here with the element at hand
/// and draw again on `ActualThemeChanged`. In XAML use ThemeResource instead.</summary>
internal static class StudioTheme
{
    static readonly Windows.UI.ViewManagement.AccessibilitySettings Accessibility = new();

    public static Brush Brush(FrameworkElement element, string key) => (Brush)Find(element, key);
    public static Windows.UI.Color Color(FrameworkElement element, string key) => (Windows.UI.Color)Find(element, key);

    static object Find(FrameworkElement element, string key)
    {
        var theme = Accessibility.HighContrast ? "HighContrast" : element.ActualTheme == ElementTheme.Dark ? "Dark" : "Light";
        return Search(Application.Current.Resources, theme, key) ?? Application.Current.Resources[key];
    }

    static object? Search(ResourceDictionary dictionary, string theme, string key)
    {
        if (dictionary.ThemeDictionaries.TryGetValue(theme, out var themed) && themed is ResourceDictionary colors && colors.TryGetValue(key, out var found)) return found;
        // Later dictionaries win, as they do in XAML.
        for (var index = dictionary.MergedDictionaries.Count - 1; index >= 0; index--)
            if (Search(dictionary.MergedDictionaries[index], theme, key) is { } inner) return inner;
        return null;
    }
}
