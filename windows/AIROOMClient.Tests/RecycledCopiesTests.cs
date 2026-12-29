using System.Text.Json;
using AIROOM.Desktop.Pages.Settings;
using Xunit;
using Item = AIROOM.Desktop.Pages.Settings.RecycledCopies.Item;
using Request = AIROOM.Desktop.Pages.Settings.RecycledCopies.Request;

namespace AIROOM.Client.Tests;

[Collection(nameof(ProjectWritePromptTests))]
public sealed class RecycledCopiesTests
{
    static readonly Item First = new(Guid.NewGuid(), @"C:\副本\desk", @"C:\AI Room\回收區\1", "2026-12-29T11:00:00Z", true);
    static readonly Item Second = First with { Id = Guid.NewGuid(), Location = @"C:\AI Room\回收區\2" };

    static async Task<RecycledCopies> Ready()
    {
        var copies = new RecycledCopies();
        copies.Access(true, false);
        await copies.Refresh(() => Task.FromResult<Item[]?>([First, Second]));
        Assert.Null(copies.Selected);
        copies.Select(1);
        return copies;
    }

    static Task<bool> UnexpectedSend(string _, Request __) => throw new InvalidOperationException("No decision expected");
    static Task<bool> UnexpectedDialog(Item _) => throw new InvalidOperationException("No question expected");

    [Fact]
    public async Task ManualRecoveryShowsAPathAndRequiresSeparateRemovalConfirmation()
    {
        var copies = await Ready();
        var row = Second with { CanRestore = false, ManualNotice = "Copy these files manually." };
        await copies.Refresh(() => Task.FromResult<Item[]?>([First, row]));
        copies.Select(1);
        Assert.Same(row, copies.Selected);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
        Assert.Null(await copies.Decide(true, () => true, _ => Task.FromResult(false), UnexpectedSend));
        Assert.True(await copies.Decide(true, () => true, _ => Task.FromResult(true), (name, ticket) =>
        {
            Assert.Equal("settings.recycleDelete", name);
            Assert.Equal(row.Id, ticket.Id);
            return Task.FromResult(true);
        }));
    }

    [Fact]
    public async Task ManualRecoveryRejectsConflictingOrEmptyInformation()
    {
        var row = Second with { CanRestore = false, ManualNotice = "Read the remaining copy." };
        var retained = row with { RetainedNotice = "Kept", Date = "", Path = row.Location };
        var invalid = row with { UnavailableNotice = "Offline", Date = "", Path = row.Location };
        foreach (var bad in new[] { row with { CanRestore = true }, row with { ManualNotice = "  " },
                     row with { Path = row.Location }, retained, invalid })
        {
            var copies = await Ready();
            await copies.Refresh(() => Task.FromResult<Item[]?>([First, bad]));
            Assert.Null(copies.Items);
        }
    }

    [Fact]
    public async Task AnUnverifiedEntryIsVisibleButCannotBeRestoredDeletedOrRetried()
    {
        var copies = await Ready();
        var unavailable = Second with { Path = Second.Location, CanRestore = false, Date = "",
            UnavailableNotice = "Verify this location before using it." };
        await copies.Refresh(() => Task.FromResult<Item[]?>([First, unavailable]));
        Assert.Equal(1, copies.UnavailableCount);
        Assert.Equal(0, copies.RetainedCount);
        copies.Select(1);
        Assert.Same(unavailable, copies.Selected);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
        copies.Select(0);
        Assert.True(await copies.Decide(false, () => true, _ => Task.FromResult(true), (call, request) =>
        {
            Assert.Equal("settings.recycleRestore", call);
            Assert.Equal(First.Id, request.Id);
            return Task.FromResult(true);
        }));
    }

    [Fact]
    public async Task MixedUnavailableAndActionableFieldsInvalidateTheReply()
    {
        var row = Second with { Path = Second.Location, CanRestore = false, Date = "", UnavailableNotice = "Check this item." };
        foreach (var bad in new[] { row with { RetainedNotice = "Kept" }, row with { Date = First.Date },
                     row with { CanRestore = true }, row with { UnavailableNotice = " " }, row with { SizeBytes = 1L },
                     row with { Location = First.Path } })
        {
            var copies = await Ready();
            await copies.Refresh(() => Task.FromResult<Item[]?>([First, bad]));
            Assert.Null(copies.Items);
            Assert.Null(copies.Selected);
        }
    }

    [Fact]
    public async Task AKeptSnapshotOnlyOffersOneRetryAndUsesTheDisplayedTicket()
    {
        var rows = HostView.Read<Item[]>(JsonSerializer.SerializeToElement(new[] {
            new { id = First.Id, path = First.Path, location = First.Path, date = "", canRestore = false,
                  sizeBytes = 77L, retainedNotice = "Close the file before retrying." }
        }));
        var row = Assert.Single(rows);
        Assert.True(row.IsRetained);
        Assert.Null(row.RecycledAt);
        Assert.Equal("Close the file before retrying.", row.RetainedNotice);
        var copies = await Ready();
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
        await copies.Refresh(() => Task.FromResult<Item[]?>([row, Second]));
        Assert.Equal(1, copies.RetainedCount);
        Assert.Equal(77m, copies.KnownBytes);
        copies.Select(0);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
        Assert.Null(await copies.Decide(false, () => true, _ => Task.FromResult(false), UnexpectedSend, retry: true));
        Assert.True(await copies.Decide(false, () => true, _ => Task.FromResult(true), (command, ticket) =>
        {
            Assert.Equal("settings.recycleRetry", command);
            Assert.Equal(row.Id, ticket.Id);
            Assert.Equal("id", Assert.Single(JsonSerializer.SerializeToElement(ticket, JsonSerializerOptions.Web).EnumerateObject()).Name);
            return Task.FromResult(true);
        }, retry: true));
        Assert.Equal(0, copies.RetainedCount);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
    }

    [Fact]
    public async Task MalformedRetainedItemsCannotBeTreatedAsOrdinaryTrash()
    {
        var row = First with { Location = First.Path, CanRestore = false, Date = "", RetainedNotice = "Busy" };
        foreach (var bad in new[] { row with { CanRestore = true }, row with { Date = First.Date },
                     row with { Location = First.Location }, row with { RetainedNotice = "" }, row with { RetainedNotice = null } })
        {
            var copies = await Ready();
            await copies.Refresh(() => Task.FromResult<Item[]?>([bad]));
            Assert.Null(copies.Items);
            Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend, retry: true));
        }
    }

    [Theory]
    [InlineData(false, "大小未知", "總大小未知")]
    [InlineData(true, "Size unknown", "Total size unknown")]
    public async Task AnUnreadableSizeIsNotAnEmptyCopy(bool english, string unknown, string total)
    {
        bool previous = Desktop.T.English;
        try
        {
            Desktop.T.English = english;
            var row = HostView.Read<Item>(JsonSerializer.SerializeToElement(new
            {
                id = First.Id, path = First.Path, location = First.Location, date = First.Date,
                canRestore = true, sizeBytes = (long?)null
            }));
            var copies = await Ready();
            await copies.Refresh(() => Task.FromResult<Item[]?>([row]));
            Assert.True(copies.HasUnknown);
            Assert.Equal(unknown, row.Size);
            Assert.Equal(total, copies.Usage);
            Assert.False(copies.Warn);
            Assert.Equal("0 B", (row with { SizeBytes = 0 }).Size);
            Assert.Equal("1 KiB", (row with { SizeBytes = 1024 }).Size);
            Assert.Equal("1 MiB", (row with { SizeBytes = 1048576 }).Size);
            Assert.Equal("1 GiB", (row with { SizeBytes = 1L << 30 }).Size);
        }
        finally { Desktop.T.English = previous; }
    }

    [Theory]
    [InlineData(1073741822L, 1L, false)]
    [InlineData(1073741823L, 1L, true)]
    [InlineData(long.MaxValue, long.MaxValue, true)]
    public async Task WarningSumsKnownCopiesWithoutOverflowOrSelectingOne(long first, long second, bool warn)
    {
        var rows = HostView.Read<Item[]>(JsonSerializer.SerializeToElement(new[] {
            First with { SizeBytes = first }, Second with { SizeBytes = second, CanRestore = false },
            First with { Id = Guid.NewGuid() }
        }, JsonSerializerOptions.Web));
        var copies = await Ready();
        await copies.Refresh(() => Task.FromResult<Item[]?>(rows));
        Assert.Equal((decimal)first + second, copies.KnownBytes);
        Assert.True(copies.HasUnknown);
        Assert.Equal(warn, copies.Warn);
        Assert.Null(copies.Selected);
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
        copies.Access(false, false);
        Assert.False(copies.Warn);
        Assert.False(copies.HasUnknown);
        Assert.Equal(0m, copies.KnownBytes);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task OccupiedOriginalRequiresANewSelectionAndNeverTriggersOverwrite(bool leave)
    {
        var copies = await Ready();
        int requests = 0, questions = 0;
        var result = await copies.Decide(false, () => true, _ => Task.FromResult(true), (call, ticket) =>
        {
            requests++;
            Assert.Equal("settings.recycleRestore", call);
            Assert.Equal(Second.Id, ticket.Id);
            if (leave) copies.Access(false, false);
            throw new HostException("recycleOccupied", "same name");
        }, item =>
        {
            questions++;
            Assert.Same(Second, item);
            Assert.Null(copies.Items);
            Assert.True(copies.Busy);
            return Task.CompletedTask;
        });
        Assert.False(result);
        Assert.Equal(1, requests);
        Assert.Equal(leave ? 0 : 1, questions);
        Assert.Null(copies.Items);
        Assert.Null(copies.Selected);
        copies.Access(true, false);
        await copies.Refresh(() => Task.FromResult<Item[]?>([Second with { Id = Guid.NewGuid() }]));
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
    }

    [Theory]
    [InlineData(false, "recycleChanged")]
    [InlineData(true, "recycleOccupied")]
    public async Task AStaleTicketOrFailedDeletionReportsTheActualHostError(bool delete, string code)
    {
        var copies = await Ready();
        var error = await Assert.ThrowsAsync<HostException>(() => copies.Decide(delete, () => true, _ => Task.FromResult(true),
            (_, _) => throw new HostException(code, "expired"), _ => throw new InvalidOperationException("Not a restore collision.")));
        Assert.Equal(code, error.Code);
        Assert.False(copies.Busy);
        Assert.Null(copies.Items);
    }

    [Theory]
    [InlineData(false, "settings.recycleRestore")]
    [InlineData(true, "settings.recycleDelete")]
    public async Task OnlyTheSelectedTicketIsSentAfterConfirmation(bool delete, string command)
    {
        var copies = await Ready();
        int confirmations = 0, calls = 0;
        var done = await copies.Decide(delete, () => true, item =>
        {
            confirmations++;
            Assert.Same(Second, item);
            return Task.FromResult(true);
        }, (call, ticket) =>
        {
            calls++;
            Assert.Equal(1, confirmations);
            Assert.Equal(command, call);
            var parameters = JsonSerializer.SerializeToElement(ticket, JsonSerializerOptions.Web);
            Assert.Equal("id", Assert.Single(parameters.EnumerateObject()).Name);
            Assert.Equal(Second.Id, parameters.GetProperty("id").GetGuid());
            return Task.FromResult(true);
        });
        Assert.True(done);
        Assert.Equal(1, calls);
        Assert.Null(copies.Items);
        Assert.Null(copies.Selected);
        Assert.Null(await copies.Decide(delete, () => true, UnexpectedDialog, UnexpectedSend));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ClosingCancellingOrLosingPermissionInvalidatesTheDialog(bool delete)
    {
        var copies = await Ready();
        Assert.Null(await copies.Decide(delete, () => false, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(delete, () => true, _ => Task.FromResult(false), UnexpectedSend));
        var current = true;
        Assert.Null(await copies.Decide(delete, () => current, _ =>
        {
            current = false;
            return Task.FromResult(true);
        }, UnexpectedSend));
        Assert.Null(await copies.Decide(delete, () => true, _ =>
        {
            copies.Select(0);
            copies.Select(1);
            return Task.FromResult(true);
        }, UnexpectedSend));
        Assert.Null(await copies.Decide(delete, () => true, _ =>
        {
            copies.Access(true, true);
            copies.Access(true, false);
            return Task.FromResult(true);
        }, UnexpectedSend));
        Assert.Null(copies.Items);
        Assert.False(copies.Busy);
    }

    [Fact]
    public async Task WireDatesAndPathsAreReadableButAResidualCanOnlyBeDeleted()
    {
        var rows = HostView.Read<Item[]>(JsonSerializer.SerializeToElement(new[] {
            new { id = First.Id, path = First.Path, location = First.Location, date = "2026-12-29T11:01:02.123Z", canRestore = false }
        }));
        var item = Assert.Single(rows);
        Assert.Equal(First.Path, item.Path);
        Assert.Equal(First.Location, item.Location);
        Assert.Equal(new DateTimeOffset(2026, 12, 29, 11, 1, 2, 123, TimeSpan.Zero), item.RecycledAt);
        var copies = await Ready();
        await copies.Refresh(() => Task.FromResult<Item[]?>(rows));
        Assert.Null(copies.Selected);
        copies.Select(0);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
        Assert.Null(await copies.Decide(true, () => true, _ => Task.FromResult(false), UnexpectedSend));
        Assert.False(await copies.Decide(true, () => true, _ => Task.FromResult(true), (command, ticket) =>
        {
            Assert.Equal("settings.recycleDelete", command);
            Assert.Equal(item.Id, ticket.Id);
            return Task.FromResult(false);
        }));
        // An error may be a lost reply. A second attempt needs a new list and selection.
        Assert.Null(copies.Items);
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
    }

    [Fact]
    public async Task RefuseInvalidListsAndNeverFallBackToThePreviousChoice()
    {
        IEnumerable<Item[]?> invalid = [null, [null!], [First, First], [First with { Id = Guid.Empty }],
            [First with { Location = "" }], [First with { Path = "" }], [First with { Date = "unknown" }],
            [First with { SizeBytes = -1 }]];
        foreach (var rows in invalid)
        {
            var copies = await Ready();
            await copies.Refresh(() => Task.FromResult(rows));
            Assert.Null(copies.Items);
            copies.Select(0);
            Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
        }
    }

    [Fact]
    public async Task LateListAfterAStateChangeCannotReenableAnAction()
    {
        var copies = await Ready();
        var answer = new TaskCompletionSource<Item[]?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var read = copies.Refresh(() => answer.Task);
        Assert.True(copies.Busy);
        Assert.Null(copies.Selected);
        await copies.Refresh(() => throw new InvalidOperationException("Already reading"));
        copies.Access(false, false);
        Assert.False(copies.Available);
        copies.Access(true, false);
        answer.SetResult([First]);
        await read;
        Assert.Null(copies.Items);
        Assert.False(copies.Busy);
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(true, true)]
    public async Task WorkingOrWaitingForRestoreClearsTheListAndBlocksRefresh(bool canRestore, bool hasQuestion)
    {
        var copies = await Ready();
        copies.Access(canRestore, hasQuestion);
        Assert.False(copies.Available);
        Assert.Null(copies.Items);
        Assert.Null(copies.Selected);
        await copies.Refresh(() => throw new InvalidOperationException("The page is unavailable"));
        Assert.Null(await copies.Decide(true, () => true, UnexpectedDialog, UnexpectedSend));
        copies.Access(true, false);
        await copies.Refresh(() => Task.FromResult<Item[]?>([]));
        Assert.NotNull(copies.Items);
        Assert.Empty(copies.Items);
        copies.Select(0);
        Assert.Null(copies.Selected);
    }

    [Fact]
    public async Task NoSecondActionDuringAConfirmationOrWhileWaitingForTheHost()
    {
        var copies = await Ready();
        var answer = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var first = copies.Decide(true, () => true, _ => answer.Task, UnexpectedSend);
        Assert.True(copies.Busy);
        Assert.Null(await copies.Decide(false, () => true, UnexpectedDialog, UnexpectedSend));
        await copies.Refresh(() => throw new InvalidOperationException("A confirmation is open"));
        answer.SetResult(false);
        Assert.Null(await first);
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var second = copies.Decide(false, () => true, _ => Task.FromResult(true), (_, _) => reply.Task);
        Assert.Null(copies.Items);
        Assert.True(copies.Busy);
        await copies.Refresh(() => throw new InvalidOperationException("The host has not replied"));
        reply.SetResult(true);
        Assert.True(await second);
        Assert.False(copies.Busy);
    }
}
