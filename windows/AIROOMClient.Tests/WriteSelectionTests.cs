using AIROOM.Desktop.Controls;
using System.Text.Json;
using Xunit;
using Reply = AIROOM.Desktop.Controls.WriteSelection.Reply;

namespace AIROOM.Client.Tests;

public sealed class WriteSelectionTests
{
    static WriteSelection Question() => new(Guid.NewGuid(), [new("old.txt", "Hard links")], [new("keep.txt", "modified")]);

    [Fact]
    public void ConfirmationShowsNativePathsWithoutRewritingWirePathsOrReasons()
    {
        var question = new WriteSelection(Guid.NewGuid(),
            [new("C:/docs/old.txt", "File/folder"), new("//server/share/a.txt", "Other")],
            [new("folder/change.txt", "modified")]);
        Assert.Equal("C:\\docs\\old.txt\nFile/folder\n\n\\\\server\\share\\a.txt\nOther", question.KeptText);
        Assert.Equal(@"modified　folder\change.txt", question.RemainingText(file => file.Kind));
        Assert.Equal("C:/docs/old.txt", question.Kept[0].Path);
        Assert.Equal("folder/change.txt", question.Remaining[0].Path);
    }

    [Fact]
    public void ReadTheTwoHostRepliesWithoutTreatingAQuestionAsSuccess()
    {
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        var first = JsonSerializer.Deserialize<Reply>("""
            {"applied":false,"question":{"number":"12345678-1234-1234-1234-123456789abc",
             "kept":[{"path":"old.txt","reason":"Hard links"}],"remaining":[{"path":"keep.txt","kind":"modified"}]}}
            """, options);
        Assert.False(first!.Applied);
        Assert.Equal("old.txt", first.Question!.Kept.Single().Path);
        Assert.Equal("modified", first.Question.Remaining.Single().Kind);
        var final = JsonSerializer.Deserialize<Reply>("""{"applied":true,"notice":"done"}""", options);
        Assert.True(final!.Applied);
        Assert.Null(final.Question);
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public async Task OnlyExplicitConsentOnTheSamePageCanReturnTheTicket(bool accept, bool stay)
    {
        var prompt = Question();
        List<Guid?> calls = [];
        bool current = true;
        Task<Reply?> Write(Guid? ticket)
        {
            calls.Add(ticket);
            return Task.FromResult<Reply?>(ticket is null ? new(false, null, prompt) : new(true, "done", null));
        }
        var result = await WriteSelection.Run(() => current, Write, question =>
        {
            Assert.Same(prompt, question);
            current = stay;
            return Task.FromResult(accept);
        });
        Assert.Null(calls[0]);
        if (accept && stay)
        {
            Assert.Equal(2, calls.Count);
            Assert.Equal(prompt.Number, calls[1]);
            Assert.Equal("done", result?.Notice);
        }
        else
        {
            Assert.Single(calls);
            Assert.Null(result);
        }
    }

    [Fact]
    public async Task AFailedWriteOrAnotherQuestionCannotClearTheDraft()
    {
        foreach (var reply in new Reply?[] { null, new(false, null, Question()), new(false, null, null), new(true, null, Question()) })
        {
            int shown = 0;
            var result = await WriteSelection.Run(() => true,
                ticket => Task.FromResult(ticket == null ? new Reply(false, null, Question()) : reply),
                _ => { shown++; return Task.FromResult(true); });
            Assert.Null(result);
            Assert.Equal(1, shown);
        }
    }

    [Fact]
    public async Task NoQuestionOrWriteAfterNavigation()
    {
        bool current = true;
        int calls = 0;
        Task<Reply?> Write(Guid? ticket)
        {
            current = false;
            calls++;
            return Task.FromResult<Reply?>(new(false, null, Question()));
        }
        for (int i = 0; i < 2; i++)
            Assert.Null(await WriteSelection.Run(() => current, Write, _ => throw new InvalidOperationException()));
        Assert.Equal(1, calls);
    }

    [Fact]
    public async Task AnIncompletePromptCannotBeConfirmed()
    {
        foreach (var prompt in new[] { Question() with { Number = Guid.Empty }, Question() with { Kept = [] },
            Question() with { Kept = [new("old", "")] }, Question() with { Remaining = [new("keep", "unknown")] } })
        {
            Assert.Null(await WriteSelection.Run(() => true, _ => Task.FromResult<Reply?>(new(false, null, prompt)),
                _ => throw new InvalidOperationException()));
        }
    }

    [Fact]
    public async Task AnOrdinaryWriteDoesNotAskOrRunTwice()
    {
        int calls = 0;
        var result = await WriteSelection.Run(() => true,
            _ => { calls++; return Task.FromResult<Reply?>(new(true, null, null)); },
            _ => throw new InvalidOperationException());
        Assert.NotNull(result);
        Assert.Equal(1, calls);
    }
}
