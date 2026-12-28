using AIROOM.Desktop.Controls;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class RoundtableDraftsTests
{
    readonly RoundtableDrafts drafts = new();
    readonly Guid topic = Guid.NewGuid();

    [Fact]
    public void TypingDuringTheSendCannotSendTwiceOrBeLostToTheReply()
    {
        drafts.Type(topic, "第一句");
        var sent = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        drafts.Type(topic, "第二句 🍵");
        Assert.False(drafts.CanSend(topic));
        Assert.Null(drafts.Begin(topic));
        Assert.Equal("第一句", sent.Text);
        Assert.False(drafts.Finish(sent, accepted: true));
        Assert.Equal("第二句 🍵", drafts.Text(topic));
        Assert.True(drafts.CanSend(topic));
    }

    [Fact]
    public void EditingBackToTheSameTextStillCreatesANewDraft()
    {
        drafts.Type(topic, "照原案");
        var sent = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        drafts.Type(topic, "");
        drafts.Type(topic, sent.Text);
        Assert.False(drafts.Finish(sent, accepted: true));
        Assert.Equal("照原案", drafts.Text(topic));
        Assert.True(drafts.CanSend(topic));
    }

    [Fact]
    public void ARefusalAllowsOneRetryAndAnOldAcknowledgementCannotFinishIt()
    {
        drafts.Type(topic, "兩天內");
        var first = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        Assert.False(drafts.Finish(first, accepted: false));
        Assert.Equal("兩天內", drafts.Text(topic));
        var retry = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        Assert.False(drafts.Finish(first, accepted: true));
        Assert.False(drafts.CanSend(topic));
        Assert.Equal("兩天內", retry.Text);
        Assert.True(drafts.Finish(retry, accepted: true));
        Assert.Empty(drafts.Text(topic));
        Assert.False(drafts.CanSend(topic));
    }

    [Fact]
    public void TheReplyOnlyClearsItsOwnUneditedTopic()
    {
        var other = Guid.NewGuid();
        drafts.Type(topic, "甲");
        var first = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        drafts.Type(other, "乙");
        Assert.True(drafts.CanSend(other));
        Assert.False(drafts.CanSend(topic));
        Assert.Equal("甲", drafts.Text(topic));
        Assert.True(drafts.Finish(first, accepted: true));
        Assert.Equal("乙", drafts.Text(other));
        Assert.Empty(drafts.Text(topic));
    }

    [Fact]
    public void RejectionKeepsTheMostRecentDraftIncludingWhitespace()
    {
        drafts.Type(topic, "will be rejected");
        var sent = Assert.IsType<RoundtableDrafts.Pending>(drafts.Begin(topic));
        drafts.Type(topic, "   ");
        Assert.False(drafts.Finish(sent, accepted: false));
        Assert.Equal("   ", drafts.Text(topic));
        Assert.False(drafts.CanSend(topic));
        Assert.Null(drafts.Begin(topic));
    }
}
