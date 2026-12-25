using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>What the owner is writing in one field of the project page. It stays while the app is
/// open, so looking at another project or page does not cost the text. Nothing of it is saved.</summary>
internal sealed class ProjectDraft
{
    static readonly Dictionary<(Guid, string), string> Kept = [];
    readonly TextBox box;
    readonly string field;
    Guid project;

    public event Action? Changed;

    public ProjectDraft(TextBox box, string field)
    {
        (this.box, this.field) = (box, field);
        box.TextChanged += (_, _) =>
        {
            Kept[(project, field)] = box.Text;
            Changed?.Invoke();
        };
    }

    /// <summary>With `\n` between lines. A text box writes `\r`.</summary>
    public string Text => box.Text.Replace("\r\n", "\n").Replace('\r', '\n');
    public bool IsEmpty => string.IsNullOrWhiteSpace(box.Text);

    /// <summary>The field belongs to this project now.</summary>
    public void Open(Guid id)
    {
        if (id == project) return;
        project = id;
        box.Text = Kept.GetValueOrDefault((project, field), "");
    }

    public void Clear() => box.Text = "";
}
