using System.Text;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>
/// Renders the light Markdown models write (headings, **bold**, *italic*,
/// `code`, code blocks, lists) without turning links into anything clickable —
/// model output must never become a click target. Port of the macOS RichText view.
/// </summary>
public static class RichText
{
    static readonly FontFamily Code = new("Consolas, Microsoft JhengHei UI");

    /// <summary>Bold as everywhere else in the app; see StudioType.</summary>
    static Span Strong() => new() { FontWeight = FontWeights.Bold, FontFamily = (FontFamily)Application.Current.Resources["StudioStrongFont"] };

    public static TextBlock Block(string source) => new()
    {
        TextWrapping = TextWrapping.Wrap,
        IsTextSelectionEnabled = true,
        Inlines = { Render(source) },
    };

    public static Span Render(string source)
    {
        var block = new Span();
        var isCode = false;
        var isFirst = true;
        foreach (var line in source.Replace("\r\n", "\n").Split('\n'))
        {
            // The fence itself says nothing to a reader.
            if (line.TrimStart().StartsWith("```")) { isCode = !isCode; continue; }
            if (!isFirst) block.Inlines.Add(new LineBreak());
            isFirst = false;
            if (isCode) { block.Inlines.Add(new Run { Text = line, FontFamily = Code }); continue; }

            // Headings: "# " through "###### " render as bold lines.
            var hashes = 0;
            while (hashes < line.Length && line[hashes] == '#') hashes++;
            if (hashes is >= 1 and <= 6 && hashes < line.Length && line[hashes] == ' ')
            {
                var heading = Strong();
                AppendStyled(heading, line[(hashes + 1)..]);
                block.Inlines.Add(heading);
                continue;
            }

            // Bullets: "- item" / "* item" render as • items, as deep as they were written.
            var trimmed = line.TrimStart();
            AppendStyled(block, trimmed.StartsWith("- ") || trimmed.StartsWith("* ")
                ? line[..^trimmed.Length] + "• " + trimmed[2..] : line);
        }
        return block;
    }

    /// <summary>Splits one line into runs: `code`, **bold**, *italic*, plain.</summary>
    static void AppendStyled(Span target, string line)
    {
        // Chinese input methods write full-width stars. Same length, so the text itself is not touched.
        var marks = line.Replace('＊', '*');
        var plain = new StringBuilder();
        for (var i = 0; i < line.Length;)
        {
            if (marks[i] == '`' && marks.IndexOf('`', i + 1) is var tick && tick > i + 1)
            {
                Flush();
                target.Inlines.Add(new Run { Text = line[(i + 1)..tick], FontFamily = Code });
                i = tick + 1;
            }
            else if (marks[i] == '*' && i + 1 < marks.Length && marks[i + 1] == '*' && marks.IndexOf("**", i + 2, StringComparison.Ordinal) is var bold && bold > i + 2)
            {
                Flush();
                var span = Strong();
                AppendStyled(span, line[(i + 2)..bold]);
                target.Inlines.Add(span);
                i = bold + 2;
            }
            else if (marks[i] == '*' && marks.IndexOf('*', i + 1) is var star && star > i + 1 && marks[i + 1] != ' ' && marks[star - 1] != ' ')
            {
                Flush();
                target.Inlines.Add(new Run { Text = line[(i + 1)..star], FontStyle = Windows.UI.Text.FontStyle.Italic });
                i = star + 1;
            }
            else plain.Append(line[i++]);
        }
        Flush();

        void Flush()
        {
            if (plain.Length > 0) target.Inlines.Add(new Run { Text = plain.ToString() });
            plain.Clear();
        }
    }
}
