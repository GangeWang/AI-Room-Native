namespace AIROOM.Desktop.Backend;

/// <summary>Only a cancelled dialog is silent. Finish reading the entire selection before
/// returning any paths: a storage provider can fail on the second item.</summary>
internal static class PickerSelection
{
    public static Task<string?> Single(Func<Task<string?>> pick, Action<string> warn) =>
        Read<string?>(async () => await pick() is { } path ? Checked(path) : null, null, warn);

    public static Task<IReadOnlyList<string>> Multiple(Func<Task<IEnumerable<string>>> pick, Action<string> warn) =>
        Read<IReadOnlyList<string>>(async () => (await pick()).Select(Checked).ToArray(), [], warn);

    static string Checked(string path) =>
        string.IsNullOrWhiteSpace(path) ? throw new IOException("No local path") : path;

    // HRESULT_FROM_WIN32(ERROR_CANCELLED) can arrive without Task cancellation.
    public static bool Cancelled(Exception error) =>
        error is OperationCanceledException || error.HResult == unchecked((int)0x800704C7);

    static async Task<TValue> Read<TValue>(Func<Task<TValue>> read, TValue empty, Action<string> warn)
    {
        try { return await read(); }
        catch (Exception error) when (Cancelled(error)) { return empty; }
        catch (Exception error)
        {
            Log.Write($"picker {error.GetType().Name} 0x{error.HResult:X8}");
            warn(error is PathTooLongException || error.HResult == unchecked((int)0x800700CE)
                ? T.Of("Windows 無法選取這麼長的路徑。請選擇路徑較短的位置。",
                    "Windows cannot select a path this long. Choose a location with a shorter path.")
                : T.Of("Windows 無法完成選取。請確認檔案或資料夾可用，再試一次。",
                    "Windows could not complete the selection. Check that the file or folder is available and try again."));
            return empty;
        }
    }
}
