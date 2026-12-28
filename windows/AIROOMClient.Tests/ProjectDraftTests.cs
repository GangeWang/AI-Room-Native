using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class ProjectDraftTests
{
    readonly Guid first = Guid.NewGuid(), second = Guid.NewGuid();
    readonly ProjectDraftBook book = new();

    [Fact]
    public void AReplyFromThePreviousProjectCannotClearTheCurrentOne()
    {
        var sent = book.Remember(first, "note", "already sent");
        book.Remember(second, "note", "another project");
        Assert.True(book.Acknowledge(sent));
        Assert.Equal("", book.Open(first, "note").Text);
        Assert.Equal("another project", book.Open(second, "note").Text);
    }

    [Theory]
    [InlineData("還在補充")]
    [InlineData("第一版")]
    public void TypingEvenTheSameWordsAgainIsANewEdit(string next)
    {
        var sent = book.Remember(first, "opinion", "第一版");
        book.Remember(first, "opinion", "");
        book.Remember(first, "opinion", next);
        Assert.False(book.Acknowledge(sent));
        Assert.Equal(next, book.Open(first, "opinion").Text);
    }

    [Fact]
    public void ReturningThroughANewPageRetainsTheDraftAndIgnoresAnOldResponse()
    {
        var old = book.Remember(first, "room", "草稿");
        var reopened = book.Open(first, "room");
        Assert.False(book.Acknowledge(old));
        Assert.Equal("草稿", reopened.Text);
        Assert.True(book.Acknowledge(reopened));
        Assert.False(book.Acknowledge(reopened));
    }

    [Fact]
    public void ARejectedOrUnrelatedOpinionStaysAvailable()
    {
        book.Remember(first, "opinion", "請改最後一句");
        var unrelated = book.Remember(first, "note", "這次先不改");
        Assert.True(book.Acknowledge(unrelated));
        Assert.Equal("請改最後一句", book.Open(first, "opinion").Text);
    }
}
