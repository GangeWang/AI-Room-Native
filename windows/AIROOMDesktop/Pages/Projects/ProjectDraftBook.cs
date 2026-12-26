namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Per-session text shared across project page instances. A reply belongs
/// to the exact edit submitted. An identical string typed later is still a new edit.</summary>
internal sealed class ProjectDraftBook
{
    internal sealed class Edit(Guid project, string field, string text)
    {
        public Guid Project { get; } = project;
        public string Field { get; } = field;
        public string Text { get; } = text;
    }

    readonly Dictionary<(Guid Project, string Field), Edit> current = [];

    public Edit Open(Guid project, string field) =>
        Remember(project, field, current.GetValueOrDefault((project, field))?.Text ?? "");

    public Edit Remember(Guid project, string field, string text) =>
        current[(project, field)] = new Edit(project, field, text);

    public bool Acknowledge(Edit sent)
    {
        var key = (sent.Project, sent.Field);
        return ReferenceEquals(current.GetValueOrDefault(key), sent) && current.Remove(key);
    }
}
