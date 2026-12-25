namespace AIROOM.Desktop;

/// <summary>Where this copy of the app keeps things. `--data` puts everything in another folder,
/// for trying it out beside the owner's own data.</summary>
internal sealed class Installation
{
    public string Home { get; }
    /// <summary>Started with `--data`.</summary>
    public bool IsTrial { get; }
    public string DataFolder => Path.Combine(Home, "data");
    public string PreferencesFile => Path.Combine(Home, "window.json");
    public string LogFile => Path.Combine(Home, "app.log");
    /// <summary>Beside the app; AIROOM_HOST_EXE while developing.</summary>
    public string HostExecutable { get; } = Environment.GetEnvironmentVariable("AIROOM_HOST_EXE") is { Length: > 0 } chosen
        ? chosen : Path.Combine(AppContext.BaseDirectory, "host", "airoom-host.exe");

    /// <summary>So that the host knows which version it belongs to, and can tell when there is a newer one.</summary>
    public static IReadOnlyDictionary<string, string?> HostEnvironment { get; } =
        new Dictionary<string, string?> { ["AIROOM_VERSION"] = typeof(Installation).Assembly.GetName().Version?.ToString(3) };

    public Installation(string[] args)
    {
        var at = Array.IndexOf(args, "--data");
        IsTrial = at >= 0;
        // Not `AIROOMNative`: that folder belongs to the older app, which stays usable.
        Home = at >= 0 && at + 1 < args.Length ? Path.GetFullPath(args[at + 1])
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AI Room");
    }
}
