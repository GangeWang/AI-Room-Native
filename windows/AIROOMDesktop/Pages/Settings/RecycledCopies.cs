using System.Globalization;
using AIROOM.Client;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>The displayed paths are for the owner. Only the host knows where to move a copy.</summary>
internal sealed class RecycledCopies
{
    // This endpoint returns ISO 8601 text. The usual HostWire DateTimeOffset converter expects milliseconds.
    internal sealed record Item(Guid Id, string Path, string Location, string Date, bool CanRestore,
                                long? SizeBytes = null, string? RetainedNotice = null, string? UnavailableNotice = null,
                                string? ManualNotice = null)
    {
        public bool IsRetained => RetainedNotice is not null;
        public bool IsUnavailable => UnavailableNotice is not null;
        public DateTimeOffset? RecycledAt => DateTimeOffset.TryParse(Date, CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal, out var time) ? time : null;

        public string Size => SizeBytes is { } bytes ? FormatSize(bytes) : T.Of("大小未知", "Size unknown");
    }

    internal sealed record Request(Guid Id);

    const long GiB = 1L << 30;
    // A list can contain several Int64-sized entries. Never wrap the sum or count an unknown size as zero.
    public decimal KnownBytes { get; private set; }
    public bool HasUnknown { get; private set; }
    public bool Warn => KnownBytes >= GiB;
    public int RetainedCount => Items?.Count(row => row.IsRetained) ?? 0;
    public int UnavailableCount => Items?.Count(row => row.IsUnavailable) ?? 0;
    public string Usage => HasUnknown
        ? KnownBytes == 0 ? T.Of("總大小未知", "Total size unknown")
                          : T.Of($"已知大小合計 {FormatSize(KnownBytes)}，部分項目大小未知。", $"Known sizes total {FormatSize(KnownBytes)}. Some sizes are unknown.")
        : T.Of($"合計 {FormatSize(KnownBytes)}", $"Total {FormatSize(KnownBytes)}");

    static string FormatSize(decimal bytes) => bytes switch
    {
        >= GiB => $"{bytes / GiB:0.##} GiB",
        >= 1048576 => $"{bytes / 1048576:0.##} MiB",
        >= 1024 => $"{bytes / 1024:0.##} KiB",
        _ => $"{bytes} B"
    };

    public bool Available { get; private set; }
    public bool Busy { get; private set; }
    public IReadOnlyList<Item>? Items { get; private set; }
    public Item? Selected { get; private set; }
    int revision;

    public void Access(bool canRestore, bool hasQuestion)
    {
        Available = canRestore && !hasQuestion;
        if (!Available) Clear();
    }

    void Clear()
    {
        revision++;
        Items = null;
        Selected = null;
        KnownBytes = 0;
        HasUnknown = false;
    }

    public void Select(int index)
    {
        var selection = Available && Items is { } items && index >= 0 && index < items.Count ? items[index] : null;
        if (!ReferenceEquals(Selected, selection)) revision++;
        Selected = selection;
    }

    public async Task Refresh(Func<Task<Item[]?>> read)
    {
        if (!Available || Busy) return;
        Clear();
        int before = revision;
        Busy = true;
        try
        {
            var rows = await read();
            if (before != revision || rows is null) return;
            var ids = new HashSet<Guid>();
            foreach (var row in rows)
            {
                if (row is null || row.Id == Guid.Empty || !ids.Add(row.Id) || row.SizeBytes is < 0
                    || string.IsNullOrWhiteSpace(row.Path) || string.IsNullOrWhiteSpace(row.Location)) return;
                if (row.ManualNotice is { } reason && (row.CanRestore || row.IsRetained || row.IsUnavailable
                    || row.Path == row.Location || string.IsNullOrWhiteSpace(reason))) return;
                if (row.IsUnavailable)
                {
                    if (row.CanRestore || row.IsRetained || row.SizeBytes != null || row.Path != row.Location
                        || row.Date != "" || string.IsNullOrWhiteSpace(row.UnavailableNotice)) return;
                }
                else if (row.IsRetained)
                {
                    if (row.CanRestore || row.Path != row.Location || row.Date != "" || string.IsNullOrWhiteSpace(row.RetainedNotice)) return;
                }
                else if (row.RecycledAt is null) return;
            }
            KnownBytes = rows.Sum(row => (decimal)row.SizeBytes.GetValueOrDefault());
            HasUnknown = rows.Any(row => row.SizeBytes is null);
            Items = rows;
        }
        finally { Busy = false; }
    }

    /// <summary>Null for an obsolete or cancelled action. Once sent, even a failed request
    /// requires a fresh list: the connection might have ended before the reply arrived.</summary>
    public async Task<bool?> Decide(bool delete, Func<bool> onPage, Func<Item, Task<bool>> confirm,
        Func<string, Request, Task<bool>> send, Func<Item, Task>? occupied = null, bool retry = false)
    {
        if (!Available || Busy || Selected is not { } item || item.IsUnavailable || retry != item.IsRetained
            || (retry ? delete : !delete && !item.CanRestore) || !onPage()) return null;
        int before = revision;
        Busy = true;
        try
        {
            if (!await confirm(item) || before != revision || !onPage()) return null;
            Clear();
            int sent = revision;
            var command = retry ? "settings.recycleRetry" : delete ? "settings.recycleDelete" : "settings.recycleRestore";
            try { return await send(command, new Request(item.Id)); }
            catch (HostException error) when (!delete && !retry && error.Code == "recycleOccupied" && occupied is not null)
            {
                // The old ticket is spent. The only offer here is to reread, never an automatic retry.
                if (sent == revision && onPage()) await occupied(item);
                return false;
            }
        }
        finally { Busy = false; }
    }
}
