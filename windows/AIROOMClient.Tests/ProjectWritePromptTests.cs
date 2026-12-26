using System.Text.Json;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class ProjectWritePromptTests
{
    readonly ProjectWritePrompt shown = new(Guid.NewGuid(), Guid.NewGuid(), false, 1,
        "C:/sample/write-back.json", ["index.html"], true, false, false, null);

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
