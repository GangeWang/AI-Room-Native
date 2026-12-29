using AIROOM.Desktop;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class InstallationTests
{
    [Theory]
    [InlineData("--data")]
    [InlineData("--data", "")]
    [InlineData("--data", " ")]
    [InlineData("--data", "--other")]
    [InlineData("--data", "first", "--data", "second")]
    [InlineData("--data=first")]
    public void InvalidTrialArgumentsNeverFallBackToTheOwnersFolder(params string[] arguments)
    {
        Assert.Throws<ArgumentException>(() => new Installation(arguments));
    }

    [Fact]
    public void TheInstallationHintIsLimitedToTheFailedStageAndItsOwnLengthUnit()
    {
        var directory = @"C:\" + new string('a', 120) + @"\";
        const string host = @"\host\airoom-host.exe";
        var path = directory + new string('b', 259 - directory.Length - host.Length) + host;
        Assert.False(Installation.SuggestShorterFolder("launch", path));
        Assert.True(Installation.SuggestShorterFolder("launch", "C:\\x" + path[3..]));
        var unicode = directory + new string('測', 80) + host;
        var at262 = directory + new string('測', 39) + host;
        Assert.Equal(262, System.Text.Encoding.UTF8.GetByteCount(at262));
        Assert.False(Installation.SuggestShorterFolder("crashing", at262));
        Assert.True(Installation.SuggestShorterFolder("crashing", "C:\\x" + at262[3..]));
        Assert.False(Installation.SuggestShorterFolder("launch", unicode));
        Assert.False(Installation.SuggestShorterFolder("folderInUse", path + "x"));
        Assert.False(Installation.SuggestShorterFolder("crashing", null));
    }

    [Fact]
    public void TheTrialUsesOnlyTheRequestedFolder()
    {
        var installation = new Installation(["--data", "餅乾 測試"]);
        Assert.True(installation.IsTrial);
        Assert.Equal(Path.GetFullPath("餅乾 測試"), installation.Home);
        Assert.Equal(Path.Combine(installation.Home, "data"), installation.DataFolder);
    }
}
