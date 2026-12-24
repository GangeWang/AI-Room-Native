using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>
/// Joins a text box to a value the host keeps: what the owner types is saved while they type,
/// and what comes back never disturbs the typing. `save` answers with the value as it was
/// kept, which can be shorter than what was typed, or null when it was not kept.
/// </summary>
internal sealed class SavedText
{
    readonly TextBox box;
    readonly Func<string, Task<string?>> save;
    readonly bool isPath;
    string kept = "";
    int underway;
    bool isComposing;

    /// <summary>Paths are shown the way Windows writes them and saved the way the host does, with `/`.</summary>
    public SavedText(TextBox box, Func<string, Task<string?>> save, bool isPath = false)
    {
        (this.box, this.save, this.isPath) = (box, save, isPath);
        // Not TextChanged: that comes a little later, and an answer in between would undo a letter.
        box.TextChanging += (_, _) => Typed();
        // Half a syllable is not a name.
        box.TextCompositionStarted += (_, _) => isComposing = true;
        box.TextCompositionEnded += (_, _) => { isComposing = false; Typed(); };
    }

    /// <summary>The value as the host has it now.</summary>
    public void Show(string value)
    {
        // Answers to earlier letters are out of date.
        if (underway > 0 || isComposing) return;
        kept = isPath ? value.Replace('\\', '/') : value;
        var text = isPath ? Native(value) : value;
        if (box.Text == text) return;
        var caret = box.SelectionStart;
        box.Text = text;
        box.SelectionStart = Math.Min(caret, text.Length);
    }

    public static string Native(string path) => path.Replace('/', '\\');

    async void Typed()
    {
        var value = isPath ? box.Text.Replace('\\', '/') : box.Text;
        if (isComposing || value == kept) return;
        kept = value;
        underway++;
        var answer = await save(value);
        underway--;
        if (answer is not null) Show(answer);
    }
}
