using System.Text.Json;

namespace AIROOM.Client.Tests;

/// <summary>One private test folder, shared only by the children of that test.</summary>
internal static class OfflineProfile
{
    public static IReadOnlyDictionary<string, string?> ForChild(DirectoryInfo folder, string? searchPath)
    {
        var home = folder.CreateSubdirectory("home").FullName;
        var drive = Path.GetPathRoot(home)!.TrimEnd(Path.DirectorySeparatorChar);
        var temp = folder.CreateSubdirectory("temp").FullName;
        var swift = (searchPath ?? "").Split(Path.PathSeparator, StringSplitOptions.TrimEntries)
            .FirstOrDefault(path => Path.IsPathFullyQualified(path) && !Path.GetPathRoot(path)!.StartsWith(@"\\", StringComparison.Ordinal)
                && File.Exists(Path.Combine(path, "swiftCore.dll")));
        return new Dictionary<string, string?>
        {
            ["USERPROFILE"] = home, ["HOME"] = home, ["HOMEDRIVE"] = drive, ["HOMEPATH"] = home[drive.Length..],
            ["APPDATA"] = folder.CreateSubdirectory("APPDATA").FullName,
            ["LOCALAPPDATA"] = folder.CreateSubdirectory("LOCALAPPDATA").FullName,
            ["TEMP"] = temp, ["TMP"] = temp,
            ["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            ["PATH"] = Environment.SystemDirectory + (swift is null ? "" : Path.PathSeparator + swift)
        };
    }

    // Only before the first successful start. Old-app detection needs a missing
    // destination and a restarted host must reload its own saved state.
    public static void Seed(string data)
    {
        if (Directory.Exists(data)) throw new IOException("Offline tests need a fresh data folder.");
        var root = Directory.CreateDirectory(data).FullName;
        string Absent(string file) => Path.Combine(root, "missing", file);
        using var file = File.Open(Path.Combine(root, "state.json"), FileMode.CreateNew, FileAccess.Write);
        JsonSerializer.Serialize(file, new
        {
            settings = new
            {
                userName = "QA", checkForUpdates = false,
                claudePath = Absent("claude.exe"), codexPath = Absent("codex.exe"),
                deepseekPath = Absent("dsh.exe"), antigravityPath = Absent("agy.exe"), zcodePath = Absent("zcode.exe")
            },
            schedulesPaused = true, schedules = Array.Empty<object>(),
            dailyOpening = new { enabled = false },
            autoChat = new { enabled = false, intervalMinutes = 120, dailyLimit = 2, firedDays = new { } }
        });
    }
}
