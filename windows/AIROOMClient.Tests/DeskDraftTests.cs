using AIROOM.Desktop.Pages;
using Xunit;

namespace AIROOM.Client.Tests;

/// <summary>The desk's typed text against what the host says about it.</summary>
public class DeskDraftTests
{
    static readonly Guid Topic = Guid.NewGuid(), Other = Guid.NewGuid(), Message = Guid.NewGuid();
    static DeskDraft.Known Host(string text, int edit, Guid? after = null) => new(text, edit, after);

    static DeskDraft Open(string text = "", int edit = 0)
    {
        var draft = new DeskDraft();
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Topic, Host(text, edit)));
        return draft;
    }

    [Fact]
    public void ACombinedCharacterAndAnEmojiEachUseOnePlaceInTheDraft()
    {
        var full = new string('字', 29_997) + "\r\ne\u0301👩🏽‍💻";
        Assert.True(DeskDraft.Fits(full, 30_000));
        Assert.False(DeskDraft.Fits(full + "尾", 30_000));
    }

    [Fact]
    public void TheFirstWordsComeFromTheHostAndCountingGoesOn()
    {
        var draft = Open("寫到一半", 7);
        Assert.Equal("寫到一半", draft.Text);
        Assert.Equal(8, draft.Type("寫到一半了"));
    }

    [Fact]
    public void AnEchoOfOlderTypingIsNotShown()
    {
        var draft = Open();
        draft.Type("一");
        draft.Type("一二");
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("一", 1)));
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("一二", 2)));
        Assert.Equal("一二", draft.Text);
    }

    [Fact]
    public void AMessageThatWentOutEmptiesTheEditor()
    {
        var draft = Open();
        draft.Type("送出");
        draft.Sent();
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("", 1, Message)));
        Assert.Equal(2, draft.Type("下"));
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("下", 2, Message)));
    }

    [Fact]
    public void AnotherTopicBringsItsOwnWordsEvenWhenTheyAreTheSame()
    {
        var draft = Open();
        draft.Type("一樣");
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Other, Host("一樣", 1)));
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Topic, Host("從備份來的", 1)));
        Assert.Equal("從備份來的", draft.Text);
    }

    [Fact]
    public void AfterTheHostWasRestartedItIsToldAgain()
    {
        var draft = Open();
        draft.Type("還沒存");
        draft.CutOff();
        Assert.Equal(DeskDraft.Step.SendAgain, draft.Hear(Topic, Host("還", 0)));
        Assert.Equal(2, draft.Type(draft.Text));
        // Lines that were on the way still carry the old count.
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("還", 0)));
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("還沒存", 2)));
        Assert.Equal("還沒存", draft.Text);
    }

    [Fact]
    public void WhatWasSentJustBeforeTheHostEndedDoesNotComeBack()
    {
        var draft = Open();
        draft.Type("送出去了");
        draft.CutOff();
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Topic, Host("", 0, Message)));
        Assert.Equal("", draft.Text);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void TextTypedAfterSubmissionIsKeptEvenWhenTheMessageEchoNeverCame(bool failed)
    {
        var draft = Open();
        draft.Type("這是第一筆");
        draft.Sent();
        draft.Type("這是第二筆");
        if (failed) draft.Refused();
        draft.CutOff();
        Assert.Equal(DeskDraft.Step.SendAgain, draft.Hear(Topic, Host("", 0, Message)));
        Assert.Equal("這是第二筆", draft.Text);
        var edit = draft.Type(draft.Text);
        Assert.Equal(DeskDraft.Step.Nothing, draft.Hear(Topic, Host("這是第二筆", edit, Message)));
    }

    [Fact]
    public void APostSubmissionEditDoesNotLeakIntoAnotherTopic()
    {
        var draft = Open();
        draft.Type("這是第一筆");
        draft.Sent();
        draft.Type("這是第二筆");
        draft.CutOff();
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Other, Host("另一個話題", 0, Message)));
        Assert.Equal("另一個話題", draft.Text);
    }

    [Fact]
    public void AfterARefusedChangeTheHostIsHeardAgain()
    {
        var draft = Open("原本", 3);
        draft.Type("沒收下");
        draft.Refused();
        Assert.Equal(DeskDraft.Step.Replace, draft.Hear(Topic, Host("恢復的", 3)));
    }
}
