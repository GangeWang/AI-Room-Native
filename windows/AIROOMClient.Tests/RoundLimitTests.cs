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
        var prompts = new Queue<RoundLimit.Prompt>([Ask(true), Ask(false), new(true, null, null)]);
        Assert.True(await Run(prompts, panel => panel.Uncertain ? new("keep", []) : new("reduce", [1])));
        Assert.Equal(["keep", "reduce"], sent.Select(r => r.Action));
        Assert.Equal(1, Assert.Single(sent[1].Indices));
        Assert.Equal(1, starts);
        Assert.Empty(cancelled);
    }

    [Fact]
    public async Task CancelNavigationAndInvalidSelectionsNeverResume()
    {
        foreach (var reply in new RoundLimit.Selection?[] { null, new("withdraw", []), new("reduce", []),
            new("reduce", [0, 0]), new("reduce", [-1]), new("reduce", [2]) })
            Assert.False(await Run(new([Ask(false)]), _ => reply));
        Assert.False(await Run(new([Ask(true)]), _ => new("reduce", [0])));
        Assert.False(await Run(new([Ask(true)]), _ => { current = false; return new("withdraw", []); }));
        Assert.Equal(8, cancelled.Count);
        Assert.Empty(sent);
        Assert.Equal(0, starts);
    }
}
