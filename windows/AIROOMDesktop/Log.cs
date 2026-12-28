using System.Text;

namespace AIROOM.Desktop;

/// <summary>What went wrong, for the owner to send along. Never what anyone wrote.</summary>
internal static class Log
{
    static readonly Lock Gate = new();
    /// <summary>Empty until the program has chosen a place; nothing is written before that.</summary>
    public static string File { get; set; } = "";

    public static void Write(string message)
    {
        if (File.Length == 0) return;
        try
        {
            lock (Gate) System.IO.File.AppendAllText(File, $"{DateTimeOffset.Now:MM-dd HH:mm:ss.fff} {message}\n", Encoding.UTF8);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
