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
