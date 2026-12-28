using AIROOM.Desktop.Shell;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class NavigationChoicesTests
{
    readonly NavigationChoices choices = new();
    readonly SidebarTarget.Route home = new("home");
    readonly SidebarTarget.Member first = new("first"), second = new("second");
    readonly SidebarTarget.Project project = new(Guid.NewGuid());

    [Theory]
    [InlineData("首頁", "首頁")]
    [InlineData("Home", "HOME")]
    public void ExactSelectionsUseIdentityEvenAcrossThreeKindsOfDestination(string page, string name)
    {
        choices.Update([(page, home), (name, first), (name, second), (name, project)], "");
        var list = choices.Matches(name);
        Assert.Equal(4, list.Length);
        Assert.Equal(4, list.Select(item => item.Caption).Distinct(StringComparer.CurrentCultureIgnoreCase).Count());
        Assert.Equal(home, choices.Resolve(list[0], name));
        Assert.Equal(first, choices.Resolve(list[1], name));
        Assert.Equal(second, choices.Resolve(list[2], name));
        Assert.Equal(project, choices.Resolve(list[3], name));
        Assert.Null(choices.Resolve(null, name));
        Assert.Null(choices.Resolve(name, name));
    }

    [Fact]
    public void TypingCanFindAUniqueNameOrSubstringButAmbiguityDoesNotSend()
    {
        choices.Update([("Home", home), ("Home page", first), ("茶館", project)], "");
        Assert.Equal(home, choices.Resolve(null, "HOME"));
        Assert.Equal(first, choices.Resolve(null, "page"));
        Assert.Equal(project, choices.Resolve(null, "茶"));
        Assert.Null(choices.Resolve(null, "hom"));
        Assert.Null(choices.Resolve(null, "unknown"));
        Assert.Null(choices.Resolve(null, ""));
    }

    [Fact]
    public void AnOldSelectionCannotTakeThePlaceOfANewProjectWithTheSameName()
    {
        const string text = "Project";
        choices.Update([(text, project)], "");
        var selected = Assert.Single(choices.Matches(text));
        var next = new SidebarTarget.Project(Guid.NewGuid());
        choices.Update([(text, next)], text);
        Assert.Null(choices.Resolve(selected, text));
        Assert.Null(choices.Resolve(null, text));
        Assert.Equal(next, choices.Resolve(Assert.Single(choices.Matches(text)), text));
        choices.Edited();
        Assert.Equal(next, choices.Resolve(null, text));
        choices.Update([(text, project)], text);
        Assert.Null(choices.Resolve(selected, text));
    }

    [Fact]
    public void ATranslationCannotRedirectTheOldPageChoiceToAMember()
    {
        choices.Update([("Home", home), ("Other", first)], "");
        var prior = Assert.Single(choices.Matches("Home"));
        choices.Update([("首頁", home), ("Home", first)], "Home");
        Assert.Null(choices.Resolve(prior, "Home"));
        Assert.Null(choices.Resolve(null, "Home"));
        Assert.Equal(home, choices.Resolve(null, "首頁"));
        Assert.Equal(first, choices.Resolve(Assert.Single(choices.Matches("Home")), "Home"));
    }

    [Fact]
    public void AChangedNameInvalidatesOnlyTheChangedChoice()
    {
        var rows = new (string Label, SidebarTarget Target)[] { ("First", first), ("Second", second) };
        Assert.True(choices.Update(rows, ""));
        var initial = choices.Matches("");
        Assert.False(choices.Update(rows, ""));
        Assert.True(choices.Update([("Renamed", first), ("Second", second)], ""));
        Assert.Null(choices.Resolve(initial[0], "First"));
        Assert.Equal(second, choices.Resolve(initial[1], "Second"));
        Assert.Equal(first, choices.Resolve(null, "Renamed"));
    }

    [Fact]
    public void DroppingADuplicateDoesNotSilentlyPickTheRemainingDestination()
    {
        choices.Update([("Desk", first), ("Desk", second)], "");
        var both = choices.Matches("Desk");
        choices.Update([("Desk", second)], "Desk");
        Assert.Null(choices.Resolve(both[0], "Desk"));
        Assert.Null(choices.Resolve(null, "Desk"));
        choices.Edited();
        Assert.Equal(second, choices.Resolve(null, "Desk"));
    }
}
