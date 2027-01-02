using System.Text.Json;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class RoundLimitTests
{
    readonly RoundLimit client = new();
    readonly Guid number = Guid.NewGuid();
    readonly List<Guid> cancelled = [];
    readonly List<RoundLimit.Selection> sent = [];
    bool current = true;
    int starts;

    RoundLimit.Prompt Ask(bool uncertain) => new(false, number,
        new("Limit", "message", "backup", ["a", "b"], uncertain, "yes", uncertain ? "undo" : null, "cancel"));

    RoundLimit.Prompt Conflict(bool? canUseRound = true) => new(false, number,
        HostView.Read<RoundLimit.Panel>(JsonSerializer.SerializeToElement(new
        {
            title = "Which version?", message = "message", backup = "backup", choices = new[] { "conflict", "same" },
            uncertain = true, primary = "round", secondary = "proposal", cancel = "cancel", conflicted = true, canUseRound
        })));

    Task<bool> Run(Queue<RoundLimit.Prompt> prompts, Func<RoundLimit.Panel, RoundLimit.Selection?> answer) =>
        client.Run(() => current, () => Task.FromResult<RoundLimit.Prompt?>(prompts.Dequeue()),
            panel => Task.FromResult(answer(panel)), (ticket, selection) =>
            {
                Assert.Equal(number, ticket);
                sent.Add(selection);
                return Task.FromResult(true);
            },
            ticket => { cancelled.Add(ticket); return Task.CompletedTask; },
            () => { starts++; return Task.FromResult(true); });

    [Fact]
    public async Task KeepCanLeadToAnotherQuestionBeforeOneResume()
    {
        var stages = new List<RoundLimit.Stage?>();
        client.ProgressChanged += () => stages.Add(client.Progress);
        var prompts = new Queue<RoundLimit.Prompt>([Ask(true), Ask(false), new(true, null, null)]);
        Assert.True(await Run(prompts, panel => panel.Uncertain ? new("keep", []) : new("reduce", [1])));
        var checking = RoundLimit.Stage.Checking;
        var applying = RoundLimit.Stage.Applying;
        Assert.Equal(new RoundLimit.Stage?[] { checking, null, applying, null, checking, null, applying, null, checking, null }, stages);
        Assert.Equal(["keep", "reduce"], sent.Select(r => r.Action));
        Assert.Equal(1, Assert.Single(sent[1].Indices));
        Assert.Equal(1, starts);
        Assert.Empty(cancelled);
    }

    [Fact]
    public void EarlierHostWithoutConflictFlagsKeepsOriginalActions()
    {
        var panel = HostView.Read<RoundLimit.Panel>(JsonSerializer.SerializeToElement(new
        {
            title = "Limit", message = "message", backup = "backup", choices = new[] { "a" },
            uncertain = true, primary = "keep", secondary = "undo", cancel = "cancel"
        }));
        Assert.False(panel.Conflicted);
        Assert.Null(panel.CanUseRound);
        Assert.Equal("keep", panel.WholePrimary?.Action);
        Assert.Equal("withdraw", panel.WholeSecondary?.Action);
    }

    [Theory]
    [InlineData(true, "useRound")]
    [InlineData(false, "useProposal")]
    public async Task ConflictChoiceAppliesToTheGroupBeforeAnotherQuestion(bool primary, string expected)
    {
        var prompts = new Queue<RoundLimit.Prompt>([Conflict(), Ask(false), new(true, null, null)]);
        Assert.True(await Run(prompts, panel => panel.Conflicted
            ? (primary ? panel.WholePrimary : panel.WholeSecondary) : new("reduce", [0])));
        Assert.Equal([expected, "reduce"], sent.Select(r => r.Action));
        Assert.Empty(sent[0].Indices);
        Assert.Equal(0, Assert.Single(sent[1].Indices));
        Assert.Equal(1, starts);
        Assert.Empty(cancelled);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(null)]
    public async Task OnlyProposalIsAvailableWithoutCapacityForTheRound(bool? allowed)
    {
        var conflict = Conflict(allowed);
        Assert.Null(conflict.Panel!.WholePrimary);
        Assert.False(conflict.Panel.CancelOnly);
        Assert.Equal("round", conflict.Panel.PrimaryLabel);
        Assert.False(await Run(new([conflict, new(true, null, null)]), _ => new("useRound", [])));
        Assert.Equal(number, Assert.Single(cancelled));
        Assert.True(await Run(new([conflict, new(true, null, null)]), panel => panel.WholeSecondary));
        Assert.Equal("useProposal", Assert.Single(sent).Action);
        Assert.Equal(1, starts);
    }

    [Fact]
    public async Task ProtectedConflictShowsBackupAndOnlyAllowsCancellation()
    {
        // Swift omits the secondary title when the baseline cannot be replaced.
        var panel = HostView.Read<RoundLimit.Panel>(JsonSerializer.SerializeToElement(new
        {
            title = "Which version?", message = "Check the backup and file protections, then cancel and retry.",
            backup = "round-recovery/abc", choices = new[] { "conflict" }, uncertain = true,
            primary = "Use round version", cancel = "Cancel", conflicted = true, canUseRound = false
        }));
        var shown = 0;
        foreach (var action in new string?[] { null, "useRound", "useProposal", "keep", "withdraw" })
        {
            Assert.False(await Run(new([new(false, number, panel), new(true, null, null)]), visible =>
            {
                shown++;
                Assert.Contains("file protections", visible.Message);
                Assert.Equal("round-recovery/abc", visible.Backup);
                Assert.True(visible.CancelOnly);
                Assert.Empty(visible.PrimaryLabel);
                Assert.Null(visible.Secondary);
                Assert.Equal("Cancel", visible.Cancel);
                Assert.Null(visible.WholePrimary);
                Assert.Null(visible.WholeSecondary);
                return action == null ? null : new(action, []);
            }));
        }
        Assert.Equal(5, shown);
        Assert.Equal(5, cancelled.Count);
        Assert.Empty(sent);
        Assert.Equal(0, starts);
        Assert.Null(client.Progress);
        Assert.Null((panel with { CanUseRound = true }).WholePrimary);
    }

    [Fact]
    public async Task ConflictRejectsOldOrPartialAnswersAndStaleProjects()
    {
        foreach (var reply in new RoundLimit.Selection?[] { null, new("keep", []), new("withdraw", []),
            new("reduce", [0]), new("useRound", [0]), new("useProposal", [1]) })
            Assert.False(await Run(new([Conflict(), new(true, null, null)]), _ => reply));
        Assert.False(await Run(new([Ask(true)]), _ => new("useRound", [])));
        Assert.False(await Run(new([Ask(false)]), _ => new("useProposal", [])));
        var invalid = Conflict().Panel! with { Uncertain = false };
        Assert.False(await Run(new([new(false, number, invalid), new(true, null, null)]), _ => new("reduce", [0])));
        Assert.False(await Run(new([Conflict()]), panel => { current = false; return panel.WholeSecondary; }));
        Assert.Equal(10, cancelled.Count);
        Assert.Empty(sent);
        Assert.Equal(0, starts);
        Assert.Null(client.Progress);
    }

    [Fact]
    public async Task PendingReviewIsScopedToTheCurrentProjectAndCannotReenter()
    {
        Guid project = Guid.NewGuid(), displayed = project;
        var pending = new TaskCompletionSource<RoundLimit.Prompt?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var run = client.Run(() => displayed == project, () => pending.Task,
            _ => throw new InvalidOperationException(), (_, _) => throw new InvalidOperationException(),
            id => { cancelled.Add(id); return Task.CompletedTask; }, () => throw new InvalidOperationException());
        Assert.Equal(RoundLimit.Stage.Checking, client.Progress);
        Assert.False(await Run(new(), _ => null));
        Assert.Equal(RoundLimit.Stage.Checking, client.Progress);
        displayed = Guid.NewGuid();
        Assert.Null(client.Progress);
        pending.SetResult(Ask(true));
        Assert.False(await run);
        Assert.Equal(number, Assert.Single(cancelled));
        displayed = project;
        Assert.Null(client.Progress);
    }

    [Fact]
    public async Task FailedOrInterruptedApplyClearsProgressAndAllowsRetry()
    {
        Task<bool> Apply(bool fail) => client.Run(() => current, () => Task.FromResult<RoundLimit.Prompt?>(Ask(true)),
            _ => { Assert.Null(client.Progress); return Task.FromResult<RoundLimit.Selection?>(new("keep", [])); },
            (_, _) =>
            {
                Assert.Equal(RoundLimit.Stage.Applying, client.Progress);
                return fail ? Task.FromException<bool>(new InvalidOperationException()) : Task.FromResult(false);
            }, _ => throw new InvalidOperationException(), () => throw new InvalidOperationException());
        await Assert.ThrowsAsync<InvalidOperationException>(() => Apply(true));
        Assert.Null(client.Progress);
        Assert.False(await Apply(false));
        Assert.Null(client.Progress);
        Assert.True(await Run(new([new(true, null, null)]), _ => null));
        Assert.Equal(1, starts);
    }

    [Fact]
    public async Task CancelNavigationAndInvalidSelectionsNeverResume()
    {
        foreach (var reply in new RoundLimit.Selection?[] { null, new("withdraw", []), new("reduce", []),
            new("reduce", [0, 0]), new("reduce", [-1]), new("reduce", [2]) })
            Assert.False(await Run(new([Ask(false)]), _ => reply));
        Assert.False(await Run(new([Ask(true)]), _ => new("reduce", [0])));
        Assert.False(await Run(new([Ask(true)]), _ => { current = false; return new("withdraw", []); }));
        Assert.Null(client.Progress);
        Assert.Equal(8, cancelled.Count);
        Assert.Empty(sent);
        Assert.Equal(0, starts);
    }
}
