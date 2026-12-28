using System.Text.Json;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class QuotaWaitTests
{
    static readonly string[] Candidates = ["Codex", "Jun"];
    readonly Guid project = Guid.NewGuid(), ticket = Guid.NewGuid();

    [Fact]
    public void OnlyOfferedMembersGetButtonsAndTheClickEchoesTheOriginalTicket()
    {
        var line = JsonSerializer.SerializeToElement(new
        {
            agent = "Claude Code", name = "Lead", isReady = false, stoppedAt = "Task", message = "",
            canHandOver = true, isChecking = false, handoff = new { ticket, candidates = Candidates }
        });
        var wait = HostView.Read<QuotaWait>(line);
        var choices = wait.Assignments(project);
        Assert.Equal(Candidates, choices.Select(call => call.To));
        var request = JsonSerializer.SerializeToElement(choices[1], JsonSerializerOptions.Web);
        Assert.Equal(["from", "project", "ticket", "to"], request.EnumerateObject().Select(field => field.Name).Order());
        Assert.Equal(project, request.GetProperty("project").GetGuid());
        Assert.Equal("Claude Code", request.GetProperty("from").GetString());
        Assert.Equal("Jun", request.GetProperty("to").GetString());
        Assert.Equal(ticket, request.GetProperty("ticket").GetGuid());
    }

    [Fact]
    public void AChangedWaitOrProjectInvalidatesTheButtonEvenWithTheSameCandidate()
    {
        var wait = new QuotaWait("A", "Lead", false, "", null, "", true, false, Handoff: new(ticket, ["B"]));
        var button = Assert.Single(wait.Assignments(project));
        Assert.Contains(button, (wait with { IsChecking = true }).Assignments(project));
        Assert.DoesNotContain(button, wait.Assignments(Guid.NewGuid()));
        Assert.DoesNotContain(button, (wait with { Agent = "C" }).Assignments(project));
        Assert.DoesNotContain(button, (wait with { Handoff = new(Guid.NewGuid(), ["B"]) }).Assignments(project));
        Assert.DoesNotContain(button, (wait with { Handoff = new(ticket, ["C"]) }).Assignments(project));
    }

    [Fact]
    public void NoFallbackToTheRosterOrToAWriter()
    {
        var wait = new QuotaWait("A", "Lead", false, "", null, "", true, false);
        Assert.Empty(wait.Assignments(project));
        Assert.Empty((wait with { Handoff = new(ticket, []) }).Assignments(project));
        Assert.Empty((wait with { Handoff = new(Guid.Empty, ["B"]) }).Assignments(project));
        var offered = wait with { Handoff = new(ticket, ["B"]) };
        Assert.Empty(offered.Assignments(null));
        Assert.Empty(offered.Assignments(Guid.Empty));
        Assert.Empty((offered with { CanHandOver = false }).Assignments(project));
        Assert.Empty((offered with { Writing = new(Guid.NewGuid(), Guid.NewGuid(), "executing", "round", ["B"]) }).Assignments(project));
    }
}
