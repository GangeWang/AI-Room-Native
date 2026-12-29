namespace AIROOM.Desktop.Controls;

/// <summary>The desk can only move this topic's copy to AI Room Trash.</summary>
internal sealed record DeskDiscard(string Agent, Guid Topic, int? Comparison)
{
    public async Task<bool> Run(Func<bool> current, Func<Task<bool>> confirm, Func<string, DeskDiscard, Task<bool>> send)
    {
        if (!current() || !await confirm() || !current()) return false;
        return await send("desk.discard", this);
    }
}
