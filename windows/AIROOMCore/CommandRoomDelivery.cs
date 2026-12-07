using System.Diagnostics;
using System.Text.Json.Serialization;

namespace AIROOMCore;

public sealed record CommandRoomDeliveryPreview(Guid RoomID, string Branch, string Head, string OwnerRoot,
    string? Remote, string? GitHubRepo, string? ExistingBranch, string Changes, string Uncommitted);

public sealed record CommandRoomDeliveryRecord(string Branch, string Head, bool Pushed, bool PullRequestRequested,
    bool PushRequested, [property: JsonPropertyName("pullRequestURL")] string? PullRequestUrl,
    [property: JsonPropertyName("compareURL")] string? CompareUrl, bool Retired, IReadOnlyList<string> Problems,
    [property: JsonConverter(typeof(AppleDateConverter))] DateTimeOffset At)
{
    public string? RetainedFolder { get; init; }
}

public interface ICommandRoomPullRequests
{
    Task<string> OpenAsync(string repository, string branch, string title, string body, CancellationToken cancellation);
}

public sealed class CommandRoomDelivery(CommandRoomLocalCheckout locations, ICommandRoomFiles files,
    ICommandRoomGit git, ICommandRoomPullRequests pulls, ICommandRoomWorkspace? workspace = null)
{
    readonly ICommandRoomWorkspace ownerWorkspace = workspace ?? new CommandRoomWorkspace(git);

    public async Task<CommandRoomDeliveryPreview> PreviewAsync(CommandRoomSetupRecord room, CancellationToken cancellation)
    {
        if (room.Project is not null) throw new IOException("此指揮室已升級成專案。");
        await files.VerifyAsync(room, cancellation).ConfigureAwait(false);
        var local = locations.Locate(room);
        var source = await ownerWorkspace.InspectAsync(room.Folder, cancellation).ConfigureAwait(false);
        if (!string.Equals(source.Root, room.Folder, StringComparison.OrdinalIgnoreCase))
            throw new IOException("擁有者的 Git 根目錄已變更。");
        string[] scope = ["--git-dir", local.GitDirectory, "--work-tree", local.Folder];
        var baseHead = room.BaseHead ?? await FindStartingCommitAsync(local, scope, cancellation).ConfigureAwait(false);
        if (baseHead.Length is not (40 or 64) || !baseHead.All(char.IsAsciiHexDigit))
            throw new IOException("無法確認指揮室的起始提交。");
        var changes = await CheckAsync(local.Folder, [.. scope, "log", "-8", "--format=%h %s", "--name-status",
            "--no-renames", "--no-ext-diff", "--no-textconv", $"{baseHead}..{room.Head}"], cancellation).ConfigureAwait(false);
        var status = await CheckAsync(local.Folder, [.. scope, "status", "--porcelain=v1", "--untracked-files=all",
            "--ignored=matching"], cancellation).ConfigureAwait(false);
        var remote = await git.RunAsync(source.Root, ["remote", "get-url", "--push", "origin"], cancellation).ConfigureAwait(false);
        var branch = await git.RunAsync(source.Root, ["show-ref", "--verify", "--hash", "refs/heads/" + room.Branch], cancellation)
            .ConfigureAwait(false);
        var destination = remote.ExitCode == 0 ? remote.Output.Trim() : null;
        return new(room.Id, room.Branch, room.Head!, source.Root, destination, GitHubRepo(destination),
            branch.ExitCode == 0 ? branch.Output.Trim() : null, changes, status);
    }

    async Task<string> FindStartingCommitAsync(CommandRoomCheckout local, string[] scope, CancellationToken cancellation)
    {
        var baseline = await git.RunAsync(local.Folder,
            [.. scope, "rev-parse", "--verify", "refs/remotes/origin/HEAD^{commit}"], cancellation).ConfigureAwait(false);
        if (baseline.ExitCode == 0) return baseline.Output.Trim();
        var reflog = await CheckAsync(local.Folder, [.. scope, "reflog", "show", "--format=%H",
            "refs/heads/" + local.Branch], cancellation).ConfigureAwait(false);
        return reflog.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).LastOrDefault() ?? "";
    }

    public async Task<CommandRoomDeliveryRecord> DeliverAsync(CommandRoomSetupRecord room, CommandRoomDeliveryPreview approved,
        bool push, bool pullRequest, string title, string body, CancellationToken cancellation)
    {
        if (pullRequest && (!push || string.IsNullOrWhiteSpace(title)))
            throw new IOException("開啟 PR 前，請指定推送並填寫標題。");
        if (push && approved.GitHubRepo is null)
            throw new IOException("從指揮室推送需要 GitHub 的 HTTPS origin。");
        var current = await PreviewAsync(room, cancellation).ConfigureAwait(false);
        if (approved != current) throw new IOException("交付內容已變更，請重新預覽。");
        if (current.ExistingBranch is { } existing && !existing.Equals(current.Head, StringComparison.OrdinalIgnoreCase))
            throw new IOException("擁有者已存在同名分支，未覆蓋。");

        var local = locations.Locate(room);
        if (current.ExistingBranch is null)
        {
            await CheckAsync(current.OwnerRoot, ["fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                "--", local.GitDirectory, current.Head], cancellation).ConfigureAwait(false);
            cancellation.ThrowIfCancellationRequested();
            await CheckAsync(current.OwnerRoot, ["update-ref", "refs/heads/" + current.Branch, current.Head,
                new string('0', current.Head.Length)], CancellationToken.None).ConfigureAwait(false);
        }

        var problems = new List<string>();
        string? prUrl = null;
        string? compareUrl = null;
        var pushed = false;
        if (push && current.GitHubRepo is { } repository)
        {
            var remoteUrl = $"https://github.com/{repository}.git";
            try
            {
                cancellation.ThrowIfCancellationRequested();
                var remoteRef = "refs/heads/" + current.Branch;
                string[] network = ["--git-dir", local.GitDirectory, "-c", "protocol.file.allow=never",
                    "-c", "protocol.https.allow=always", "-c", "credential.helper=manager"];
                var heads = await CheckAsync(local.Folder, [.. network, "ls-remote", "--heads", "--", remoteUrl, remoteRef],
                    cancellation).ConfigureAwait(false);
                if (heads.Length == 0)
                    await CheckAsync(local.Folder, [.. network, "push", $"--force-with-lease={remoteRef}:",
                        "--", remoteUrl, $"{current.Head}:{remoteRef}"], cancellation).ConfigureAwait(false);
                else if (!string.Equals(heads.TrimEnd('\r', '\n'), $"{current.Head}\t{remoteRef}", StringComparison.Ordinal))
                    throw new IOException("遠端已有同名分支，未覆蓋。");
                pushed = true;
                compareUrl = $"https://github.com/{repository}/compare/{Uri.EscapeDataString(current.Branch)}?expand=1";
                if (pullRequest)
                    prUrl = await pulls.OpenAsync(repository, current.Branch, title, body, cancellation).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
            {
                problems.Add("遠端作業已取消，請核對 GitHub 的分支與 PR。");
            }
            catch (IOException error)
            {
                problems.Add(CommandRoomProtocol.Text(error.Message, 600));
            }
        }
        return new(current.Branch, current.Head, pushed, pullRequest, push, prUrl, compareUrl,
            false, problems, DateTimeOffset.Now);
    }

    static string? GitHubRepo(string? remote)
    {
        if (!Uri.TryCreate(remote, UriKind.Absolute, out var url) || url.Scheme != "https" || url.Host != "github.com"
            || !url.IsDefaultPort || url.UserInfo.Length != 0 || url.Query.Length != 0 || url.Fragment.Length != 0) return null;
        var path = url.AbsolutePath.Trim('/');
        if (path.EndsWith(".git", StringComparison.OrdinalIgnoreCase)) path = path[..^4];
        var parts = path.Split('/');
        return parts.Length == 2 && parts.All(part => part.Length > 0 && part is not "." and not ".."
            && part.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or '.')) ? path : null;
    }

    async Task<string> CheckAsync(string root, IReadOnlyList<string> args, CancellationToken cancellation)
    {
        var result = await git.RunAsync(root, args, cancellation).ConfigureAwait(false);
        if (result.ExitCode != 0) throw new IOException($"Git 交付失敗。{CommandRoomProtocol.Text(result.Error.Trim(), 500)}");
        return result.Output;
    }
}

public sealed class CommandRoomGitHubPullRequests : ICommandRoomPullRequests
{
    public async Task<string> OpenAsync(string repository, string branch, string title, string body, CancellationToken cancellation)
    {
        var gh = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)
            .Select(path => path.Trim().Trim('"')).Where(Path.IsPathFullyQualified)
            .Select(path => Path.Combine(path, "gh.exe")).FirstOrDefault(File.Exists)
            ?? throw new IOException("請安裝並登入 GitHub CLI，或使用交付紀錄的比較連結。");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromMinutes(2));
        var start = new ProcessStartInfo(gh)
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
            RedirectStandardOutput = true, RedirectStandardError = true,
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        };
        start.Environment["GH_PROMPT_DISABLED"] = "1";
        string[] args = ["pr", "create", "--repo", "github.com/" + repository, "--head", branch, "--title", title, "--body-file", "-"];
        foreach (var arg in args) start.ArgumentList.Add(arg);
        try
        {
            using var process = Process.Start(start) ?? throw new IOException("無法啟動 GitHub CLI。");
            try
            {
                var output = process.StandardOutput.ReadToEndAsync(deadline.Token);
                var error = process.StandardError.ReadToEndAsync(deadline.Token);
                await process.StandardInput.WriteAsync(body.AsMemory(), deadline.Token).ConfigureAwait(false);
                process.StandardInput.Close();
                await process.WaitForExitAsync(deadline.Token).ConfigureAwait(false);
                var url = (await output.ConfigureAwait(false)).Trim();
                var detail = await error.ConfigureAwait(false);
                if (process.ExitCode != 0 || !url.StartsWith($"https://github.com/{repository}/pull/", StringComparison.OrdinalIgnoreCase))
                    throw new IOException($"GitHub 未確認建立 PR。{CommandRoomProtocol.Text(detail.Trim(), 400)}");
                return url;
            }
            catch (OperationCanceledException)
            {
                try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
                catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { }
                cancellation.ThrowIfCancellationRequested();
                throw new IOException("GitHub 未在時限內確認 PR。");
            }
        }
        catch (System.ComponentModel.Win32Exception error)
        {
            throw new IOException("無法啟動 GitHub CLI。", error);
        }
    }
}
