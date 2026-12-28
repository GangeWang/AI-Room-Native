using System.Diagnostics;

namespace AIROOM.Client;

/// <summary>A running host: its two streams, and a way to be rid of it.</summary>
public interface IHostProcess : IDisposable
{
    Stream Input { get; }
    Stream Output { get; }
    /// <summary>For one that does not end by itself after its input was closed.</summary>
    void Kill();
}

/// <summary>`airoom-host.exe` without a window. It ends by itself when this program does, after a last save.</summary>
public sealed class HostProcess : IHostProcess
{
    private readonly Process process;

    public HostProcess(string executable, IReadOnlyDictionary<string, string?>? environment = null)
        : this(executable, environment, inheritEnvironment: true) { }

    /// <summary>With inheritance off only the supplied environment reaches the host.</summary>
    public HostProcess(string executable, IReadOnlyDictionary<string, string?>? environment, bool inheritEnvironment)
    {
        var start = new ProcessStartInfo(executable)
        {
            CreateNoWindow = true, UseShellExecute = false,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            WorkingDirectory = Path.GetDirectoryName(executable)!
        };
        if (!inheritEnvironment) start.Environment.Clear();
        if (environment != null)
            foreach (var (name, value) in environment) start.Environment[name] = value;
        process = Process.Start(start)!;
        Id = process.Id;
        process.ErrorDataReceived += (_, line) => { if (line.Data is { } text) Trace.WriteLine(text, "airoom-host"); };
        process.BeginErrorReadLine();
    }

    /// <summary>Still known after this object let go of the process.</summary>
    public int Id { get; }
    public Stream Input => process.StandardInput.BaseStream;
    public Stream Output => process.StandardOutput.BaseStream;
    public void Kill() { try { process.Kill(); } catch (InvalidOperationException) { } }
    public void Dispose() => process.Dispose();
}
