using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>One input on the current project. The session keeps drafts in memory only.</summary>
internal sealed class ProjectDraft
{
    static readonly ProjectDraftBook Book = new();
    readonly TextBox box;
    readonly string field;

    public event Action? Changed;
    public ProjectDraftBook.Edit? Current { get; private set; }

    public ProjectDraft(TextBox box, string field)
    {
        (this.box, this.field) = (box, field);
        // Capture the text synchronously. TextChanged may arrive after another
        // project has opened or a pending submission has completed.
        box.TextChanging += (_, _) =>
        {
            if (Current is { } edit && edit.Text != box.Text)
                Current = Book.Remember(edit.Project, field, box.Text);
        };
        box.TextChanged += (_, _) => Changed?.Invoke();
    }

    public string Text => box.Text.Replace("\r\n", "\n").Replace('\r', '\n');
    public bool IsEmpty => string.IsNullOrWhiteSpace(box.Text);

    public void Open(Guid id)
    {
        if (id == Current?.Project) return;
        Current = Book.Open(id, field);
        box.Text = Current.Text;
        box.ClearUndoRedoHistory();
    }

    public async Task<bool> Submit(Func<string, Task<bool>> send)
    {
        var sent = Current;
        return sent is not null && await send(Text) && ClearIfUnchanged(sent);
    }

    public bool ClearIfUnchanged(ProjectDraftBook.Edit? sent)
    {
        if (sent is null || !Book.Acknowledge(sent) || !ReferenceEquals(Current, sent)) return false;
        box.Text = "";
        return true;
    }
}
