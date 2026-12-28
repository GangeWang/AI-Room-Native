namespace AIROOM.Desktop.Pages.Live;

/// <summary>Remember in-flight edits until the host replies, including during navigation.</summary>
internal sealed class LiveEdits
{
    readonly HashSet<Task> tasks = [];
    public bool Pending => tasks.Count != 0;
    public event Action? Changed;

    public async Task<T> Track<T>(Task<T> work)
    {
        tasks.Add(work);
        Changed?.Invoke();
        try { return await work; }
        finally
        {
            tasks.Remove(work);
            Changed?.Invoke();
        }
    }

    public Task Flush() => Task.WhenAll(tasks.ToArray());
}
