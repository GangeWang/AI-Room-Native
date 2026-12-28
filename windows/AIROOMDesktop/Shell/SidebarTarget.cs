namespace AIROOM.Desktop.Shell;

/// <summary>A place in the app: a page, or a page about one member, project and so on.</summary>
public abstract record SidebarTarget
{
    public sealed record Route(string Tag, string Key = "") : SidebarTarget;
    public sealed record Member(string Id) : SidebarTarget;
    public sealed record Project(Guid Id) : SidebarTarget;

    /// <summary>From how the host names a place.</summary>
    public static SidebarTarget Of(string kind, string id) => kind switch
    {
        "project" when Guid.TryParse(id, out var project) => new Project(project),
        "member" => new Member(id),
        "memberCard" => new Route("members", id),
        "roundtable" => new Route("roundtable", id),
        "room" => new Route("lounge", id),
        _ => new Route("settings"),
    };
}
