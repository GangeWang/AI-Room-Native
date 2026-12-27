using System.Diagnostics;
using AIROOM.Desktop;

namespace AIROOM.Pictures;

/// <summary>WinUI retains resources after a hidden window closes. Keep a full
/// gallery within the memory budget of a small set of previews.</summary>
internal static class PictureBatches
{
    const int BatchSize = 8;
    const string Exact = "--render-batch";

    public static bool IsWorker(string[] args) => args.Length > 2 && args[2] == Exact;

    public static string[] SelectFiles(string[] args)
    {
        var files = Directory.GetFiles(args[0], "*.json").Order();
        if (!IsWorker(args))
        {
            var filters = args[2..];
            return [.. files.Where(file => filters.Length == 0 || filters.Any(Path.GetFileName(file).Contains))];
        }

        // Workers accept only basenames in the original directory. A removed
        // sample must fail the run rather than silently reduce coverage.
        var names = args[3..];
        var selected = files.Where(file => names.Contains(Path.GetFileName(file))).ToArray();
        if (names.Length is 0 or > BatchSize || selected.Length != names.Length)
            throw new InvalidDataException("Missing or invalid sample batch.");
        return selected;
    }

    public static int? Run(string[] args, string[] files)
    {
        if (files.Length <= BatchSize) return null;
        var exe = Environment.ProcessPath ?? throw new InvalidOperationException("Missing preview executable.");
        foreach (var batch in files.Chunk(BatchSize))
        {
            var start = new ProcessStartInfo(exe)
            {
                UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden
            };
            if (Path.GetFileNameWithoutExtension(exe).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
                start.ArgumentList.Add(typeof(Program).Assembly.Location);
            start.ArgumentList.Add(args[0]);
            start.ArgumentList.Add(args[1]);
            start.ArgumentList.Add(Exact);
            foreach (var file in batch) start.ArgumentList.Add(Path.GetFileName(file));

            using var worker = Process.Start(start) ?? throw new InvalidOperationException("Could not start preview batch.");
            worker.WaitForExit();
            if (worker.ExitCode != 0)
            {
                Log.Write($"FAIL preview batch starting at {Path.GetFileName(batch[0])}, exit {worker.ExitCode}.");
                return 1;
            }
        }
        return 0;
    }
}
