namespace AIROOM.Desktop.Backend;

/// <summary>A picker cancellation has no items. A folder or an item without a local path still counts
/// as an item the owner tried to attach. Keep temporary images alive until the host has read them.</summary>
internal sealed class AttachmentBatch : IDisposable
{
    readonly List<string> paths = [];
    Action? release;
    public IReadOnlyList<string> Paths => paths;
    public int Skipped { get; }

    public AttachmentBatch(IEnumerable<string?> candidates, Action? release = null)
    {
        this.release = release;
        foreach (var path in candidates)
        {
            if (string.IsNullOrWhiteSpace(path)) Skipped++;
            else paths.Add(path);
        }
    }

    public void Dispose() => Interlocked.Exchange(ref release, null)?.Invoke();
}
