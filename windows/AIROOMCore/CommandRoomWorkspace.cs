using System.Text;

namespace AIROOMCore;

/// <summary>Prepares an independent checkout of an existing, explicitly selected local Git repository.</summary>
public sealed class CommandRoomWorkspace(ICommandRoomGit? git = null) : ICommandRoomWorkspace, ICommandRoomInitializer
{
    const string WorkArea = CommandRoomCheckout.WorkArea;
    const string ExcludeLine = "/" + WorkArea + "/";
    readonly ICommandRoomGit runner = git ?? new CommandRoomGitProcess();

    public async Task<CommandRoomRepository> InspectAsync(string folder, CancellationToken cancellation = default)
    {
        var selected = Path.GetFullPath(folder);
        RequirePlainDirectory(selected);
        var top = await runner.RunAsync(selected, ["rev-parse", "--show-toplevel"], cancellation).ConfigureAwait(false);
        if (top.ExitCode != 0 || string.IsNullOrWhiteSpace(top.Output))
        {
            for (var current = new DirectoryInfo(selected); current is not null; current = current.Parent)
                if (Path.Exists(Path.Combine(current.FullName, ".git")))
                    throw new IOException("無法開啟此 Git 專案。");
            return new(selected, "");
        }
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(top.Output.TrimEnd('\r', '\n')));
        RequirePlainDirectory(root);
        if (Directory.Exists(Path.Combine(root, ".git"))) RequirePlainDirectory(Path.Combine(root, ".git"));
        else if (WorkspaceFileTransaction.ExistingFile(root, ".git") is null)
            throw new IOException("無法確認 Git 工作目錄的資料位置。");
        var head = await runner.RunAsync(root, ["rev-parse", "--verify", "HEAD^{commit}"], cancellation)
            .ConfigureAwait(false);
        var commit = head.Output.Trim();
        if (head.ExitCode != 0 || !IsObjectId(commit))
            throw new IOException("這個 Git 專案還沒有可用的提交紀錄。");
        return new(root, commit);
    }

    public async Task<CommandRoomRepository> InitializeAsync(string folder, CancellationToken cancellation)
    {
        var source = await InspectAsync(folder, cancellation).ConfigureAwait(false);
        if (source.Commit.Length != 0 || Path.Exists(Path.Combine(source.Root, WorkArea)))
            throw new IOException("資料夾已變更，請重新確認 Git 初始化。");
        return await new CommandRoomGitInitializer(runner).InitializeAsync(source.Root, cancellation).ConfigureAwait(false);
    }

    public async Task PrepareAsync(CommandRoomRepository repository, CommandRoomCheckout checkout,
        CancellationToken cancellation)
    {
        var current = await InspectAsync(repository.Root, cancellation).ConfigureAwait(false);
        if (!PathEquals(repository.Root, current.Root) || current.Commit != repository.Commit)
            throw new IOException("專案的最新提交已變更，請重新確認要使用的提交。");

        var work = Path.GetFullPath(checkout.Folder);
        var gitDirectory = Path.GetFullPath(checkout.GitDirectory);
        var workArea = Path.Combine(current.Root, WorkArea);
        if (!PathEquals(Path.GetDirectoryName(work), workArea)
            || checkout.Branch != $"command-room/{Path.GetFileName(work)}"
            || IsWithin(current.Root, gitDirectory) || IsWithin(gitDirectory, current.Root))
            throw new IOException("工作區路徑與指揮室分支不相符。");
        if (Path.Exists(work) || Path.Exists(gitDirectory))
            throw new IOException("指揮室工作區已存在，已保留現有檔案。");

        cancellation.ThrowIfCancellationRequested();
        var common = await CheckAsync(current.Root, ["rev-parse", "--path-format=absolute", "--git-common-dir"],
            "無法確認 Git 共用資料位置。", cancellation).ConfigureAwait(false);
        var metadata = Path.GetFullPath(common.TrimEnd('\r', '\n'), current.Root);
        RequirePlainDirectory(metadata);
        AddWorkAreaExclusion(metadata);
        await CheckAsync(current.Root, ["check-ignore", "--no-index", "--", WorkArea + "/"],
            "無法確認 Git 已排除指揮室工作區。", cancellation).ConfigureAwait(false);
        CreatePlainDirectory(workArea);
        CreatePlainDirectory(Path.GetDirectoryName(gitDirectory)!);

        await CheckAsync(workArea, ["clone", "--quiet", "--no-local", "--single-branch", "--no-tags",
            "--no-checkout", "--template=", "--separate-git-dir", gitDirectory, "--", current.Root, work],
            "無法複製 Git 專案。", cancellation).ConfigureAwait(false);
        RequirePlainDirectory(work);
        RequirePlainDirectory(gitDirectory);
        string[] scoped = ["--git-dir", gitDirectory, "--work-tree", work];
        var clonedHead = await CheckAsync(work, [.. scoped, "rev-parse", "--verify", "HEAD^{commit}"],
            "無法確認工作區的提交。", cancellation).ConfigureAwait(false);
        if (clonedHead.Trim() != current.Commit)
            throw new IOException("複製時專案的最新提交已變更，已保留工作區。");
        await CheckAsync(work, [.. scoped, "checkout", "--quiet", "--no-recurse-submodules", "-b",
            checkout.Branch, current.Commit], "無法建立指揮室分支。", cancellation).ConfigureAwait(false);
    }

    static void AddWorkAreaExclusion(string metadata)
    {
        var info = Path.Combine(metadata, "info");
        CreatePlainDirectory(info);
        var exclude = Path.Combine(info, "exclude");
        _ = WorkspaceFileTransaction.ExistingFile(info, "exclude");
        using var file = new FileStream(exclude, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.Read);
        using var reader = new StreamReader(file, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
        while (reader.ReadLine() is { } line)
        {
            if (line == ExcludeLine) return;
        }
        file.Seek(0, SeekOrigin.End);
        file.Write(Encoding.UTF8.GetBytes($"\n{ExcludeLine}\n"));
        file.Flush(flushToDisk: true);
    }

    async Task<string> CheckAsync(string folder, string[] arguments, string error, CancellationToken cancellation)
    {
        var result = await runner.RunAsync(folder, arguments, cancellation).ConfigureAwait(false);
        if (result.ExitCode == 0) return result.Output;
        var detail = PrivacyGuard.Redact(result.Error.Trim());
        throw new IOException(detail.Length == 0 ? error : $"{error} {detail[..Math.Min(400, detail.Length)]}");
    }

    static void CreatePlainDirectory(string path)
    {
        // Verify the nearest existing ancestor before creating children.
        var ancestor = new DirectoryInfo(path);
        while (!ancestor.Exists && ancestor.Parent is { } parent) ancestor = parent;
        RequirePlainDirectory(ancestor.FullName);
        Directory.CreateDirectory(path);
        RequirePlainDirectory(path);
    }

    static void RequirePlainDirectory(string path)
    {
        try { WorkspaceFileTransaction.RequirePlainDirectory(path); }
        catch (WorkspaceError error) { throw new IOException(error.Message, error); }
    }

    static bool IsObjectId(string value) => value.Length is 40 or 64 && value.All(char.IsAsciiHexDigit);
    static bool PathEquals(string? left, string right) => string.Equals(left, right, StringComparison.OrdinalIgnoreCase);
    static bool IsWithin(string parent, string path) => PathEquals(path, parent)
        || path.StartsWith(Path.EndsInDirectorySeparator(parent) ? parent : parent + Path.DirectorySeparatorChar,
            StringComparison.OrdinalIgnoreCase);
}
