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
    public ProjectDraftBook.Edit? LiveEdit => Current is { } edit && Book.IsCurrent(edit) && edit.Text == box.Text ? edit : null;
    public bool IsComposing { get; private set; }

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

    public string Text => ProjectDraftBook.ForHost(box.Text);
    public bool IsEmpty => string.IsNullOrWhiteSpace(box.Text);

    public void WatchComposition(Action update)
    {
        box.TextCompositionStarted += (_, _) =>
        {
            IsComposing = true;
            // Selecting a candidate starts a new edit even before the first TextChanging.
            if (Current is { } edit && Book.IsCurrent(edit))
                Current = Book.Remember(edit.Project, field, box.Text);
            update();
        };
        box.TextCompositionEnded += (_, _) => { IsComposing = false; update(); };
    }

    public bool Restore(ProjectDraftBook.Edit expected, string text)
    {
        if (!ReferenceEquals(Current, expected) || !Book.IsCurrent(expected) || IsComposing || box.Text.Length != 0) return false;
        box.Text = text;
        box.Focus(Microsoft.UI.Xaml.FocusState.Programmatic);
        box.Select(box.Text.Length, 0);
        return true;
    }

    public void Open(Guid id)
    {
        if (id == Current?.Project) return;
        IsComposing = false;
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
        Current = Book.Remember(sent.Project, field, "");
        box.Text = "";
        return true;
    }
}
