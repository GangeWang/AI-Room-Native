using System.Text.Json;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

[CollectionDefinition(nameof(ProjectWritePromptTests), DisableParallelization = true)]
public sealed class ProjectWriteLanguageCollection { }

[Collection(nameof(ProjectWritePromptTests))]
public sealed class ProjectWritePromptTests
{
    static readonly string[] ExamplePaths = ["src/index.html", "menu.json", "old.css", "4", "5", "six.txt"];
    readonly ProjectWritePrompt shown = new(Guid.NewGuid(), Guid.NewGuid(), false, 1,
        "C:/sample/write-back.json", ["index.html"], true, false, false, null, "archiveOnly");

    [Fact]
    public void ConfirmEchoesOnlyTheProjectTicketAndExplicitConsent()
    {
        var shownLine = JsonSerializer.SerializeToElement(new
        {
            project = shown.Project, ticket = shown.Ticket, checking = false, number = 1, journal = shown.Journal,
            paths = shown.Paths, canRecover = true, canFinishManually = false, cleanupOnly = false,
        });
        var fromHost = HostView.Read<ProjectWritePrompt>(shownLine);
        var decision = fromHost.Confirm(fromHost, shown.Project, true, false, false, true);
        Assert.NotNull(decision);
        var result = JsonSerializer.SerializeToElement(decision, JsonSerializerOptions.Web);
        Assert.Equal(["confirmed", "project", "ticket"], result.EnumerateObject().Select(field => field.Name).Order());
        Assert.Equal(shown.Project, result.GetProperty("project").GetGuid());
        Assert.Equal(shown.Ticket, result.GetProperty("ticket").GetGuid());
        Assert.True(result.GetProperty("confirmed").GetBoolean());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void CancelOrStalePageCannotAnswerTheCurrentPrompt(bool manual)
    {
        var prompt = shown with { CanFinishManually = manual, CanRecover = !manual };
        Assert.NotNull(prompt.Confirm(prompt, prompt.Project, true, false, manual, true));
        Assert.Null(prompt.Confirm(prompt, prompt.Project, true, false, manual, false));
        Assert.Null(prompt.Confirm(prompt, prompt.Project, true, false, !manual, true));
        Assert.Null(prompt.Confirm(null, prompt.Project, true, false, manual, true));
        Assert.Null(prompt.Confirm(prompt with { }, prompt.Project, true, false, manual, true));
        Assert.Null(prompt.Confirm(prompt with { Ticket = Guid.NewGuid() }, prompt.Project, true, false, manual, true));
        Assert.Null(prompt.Confirm(prompt, Guid.NewGuid(), true, false, manual, true));
        Assert.Null(prompt.Confirm(prompt, prompt.Project, false, false, manual, true));
        Assert.Null(prompt.Confirm(prompt, prompt.Project, true, true, manual, true));
    }

    [Theory]
    [InlineData("updateReceipt", true, "保留已寫入的版本", "只會更新寫入紀錄")]
    [InlineData("compareFirstWrite", false, "我已手動處理", "本輪第一次寫入")]
    [InlineData("archiveOnly", false, "我已手動處理", "之後遇到衝突仍會停止")]
    public void ManualDecisionDescribesTheDisplayedVersionsAndOnlyEchoesTheTicket(
        string action, bool recover, string label, string detail)
    {
        var data = JsonSerializer.SerializeToElement(new
        {
            project = shown.Project, ticket = shown.Ticket, checking = false, number = 1, journal = shown.Journal,
            paths = ExamplePaths,
            canRecover = recover, canFinishManually = true, cleanupOnly = false, manualAction = action,
        });
        var prompt = HostView.Read<ProjectWritePrompt>(data);
        Assert.Equal(action, prompt.ManualAction);
        Assert.True(prompt.OffersManual);
        Assert.StartsWith(label, ProjectWriteText.ManualButton(prompt));
        var question = ProjectWriteText.Question(prompt, manual: true);
        Assert.Contains(detail, question.Note);
        Assert.Contains("AI Room 回收區", question.Note);
        Assert.DoesNotContain("資源回收筒", question.Note);
        Assert.Equal("封存紀錄", question.Action);
        if (action == "archiveOnly")
        {
            Assert.DoesNotContain("index.html", question.Note);
        }
        else
        {
            Assert.Contains(@"src\index.html" + "\nmenu.json\nold.css\n4\n5\n", question.Note);
            Assert.DoesNotContain("six.txt", question.Note);
            Assert.Contains("完整清單", question.Note);
        }
        var answer = prompt.Confirm(prompt, prompt.Project, true, false, manual: true, accepted: true);
        Assert.NotNull(answer);
        var json = JsonSerializer.SerializeToElement(answer, JsonSerializerOptions.Web);
        Assert.Equal(["confirmed", "project", "ticket"], json.EnumerateObject().Select(field => field.Name).Order());
        Assert.Equal(prompt.Ticket, json.GetProperty("ticket").GetGuid());
        Assert.Null(prompt.Confirm(prompt with { ManualAction = "archiveOnly" }, prompt.Project, true, false, true, true));
        Assert.Equal(recover, prompt.Allows(prompt.Project, true, false, manual: false));
        if (recover)
        {
            var restore = ProjectWriteText.Question(prompt, manual: false);
            Assert.Equal("回復", restore.Action);
            Assert.DoesNotContain("封存", restore.Note);
        }
    }

    [Theory]
    [InlineData("updateReceipt", "Keep written versions", "updates the receipt")]
    [InlineData("compareFirstWrite", "I handled this manually", "first write for this round")]
    [InlineData("archiveOnly", "I handled this manually", "Conflicts will still block")]
    public void EnglishConfirmationUsesTheSameOperationAndListsOnlyAffectedVersions(
        string mode, string button, string detail)
    {
        var previous = Desktop.T.English;
        try
        {
            Desktop.T.English = true;
            var prompt = shown with { ManualAction = mode, CanRecover = mode == "updateReceipt", CanFinishManually = true };
            Assert.StartsWith(button, ProjectWriteText.ManualButton(prompt));
            var question = ProjectWriteText.Question(prompt, manual: true);
            Assert.Equal("Archive record", question.Action);
            Assert.Contains(detail, question.Note);
            Assert.Contains("AI Room Trash", question.Note);
            Assert.DoesNotContain("Recycle Bin", question.Note);
            Assert.Equal(mode != "archiveOnly", question.Note.Contains("index.html", StringComparison.Ordinal));
            Assert.DoesNotContain("full list", question.Note);
            Assert.Contains("File Explorer", ProjectWriteText.Explanation(shown with { CanRecover = false }));
        }
        finally { Desktop.T.English = previous; }
    }

    [Fact]
    public void MissingOrInconsistentReceiptCannotFallBackToArchive()
    {
        var keep = shown with { CanFinishManually = true, ManualAction = "updateReceipt" };
        ProjectWritePrompt[] invalid = [
            keep with { ManualAction = null }, keep with { ManualAction = "future" }, keep with { CleanupOnly = true },
            keep with { CanRecover = false }, keep with { Paths = [] }, keep with { CanFinishManually = false },
            keep with { Paths = [""] }, keep with { Paths = ["good.txt", null!] },
            keep with { ManualAction = "compareFirstWrite", Paths = [] },
        ];
        foreach (var prompt in invalid)
        {
            Assert.False(prompt.OffersManual);
            Assert.Null(prompt.Confirm(prompt, prompt.Project, true, false, true, true));
        }
        var missing = keep with { ManualAction = null };
        Assert.Contains("重新檢查", ProjectWriteText.Explanation(missing));
        Assert.True(missing.Allows(missing.Project, true, false, manual: false));
        Assert.Contains("無法讀取寫入紀錄", ProjectWriteText.Explanation(shown with { CanRecover = false }));
        Assert.Contains("完成清理", ProjectWriteText.Question(shown with { CleanupOnly = true }, false).Title);
    }

    [Theory]
    [InlineData(false, "AI Room 回收區", "資源回收筒")]
    [InlineData(true, "AI Room Trash", "Recycle Bin")]
    public void CleanupAfterRestoreNamesTheSameDestination(bool english, string expected, string oldName)
    {
        var previous = Desktop.T.English;
        try
        {
            Desktop.T.English = english;
            var prompt = shown with { CleanupOnly = true };
            var question = ProjectWriteText.Question(prompt, manual: false);
            Assert.Contains(expected, question.Note);
            Assert.DoesNotContain(oldName, question.Note);
        }
        finally { Desktop.T.English = previous; }
    }

    [Fact]
    public void CheckingOrMissingEvidenceCannotBeApproved()
    {
        var both = shown with { CanFinishManually = true, Problem = "cleanup failed", CleanupOnly = true };
        Assert.True(both.Allows(both.Project, true, false, false));
        Assert.True(both.Allows(both.Project, true, false, true));
        ProjectWritePrompt[] blocked =
        [
            both with { Checking = true }, both with { Journal = null }, both with { Ticket = Guid.Empty },
            both with { Project = Guid.Empty }, both with { CanRecover = false, CanFinishManually = false },
        ];
        foreach (var prompt in blocked)
        {
            Assert.False(prompt.Allows(prompt.Project, true, false, false));
            Assert.False(prompt.Allows(prompt.Project, true, false, true));
        }
    }
}
