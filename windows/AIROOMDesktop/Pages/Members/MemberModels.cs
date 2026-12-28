using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Members;

// The parts of the `members` view, as MembersPage.swift sends them.

/// <summary>A text that saves while it is typed, and which of our own edits it holds.</summary>
internal sealed record TypedText(string Text, int Edit);
internal sealed record ModelItem(string Id, string Title, bool IsDefault);
internal sealed record RoutineItem(string Id, string Title, int From, int To, string Example, TypedText Text);
internal sealed record RelationItem(string Id, string Name, TypedText Text);

internal sealed record MemberCard(MemberLook Look, bool IsBuiltIn, bool IsBusy, bool IsEnabled, bool IsHidden, string? Notice, string Quote,
    TypedText Name, TypedText UserTitle, TypedText Motto, TypedText Persona, string Color, string? Planned, string? PersonaFile, string? ImportsFrom,
    bool HasTemplatePersona, string Talkativeness, string Model, string Effort, IReadOnlyList<ModelItem> Models, IReadOnlyList<string> Efforts,
    bool IsLoadingModels, Face DefaultFace, bool IsFramed, string Period, string? Status, IReadOnlyList<RoutineItem> Routine,
    IReadOnlyList<string> Quirks, IReadOnlyList<RelationItem> Relations, int MemoriesOn, int MemoryCharacters)
{
    public string Id => Look.Id;
    public string Program => Look.Executor;
    /// <summary>Whether this version can run the saved program.</summary>
    public bool Runs => Notice is null;
}

internal sealed record MemoryItem(Guid Id, string Member, string Text, string Note, bool IsOn);
internal sealed record OptionItem(string Id, string Title);
internal sealed record TemplateItem(string Id, string Name, string Color, string? Art, Face Face, string Program, string? Planned);

/// <summary>What is the same for every member.</summary>
internal sealed record MemberFacts(bool CanEdit, bool CanStorePictures, string Storage, string OwnerName, IReadOnlyList<string> Programs,
    IReadOnlyList<OptionItem> Talkativeness, IReadOnlyList<TemplateItem> Templates, int QuirksMax, int MemoryLimit, int PersonaLimit)
{
    public static MemberFacts Of(Client.HostView view) => new(view.Value<bool>("canEdit"), view.Value<bool>("canStorePictures"),
        view.Value<string>("storage") ?? "", view.Value<string>("ownerName") ?? "", view.Value<string[]>("programs") ?? [],
        view.Value<OptionItem[]>("talkativeness") ?? [], view.Value<TemplateItem[]>("templates") ?? [],
        view.Value<int>("quirksMax"), view.Value<int>("memoryLimit"), view.Value<int>("personaLimit"));
}

/// <summary>An entry of a drop-down list, which shows its words.</summary>
internal sealed record PickItem(string Id, string Title)
{
    public override string ToString() => Title;
}

// What a call answers.
internal sealed record FoundPersona(string Path, string Text, bool Truncated);
internal sealed record MemorySource(string Id, string Label, int Count);
internal sealed record MemorySources(string Note, IReadOnlyList<MemorySource> Sources);
internal sealed record MemoryCandidate(string Text, string Origin, string Label);
