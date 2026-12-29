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
        foreach (var other in new[] { null, file[..259], Path.GetDirectoryName(file) })
        {
            var shell = new FakeShell(other);
            Assert.False(ExplorerSelection.Reveal(file, _ => true, shell));
            Assert.Equal("init parse path release end", shell.Trace);
        }
        var exact = new FakeShell(file);
        Assert.True(ExplorerSelection.Reveal(file, _ => true, exact));
        Assert.Equal("init parse path open release end", exact.Trace);
    }

    const string Folder = @"C:\資料 空白,符號";
    const int Failure = unchecked((int)0x80070003);

    [Fact]
    public void ExplorerMustAcknowledgeTheSelection()
    {
        foreach (var status in new[] { Failure, 1, 0 })
        {
            var shell = new FakeShell(Folder) { OpenResult = status };
            Assert.Equal(status == 0, ExplorerSelection.Reveal(Folder, _ => true, shell));
            Assert.Equal("init parse path open release end", shell.Trace);
        }
    }

    [Fact]
    public void InvalidOrMissingTargetsNeverReachTheShell()
    {
        var shell = new FakeShell(Folder);
        var checks = new List<string>();
        bool Missing(string path) { checks.Add(path); return false; }
        Assert.False(ExplorerSelection.Reveal("relative/path.txt", Missing, shell));
        Assert.False(ExplorerSelection.Reveal(Folder + "\"", Missing, shell));
        Assert.Empty(checks);
        Assert.False(ExplorerSelection.Reveal("C:/資料 空白,符號/", Missing, shell));
        Assert.Equal(Folder, Assert.Single(checks));
        Assert.Empty(shell.Trace);
    }

    [Fact]
    public void ShellInitializationBalancesOnlySuccessfulCalls()
    {
        var failed = new FakeShell(Folder) { InitResult = Failure };
        Assert.False(ExplorerSelection.Reveal(Folder, _ => true, failed));
        Assert.Equal("init", failed.Trace);

        var existing = new FakeShell(Folder) { InitResult = 1 };
        Assert.True(ExplorerSelection.Reveal("C:/資料 空白,符號/", path => path == Folder, existing));
        Assert.Equal(Folder, existing.ParsedPath);
        Assert.Equal("init parse path open release end", existing.Trace);
    }

    [Fact]
    public void ParseMustReturnSuccessAndAnItemBeforeResolution()
    {
        foreach (var status in new[] { Failure, 1 })
        {
            var failed = new FakeShell(Folder) { ParseResult = status };
            Assert.False(ExplorerSelection.Reveal(Folder, _ => true, failed));
            Assert.Equal("init parse release end", failed.Trace);
        }
        var empty = new FakeShell(Folder) { Item = 0 };
        Assert.False(ExplorerSelection.Reveal(Folder, _ => true, empty));
        Assert.Equal("init parse end", empty.Trace);
    }

    [Fact]
    public void FailedResolutionDoesNotSelectEvenWhenItSuppliesAMatchingPath()
    {
        foreach (var status in new[] { Failure, 1 })
        {
            var shell = new FakeShell(Folder) { PathResult = status };
            Assert.False(ExplorerSelection.Reveal(Folder, _ => true, shell));
            Assert.Equal("init parse path release end", shell.Trace);
        }
    }

    [Fact]
    public void UnexpectedShellExceptionStillReleasesTheItemAndApartment()
    {
        var shell = new FakeShell(Folder) { ThrowOnOpen = true };
        Assert.False(ExplorerSelection.Reveal(Folder, _ => true, shell));
        Assert.Equal("init parse path open release end", shell.Trace);
    }

    [Fact]
    public void ShellSpellingDoesNotChangeTheTarget()
    {
        foreach (var (plain, extended) in new[]
        {
            (Folder, @"\\?\" + Folder),
            (@"\\server\share\資料\file.txt", @"\\?\UNC\server\share\資料\file.txt")
        })
        {
            var ordinary = new FakeShell(extended);
            Assert.True(ExplorerSelection.Reveal(plain, p => p == plain, ordinary));
            Assert.Equal(plain, ordinary.ParsedPath);
            var fromPicker = new FakeShell(plain);
            Assert.True(ExplorerSelection.Reveal(extended.Replace('\\', '/'), p => p == plain, fromPicker));
            Assert.Equal(plain, fromPicker.ParsedPath);
            var wrong = new FakeShell(extended + ".other");
            Assert.False(ExplorerSelection.Reveal(plain, _ => true, wrong));
            Assert.DoesNotContain("open", wrong.Trace);
        }
    }

    [Fact]
    public void DeviceAndAmbiguousNamesAreNotRewrittenAsRegularItems()
    {
        var shell = new FakeShell(Folder);
        foreach (var name in new[] { @"\\.\C:\test", @"\\?\GLOBALROOT\Device\HarddiskVolume1", @"\\?\C:relative",
                                     @"\\?\C:\folder.\file", @"\\?\C:\folder\file " })
            Assert.False(ExplorerSelection.Reveal(name, _ => true, shell));
        Assert.Empty(shell.Trace);
    }

    [Fact]
    public void NativeShellResolvesLongFilesAndFoldersBeforeOpening()
    {
        var root = Directory.CreateTempSubdirectory("room-reveal-");
        try
        {
            var parent = Path.Combine(root.FullName, "檔案, 測試");
            if (parent.Length < 120) parent = Path.Combine(parent, new string('a', 120 - parent.Length));
            Directory.CreateDirectory(parent);
            var opened = 0;
            var shell = new WindowsExplorerShell(item => { Assert.NotEqual((nint)0, item); opened++; return 0; });
            foreach (var length in Lengths)
            {
                var prefix = Path.Combine(parent, length + "-");
                var file = prefix + new string('b', length - prefix.Length - 4) + ".txt";
                File.WriteAllText(file, "test");
                Assert.Equal(length, file.Length);
                Assert.True(ExplorerSelection.Reveal(file, Path.Exists, shell));
                Assert.True(ExplorerSelection.Reveal("//?/" + file.Replace('\\', '/'), Path.Exists, shell));
            }
            var folder = Directory.CreateDirectory(Path.Combine(parent, new string('c', 299 - parent.Length)));
            Assert.Equal(300, folder.FullName.Length);
            Assert.True(ExplorerSelection.Reveal(folder.FullName, Path.Exists, shell));
            Assert.False(ExplorerSelection.Reveal(Path.Combine(folder.FullName, "absent"), Path.Exists, shell));
            Assert.Equal(7, opened);
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Fact]
    public void AShortShellNameMustBeTheAliasOfTheRequestedItem()
    {
        var file = @"D:\Long folder\" + new string('a', 135) + @"\" + new string('b', 134) + ".txt";
        const string alias = @"D:\LONGFO~1\AAAAAA~1\BBBBBB~1.TXT";
        var same = new FakeShell(alias) { ShortNameForTarget = @"\\?\" + alias };
        Assert.True(ExplorerSelection.Reveal(file, _ => true, same));
        Assert.Equal(file, same.ShortNameRequest);
        Assert.Equal("init parse path open release end", same.Trace);
        foreach (var name in new[] { null, @"D:\LONGFO~1\AAAAAA~1\BBBBBB~2.TXT" })
        {
            var different = new FakeShell(alias) { ShortNameForTarget = name };
            Assert.False(ExplorerSelection.Reveal(file, _ => true, different));
            Assert.DoesNotContain("open", different.Trace);
        }
        foreach (var name in new[] { @"E:\LONGFO~1\FILE.TXT", @"\\server\share\FILE.TXT" })
        {
            var outside = new FakeShell(name) { ShortNameForTarget = name };
            Assert.False(ExplorerSelection.Reveal(file, _ => true, outside));
            Assert.Null(outside.ShortNameRequest);
        }
    }

    sealed class FakeShell(string? resolved) : IExplorerShell
    {
        readonly List<string> calls = [];
        public string Trace => string.Join(' ', calls);
        public string? ParsedPath { get; private set; }
        public int InitResult { get; init; }
        public int ParseResult { get; init; }
        public int PathResult { get; init; }
        public int OpenResult { get; init; }
        public bool ThrowOnOpen { get; init; }
        public nint Item { get; init; } = 42;

        public int Initialize() { calls.Add("init"); return InitResult; }
        public int Parse(string path, out nint item)
        {
            calls.Add("parse");
            ParsedPath = path;
            item = Item;
            return ParseResult;
        }
        public int GetPath(nint item, out string? path)
        {
            Assert.Equal(Item, item);
            calls.Add("path");
            path = resolved;
            return PathResult;
        }
        public string? ShortNameForTarget { get; init; }
        public string? ShortNameRequest { get; private set; }
        public string? ShortName(string target) { ShortNameRequest = target; return ShortNameForTarget; }
        public int Open(nint item)
        {
            Assert.Equal(Item, item);
            calls.Add("open");
            if (ThrowOnOpen) throw new COMException();
            return OpenResult;
        }
        public void Release(nint item) { Assert.Equal(Item, item); calls.Add("release"); }
        public void Uninitialize() => calls.Add("end");
    }
}
