using AIROOM.Desktop.Pages.Projects;
using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class RoundReopeningTests
{
    readonly RoundReopening review = new();
    readonly Guid id = Guid.NewGuid();
    readonly List<RoundReopening.Answer?> replies = [];
    readonly List<Guid> cancelled = [];
    bool current = true;
    int questions;

    Task<bool> Run(RoundReopening.Check? check, RoundReopening.Choice choice = RoundReopening.Choice.Cancel,
        Action? whileAsking = null) =>
        review.Run(() => current, () => Task.FromResult(check), message =>
        {
            Assert.Equal("sample.txt", message);
            questions++;
            whileAsking?.Invoke();
            return Task.FromResult(choice);
        }, answer =>
        {
            replies.Add(answer);
            return Task.FromResult(true);
        }, number =>
        {
            cancelled.Add(number);
            return Task.CompletedTask;
        });

    [Fact]
    public async Task OnlyAnExplicitReadyReplyCanContinueWithoutAnAnswer()
    {
        var ready = JsonSerializer.Deserialize<RoundReopening.Check>("""{"ready":true}""", new JsonSerializerOptions(JsonSerializerDefaults.Web));
        Assert.True(await Run(ready));
        Assert.Null(Assert.Single(replies));
        Assert.False(await Run(null));
        Assert.False(await Run(new(false, null, null)));
        Assert.False(await Run(new(true, id, "sample.txt")));
        Assert.False(await Run(new(false, Guid.Empty, "sample.txt")));
        Assert.False(await Run(new(false, id, " ")));
        Assert.Equal(0, questions);
        Assert.Single(replies);
        Assert.Equal(id, Assert.Single(cancelled));
    }

    [Theory]
    [InlineData(true, "repeatTasks")]
    [InlineData(false, "useCurrentFolder")]
    public async Task SendsTheChoiceWithTheSameTicketExactlyOnce(bool repeat, string value)
    {
        var check = new RoundReopening.Check(false, id, "sample.txt");
        Assert.True(await Run(check, repeat ? RoundReopening.Choice.RepeatTasks : RoundReopening.Choice.UseCurrentFolder));
        Assert.Equal(new RoundReopening.Answer(id, value), Assert.Single(replies));
        Assert.Empty(cancelled);
        Assert.Equal(1, questions);
    }

    [Fact]
    public async Task CancellationAndNavigationDoNotSubmitTheDraft()
    {
        var check = new RoundReopening.Check(false, id, "sample.txt");
        Assert.False(await Run(check));
        Assert.False(await Run(check, RoundReopening.Choice.RepeatTasks, () => current = false));
        Assert.False(await Run(check));
        Assert.Equal(2, questions);
        Assert.Equal(new[] { id, id }, cancelled);
        Assert.Empty(replies);
    }

    [Fact]
    public async Task ASecondClickCannotReplaceAnOpenQuestion()
    {
        var check = new RoundReopening.Check(false, id, "sample.txt");
        Task<bool>? nested = null;
        Assert.True(await Run(check, RoundReopening.Choice.UseCurrentFolder, () => nested = Run(check)));
        Assert.False(await nested!);
        Assert.Equal(1, questions);
        Assert.Single(replies);
    }
}
