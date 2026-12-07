using System.Diagnostics;
using System.Text;

namespace AIROOMCore;

public sealed record CommandRoomGitResult(int ExitCode, string Output, string Error);

public interface ICommandRoomGit
{
    Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments,
        CancellationToken cancellation);

    Task<CommandRoomGitResult> RunWithIndexAsync(string folder, IReadOnlyList<string> arguments, string indexFile,
        CancellationToken cancellation) => throw new NotSupportedException("此 Git 程序無法使用隔離暫存區。");
}

/// <summary>Runs noninteractive Git commands with a deadline for the process and its pipes.</summary>
public sealed class CommandRoomGitProcess(string? executable = null, TimeSpan? timeout = null) : ICommandRoomGit
{
    public Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments, CancellationToken cancellation) =>
        RunAsync(folder, arguments, null, cancellation);

    public Task<CommandRoomGitResult> RunWithIndexAsync(string folder, IReadOnlyList<string> arguments, string indexFile,
        CancellationToken cancellation) => RunAsync(folder, arguments, Path.GetFullPath(indexFile), cancellation);

    async Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments, string? indexFile,
        CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        var binary = executable ?? LocateGit() ?? throw new IOException("找不到 Git for Windows。");
        var start = new ProcessStartInfo(Path.GetFullPath(binary))
        {
            WorkingDirectory = folder,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        start.Environment.Clear();
        if (indexFile is not null) start.Environment["GIT_INDEX_FILE"] = indexFile;
        foreach (var name in new[] { "SystemRoot", "WINDIR", "TEMP", "TMP" })
            if (Environment.GetEnvironmentVariable(name) is { Length: > 0 } value) start.Environment[name] = value;
        start.Environment["PATH"] = string.Join(Path.PathSeparator, Path.GetDirectoryName(binary),
            Environment.GetFolderPath(Environment.SpecialFolder.System));
        start.Environment["GIT_TERMINAL_PROMPT"] = "0";
        start.Environment["GIT_CONFIG_NOSYSTEM"] = "1";
        start.Environment["GIT_CONFIG_GLOBAL"] = "NUL";
        start.Environment["GIT_ATTR_NOSYSTEM"] = "1";
        start.Environment["GIT_LFS_SKIP_SMUDGE"] = "1";
        start.Environment["GIT_OPTIONAL_LOCKS"] = "0";
        start.Environment["GCM_INTERACTIVE"] = "Never";
        string[] defaults = ["-c", "core.hooksPath=NUL", "-c", "core.fsmonitor=false",
            "-c", "core.longpaths=true", "-c", "protocol.allow=never", "-c", "protocol.file.allow=always"];
        foreach (var argument in defaults) start.ArgumentList.Add(argument);
        foreach (var argument in arguments) start.ArgumentList.Add(argument);

        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(timeout ?? TimeSpan.FromMinutes(2));
        using var process = new Process { StartInfo = start };
        try
        {
            if (!process.Start()) throw new IOException("無法啟動 Git。");
        }
        catch (System.ComponentModel.Win32Exception failure)
        {
            throw new IOException("無法啟動 Git for Windows。", failure);
        }
        process.StandardInput.Close();
        try
        {
            var stdout = process.StandardOutput.ReadToEndAsync(deadline.Token);
            var stderr = process.StandardError.ReadToEndAsync(deadline.Token);
            await Task.WhenAll(process.WaitForExitAsync(deadline.Token), stdout, stderr).WaitAsync(deadline.Token)
                .ConfigureAwait(false);
            return new(process.ExitCode, await stdout.ConfigureAwait(false), await stderr.ConfigureAwait(false));
        }
        catch (OperationCanceledException)
        {
            try
            {
                if (!process.HasExited) process.Kill(entireProcessTree: true);
                await process.WaitForExitAsync(CancellationToken.None).WaitAsync(TimeSpan.FromSeconds(2), CancellationToken.None)
                    .ConfigureAwait(false);
            }
            catch (Exception failure) when (failure is InvalidOperationException or TimeoutException
                or System.ComponentModel.Win32Exception) { }
            cancellation.ThrowIfCancellationRequested();
            throw new IOException("Git 操作已逾時。已保留工作區檔案。");
        }
    }

    static string? LocateGit()
    {
        string[] installed = [Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)];
        var configured = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)
            .Select(directory => directory.Trim().Trim('"')).Where(Path.IsPathFullyQualified);
        return installed.Where(root => root.Length > 0).Select(root => Path.Combine(root, "Git", "cmd"))
            .Concat(configured).Select(directory => Path.Combine(directory, "git.exe")).FirstOrDefault(File.Exists);
    }
}
