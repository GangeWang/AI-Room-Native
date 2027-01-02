namespace AIROOM.Desktop.Pages.Projects;

/// The Host reads the backup inventory only when asked. An empty response
/// means there are no backups. A failed call must not count as an empty list.
internal sealed class ProjectDeletionReview
{
    bool active;

    public async Task<bool> Run(Func<bool> current, Func<Task<string?>> query,
        Func<string, Task<bool>> confirm, Func<Task<bool>> delete)
    {
        if (active || !current()) return false;
        active = true;
        try
        {
            var notice = await query();
            if (notice is null || !current()) return false;
            var copies = T.Of("副本會移到 AI Room 回收區，原始資料夾不受影響。",
                "Its copies go to AI Room Trash. The original folder stays untouched.");
            var message = notice.Length == 0 ? copies : $"{copies}\n\n{notice}";
            return await confirm(message) && current() && await delete();
        }
        finally { active = false; }
    }
}
