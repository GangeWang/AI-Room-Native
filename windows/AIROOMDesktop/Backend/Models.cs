namespace AIROOM.Desktop.Backend;

/// <summary>Where the face sits in a picture, as fractions of it, and how far to zoom in.</summary>
public sealed record Face(double X, double Y, double Zoom)
{
    public static readonly Face Default = new(0.5, 0.16, 3.4);

    /// <summary>Keeps the crop inside the picture, as `PortraitFaceAnchor.constrained` does.</summary>
    public Face Constrained(double width, double height, double least = 2.5, double most = 7)
    {
        if (!(width > 0) || !(height > 0)) return this;
        var zoom = Math.Clamp(Zoom, least, most);
        var (marginX, marginY) = (0.5 / zoom, 0.5 / (zoom * height / width));
        return marginY > 0.5 ? this : new Face(Math.Clamp(X, marginX, 1 - marginX), Math.Clamp(Y, marginY, 1 - marginY), zoom);
    }
}

/// <summary>How a member is drawn. `MemberLook` in AIROOMHostKit.</summary>
public sealed record MemberLook(string Id, string Name, string Color, string Executor, string? Art, Guid? Portrait, Guid? Avatar,
    Face? Face, Face? AvatarFace, double Scale = 1, double OffsetX = 0, double OffsetY = 0);

public sealed record ShellMember(MemberLook Look, bool IsBusy, string Status, double? Quota, string? QuotaWindow);
public sealed record ShellProject(Guid Id, string Title, bool NeedsYou);
