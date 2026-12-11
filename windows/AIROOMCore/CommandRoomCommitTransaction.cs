using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace AIROOMCore;

/// <summary>Write-ahead record of the exact local commit the owner or worker authorized.</summary>
internal sealed record CommandRoomCommitIntent(Guid Room, Guid Task, Guid? Approval, string Branch, string Parent,
    string Commit, string Tree, string ParentTree, string Path, string SourceHash, byte[]? Content);

/// <summary>Stages a single-file commit in a private index, then keeps its intent until the room checkpoint is durable.</summary>
internal sealed class CommandRoomCommitTransaction(ICommandRoomGit git)
{
    const string JournalName = "airoom-commit-intent.json";

    public async Task<CommandRoomCommitIntent> PrepareAsync(CommandRoomCheckout local, CommandRoomSetupRecord room,
        CommandRoomTask task, CommandRoomFileReview review, Guid? approval, CancellationToken token)
    {
        var path = review.Edit.Path;
        var parent = room.Head!;
        var parentTree = await ObjectIdAsync(local, ["rev-parse", $"{parent}^{{tree}}"], token).ConfigureAwait(false);
        var scratch = Directory.CreateTempSubdirectory("airoom-commit-").FullName;
        try
        {
            var index = Path.Combine(scratch, "index");
            await RunAsync(local, ["read-tree", parent], token, index).ConfigureAwait(false);
            var content = review.Edit.Content is { } text ? Encoding.UTF8.GetBytes(text) : null;
            if (content is { Length: > 262_144 } || (review.Edit.Content is { } proposed
                && (proposed.Contains('\0') || PrivacyGuard.ContainsSecrets(proposed))))
                throw new IOException("檔案過大、含非文字資料或可能含有機密。");
            if (content is null)
            {
                await RunAsync(local, ["--literal-pathspecs", "update-index", "--force-remove", "--", path],
                    token, index).ConfigureAwait(false);
            }
            else
            {
                var entry = await RunAsync(local, ["--literal-pathspecs", "ls-tree", "-rz", parent, "--", path], token)
                    .ConfigureAwait(false);
                var mode = entry.Length == 0 ? "100644" : entry.Split(' ', 2)[0];
                if (mode is not ("100644" or "100755")) throw new IOException("無法提交非普通檔案。");
                var bytes = Path.Combine(scratch, "content");
                await File.WriteAllBytesAsync(bytes, content, token).ConfigureAwait(false);
                var blob = await ObjectIdAsync(local, ["hash-object", "-w", "--no-filters", "--", bytes], token).ConfigureAwait(false);
                await RunAsync(local, ["update-index", "--add", "--cacheinfo", mode, blob, path], token, index).ConfigureAwait(false);
            }

            var tree = await ObjectIdAsync(local, ["write-tree"], token, index).ConfigureAwait(false);
            await VerifyPathAsync(local, parent, tree, path, token).ConfigureAwait(false);
            var message = string.IsNullOrWhiteSpace(review.Edit.Message) ? $"Update {path}" : review.Edit.Message;
            var commit = await ObjectIdAsync(local, ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost",
                "-c", "commit.gpgsign=false", "commit-tree", tree, "-p", parent, "-m",
                $"{message}\n\nAIROOM-Room: {room.Id}\nAIROOM-Task: {task.Id}\nAIROOM-Member: {task.Member.RawValue}"],
                token).ConfigureAwait(false);
            var intent = new CommandRoomCommitIntent(room.Id, task.Id, approval, local.Branch, parent,
                commit, tree, parentTree, path, review.AppliedHash ?? review.BeforeHash, content);
            token.ThrowIfCancellationRequested();
            Write(local, intent);
            return intent;
        }
        finally { Directory.Delete(scratch, recursive: true); }
    }

    public async Task PublishAsync(CommandRoomCheckout local, CommandRoomCommitIntent intent, CancellationToken token)
    {
        var branch = (await RunAsync(local, ["symbolic-ref", "HEAD"], token).ConfigureAwait(false)).Trim();
        var head = await ObjectIdAsync(local, ["rev-parse", "--verify", "HEAD^{commit}"], token).ConfigureAwait(false);
        if (branch != "refs/heads/" + intent.Branch || (head != intent.Parent && head != intent.Commit))
            throw new IOException("指揮室分支或 HEAD 已在 App 外變更，提交紀錄已保留。");

        var parentage = (await RunAsync(local, ["rev-list", "--parents", "-n", "1", intent.Commit], token)
            .ConfigureAwait(false)).Trim();
        var tree = await ObjectIdAsync(local, ["rev-parse", $"{intent.Commit}^{{tree}}"], token).ConfigureAwait(false);
        var parentTree = await ObjectIdAsync(local, ["rev-parse", $"{intent.Parent}^{{tree}}"], token).ConfigureAwait(false);
        if (parentage != $"{intent.Commit} {intent.Parent}" || tree != intent.Tree || parentTree != intent.ParentTree)
            throw new IOException("待復原的 Git 提交與紀錄不符。");
        await VerifyPathAsync(local, intent.Parent, intent.Tree, intent.Path, token).ConfigureAwait(false);
        if (head == intent.Commit) return;

        var staged = await ObjectIdAsync(local, ["write-tree"], token).ConfigureAwait(false);
        if (staged != intent.Tree && staged != intent.ParentTree)
            throw new IOException("指揮室已有其他暫存變更，提交紀錄已保留。");
        var expected = Hash(intent.Content);
        var current = ReadWorkingFile(local, intent.Path);
        var currentHash = Hash(current);
        if (currentHash != expected)
        {
            if (currentHash != intent.SourceHash)
                throw new IOException("檔案已變更，待復原的提交與現有內容均已保留。");
            token.ThrowIfCancellationRequested();
            Apply(local, intent, current);
        }
        if (staged != intent.Tree)
        {
            await RunAsync(local, ["--literal-pathspecs", "add", "-A", "--", intent.Path], token).ConfigureAwait(false);
            staged = await ObjectIdAsync(local, ["write-tree"], token).ConfigureAwait(false);
        }
        if (staged != intent.Tree || Hash(ReadWorkingFile(local, intent.Path)) != expected)
            throw new IOException("Git 暫存內容或工作區檔案與待提交的版本不符。");
        await RunAsync(local, ["update-ref", "refs/heads/" + intent.Branch, intent.Commit, intent.Parent], token)
            .ConfigureAwait(false);
    }

    static byte[]? ReadWorkingFile(CommandRoomCheckout local, string path)
    {
        var file = WorkspaceFileTransaction.ExistingFile(local.Folder, path);
        if (file is null) return null;
        if (new FileInfo(file).Length > 262_144) throw new IOException("目前的檔案超出指揮室提交上限。");
        return File.ReadAllBytes(file);
    }

    static void Apply(CommandRoomCheckout local, CommandRoomCommitIntent intent, byte[]? before)
    {
        var scratch = Directory.CreateTempSubdirectory("airoom-commit-apply-").FullName;
        var journal = Path.Combine(scratch, "apply.json");
        try
        {
            var baseline = Directory.CreateDirectory(Path.Combine(scratch, "before")).FullName;
            var proposed = Directory.CreateDirectory(Path.Combine(scratch, "after")).FullName;
            WriteCopy(baseline, intent.Path, before);
            WriteCopy(proposed, intent.Path, intent.Content);
            WorkspaceFileTransaction.Apply(local.Folder, baseline, proposed, [intent.Path], journal);
        }
        finally
        {
            if (!File.Exists(journal)) Directory.Delete(scratch, recursive: true);
        }
    }

    internal static void WriteCopy(string root, string path, byte[]? data)
    {
        if (data is null) return;
        var file = Path.Combine(root, path);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        File.WriteAllBytes(file, data);
    }

    internal static string Hash(byte[]? data) => data is null ? "absent" : Convert.ToHexString(SHA256.HashData(data));

    static void Write(CommandRoomCheckout local, CommandRoomCommitIntent intent)
    {
        var pending = Path.Combine(local.GitDirectory, JournalName);
        var temp = pending + "." + Guid.NewGuid().ToString("N");
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(stream, intent, CoreJson.Default);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, pending);
        }
        finally { File.Delete(temp); }
    }

    internal static CommandRoomCommitIntent? Read(CommandRoomCheckout local, Guid room)
    {
        var pending = WorkspaceFileTransaction.ExistingFile(local.GitDirectory, JournalName);
        if (pending is null) return null;
        if (new FileInfo(pending).Length > 400_000) throw new IOException("指揮室提交紀錄過大。");
        CommandRoomCommitIntent? intent;
        try { intent = CoreJson.Deserialize<CommandRoomCommitIntent>(File.ReadAllText(pending)); }
        catch (JsonException error) { throw new IOException("指揮室提交紀錄無法讀取。", error); }
        if (intent is null || intent.Room != room || intent.Branch != local.Branch
            || !IsObjectId(intent.Parent) || !IsObjectId(intent.Commit) || !IsObjectId(intent.Tree) || !IsObjectId(intent.ParentTree)
            || string.IsNullOrEmpty(intent.Path) || CommandRoomPath.Normalize(intent.Path) != intent.Path
            || intent.Content is { Length: > 262_144 } || (intent.SourceHash != "absent" && (intent.SourceHash is not { Length: 64 } || !IsObjectId(intent.SourceHash))))
            throw new IOException("指揮室提交紀錄與目前房間不符。");
        return intent;
    }

    internal static void Clear(CommandRoomCheckout local) => File.Delete(Path.Combine(local.GitDirectory, JournalName));

    async Task VerifyPathAsync(CommandRoomCheckout local, string parent, string tree, string path, CancellationToken token)
    {
        var paths = (await RunAsync(local, ["diff-tree", "--no-commit-id", "-r", "--name-only",
            "--no-renames", "-z", parent, tree], token).ConfigureAwait(false)).Split('\0', StringSplitOptions.RemoveEmptyEntries);
        if (paths.Length != 1 || paths[0] != path) throw new IOException("Git 提交樹與核准的檔案不符。");
    }

    async Task<string> ObjectIdAsync(CommandRoomCheckout local, IReadOnlyList<string> args, CancellationToken token, string? index = null)
    {
        var result = (await RunAsync(local, args, token, index).ConfigureAwait(false)).Trim();
        return IsObjectId(result) ? result : throw new IOException("Git 未回傳有效的物件識別碼。");
    }

    static bool IsObjectId(string? value) => value is { Length: 40 or 64 } && value.All(char.IsAsciiHexDigit);

    async Task<string> RunAsync(CommandRoomCheckout local, IReadOnlyList<string> arguments, CancellationToken token, string? index = null)
    {
        string[] scoped = ["--git-dir", local.GitDirectory, "--work-tree", local.Folder, .. arguments];
        var result = index is null ? await git.RunAsync(local.Folder, scoped, token).ConfigureAwait(false)
            : await git.RunWithIndexAsync(local.Folder, scoped, index, token).ConfigureAwait(false);
        if (result.ExitCode != 0) throw new IOException($"Git 提交操作失敗。{CommandRoomProtocol.Text(result.Error.Trim(), 400)}");
        return result.Output;
    }
}
