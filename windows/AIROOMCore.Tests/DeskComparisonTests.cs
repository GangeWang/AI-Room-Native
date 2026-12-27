using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class DeskComparisonTests : IDisposable
{
    readonly string root = Path.Combine(Path.GetTempPath(), $"compare-{Guid.NewGuid():N}");
    readonly Guid topic = Guid.NewGuid();
    readonly DeskWorkspace desk;
    readonly string source;
    readonly string copy;

    public DeskComparisonTests()
    {
        source = Path.Combine(root, "source");
        Directory.CreateDirectory(source);
        File.WriteAllText(Path.Combine(source, "note.txt"), "original");
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
        copy = desk.Staging.Prepare(topic, source);
    }

    [Fact]
    public void BlockedFilesPreventApplyAndFolderChangeUntilRechecked()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "changed");
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        var blocked = DeskComparison.Read(desk, topic);
        Assert.NotNull(blocked.Failure);
        Assert.False(blocked.CanApply);
        Assert.True(blocked.BlocksFolderChange);
        Assert.Contains(".env", blocked.Describe(InterfaceLanguage.ZhTW));
        Assert.Contains(".env", blocked.Describe(InterfaceLanguage.English));
        Assert.DoesNotContain("禁止", blocked.Describe(InterfaceLanguage.English));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        File.Delete(Path.Combine(copy, ".env"));
        var result = DeskComparison.Read(desk, topic, blocked);
        Assert.Null(result.Failure);
        Assert.True(result.CanApply);
        Assert.Equal("note.txt", Assert.Single(result.Changes).Path);
        Assert.Single(desk.Apply(topic, source));
        Assert.Equal("changed", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void LosingTheCopyDoesNotShowAStaleListAsActionable()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "changed");
        var earlier = DeskComparison.Read(desk, topic);
        var saved = Path.Combine(root, "saved-copy");
        Directory.Move(copy, saved);
        var missing = DeskComparison.Read(desk, topic, earlier);
        Assert.NotNull(missing.Failure);
        Assert.True(missing.BlocksFolderChange);
        Assert.False(missing.CanApply);
        Assert.Equal(earlier.Changes, missing.Changes);
        Directory.Move(saved, copy);
        desk.Discard(topic);
        var empty = DeskComparison.Read(desk, topic, missing);
        Assert.Null(empty.Failure);
        Assert.False(empty.BlocksFolderChange);
        Assert.Empty(empty.Changes);
    }

    public void Dispose() => Directory.Delete(root, true);
}
