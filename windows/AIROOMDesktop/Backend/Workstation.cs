using System.Text.Json;
using AIROOM.Client;

namespace AIROOM.Desktop.Backend;

/// <summary>What the old app left behind, as the host found it.</summary>
public sealed record OldAppLook(bool Found, bool IsUnfinished, bool IsNew);

/// <summary>The one connection all pages share. Belongs to the interface thread.</summary>
public sealed class Workstation
{
    readonly Action<Action> post;
    readonly string root;

    public HostClient Host { get; }
    internal string? HostExecutable { get; init; }
    /// <summary>What every page needs: members, projects, language and counts.</summary>
    public HostView Shell { get; }
    public ArtStore Art { get; }
    /// <summary>Where everything is kept.</summary>
    public string Folder => root;
    public bool IsOpen => Host.State == HostState.Ready && Shell.Value<bool>("isLoaded");

    /// <summary>Something the owner asked for did not happen, in words.</summary>
    public event Action<string>? Refused;
    /// <summary>Something was done, or ended long after it was asked for, in words.</summary>
    public event Action<string>? Told;
    /// <summary>Asks whether to bring the old app's data. True brings it, false starts empty.</summary>
    public Func<OldAppLook, Task<bool>>? AskAboutOldData { get; set; }
    /// <summary>What was brought and what was not.</summary>
    public event Action<JsonElement>? Brought;

    public Workstation(Func<IHostProcess> launch, string root, Action<Action> post)
    {
        this.post = post;
        this.root = root.Replace('\\', '/');
        Host = new HostClient(launch, root, post) { Prepare = Prepare };
        Art = new ArtStore(Host);
        Shell = Host.Open("shell");
        Host.Said += (what, with) =>
        {
            if (what != "notice") return;
            (with.GetProperty("isProblem").GetBoolean() ? Refused : Told)?.Invoke(with.GetProperty("text").GetString() ?? "");
        };
        Shell.Changed += _ => T.English = Shell.Value<string>("language") == "en";
    }

    /// <summary>Runs before the host opens the folder, off the interface thread.</summary>
    async Task Prepare(HostConnection connection)
    {
        var look = (await connection.Call<OldAppLook>("oldApp.look", new { root }))!;
        if (!look.IsUnfinished && !(look.IsNew && look.Found)) return;
        var answer = new TaskCompletionSource<bool>();
        post(async () => answer.SetResult(AskAboutOldData is { } ask && await ask(look)));
        if (!await answer.Task)
        {
            // Without a Recycle Bin the half-moved files stay beside the data; the owner should know where.
            if (look.IsUnfinished && await connection.Call<string>("oldApp.abandon", new { root }) is { Length: > 0 } kept)
                post(() => Refuse(T.Of($"搬到一半的檔案沒辦法放進資源回收筒，留在 {kept}。確定不需要後可以自己刪掉。",
                    $"The half-moved files could not go to the Recycle Bin. They are in {kept}; delete them once you are sure.")));
            return;
        }
        var report = await connection.Call("oldApp.bring", new { root });
        post(() => Brought?.Invoke(report));
    }

    /// <summary>For what the owner asked for. False when it did not happen; the reason has then been shown.</summary>
    public async Task<bool> Do(string call, object? with = null)
    {
        try { await Host.Call(call, with); return true; }
        catch (HostException error) { Refused?.Invoke(Words(error)); return false; }
    }

    /// <summary>Like <see cref="Do"/>, with an answer. Default when it did not happen.</summary>
    public async Task<TAnswer?> Ask<TAnswer>(string call, object? with = null)
    {
        try { return await Host.Call<TAnswer>(call, with); }
        catch (HostException error) { Refused?.Invoke(Words(error)); return default; }
    }

    public void Refuse(string words) => Refused?.Invoke(words);
    public void Tell(string words) => Told?.Invoke(words);

    public static string Words(HostException error) => error.Code switch
    {
        HostException.Gone => T.Of("核心剛剛中斷，不確定這個動作有沒有完成。請看一下結果，再決定要不要重做。",
            "The core just stopped. It is not certain whether this was done. Check the result before trying again."),
        "failed" when error.Detail.Length > 0 => error.Detail,
        _ when error.Detail.Length > 0 => error.Detail,
        _ => T.Of($"這個動作沒有完成（{error.Code}）。", $"This was not done ({error.Code})."),
    };
}
