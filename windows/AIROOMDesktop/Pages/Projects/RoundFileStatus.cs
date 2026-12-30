namespace AIROOM.Desktop.Pages.Projects;

/// A missing count is not an empty change list. Only an explicit zero
/// with no error may be shown as a round that changed nothing.
internal readonly record struct RoundFileStatus(int? Count, string? ReadError)
{
    public bool NeedsRead => Count is null or < 0 || ReadError != null;
    public bool ShowsFiles => !NeedsRead && Count > 0;
    public string Notice => NeedsRead
        ? string.IsNullOrWhiteSpace(ReadError) ? T.Of("無法讀取這一輪的變更清單。", "Could not read the changes for this round.") : ReadError
        : ShowsFiles ? "" : T.Of("這一輪沒有檔案改動。", "No file changes this round.");
}
