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
    public void TheTrialUsesOnlyTheRequestedFolder()
    {
        var installation = new Installation(["--data", "餅乾 測試"]);
        Assert.True(installation.IsTrial);
        Assert.Equal(Path.GetFullPath("餅乾 測試"), installation.Home);
        Assert.Equal(Path.Combine(installation.Home, "data"), installation.DataFolder);
    }
}
