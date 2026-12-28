using System.Text.Json;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class PlanRequestTests
{
    const string Original = "  保留照片 🍵\r\n換一行\ne\u0301  ";
    readonly PlanRequest request = new();
    readonly ProjectDraftBook drafts = new();
    readonly PlanRequest.Target plan = new(Guid.NewGuid(), 2, 3, 4, Original);
    readonly PlanRequest.Input original;

    public PlanRequestTests()
    {
        request.Show(plan);
        original = new(plan, drafts.Open(plan.Project, "opinion"), Writable: true, Composing: false);
    }

    static Task<bool> Unexpected(PlanRequest.Submission _) => throw new InvalidOperationException("Unexpected submission");
    static void Refresh() { }

    [Theory]
    [InlineData(" ")]
    [InlineData("\t\r\n")]
    [InlineData("　")]
    [InlineData("另有修改")]
    [InlineData(Original)]
    public async Task EvenWhitespaceOrTheSameRequestProtectsTheDraft(string text)
    {
        var edit = drafts.Remember(plan.Project, "opinion", text);
        var input = original with { Draft = edit };
        Assert.Null(request.Offer(input));
        Assert.False(await request.Send(input, true, Unexpected, Refresh));
        Assert.True(drafts.IsCurrent(edit));
        Assert.Equal(text, drafts.Open(plan.Project, "opinion").Text);
    }

    [Fact]
    public async Task NeverOfferOrSubmitAgainstStaleOrBlockedInput()
    {
        PlanRequest.Input[] changes =
        [
            original with { Current = null },
            original with { Draft = null },
            original with { Draft = drafts.Open(Guid.NewGuid(), "opinion") },
            original with { Current = plan with { Project = Guid.NewGuid() } },
            original with { Current = plan with { Pending = Original.Trim() } },
            original with { Current = plan with { Segment = 3 } },
            original with { Current = plan with { Version = 4 } },
            original with { Current = plan with { Calls = 5 } },
            original with { Writable = false },
            original with { Composing = true }
        ];
        foreach (var input in changes)
        {
            Assert.False(request.Ready(input));
            Assert.Null(request.Offer(input));
            Assert.False(await request.Send(input, true, Unexpected, Refresh));
            Assert.False(await request.Send(input, false, Unexpected, Refresh));
        }
        request.Show(null);
        Assert.False(await request.Send(original, true, Unexpected, Refresh));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    public async Task OldPlansHaveNoRetryButAllowANewRequest(string? pending)
    {
        var previous = plan with { Pending = pending };
        request.Show(previous);
        var input = original with { Current = previous };
        Assert.Null(request.Offer(input));
        Assert.False(await request.Send(input, true, Unexpected, Refresh));
        Assert.True(request.Ready(input));
    }

    [Fact]
    public async Task RetrySendsOnlyTheOriginalAndProjectOnceIncludingBeforeTheNextObservation()
    {
        Assert.Equal(Original, request.Offer(original));
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var sent = request.Send(original, true, call =>
        {
            var wire = JsonSerializer.SerializeToElement(call, JsonSerializerOptions.Web);
            Assert.Equal(2, wire.EnumerateObject().Count());
            Assert.Equal(plan.Project, wire.GetProperty("project").GetGuid());
            Assert.Equal(Original, wire.GetProperty("note").GetString());
            return reply.Task;
        }, Refresh);
        Assert.Null(request.Offer(original));
        Assert.False(await request.Send(original, true, Unexpected, Refresh));
        Assert.False(await request.Send(original, false, Unexpected, Refresh));
        reply.SetResult(true);
        Assert.True(await sent);
        request.Show(plan with { });
        Assert.False(await request.Send(original, true, Unexpected, Refresh));
        request.Show(null);
        request.Show(plan);
        Assert.True(request.Ready(original));
    }

    [Fact]
    public async Task AReplyForAnOldCardDoesNotDisableAReplacement()
    {
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var sent = request.Send(original, true, _ => reply.Task, Refresh);
        var next = plan with { Project = Guid.NewGuid() };
        request.Show(next);
        var different = new PlanRequest.Input(next, drafts.Open(next.Project, "opinion"), true, false);
        Assert.Null(request.Offer(different));
        reply.SetResult(true);
        Assert.True(await sent);
        Assert.Equal(Original, request.Offer(different));
    }

    [Fact]
    public async Task TheHostSeesTheEntireDraftAndARefusalCanBeCorrected()
    {
        var longText = new string('茶', 4000) + "🍵";
        var edit = drafts.Remember(plan.Project, "opinion", longText);
        var input = original with { Draft = edit };
        Assert.False(await request.Send(input, false, call =>
        {
            Assert.Equal(longText, call.Note);
            return Task.FromResult(false);
        }, Refresh));
        Assert.True(drafts.IsCurrent(edit));
        Assert.True(request.Ready(input));
        var changed = drafts.Remember(plan.Project, "opinion", "改好了\r\n🍵");
        Assert.True(await request.Send(input with { Draft = changed }, false, call =>
        {
            Assert.Equal("改好了\n🍵", call.Note);
            drafts.Remember(plan.Project, "opinion", changed.Text);
            return Task.FromResult(true);
        }, Refresh));
        Assert.False(drafts.Acknowledge(changed));
        Assert.Equal(changed.Text, drafts.Open(plan.Project, "opinion").Text);
    }
}
