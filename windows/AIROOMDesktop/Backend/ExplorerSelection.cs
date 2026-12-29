using System.Runtime.InteropServices;

namespace AIROOM.Desktop.Backend;

/// <summary>Select the item in its parent folder. Explorer's command line can open the
/// desktop instead of the requested path, even when the process starts successfully.</summary>
internal static class ExplorerSelection
{
    public static bool Reveal(string path) => Reveal(path, Path.Exists, WindowsExplorerShell.Instance);

    internal static bool Reveal(string path, Func<string, bool> exists, IExplorerShell shell)
    {
        var target = ShellPath(path);
        if (target is null || !exists(target)) return false;

        // S_FALSE still owns one COM initialization. Parsing, resolution and
        // selection, in contrast, must each return S_OK for the requested item.
        if (shell.Initialize() < 0) return false;
        nint item = 0;
        try
        {
            if (shell.Parse(target, out item) != 0 || item == 0) return false;
            if (shell.GetPath(item, out var resolved) != 0) return false;
            return Matches(target, ShellPath(resolved), shell) && shell.Open(item) == 0;
        }
        catch (COMException) { return false; }
        finally
        {
            if (item != 0) shell.Release(item);
            shell.Uninitialize();
        }
    }

    static bool Matches(string target, string? resolved, IExplorerShell shell)
    {
        if (resolved is null) return false;
        if (string.Equals(target, resolved, StringComparison.OrdinalIgnoreCase)) return true;

        // On volumes with 8.3 names, the Shell may return a short alias instead
        // of the extended name. Ask Windows about the original target only.
        if (target.Length < 260 || target[1] != ':' || resolved.Length >= target.Length ||
            !string.Equals(Path.GetPathRoot(target), Path.GetPathRoot(resolved), StringComparison.OrdinalIgnoreCase))
            return false;
        return string.Equals(ShellPath(shell.ShortName(target)), resolved, StringComparison.OrdinalIgnoreCase);
    }

    // The Shell can return an extended drive or UNC name but expects a plain
    // name on input. Never turn a device namespace into a filesystem target.
    static string? ShellPath(string? path)
    {
        if (string.IsNullOrEmpty(path) || path.Contains('"')) return null;
        path = path.Replace('/', '\\');
        if (path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
            path = @"\\" + path[8..];
        else if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
        {
            if (path.Length < 7 || !char.IsAsciiLetter(path[4]) || path[5] != ':' || path[6] != '\\') return null;
            path = path[4..];
        }
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\.\", StringComparison.Ordinal)
            || path.StartsWith(@"\\?\", StringComparison.Ordinal)) return null;
        // Plain Win32 names can silently trim dots and spaces from components.
        if (path.Split('\\').Any(part => part.EndsWith('.') || part.EndsWith(' '))) return null;
        return Path.TrimEndingDirectorySeparator(path);
    }
}

internal interface IExplorerShell
{
    int Initialize();
    int Parse(string path, out nint item);
    int GetPath(nint item, out string? path);
    string? ShortName(string target);
    int Open(nint item);
    void Release(nint item);
    void Uninitialize();
}

internal sealed class WindowsExplorerShell(Func<nint, int> open) : IExplorerShell
{
    // With zero children the absolute ID identifies the one file or folder to select.
    internal static readonly WindowsExplorerShell Instance = new(item => SHOpenFolderAndSelectItems(item, 0, 0, 0));

    // A WinUI thread already uses STA. A background worker normally uses MTA.
    public int Initialize() =>
        CoInitializeEx(0, Thread.CurrentThread.GetApartmentState() == ApartmentState.STA ? 2u : 0u);

    public int Parse(string path, out nint item) => SHParseDisplayName(path, 0, out item, 0, 0);

    public int GetPath(nint item, out string? path)
    {
        const uint fileSystemPath = 0x80058000; // SIGDN_FILESYSPATH
        var result = SHGetNameFromIDList(item, fileSystemPath, out var name);
        try
        {
            path = result == 0 && name != 0 ? Marshal.PtrToStringUni(name) : null;
            return result;
        }
        finally
        {
            Marshal.FreeCoTaskMem(name);
        }
    }

    public string? ShortName(string target)
    {
        var buffer = new char[32768];
        var count = GetShortPathNameW(@"\\?\" + target, buffer, (uint)buffer.Length);
        return count > 0 && count < buffer.Length ? new string(buffer, 0, (int)count) : null;
    }

    public int Open(nint item) => open(item);
    public void Release(nint item) => Marshal.FreeCoTaskMem(item);
    public void Uninitialize() => CoUninitialize();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern uint GetShortPathNameW(string path, [Out] char[] buffer, uint length);

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(nint reserved, uint apartment);

    [DllImport("ole32.dll")]
    static extern void CoUninitialize();

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int SHParseDisplayName(string path, nint context, out nint item, uint attributes, nint result);

    [DllImport("shell32.dll")]
    static extern int SHGetNameFromIDList(nint item, uint format, out nint name);

    [DllImport("shell32.dll")]
    static extern int SHOpenFolderAndSelectItems(nint item, uint count, nint children, uint flags);
}
