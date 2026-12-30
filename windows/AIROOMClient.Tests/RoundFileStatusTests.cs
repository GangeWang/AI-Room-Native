using AIROOM.Desktop.Pages.Projects;
using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class RoundFileStatusTests
{
    static RoundFileStatus Read(string json) =>
        JsonSerializer.Deserialize<RoundFileStatus>(json, new JsonSerializerOptions(JsonSerializerDefaults.Web));

    [Fact]
    public void OnlyAnExplicitZeroIsAnEmptyRound()
    {
        var empty = Read("""{"count":0}""");
        Assert.False(empty.NeedsRead);
        Assert.False(empty.ShowsFiles);
        Assert.NotEmpty(empty.Notice);
        foreach (var json in new[] { "{}", """{"count":null}""", """{"count":-1}""", """{"count":0,"readError":""}""" })
        {
            var unreadable = Read(json);
            Assert.True(unreadable.NeedsRead);
            Assert.False(unreadable.ShowsFiles);
            Assert.NotEqual(empty.Notice, unreadable.Notice);
            Assert.NotEmpty(unreadable.Notice);
        }
    }

    [Fact]
    public void AReadFailureSuppressesRowsAndTheOwnerDecisionEvenWithAnOldCount()
    {
        foreach (var json in new[] { """{"readError":"Check the copy."}""", """{"count":4,"readError":"Check the copy."}""" })
        {
            var failure = Read(json);
            Assert.True(failure.NeedsRead);
            Assert.False(failure.ShowsFiles);
            Assert.Equal("Check the copy.", failure.Notice);
        }
        var current = Read("""{"count":4}""");
        Assert.False(current.NeedsRead);
        Assert.True(current.ShowsFiles);
        Assert.Empty(current.Notice);
    }
}
