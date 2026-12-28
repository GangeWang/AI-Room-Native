using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class OfflineProfileTests : IDisposable
{
    private readonly DirectoryInfo folder = Directory.CreateTempSubdirectory("airoom-profile-");
    public void Dispose() => folder.Delete(recursive: true);

    [Fact]
    public void ChildrenGetOnlyPrivateFoldersWindowsAndTheSwiftRuntime()
    {
        var other = folder.CreateSubdirectory("other").FullName;
        var swift = folder.CreateSubdirectory("swift runtime").FullName;
        File.WriteAllText(Path.Combine(swift, "swiftCore.dll"), "");
        var profile = OfflineProfile.ForChild(folder, string.Join(Path.PathSeparator, ".", other, swift, other));
        string[] keys = ["USERPROFILE", "HOME", "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP", "SystemRoot", "PATH"];
        Assert.Equal(keys.Order(), profile.Keys.Order());
        Assert.Equal(profile["USERPROFILE"], profile["HOME"]);
        Assert.Equal(profile["USERPROFILE"], profile["HOMEDRIVE"] + profile["HOMEPATH"]);
        foreach (var key in new[] { "USERPROFILE", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP" })
        {
            Assert.True(Directory.Exists(profile[key]));
            Assert.Equal(folder.FullName, Path.GetDirectoryName(profile[key]));
        }
        Assert.Equal(Environment.GetFolderPath(Environment.SpecialFolder.Windows), profile["SystemRoot"]);
        Assert.Equal(Environment.SystemDirectory + Path.PathSeparator + swift, profile["PATH"]);
        Assert.Equal(Environment.SystemDirectory, OfflineProfile.ForChild(folder, other)["PATH"]);
        Assert.False(Directory.Exists(Path.Combine(folder.FullName, "data")));
    }

    [Fact]
    public void FreshStateDisablesChecksSchedulesAndAllFiveCliLookups()
    {
        var data = Path.Combine(folder.FullName, "data");
        OfflineProfile.Seed(data);
        using var state = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(data, "state.json")));
        var root = state.RootElement;
        var settings = root.GetProperty("settings");
        Assert.Equal("QA", settings.GetProperty("userName").GetString());
        Assert.False(settings.GetProperty("checkForUpdates").GetBoolean());
        Assert.True(root.GetProperty("schedulesPaused").GetBoolean());
        Assert.Empty(root.GetProperty("schedules").EnumerateArray());
        Assert.False(root.GetProperty("autoChat").GetProperty("enabled").GetBoolean());
        Assert.False(root.GetProperty("dailyOpening").GetProperty("enabled").GetBoolean());
        foreach (var key in new[] { "claudePath", "codexPath", "deepseekPath", "antigravityPath", "zcodePath" })
        {
            var path = settings.GetProperty(key).GetString()!;
            Assert.True(Path.IsPathFullyQualified(path));
            Assert.Equal(Path.Combine(data, "missing"), Path.GetDirectoryName(path));
            Assert.False(File.Exists(path));
        }
        var existing = folder.CreateSubdirectory("already-in-use").FullName;
        Assert.Throws<IOException>(() => OfflineProfile.Seed(existing));
        Assert.Empty(Directory.EnumerateFileSystemEntries(existing));
    }
}
