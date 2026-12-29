using System.Runtime.InteropServices;
using AIROOM.Desktop.Backend;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class PickerSelectionTests
{
    static readonly int[] Lengths = [259, 260, 300];

    [Fact]
    public async Task CancellationStaysSilentForBothKindsOfDialog()
    {
        var notices = new List<string>();
        Assert.Null(await PickerSelection.Single(() => Task.FromResult<string?>(null), notices.Add));
        Assert.Empty(await PickerSelection.Multiple(() => Task.FromResult<IEnumerable<string>>([]), notices.Add));
        Assert.Null(await PickerSelection.Single(() => throw new OperationCanceledException(), notices.Add));
        Assert.Empty(await PickerSelection.Multiple(() => throw new COMException("cancelled", unchecked((int)0x800704C7)), notices.Add));
        Assert.Empty(notices);
    }

    [Fact]
    public async Task PickerFailuresWarnOnceWithoutExposingPaths()
    {
        var notices = new List<string>();
        foreach (var failure in new Exception[]
        {
            new IOException("private"), new UnauthorizedAccessException("private"),
            new COMException("private"), new InvalidOperationException("private"),
        })
        {
            Assert.Null(await PickerSelection.Single(() => Task.FromException<string?>(failure), notices.Add));
            var warning = Assert.Single(notices);
            Assert.False(string.IsNullOrWhiteSpace(warning));
            Assert.DoesNotContain("private", warning);
            notices.Clear();
        }
    }

    [Fact]
    public async Task AProviderFailureDoesNotReturnAPartialSelection()
    {
        static IEnumerable<string> Results()
        {
            yield return @"C:\valid.png";
            throw new COMException("private", unchecked((int)0x800700CE));
        }
        var notices = new List<string>();
        Assert.Empty(await PickerSelection.Multiple(() => Task.FromResult(Results()), notices.Add));
        var tooLong = Assert.Single(notices);
        Assert.DoesNotContain("private", tooLong);
        notices.Clear();
        Assert.Null(await PickerSelection.Single(() => throw new PathTooLongException("private"), notices.Add));
        Assert.Equal(tooLong, Assert.Single(notices));
        notices.Clear();
        Assert.Null(await PickerSelection.Single(() => throw new IOException("private"), notices.Add));
        Assert.NotEqual(tooLong, Assert.Single(notices));
    }

    [Fact]
    public async Task SelectionWithoutALocalPathIsNotCancellation()
    {
        var notices = new List<string>();
        Assert.Null(await PickerSelection.Single(() => Task.FromResult<string?>(""), notices.Add));
        Assert.Empty(await PickerSelection.Multiple(() => Task.FromResult<IEnumerable<string>>([@"C:\valid.png", " "]), notices.Add));
        Assert.Equal(2, notices.Count);
    }

    [Fact]
    public async Task LongPathsAreNotShortenedOrRejectedByThePickerBoundary()
    {
        var notices = new List<string>();
        var paths = Lengths.Select(length =>
        {
            var prefix = @"C:\資料, 測試\" + new string('a', 140) + @"\";
            return prefix + new string('b', length - prefix.Length - 4) + ".png";
        }).ToArray();
        foreach (var path in paths)
            Assert.Equal(path, await PickerSelection.Single(() => Task.FromResult<string?>(path), notices.Add));
        Assert.Equal(paths, await PickerSelection.Multiple(() => Task.FromResult<IEnumerable<string>>(paths), notices.Add));
        Assert.Empty(notices);
    }

    [Fact]
    public void ExplorerDoesNotOpenADifferentOrTruncatedItem()
    {
        var file = @"D:\資料, 測試\" + new string('a', 140) + @"\" + new string('b', 140) + @"\選取的檔案.txt";
        var calls = 0;
        int Open() { calls++; return 0; }
        Assert.False(ExplorerSelection.Select(file, null, Open));
        Assert.False(ExplorerSelection.Select(file, file[..259], Open));
        Assert.False(ExplorerSelection.Select(file, Path.GetDirectoryName(file), Open));
        Assert.Equal(0, calls);
        Assert.True(ExplorerSelection.Select(file, file, Open));
        Assert.Equal(1, calls);
    }

    [Fact]
    public void ExplorerMustAcknowledgeTheSelection()
    {
        const string folder = @"C:\資料 空白,符號";
        Assert.False(ExplorerSelection.Select(folder, folder, () => unchecked((int)0x80070003)));
        Assert.False(ExplorerSelection.Select(folder, folder, () => 1));
        Assert.True(ExplorerSelection.Select(folder, folder, () => 0));
        Assert.False(ExplorerSelection.Reveal("relative/path.txt"));
    }
}
