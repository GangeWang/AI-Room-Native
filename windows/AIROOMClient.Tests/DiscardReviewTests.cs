using AIROOM.Desktop.Controls;
using Xunit;
using Reply = AIROOM.Desktop.Controls.DiscardReview.Reply;

namespace AIROOM.Client.Tests;

public sealed class DiscardReviewTests
{
    [Theory]
    [InlineData(false, true, false)]
    [InlineData(true, false, false)]
    [InlineData(true, true, true)]
    public async Task OnlyAConfirmedCurrentQuestionCanRemoveTheCopy(bool confirm, bool stay, bool erase)
    {
        var request = new DiscardReview(Guid.NewGuid(), @"Cannot recycle C:\to Trash\work");
        var current = true;
        var calls = new List<(Guid?, bool?)>();
        var result = await DiscardReview.Run(() => current, (number, approved) =>
        {
            calls.Add((number, approved));
            return Task.FromResult<Reply?>(new(approved == true, null, number is null ? request : null));
        }, question =>
        {
            Assert.Contains(request.Message, question.Warning);
            Assert.True(question.Warning.Contains("無法還原") || question.Warning.Contains("cannot be undone"));
            current = stay;
            return Task.FromResult(confirm);
        });
        Assert.Equal(2, calls.Count);
        Assert.Equal((null as Guid?, null as bool?), calls[0]);
        Assert.Equal(request.Number, calls[1].Item1);
        Assert.Equal(erase, calls[1].Item2);
        Assert.Equal(erase, result is { Discarded: true });
    }

    [Fact]
    public async Task SuccessMissingReplyOrInvalidTicketNeverPromptsForDeletion()
    {
        foreach (var first in new Reply?[] { null, new(true, "done", null), new(false, null, null),
                     new(false, null, new(Guid.Empty, "reason")), new(false, null, new(Guid.NewGuid(), "")) })
        {
            int calls = 0;
            var result = await DiscardReview.Run(() => true, (_, _) => { calls++; return Task.FromResult(first); },
                _ => throw new InvalidOperationException("No irreversible action was offered"));
            Assert.Equal(1, calls);
            Assert.Equal(first?.Discarded == true, result != null);
        }
    }
}
