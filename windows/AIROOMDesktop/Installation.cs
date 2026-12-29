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

    // A hint after a failed launch only. Process.Start and Swift's bundle lookup
    // count different units. Never reject a working installation based on length.
    internal static bool SuggestShorterFolder(string code, string? executable)
    {
        if (string.IsNullOrEmpty(executable)) return false;
        return code switch
        {
            "launch" => executable.Length >= 260,
            "crashing" => System.Text.Encoding.UTF8.GetByteCount(executable) >= 263,
            _ => false
        };
    }

    public Installation(string[] args)
    {
        static bool DataOption(string arg) => arg.Equals("--data", StringComparison.OrdinalIgnoreCase)
            || arg.StartsWith("--data=", StringComparison.OrdinalIgnoreCase);
        var at = Array.FindIndex(args, DataOption);
        IsTrial = at >= 0;
        if (!IsTrial)
        {
            // The older app owns AIROOMNative and stays usable.
            Home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AI Room");
            return;
        }
        var path = args.ElementAtOrDefault(at + 1);
        if (args[at].Contains('=') || string.IsNullOrWhiteSpace(path) || path.StartsWith("--", StringComparison.Ordinal)
            || Array.FindIndex(args, at + 1, DataOption) >= 0)
            throw new ArgumentException("請用 --data 指定一個試用資料夾。Specify one trial folder using --data.", nameof(args));
        Home = Path.GetFullPath(path);
    }
}
