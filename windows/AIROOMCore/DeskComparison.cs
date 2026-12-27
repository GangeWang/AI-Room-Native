namespace AIROOMCore;

/// <summary>Keep the last list as evidence, but never call a failed comparison clean.</summary>
public sealed record DeskComparison(IReadOnlyList<FileChange> Changes, Exception? Failure)
{
    public bool CanApply => Failure is null && Changes.Count != 0;
    public bool BlocksFolderChange => Failure is not null || Changes.Count != 0;

    public static DeskComparison Read(DeskWorkspace desk, Guid id, DeskComparison? previous = null)
    {
        try
        {
            return new DeskComparison(desk.Changes(id), null);
        }
        catch (Exception error) when (error is WorkspaceError or NativeCLIError or IOException or UnauthorizedAccessException)
        {
            return new DeskComparison(previous?.Changes ?? [], error);
        }
    }

    public string Describe(InterfaceLanguage language)
    {
        var en = language == InterfaceLanguage.English;
        if (Failure is null)
        {
            if (Changes.Count == 0) return en ? "No changes in the task copy" : "工作副本沒有變更";
            return en ? $"Changed files in the task copy: {Changes.Count}" : $"工作副本有 {Changes.Count} 個檔案變更";
        }
        var reason = DescribeFailure(Failure, language);
        return en ? $"Could not compare the task copy. Changes are unknown. {reason}"
                  : $"無法比對工作副本，尚未確認變更。{reason}";
    }

    // Apply inventories the copy again. A newly blocked path needs the same
    // localized reason as one caught during the earlier comparison.
    public static string DescribeFailure(Exception error, InterfaceLanguage language) => error switch
    {
        WorkspaceError workspace => workspace.Describe(language),
        NativeCLIError { BlockedPath: { } path } => language == InterfaceLanguage.English
            ? $"Sensitive path blocked: {path}" : $"禁止存取機密檔案：{path}",
        _ => error.Message
    };
}
