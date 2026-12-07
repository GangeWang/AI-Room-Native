using System.Security.Cryptography;
using System.Text;

namespace AIROOMCore;

public interface ICommandRoomFiles
{
    Task<string> VerifyAsync(CommandRoomSetupRecord room, CancellationToken cancellation);
    Task<CommandRoomFileReview?> ReviewAsync(CommandRoomSetupRecord room, CommandRoomEdit edit, CancellationToken cancellation);
    Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review, CancellationToken cancellation);
}

/// <summary>Resolves a locally created room to its fixed work tree and private Git directory.</summary>
public sealed class CommandRoomLocalCheckout(string storage)
{
    const string Prefix = "command-room/";
    public static bool OwnedBranch(Guid id, string branch)
    {
        if (string.IsNullOrEmpty(branch) || !branch.StartsWith(Prefix, StringComparison.Ordinal)) return false;
        var name = branch[Prefix.Length..];
        return name.Length is > 33 and <= 80 && name.EndsWith("-" + id.ToString("N"), StringComparison.Ordinal)
            && name.All(c => char.IsAsciiLetterOrDigit(c) || c == '-');
    }

    public CommandRoomCheckout Locate(CommandRoomSetupRecord room)
    {
        if (!OwnedBranch(room.Id, room.Branch) || room.Head is not { Length: 40 or 64 }
            || !room.Head.All(char.IsAsciiHexDigit) || !Path.IsPathFullyQualified(room.Folder))
            throw new IOException("此指揮室沒有可驗證的本機工作區。");
        var root = Path.GetFullPath(room.Folder);
        var work = Path.Combine(root, CommandRoomCheckout.WorkArea, room.Branch[Prefix.Length..]);
        var git = Path.Combine(Path.GetFullPath(storage), $"{room.Id:N}.git");
        // The work tree only contains Git's pointer. Use the private directory explicitly for all commands.
        WorkspaceFileTransaction.RequirePlainDirectory(work);
        WorkspaceFileTransaction.RequirePlainDirectory(git);
        var pointer = WorkspaceFileTransaction.ExistingFile(work, ".git");
        if (pointer is null || new FileInfo(pointer).Length > 4096) throw new IOException("指揮室的 .git 指標無效。");
        var line = File.ReadAllText(pointer).TrimEnd('\r', '\n');
        if (!line.StartsWith("gitdir: ", StringComparison.Ordinal)
            || !string.Equals(Path.GetFullPath(line[8..], work), git, StringComparison.OrdinalIgnoreCase)
            || Path.Exists(Path.Combine(git, "commondir")))
            throw new IOException("指揮室的 .git 指標已變更。");
        return new(room.Branch, work, git);
    }
}

/// <summary>Reviews and commits individual text changes in the room's private repository.</summary>
public sealed class CommandRoomFiles(CommandRoomLocalCheckout checkout, ICommandRoomGit git) : ICommandRoomFiles, ICommandRoomWorktree
{
    public async Task<string> VerifyAsync(CommandRoomSetupRecord room, CancellationToken cancellation)
    {
        var local = checkout.Locate(room);
        var head = (await ScopedAsync(local, ["rev-parse", "--verify", "HEAD^{commit}"], cancellation).ConfigureAwait(false)).Trim();
        var branch = (await ScopedAsync(local, ["symbolic-ref", "HEAD"], cancellation).ConfigureAwait(false)).Trim();
        if (!string.Equals(room.Head, head, StringComparison.OrdinalIgnoreCase) || branch != "refs/heads/" + room.Branch)
            throw new IOException("指揮室分支或 HEAD 已在 App 外變更。");
        return local.Folder;
    }

    public async Task<CommandRoomFileReview?> ReviewAsync(CommandRoomSetupRecord room, CommandRoomEdit edit,
        CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(edit.Path);
        if (path != edit.Path) throw new IOException("提案路徑已變更。");
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var local = checkout.Locate(room);
        var status = await ScopedAsync(local, ["--literal-pathspecs", "status", "--porcelain=v1",
            "--untracked-files=all", "--ignored=matching", "-z", "--", path], cancellation).ConfigureAwait(false);
        if (status.Length > 0) throw new IOException($"檔案有未提交或被忽略的變更：{path}");
        var before = Read(work, path);
        if (before.Text == edit.Content) return null;
        return new(edit with { Path = path }, before.Hash, before.Text, CommandRoomPath.Risk(edit, before.Text));
    }

    public async Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(review.Edit.Path);
        if (path != review.Edit.Path) throw new IOException("提案路徑已變更。");
        if (review.AppliedHash is null)
        {
            var current = await ReviewAsync(room, review.Edit, cancellation).ConfigureAwait(false);
            if (current is null || current.BeforeHash != review.BeforeHash || current.Risk != review.Risk)
                throw new IOException("提案的檔案內容已變更，請重新派工。");
        }
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var local = checkout.Locate(room);
        var source = Read(work, path);
        var hash = review.AppliedHash ?? review.BeforeHash;
        if (source.Hash != hash || (review.AppliedHash is not null && source.Text != review.Edit.Content))
            throw new IOException("提案的檔案內容已變更。");
        if ((await ScopedAsync(local, ["diff", "--cached", "--name-only", "--no-renames", "-z"], cancellation)
            .ConfigureAwait(false)).Length != 0)
            throw new IOException("指揮室已有暫存變更，請先核對 Git 狀態。");

        var scratch = Directory.CreateTempSubdirectory("airoom-commit-").FullName;
        var journal = Path.Combine(scratch, "apply.json");
        try
        {
            var after = Directory.CreateDirectory(Path.Combine(scratch, "after")).FullName;
            WriteCopy(after, path, review.Edit.Content is { } text ? Encoding.UTF8.GetBytes(text) : null);
            cancellation.ThrowIfCancellationRequested();
            if (review.AppliedHash is null) Apply(work, path, source.Bytes, after, scratch, journal);
            var verifiedFile = review.Edit.Content is null ? null : Path.Combine(after, path);
            return await CommitWorkingFileAsync(room, task, review, local, verifiedFile).ConfigureAwait(false);
        }
        finally
        {
            if (!File.Exists(journal)) Directory.Delete(scratch, recursive: true);
        }
    }

    public async Task<CommandRoomFileReview?> WriteInPlaceAsync(CommandRoomSetupRecord room, CommandRoomEdit edit,
        CommandRoomFileReview? previous, CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(edit.Path);
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var source = Read(work, path);
        if (previous is null)
        {
            previous = await ReviewAsync(room, edit with { Path = path }, cancellation).ConfigureAwait(false);
            if (previous is null) return null;
        }
        if (source.Hash != (previous.AppliedHash ?? previous.BeforeHash) || previous.Edit.Path != path)
            throw new IOException("工作區的檔案已變更，請由擁有者處理。");

        var scratch = Directory.CreateTempSubdirectory("airoom-edit-").FullName;
        var journal = Path.Combine(scratch, "apply.json");
        try
        {
            var data = edit.Content is null ? null : Encoding.UTF8.GetBytes(edit.Content);
            if (data is { Length: > 262_144 } || (edit.Content is { } text && (text.Contains('\0') || PrivacyGuard.ContainsSecrets(text))))
                throw new IOException("檔案過大、含非文字資料或可能含有機密。");
            var after = Directory.CreateDirectory(Path.Combine(scratch, "after")).FullName;
            WriteCopy(after, path, data);
            cancellation.ThrowIfCancellationRequested();
            Apply(work, path, source.Bytes, after, scratch, journal);
            return new(edit with { Path = path }, previous.BeforeHash, previous.Before, CommandRoomPath.Risk(edit, previous.Before),
                data is null ? "absent" : Convert.ToHexString(SHA256.HashData(data)));
        }
        finally
        {
            if (!File.Exists(journal)) Directory.Delete(scratch, recursive: true);
        }
    }

    static void Apply(string work, string path, byte[]? source, string after, string scratch, string journal)
    {
        var before = Directory.CreateDirectory(Path.Combine(scratch, "before")).FullName;
        WriteCopy(before, path, source);
        WorkspaceFileTransaction.Apply(work, before, after, [path], journal);
    }

    async Task<string> CommitWorkingFileAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        CommandRoomCheckout local, string? verifiedFile)
    {
        var path = review.Edit.Path;
        try
        {
            var token = CancellationToken.None;
            await ScopedAsync(local, ["--literal-pathspecs", "add", "-A", "--", path], token).ConfigureAwait(false);
            var tree = (await ScopedAsync(local, ["write-tree"], token).ConfigureAwait(false)).Trim();
            var changes = (await ScopedAsync(local, ["diff-tree", "--no-commit-id", "-r", "--name-only",
                "--no-renames", "-z", room.Head!, tree], token).ConfigureAwait(false))
                .Split('\0', StringSplitOptions.RemoveEmptyEntries);
            if (changes.Length != 1 || changes[0] != path)
                throw new IOException("Git 暫存區的內容與核准的檔案不符。");
            var entry = await ScopedAsync(local, ["--literal-pathspecs", "ls-tree", "-rz", tree, "--", path], token)
                .ConfigureAwait(false);
            if (review.Edit.Content is null)
            {
                if (entry.Length != 0) throw new IOException("Git 暫存區的檔案尚未移除。");
            }
            else
            {
                var expected = (await ScopedAsync(local, ["hash-object", "--no-filters", "--",
                    verifiedFile!], token).ConfigureAwait(false)).Trim();
                var tab = entry.IndexOf('\t');
                var header = tab > 0 ? entry[..tab].Split(' ') : [];
                if (header.Length != 3 || header[0] is not ("100644" or "100755") || header[1] != "blob"
                    || header[2] != expected)
                    throw new IOException("Git 暫存內容與核准的文字不同。");
            }
            var message = string.IsNullOrWhiteSpace(review.Edit.Message) ? $"Update {path}" : review.Edit.Message;
            var commit = (await ScopedAsync(local, ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost",
                "-c", "commit.gpgsign=false", "commit-tree", tree, "-p", room.Head!, "-m",
                $"{message}\n\nAIROOM-Room: {room.Id}\nAIROOM-Task: {task.Id}\nAIROOM-Member: {task.Member.RawValue}"],
                token).ConfigureAwait(false)).Trim();
            await ScopedAsync(local, ["update-ref", "refs/heads/" + room.Branch, commit, room.Head!], token)
                .ConfigureAwait(false);
            return commit;
        }
        catch (Exception error)
        {
            // The clone retains any uncommitted change when the reference cannot be updated safely.
            throw new IOException($"提交未能確認，請核對工作區的檔案與暫存區。{error.Message}", error);
        }
    }

    internal async Task<string> ScopedAsync(CommandRoomCheckout local, IReadOnlyList<string> arguments, CancellationToken cancellation)
    {
        var result = await git.RunAsync(local.Folder, ["--git-dir", local.GitDirectory, "--work-tree", local.Folder, .. arguments],
            cancellation).ConfigureAwait(false);
        if (result.ExitCode != 0) throw new IOException($"Git 操作失敗。{CommandRoomProtocol.Text(result.Error.Trim(), 400)}");
        return result.Output;
    }

    static (byte[]? Bytes, string? Text, string Hash) Read(string work, string path)
    {
        var file = WorkspaceFileTransaction.ExistingFile(work, path);
        if (file is null) return (null, null, "absent");
        if (new FileInfo(file).Length > 262_144) throw new IOException($"檔案過大，請由擁有者處理：{path}");
        var data = File.ReadAllBytes(file);
        if (Array.IndexOf(data, (byte)0) >= 0) throw new IOException($"此提案只支援文字檔：{path}");
        var text = new UTF8Encoding(false, true).GetString(data);
        if (PrivacyGuard.ContainsSecrets(text)) throw new IOException($"檔案可能含有機密：{path}");
        return (data, text, Convert.ToHexString(SHA256.HashData(data)));
    }

    static void WriteCopy(string target, string path, byte[]? bytes)
    {
        if (bytes is null) return;
        var file = Path.Combine(target, path);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        File.WriteAllBytes(file, bytes);
    }
}
