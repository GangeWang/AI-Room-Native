using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOMCore;

/// <summary>
/// The complete persisted document. Room, roundtable, project, schedule and
/// live-stage sections belong to later phases; they are carried through
/// unchanged (passthrough JSON) so a future version can add them without
/// losing what a previous build wrote.
/// </summary>
public sealed class SavedState
{
    public NativeSettings Settings { get; set; } = new();
    public List<Conversation> Conversations { get; set; } = [];
    public List<MemberCard> Members { get; set; } = MemberCard.Defaults();
    public CallLedger Calls { get; set; } = new();

    /// <summary>Needs-attention items the owner ignored, by id, with the version ignored.</summary>
    public Dictionary<string, string> AttentionDismissals { get; set; } = [];

    /// <summary>Names of removed members, by id, so their old lines still say who wrote them.</summary>
    public Dictionary<string, string> FormerMembers { get; set; } = [];

    // Sections owned by later phases; carried through untouched.
    [JsonPropertyName("rooms")]
    public List<TeamRoom>? Rooms { get; set; }
    [JsonPropertyName("projects")]
    public JsonElement? Projects { get; set; }
    [JsonPropertyName("roundtables")]
    public JsonElement? Roundtables { get; set; }
    [JsonPropertyName("roundtableTopics")]
    public List<RoundtableTopic>? RoundtableTopics { get; set; }
    [JsonPropertyName("schedules")]
    public List<ScheduledActivity>? Schedules { get; set; }
    [JsonPropertyName("autoChat")]
    public AutoChatSettings? AutoChat { get; set; }
    [JsonPropertyName("teamWorkflows")]
    public JsonElement? TeamWorkflows { get; set; }
    [JsonPropertyName("liveShow")]
    public LiveShowSettings? LiveShow { get; set; }
    [JsonPropertyName("dailyOpening")]
    public DailyOpeningSettings? DailyOpening { get; set; }
    [JsonPropertyName("schedulesPaused")]
    public bool? SchedulesPaused { get; set; }
    [JsonPropertyName("scheduleRuns")]
    public List<ScheduleRun>? ScheduleRuns { get; set; }
    [JsonPropertyName("liveStage")]
    public LiveStageSettings? LiveStage { get; set; }
    [JsonPropertyName("projectFlows")]
    public List<ProjectFlow>? ProjectFlows { get; set; }

    // Windows displays command-room history. Keep the original wire data, including
    // newer room fields and records the history page cannot interpret.
    [JsonPropertyName("commandRooms")]
    public JsonElement? CommandRooms { get; set; }
    [JsonPropertyName("commandQuotaWaits")]
    public JsonElement? CommandQuotaWaits { get; set; }
}

/// <summary>An abstract seam for tests. Production Windows always uses DPAPI + AES-GCM.</summary>
public interface IStateProtector
{
    byte[] Seal(byte[] plaintext);
    byte[] Open(byte[] ciphertext);
}

public sealed class StateProtectionError : Exception
{
    public StateProtectionError(string message) : base(message) { }
}

/// <summary>
/// AES-256-GCM with a random 32-byte key protected by DPAPI (CurrentUser).
/// This is the Windows mirror of the macOS Keychain protector: the key is
/// bound to this user on this machine and never leaves it.
/// </summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class DpapiStateProtector : IStateProtector
{
    public const int KeySize = 32;
    const int NonceSize = 12;
    const int TagSize = 16;

    readonly byte[] key;

    public DpapiStateProtector(byte[]? key = null)
    {
        this.key = key ?? LoadOrCreateKey();
    }

    static byte[] LoadOrCreateKey()
    {
        var keyFile = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "AIROOMNative", "key.bin");
        if (File.Exists(keyFile))
        {
            try
            {
                var protectedKey = File.ReadAllBytes(keyFile);
                var key = System.Security.Cryptography.ProtectedData.Unprotect(protectedKey, null, DataProtectionScope.CurrentUser);
                if (key.Length == KeySize) return key;
            }
            catch
            {
                // Fall through: an unreadable key file (different user, damaged)
                // gets replaced; the state file then fails to open and the user
                // starts fresh rather than silently mixing keys.
            }
        }
        var fresh = RandomNumberGenerator.GetBytes(KeySize);
        Directory.CreateDirectory(Path.GetDirectoryName(keyFile)!);
        File.WriteAllBytes(keyFile, System.Security.Cryptography.ProtectedData.Protect(fresh, null, DataProtectionScope.CurrentUser));
        return fresh;
    }

    public byte[] Seal(byte[] plaintext)
    {
        var nonce = RandomNumberGenerator.GetBytes(NonceSize);
        var ciphertext = new byte[plaintext.Length];
        var tag = new byte[TagSize];
        using var aes = new AesGcm(key, TagSize);
        aes.Encrypt(nonce, plaintext, ciphertext, tag);
        // CryptoKit's "combined" layout: nonce ‖ ciphertext ‖ tag.
        var combined = new byte[NonceSize + plaintext.Length + TagSize];
        Buffer.BlockCopy(nonce, 0, combined, 0, NonceSize);
        Buffer.BlockCopy(ciphertext, 0, combined, NonceSize, plaintext.Length);
        Buffer.BlockCopy(tag, 0, combined, NonceSize + plaintext.Length, TagSize);
        return combined;
    }

    public byte[] Open(byte[] ciphertext)
    {
        if (ciphertext.Length < NonceSize + TagSize) throw new StateProtectionError("Encrypted state cannot be decoded or authenticated.");
        var nonce = ciphertext.AsSpan(0, NonceSize).ToArray();
        var tag = ciphertext.AsSpan(ciphertext.Length - TagSize, TagSize).ToArray();
        var body = ciphertext.AsSpan(NonceSize, ciphertext.Length - NonceSize - TagSize).ToArray();
        var plaintext = new byte[body.Length];
        try
        {
            using var aes = new AesGcm(key, TagSize);
            aes.Decrypt(nonce, body, tag, plaintext);
        }
        catch (System.Security.Cryptography.AuthenticationTagMismatchException)
        {
            throw new StateProtectionError("Encrypted state cannot be decoded or authenticated.");
        }
        return plaintext;
    }
}

public sealed record BackupFile(string Url, DateTimeOffset CreatedAt, long Bytes, bool BeforeRestore, bool Unverified = false)
{
    public string Id => Url;
}

public sealed class UnverifiedSafetyBackup(string path) : IOException($"目前存檔無法驗證，原始副本已暫存於：{path}")
{
    public string BackupPath { get; } = path;
}

public sealed record BackupDraft(Guid Topic, MemberID Agent, string Title, bool Archived, string Text,
    IReadOnlyList<ChatAttachment> Attachments);

/// <summary>What a backup holds, to look at before restoring it.</summary>
public sealed record BackupSummary(
    int DeskTopics,
    int DeskMessages,
    List<string> MemberNames,
    int Memories,
    string OwnerName)
{
    public static BackupSummary From(SavedState state) => new(
        state.Conversations.Count,
        state.Conversations.Sum(conversation => conversation.Messages.Count),
        state.Members.Select(member => member.Name).ToList(),
        state.Members.Sum(member => member.Memories.Count),
        state.Settings.UserName);
}

/// <summary>Encrypts, stores and backs up the local state document.</summary>
public sealed class LocalStateStore
{
    // AIROOM1\n — same magic as the macOS version; the files themselves are
    // platform-specific (different key stores) and never interchanged.
    static readonly byte[] Magic = "AIROOM1\n"u8.ToArray();

    readonly string protectedState;
    readonly string legacyState;
    readonly IStateProtector? protector;

    public string Root { get; }
    public string AttachmentDirectory => Path.Combine(Root, "attachments");
    public string BackupDirectory => Path.Combine(Root, "backups");

    public LocalStateStore(string? root = null, IStateProtector? customProtector = null)
    {
        Root = root ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "AIROOMNative");
        protector = customProtector ?? new DpapiStateProtector();
        protectedState = Path.Combine(Root, "state.aesgcm");
        legacyState = Path.Combine(Root, "state.json");
        Directory.CreateDirectory(Root);
    }

    SavedState Decode(byte[] data)
    {
        if (data.AsSpan().StartsWith(Magic))
        {
            if (protector is null) throw new StateProtectionError("Encryption is required.");
            return CoreJson.Deserialize<SavedState>(
                System.Text.Encoding.UTF8.GetString(protector.Open(data[Magic.Length..])));
        }
        if (protector is not null) throw new StateProtectionError("Encrypted state cannot be decoded or authenticated.");
        return CoreJson.Deserialize<SavedState>(System.Text.Encoding.UTF8.GetString(data));
    }

    byte[] Encode(SavedState state)
    {
        var plaintext = System.Text.Encoding.UTF8.GetBytes(CoreJson.Serialize(state));
        return protector is null ? plaintext : [.. Magic, .. protector.Seal(plaintext)];
    }

    static void ProtectedWrite(byte[] data, string file)
    {
        var staged = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(data);
                stream.Flush(flushToDisk: true);
            }
            File.Move(staged, file, overwrite: true);
        }
        finally { File.Delete(staged); }
    }

    public SavedState Load()
    {
        if (File.Exists(protectedState)) return Decode(File.ReadAllBytes(protectedState));
        if (File.Exists(legacyState))
        {
            var value = CoreJson.Deserialize<SavedState>(File.ReadAllText(legacyState));
            if (protector is not null)
            {
                // Fail closed: never erase legacy data before verifying an encrypted write.
                Save(value);
                _ = Decode(File.ReadAllBytes(protectedState));
                File.Delete(legacyState);
            }
            return value;
        }
        return new SavedState();
    }

    public void Save(SavedState state) => ProtectedWrite(Encode(state), protector is null ? legacyState : protectedState);

    public void SaveDrafts(IReadOnlyList<BackupDraft> drafts)
    {
        if (drafts.Count > 0) Save(MergeDrafts(Load(), drafts));
    }

    static SavedState MergeDrafts(SavedState state, IReadOnlyList<BackupDraft> drafts)
    {
        foreach (var draft in drafts)
        {
            var topic = state.Conversations.Find(item => item.Id == draft.Topic);
            if (topic is null)
            {
                topic = new Conversation(draft.Agent) { Id = draft.Topic, Title = draft.Title, Archived = draft.Archived };
                state.Conversations.Add(topic);
            }
            topic.Draft = draft.Text;
            topic.DraftAttachments = [.. draft.Attachments];
        }
        return state;
    }

    // MARK: Attachments — sealed like the state file, one file per attachment.

    public void StoreAttachment(byte[] data, Guid id)
    {
        Directory.CreateDirectory(AttachmentDirectory);
        var sealedData = protector is null ? data : [.. Magic, .. protector.Seal(data)];
        ProtectedWrite(sealedData, Path.Combine(AttachmentDirectory, $"{id.ToString("D")}.aesgcm"));
    }

    public byte[] LoadAttachment(Guid id)
    {
        var data = File.ReadAllBytes(Path.Combine(AttachmentDirectory, $"{id.ToString("D")}.aesgcm"));
        if (!data.AsSpan().StartsWith(Magic))
        {
            if (protector is not null) throw new StateProtectionError("Encrypted state cannot be decoded or authenticated.");
            return data;
        }
        if (protector is null) throw new StateProtectionError("Encryption is required.");
        return protector.Open(data[Magic.Length..]);
    }

    public List<Guid> AttachmentIDs()
    {
        if (!Directory.Exists(AttachmentDirectory)) return [];
        return Directory.EnumerateFiles(AttachmentDirectory, "*.aesgcm")
            .Select(Path.GetFileNameWithoutExtension)
            .Select(name => Guid.TryParse(name, out var id) ? id : (Guid?)null)
            .Where(id => id is not null).Select(id => id!.Value).ToList();
    }

    /// <summary>Everything needed on another machine: the saved state plus every
    /// attachment, sealed with the password. CLI sign-ins are never included.</summary>
    public byte[] ExportPortable(string password, uint rounds = PortableExportCodec.DefaultRounds)
    {
        var attachments = AttachmentIDs().ToDictionary(id => id.ToString("D"), LoadAttachment);
        var state = Load();
        state.ClearPortableObsSettings();
        return PortableExportCodec.Seal(new PortableExport(state, attachments), password, rounds);
    }

    /// <summary>Opens an export without changing anything; a wrong password fails here.</summary>
    public PortableExport OpenPortable(string file, string password)
    {
        return PortableExportCodec.Open(ReadBoundedFile(file, PortableExportCodec.MaximumBytes), password);
    }

    /// <summary>Backs up the current data first, stores the attachments under this
    /// machine's key, then replaces the state. Attachments already here are kept.
    /// Program paths and the default work folder are not taken from the file.</summary>
    public SavedState ImportPortable(PortableExport export, IReadOnlyList<BackupDraft>? drafts = null,
        string? confirmedUnverifiedBackup = null)
    {
        var attachments = new Dictionary<Guid, byte[]>();
        var existing = AttachmentIDs().ToHashSet();
        foreach (var (name, data) in export.Attachments)
        {
            if (!Guid.TryParse(name, out var id)) continue;
            if (existing.Contains(id))
            {
                if (!LoadAttachment(id).AsSpan().SequenceEqual(data))
                    throw new StateProtectionError("匯入的附件和這台電腦上的同一份附件內容不同。");
                continue;
            }
            if (!attachments.TryAdd(id, data) && !attachments[id].AsSpan().SequenceEqual(data))
                throw new StateProtectionError("匯入檔含有重複但內容不同的附件。");
        }
        Backup(beforeRestore: true, drafts, confirmedUnverifiedBackup);
        foreach (var (id, data) in attachments) StoreAttachment(data, id);
        var state = export.State;
        state.ClearMachineSettings();
        PauseRestoredAutomation(state);
        Save(state);
        return state;
    }

    // MARK: Backups — conversations and metadata, never official CLI credentials.

    public string Backup(bool beforeRestore = false, IReadOnlyList<BackupDraft>? drafts = null,
        string? confirmedUnverifiedBackup = null)
    {
        Directory.CreateDirectory(BackupDirectory);
        var date = DateTimeOffset.UtcNow.ToString("yyyy-MM-ddTHH-mm-ss.fffZ", System.Globalization.CultureInfo.InvariantCulture);
        var name = $"AIROOM-backup-{date}-{Guid.NewGuid():N}{(beforeRestore ? "-before-restore" : "")}";
        var file = Path.Combine(BackupDirectory, name + (protector is null ? ".json" : ".airoombackup"));
        var staged = file + ".tmp";
        try
        {
            var verifyAfterWriting = true;
            if (File.Exists(protectedState))
            {
                File.Copy(protectedState, staged);
                SavedState verified;
                try
                {
                    verified = Decode(File.ReadAllBytes(staged));
                }
                catch (Exception error) when (error is StateProtectionError or JsonException or CryptographicException)
                {
                    if (!beforeRestore) throw new IOException("目前存檔無法驗證，無法建立備份。", error);
                    if (confirmedUnverifiedBackup is { } approved && IsLocalBackup(approved) && IsUnverified(approved)
                        && WorkspaceStaging.EqualFiles(staged, approved))
                        return approved;
                    var unverified = Path.ChangeExtension(file, ".unverified.airoombackup");
                    File.Move(staged, unverified);
                    throw new UnverifiedSafetyBackup(unverified);
                }
                if (drafts is { Count: > 0 }) ProtectedWrite(Encode(MergeDrafts(verified, drafts)), staged);
                else verifyAfterWriting = false;
            }
            else ProtectedWrite(Encode(MergeDrafts(Load(), drafts ?? [])), staged);
            if (verifyAfterWriting) _ = Decode(File.ReadAllBytes(staged));
            File.Move(staged, file);
        }
        finally { File.Delete(staged); }
        return file;
    }

    /// <summary>Backups in the backup folder, newest first.</summary>
    public List<BackupFile> Backups()
    {
        if (!Directory.Exists(BackupDirectory)) return [];
        return Directory.EnumerateFiles(BackupDirectory)
            .Where(file =>
            {
                var extension = Path.GetExtension(file);
                return extension is ".airoombackup" or ".json"
                    && IsLocalBackup(file)
                    && Path.GetFileName(file).StartsWith("AIROOM-backup-", StringComparison.Ordinal);
            })
            .Select(file => new FileInfo(file))
            .OrderByDescending(info => info.CreationTimeUtc)
            .Select(info => new BackupFile(
                info.FullName, new DateTimeOffset(info.CreationTimeUtc), info.Length,
                Path.GetFileNameWithoutExtension(info.FullName).EndsWith("-before-restore", StringComparison.Ordinal)
                    || IsUnverified(info.FullName), IsUnverified(info.FullName)))
            .ToList();
    }

    /// <summary>
    /// Opens a backup without changing anything. Decrypting it is the integrity
    /// check: a damaged or altered file, or one sealed with another machine's
    /// key, fails here.
    /// </summary>
    public BackupSummary Preview(string file) => BackupSummary.From(DecodeBackup(file));

    public SavedState Restore(string file, IReadOnlyList<BackupDraft>? drafts = null, string? confirmedUnverifiedBackup = null)
    {
        var restored = DecodeBackup(file);
        _ = Backup(beforeRestore: true, drafts, confirmedUnverifiedBackup);
        PauseRestoredAutomation(restored);
        Save(restored);
        return restored;
    }

    /// <summary>Only a plain file directly inside the backup folder can be deleted.</summary>
    public void DeleteBackup(string file)
    {
        var full = Path.GetFullPath(file);
        if (!string.Equals(Path.GetDirectoryName(full), Path.GetFullPath(BackupDirectory), StringComparison.OrdinalIgnoreCase)
            || !Backups().Any(backup => backup.Url == full))
        {
            throw new NativeCLIError($"不允許符號連結、特殊檔案或不安全路徑：{Path.GetFileName(file)}");
        }
        File.Delete(full);
    }

    SavedState DecodeBackup(string file)
    {
        const int externalLimit = 128 * 1024 * 1024;
        if (IsUnverified(file)) throw new IOException("這是未驗證的原始存檔副本，無法直接還原。");
        return Decode(ReadBoundedFile(file, IsLocalBackup(file) ? Array.MaxLength : externalLimit));
    }

    static bool IsUnverified(string file) => file.EndsWith(".unverified.airoombackup", StringComparison.OrdinalIgnoreCase);

    bool IsLocalBackup(string file)
    {
        var full = Path.GetFullPath(file);
        return string.Equals(Path.GetDirectoryName(full), Path.GetFullPath(BackupDirectory), StringComparison.OrdinalIgnoreCase)
            && (File.GetAttributes(BackupDirectory) & FileAttributes.ReparsePoint) == 0
            && (File.GetAttributes(full) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) == 0;
    }

    static byte[] ReadBoundedFile(string file, int limit)
    {
        using var source = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (source.Length > limit) throw PortableExportError.TooLarge;
        var data = new byte[checked((int)source.Length)];
        source.ReadExactly(data);
        return data;
    }

    static void PauseRestoredAutomation(SavedState state)
    {
        if (state.AutoChat is { } chat) chat.Enabled = false;
        if (state.DailyOpening is { } opening) opening.Enabled = false;
        foreach (var item in state.Schedules ?? []) item.Enabled = false;
        state.SchedulesPaused = true;
    }
}
