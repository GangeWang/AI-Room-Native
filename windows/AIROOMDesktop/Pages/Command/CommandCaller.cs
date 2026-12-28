using AIROOM.Client;
using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Asks the host to do something with command rooms and shows why it did not happen.
/// What went wrong inside a room is already written in that room, so it is not said twice.</summary>
internal sealed class CommandCaller(Workstation station)
{
    const string ShownInRoom = "shownInRoom";

    public Workstation Station => station;

    public async Task<bool> Do(string call, object with)
    {
        try { await station.Host.Call("commandRooms." + call, with); return true; }
        catch (HostException error) { Report(error); return false; }
    }

    public async Task<TAnswer?> Ask<TAnswer>(string call, object with)
    {
        try { return await station.Host.Call<TAnswer>("commandRooms." + call, with); }
        catch (HostException error) { Report(error); return default; }
    }

    void Report(HostException error) { if (error.Code != ShownInRoom) station.Refuse(Workstation.Words(error)); }
}
