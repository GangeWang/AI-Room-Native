using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Shell;

/// The host can restore pictures without changing any member fields.
/// Refresh the affected rows once, leaving page navigation alone.
internal sealed class SidebarAvatars(ArtStore art)
{
    bool waiting, repaired;

    public void BeginUpdate(bool loaded, string? notice)
    {
        repaired = false;
        if (!loaded) return;
        var pending = !string.IsNullOrEmpty(notice);
        repaired = waiting && !pending;
        waiting = pending;
        if (repaired) art.ForgetUploads();
    }

    public bool NeedsUpdate(ShellMember member, ShellMember? shown) =>
        shown is null || member.Look != shown.Look || member.IsBusy != shown.IsBusy ||
        (repaired && (member.Look.Avatar.HasValue || member.Look.Portrait.HasValue));
}
