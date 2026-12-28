using System.Text.Json;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Backend;

/// <summary>What belongs to this window and not to the owner's data: how it looks.</summary>
public sealed class Preferences(string file)
{
    sealed record Saved(string Theme = "system");
    Saved saved = Read(file);

    public event Action? Changed;

    /// <summary>`system`, `light` or `dark`.</summary>
    public string Theme
    {
        get => saved.Theme;
        set
        {
            if (value == saved.Theme) return;
            saved = saved with { Theme = value };
            try { File.WriteAllText(file, JsonSerializer.Serialize(saved)); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Write($"preferences {error.Message}"); }
            Changed?.Invoke();
        }
    }

    public ElementTheme ElementTheme => Theme switch { "light" => ElementTheme.Light, "dark" => ElementTheme.Dark, _ => ElementTheme.Default };

    static Saved Read(string file)
    {
        try { return File.Exists(file) ? JsonSerializer.Deserialize<Saved>(File.ReadAllText(file)) ?? new() : new(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { return new(); }
    }
}
