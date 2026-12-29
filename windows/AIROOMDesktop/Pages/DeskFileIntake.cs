using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages;

/// <summary>Only the topic receiving files waits for Windows and the host. Switching topics
/// neither blocks the new draft nor lets a second selection start on returning.</summary>
internal sealed class DeskFileIntake
{
    internal sealed record Answer(int Added, string? Problem);

    readonly HashSet<Guid> pending = [];
    public bool IsPending(Guid topic) => pending.Contains(topic);

    public async Task<string?> Receive(Guid topic, Func<Task<AttachmentBatch>> read, Func<bool> sameDesk,
        Func<IReadOnlyList<string>, Task<Answer?>> attach, Action refresh)
    {
        if (!pending.Add(topic)) return null;
        try
        {
            refresh();
            AttachmentBatch batch;
            try { batch = await read(); }
            catch (Exception error) when (PickerSelection.Cancelled(error)) { return null; }
            // File providers can report arbitrary errors. Keep this boundary around the read only.
            catch (Exception)
            {
                return T.Of("Windows 無法讀取這次的附件。請重新選取檔案。",
                    "Windows couldn't read the attachments. Select the files again.");
            }

            using (batch)
            {
                string? skipped = batch.Skipped == 0 ? null : T.Of(
                    $"略過 {batch.Skipped} 個資料夾或沒有本機路徑的項目。請選取個別檔案。",
                    batch.Skipped == 1 ? "Skipped one folder or item without a local path. Select individual files."
                        : $"Skipped {batch.Skipped} folders or items without a local path. Select individual files.");
                if (batch.Paths.Count == 0) return skipped;
                if (!sameDesk()) return T.Of("原來的話題已切換或暫時無法接收附件。請在要傳送的話題重新選取檔案。",
                    "The original topic changed or can't receive attachments now. Select the files in the intended topic.");
                var answer = await attach(batch.Paths);
                // A failed host request has already displayed its own error.
                if (answer is null) return null;
                var problem = answer.Problem;
                if (string.IsNullOrWhiteSpace(problem) && answer.Added < batch.Paths.Count)
                    problem = T.Of("有檔案未附上，請核對附件清單。", "Some files weren't attached. Check the list of attachments.");
                if (string.IsNullOrWhiteSpace(problem)) return skipped;
                return skipped is null ? problem : $"{skipped}\n{problem}";
            }
        }
        finally
        {
            pending.Remove(topic);
            refresh();
        }
    }
}
