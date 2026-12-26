using AIROOM.Desktop.Pages.Live;
using Xunit;
using static AIROOM.Desktop.Pages.Live.LiveDraft.Source;

namespace AIROOM.Client.Tests;

public sealed class LiveDraftTests
{
    readonly LiveDraft draft = new();

    public LiveDraftTests() => draft.Bind(Guid.NewGuid());

    [Fact]
    public void ADeclinedCutInDoesNotSendOrEraseTheViewerComment()
    {
        draft.Type(Host, "我的插話");
        draft.Type(Viewer, "我的留言");
        draft.Rename("觀眾");
        var host = Assert.IsType<LiveDraft.Submission>(draft.Begin(Host));
        Assert.Null(draft.Begin(Host));
        Assert.Equal("", host.Name);
        var viewer = Assert.IsType<LiveDraft.Submission>(draft.Begin(Viewer));
        draft.End(host, false);
        Assert.Equal("我的插話", draft.Text(Host));
        Assert.Equal("我的留言", draft.Text(Viewer));
        Assert.Equal("觀眾", viewer.Name);
        draft.End(viewer, true);
        Assert.Equal("", draft.Text(Viewer));
        Assert.Equal("觀眾", draft.Name);
    }

    [Fact]
    public void AReplyAfterSwitchingPagesOnlyAcknowledgesTheSameEdit()
    {
        draft.Type(Host, "原稿");
        var old = draft.Begin(Host)!;
        draft.Bind(old.Run);
        Assert.Null(draft.Begin(Host));
        draft.Type(Host, "新的");
        draft.Type(Host, old.Text);
        draft.End(old, true);
        Assert.Equal("原稿", draft.Text(Host));
        var next = draft.Begin(Host)!;
        draft.End(old, true);
        Assert.Null(draft.Begin(Host));
        draft.End(next, true);
        Assert.Empty(draft.Text(Host));
    }

    [Fact]
    public void AnOldShowCannotPopulateTheNextOrTakeItsReply()
    {
        draft.Rename("小魚");
        draft.Type(Host, "主持");
        draft.Type(Viewer, "舊場");
        var obsolete = draft.Begin(Viewer)!;
        draft.Bind(Guid.NewGuid());
        Assert.Empty(draft.Name);
        Assert.Empty(draft.Text(Host));
        Assert.Empty(draft.Text(Viewer));
        draft.Type(Viewer, "新場");
        draft.End(obsolete, true);
        Assert.Equal("新場", draft.Text(Viewer));
        Assert.True(draft.CanSend(Viewer));
    }

    [Fact]
    public void CountGraphemesAfterTrimmingExactlyAsTheHostDoes()
    {
        draft.Type(Host, "  \r\n");
        Assert.False(draft.CanSend(Host));
        draft.Type(Host, new string('茶', 2000));
        Assert.True(draft.CanSend(Host));
        draft.Type(Host, draft.Text(Host) + "!");
        Assert.False(draft.CanSend(Host));
        draft.Rename(new string('名', 32));
        draft.Type(Viewer, " " + string.Concat(Enumerable.Repeat("👩‍💻", 500)) + " ");
        Assert.True(draft.CanSend(Viewer));
        draft.Rename(new string('名', 33));
        Assert.False(draft.CanSend(Viewer));
        draft.Rename("");
        draft.Type(Viewer, draft.Text(Viewer) + "🍵");
        Assert.False(draft.CanSend(Viewer));
    }
}
