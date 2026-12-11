namespace AIROOMCore;

/// <summary>
/// Member-desk working folders, as upstream AIROOM defines them:
/// - the member's **personal folder** is edited in place;
/// - **any other folder** is edited in a per-topic task copy, written back only
///   on request (conflict-checked by WorkspaceStaging).
/// Each round that may write is preceded by a snapshot, so "undo last round"
/// restores the working folder and, if that round was already written back,
/// the original files too.
/// </summary>
public sealed class DeskWorkspace
{
    const string ManifestName = "written-paths.json";
    public const string RebuiltCopyNote = "（工作副本已依原資料夾重建。請先重新核對檔案，再沿用先前的工作結論。）";

    public string Root { get; }
    public WorkspaceStaging Staging { get; }

    public DeskWorkspace(string root)
    {
        Root = Path.GetFullPath(root);
        Directory.CreateDirectory(Root);
        Staging = new WorkspaceStaging(Path.Combine(Root, "copies"));
    }

    public string PersonalFolder(MemberID agent)
    {
        var folder = Path.Combine(Root, "members", agent.Handle, "home");
        Directory.CreateDirectory(folder);
        return folder;
    }

    public bool HasCopy(Guid topic) =>
        IsPlainDirectory(Staging.WorkingDirectory(topic)) && IsPlainDirectory(Staging.BaselineDirectory(topic));

    static bool IsPlainDirectory(string path)
    {
        if (!Directory.Exists(path)) return false;
        try { WorkspaceFileTransaction.RequirePlainDirectory(path); }
        catch (WorkspaceError) { return false; }
        return true;
    }

    public string? ResumeSession(Conversation conversation)
    {
        if (conversation.WorkFolder.Length > 0 && !HasCopy(conversation.Id))
        {
            conversation.SessionID = null;
            conversation.SessionThrough = null;
            conversation.SessionProfile = null;
            conversation.SessionNotes.Clear();
        }
        return conversation.CanContinueSession ? conversation.SessionID : null;
    }

    /// <summary>The folder the CLI works in for this topic (creating the task copy on first use).</summary>
    public string WorkingFolder(Guid topic, MemberID agent, string original)
    {
        EnsureNoRecovery(topic);
        if (string.IsNullOrEmpty(original)) return PersonalFolder(agent);
        if (HasCopy(topic)) return Staging.WorkingDirectory(topic);
        return Staging.Prepare(topic, original);
    }

    public List<FileChange> Changes(Guid topic) =>
        HasCopy(topic) ? Staging.Changes(topic) : [];

    // MARK: Rounds and undo

    string RoundDirectory(Guid topic) => Path.Combine(Root, "rounds", topic.ToString("D"));

    public bool CanUndo(Guid topic)
    {
        var round = RoundDirectory(topic);
        return RecoveryRecord(topic) is null && File.Exists(Path.Combine(round, "ready"))
            && IsPlainDirectory(Path.Combine(round, "work"))
            && (IsPlainDirectory(Path.Combine(round, "personal-after"))
                || (HasCopy(topic) && IsPlainDirectory(Path.Combine(round, "baseline"))));
    }

    public string? RecoveryRecord(Guid topic) => new[]
    {
        Path.Combine(Staging.StageDirectory(topic), "write-back.json"),
        Path.Combine(RoundDirectory(topic), "undo.json"),
        Path.Combine(RoundDirectory(topic), "undo-work.json"),
        Path.Combine(RoundDirectory(topic), "undo-baseline.json"),
    }.FirstOrDefault(File.Exists);

    void EnsureNoRecovery(Guid topic)
    {
        var journal = RecoveryRecord(topic);
        if (journal is not null) throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{journal}");
    }

    public void Recover(Guid topic, MemberID agent, string original)
    {
        var record = RecoveryRecord(topic) ?? throw WorkspaceError.InvalidPhase;
        var targets = original.Length == 0 ? new[] { PersonalFolder(agent) } : new[]
        {
            Staging.WriteBackTarget(topic, original), Staging.WorkingDirectory(topic),
            Staging.BaselineDirectory(topic), RoundDirectory(topic),
        };
        WorkspaceFileTransaction.Recover(record, targets);
    }

    /// <summary>Snapshot before a writing round; replaces the previous round's snapshot.</summary>
    public (string Folder, bool RebuiltCopy) BeginRound(Guid topic, MemberID agent, string original,
        CancellationToken cancellation = default)
    {
        cancellation.ThrowIfCancellationRequested();
        EnsureNoRecovery(topic);
        var project = original.Length > 0;
        var rebuild = project && !HasCopy(topic);
        var round = RoundDirectory(topic);
        if (Directory.Exists(round))
        {
            WorkspaceFileTransaction.RequirePlainDirectory(round);
            if (CanUndo(topic) && !RequiresPersonalSelection(topic)) Directory.Delete(round, recursive: true);
            else RetainDirectory(round, topic);
        }
        if (rebuild) RetainIncompleteCopy(topic, original);
        Directory.CreateDirectory(round);
        var folder = project
            ? rebuild ? Staging.Prepare(topic, original, cancellation) : Staging.WorkingDirectory(topic)
            : PersonalFolder(agent);
        CopyDirectory(folder, Path.Combine(round, "work"), cancellation);
        if (project)
            CopyDirectory(Staging.BaselineDirectory(topic), Path.Combine(round, "baseline"), cancellation);
        File.WriteAllText(Path.Combine(round, "ready"), "");
        return (folder, rebuild);
    }

    void RetainIncompleteCopy(Guid topic, string original)
    {
        var stage = Staging.StageDirectory(topic);
        if (!Directory.Exists(stage)) return;
        WorkspaceFileTransaction.RequirePlainDirectory(stage);
        _ = Staging.WriteBackTarget(topic, original);
        if (Directory.Exists(Path.Combine(stage, "baseline-next")) || Directory.Exists(Path.Combine(stage, "baseline-previous")))
            throw WorkspaceError.UnsafeFile($"已有待確認的工作副本基準：{stage}");
        RetainDirectory(stage, topic);
    }

    static void RetainDirectory(string directory, Guid topic) =>
        Directory.Move(directory, Path.Combine(Path.GetDirectoryName(directory)!, $"retained-{topic:N}-{Guid.NewGuid():N}"));

    public void CompleteRound(Guid topic, MemberID agent, string original)
    {
        if (!string.IsNullOrEmpty(original)) return;
        var round = RoundDirectory(topic);
        var staged = Path.Combine(round, $"personal-after-next-{Guid.NewGuid():N}");
        CopyDirectory(PersonalFolder(agent), staged);
        Directory.Move(staged, Path.Combine(round, "personal-after"));
    }

    public bool CanRebuildPersonalSnapshot(Guid topic, string original)
    {
        var round = RoundDirectory(topic);
        return original.Length == 0 && RecoveryRecord(topic) is null && File.Exists(Path.Combine(round, "ready"))
            && Directory.Exists(Path.Combine(round, "work")) && !CanUndo(topic);
    }

    public void RebuildPersonalSnapshot(Guid topic, MemberID agent)
    {
        if (!CanRebuildPersonalSnapshot(topic, "")) throw WorkspaceError.InvalidPhase;
        File.WriteAllText(Path.Combine(RoundDirectory(topic), "personal-review"), "");
        CompleteRound(topic, agent, "");
    }

    public bool RequiresPersonalSelection(Guid topic) => File.Exists(Path.Combine(RoundDirectory(topic), "personal-review"));

    public IReadOnlyList<string> PersonalUndoPaths(Guid topic)
    {
        var before = Path.Combine(RoundDirectory(topic), "work");
        var after = Path.Combine(RoundDirectory(topic), "personal-after");
        return ChangesBetween(before, after).Where(path => !WorkspaceStaging.EqualFiles(
            WorkspaceFileTransaction.ExistingFile(before, path), WorkspaceFileTransaction.ExistingFile(after, path))).ToList();
    }

    /// <summary>
    /// Writes the copy's changes back to the original folder, then treats the
    /// written state as the new baseline so later rounds diff from here.
    /// </summary>
    public List<FileChange> Apply(Guid topic, string original)
    {
        EnsureNoRecovery(topic);
        var folder = Staging.WriteBackTarget(topic, original);
        var stage = Staging.StageDirectory(topic);
        if (Directory.Exists(Path.Combine(stage, "baseline-next")) || Directory.Exists(Path.Combine(stage, "baseline-previous")))
            throw WorkspaceError.UnsafeFile($"已有待確認的工作副本基準：{stage}");
        var applied = Staging.Changes(topic);
        if (applied.Count == 0) return applied;
        var paths = applied.Select(change => change.Path).ToList();
        var baseline = Staging.BaselineDirectory(topic);
        var work = Staging.WorkingDirectory(topic);
        List<WorkspaceFileTransaction.ChangeSet> changes = [new(folder, baseline, work, paths), new(baseline, baseline, work, paths)];
        var journal = Path.Combine(stage, "write-back.json");
        if (!CanUndo(topic))
        {
            WorkspaceFileTransaction.Apply(changes, journal);
            return applied;
        }
        var round = RoundDirectory(topic);
        var manifest = Path.Combine(round, ManifestName);
        var known = File.Exists(manifest) ? CoreJson.Deserialize<List<string>>(File.ReadAllText(manifest)) : [];
        var allPaths = known.Concat(paths).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var metadata = Directory.CreateDirectory(Path.Combine(stage, $"metadata-{Guid.NewGuid():N}")).FullName;
        try
        {
            File.WriteAllText(Path.Combine(metadata, ManifestName), CoreJson.Serialize(allPaths));
            changes.Add(new(round, round, metadata, [ManifestName]));
            WorkspaceFileTransaction.Apply(changes, journal);
            return applied;
        }
        finally { Directory.Delete(metadata, recursive: true); }
    }

    /// <summary>
    /// Restores the state from before the last writing round. If that round was
    /// already written back, the original files are restored as well — but only
    /// when they still hold exactly what AIROOM wrote.
    /// </summary>
    public void UndoRound(Guid topic, MemberID agent, string original, IReadOnlyList<string>? selectedPaths = null)
    {
        EnsureNoRecovery(topic);
        var round = RoundDirectory(topic);
        if (!CanUndo(topic)) throw WorkspaceError.InvalidPhase;
        var journal = Path.Combine(round, "undo.json");
        var workBefore = Path.Combine(round, "work");
        var manifest = Path.Combine(round, ManifestName);
        if (string.IsNullOrEmpty(original))
        {
            var after = Path.Combine(round, "personal-after");
            var paths = PersonalUndoPaths(topic);
            if (RequiresPersonalSelection(topic))
            {
                if (selectedPaths is not { Count: > 0 } || selectedPaths.Any(path => !paths.Contains(path, StringComparer.OrdinalIgnoreCase)))
                    throw WorkspaceError.InvalidPhase;
                paths = paths.Where(path => selectedPaths.Contains(path, StringComparer.OrdinalIgnoreCase)).ToList();
            }
            WorkspaceFileTransaction.Apply(PersonalFolder(agent), after, workBefore,
                paths, journal);
        }
        else
        {
            var baselineBefore = Path.Combine(round, "baseline");
            var paths = File.Exists(manifest) ? CoreJson.Deserialize<List<string>>(File.ReadAllText(manifest)) : [];
            var work = Staging.WorkingDirectory(topic);
            var baseline = Staging.BaselineDirectory(topic);
            WorkspaceFileTransaction.Apply([
                new(Staging.WriteBackTarget(topic, original), baseline, baselineBefore, paths),
                new(baseline, baseline, baselineBefore, ChangesBetween(baseline, baselineBefore)),
                new(work, work, workBefore, ChangesBetween(work, workBefore)),
            ], journal);
        }
        Directory.Delete(round, recursive: true);
    }

    static List<string> ChangesBetween(string before, string after) =>
        FilesUnder(before).Union(FilesUnder(after), StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>Drops the task copy (and any undo snapshot). The original is untouched.</summary>
    public void Discard(Guid topic)
    {
        EnsureNoRecovery(topic);
        Staging.Discard(topic);
        var round = RoundDirectory(topic);
        if (Directory.Exists(round)) Directory.Delete(round, recursive: true);
    }

    static void CopyDirectory(string source, string destination, CancellationToken cancellation = default)
    {
        WorkspaceFileTransaction.RequirePlainDirectory(source);
        Directory.CreateDirectory(destination);
        foreach (var relative in FilesUnder(source))
        {
            cancellation.ThrowIfCancellationRequested();
            var file = WorkspaceFileTransaction.ExistingFile(source, relative) ?? throw WorkspaceError.Missing(relative);
            var target = Path.Combine(destination, relative);
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.Copy(file, target, overwrite: false);
        }
    }

    static IEnumerable<string> FilesUnder(string root) => Directory.EnumerateFiles(root, "*", new EnumerationOptions
    {
        RecurseSubdirectories = true,
        IgnoreInaccessible = false,
        AttributesToSkip = FileAttributes.ReparsePoint,
    }).Select(file => Path.GetRelativePath(root, file));
}
