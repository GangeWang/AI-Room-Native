using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>What a round avatar is cut from, how far it may be zoomed, and where it is cut now.
/// `AvatarSource` on the Mac.</summary>
internal sealed record AvatarCrop(byte[] Data, double Width, double Height, Face Saved, Face Default, double Least, double Most, bool IsAvatar)
{
    public static bool HasPicture(MemberLook look) => look.Avatar is not null || look.Portrait is not null || look.Art is not null;

    /// <param name="width">The picture's size, as it is shown.</param>
    public static AvatarCrop Of(byte[] data, double width, double height, MemberCard card, bool isAvatar)
    {
        var look = card.Look;
        if (isAvatar)
        {
            // An uploaded avatar always covers the circle.
            var cover = Math.Max(1, width / height);
            var middle = new Face(0.5, 0.5, cover);
            return Fitted(look.AvatarFace ?? middle, middle, cover, Math.Max(cover, 8));
        }
        return look.Portrait is not null ? Fitted(look.Face ?? card.DefaultFace, card.DefaultFace, 1, 8) : Fitted(look.Face ?? card.DefaultFace, card.DefaultFace, 2.5, 7);

        AvatarCrop Fitted(Face saved, Face usual, double least, double most) => new(data, width, height,
            saved.Constrained(width, height, least, most), usual.Constrained(width, height, least, most), least, most, isAvatar);
    }

    public Face Fit(Face face) => face.Constrained(Width, Height, Least, Most);

    /// <summary>The picture was dragged: to the right means looking further left.</summary>
    public Face Moved(Face origin, double x, double y, double diameter)
    {
        var shown = diameter * origin.Zoom;
        return Fit(origin with { X = origin.X - x / shown, Y = origin.Y - y / (shown * Height / Width) });
    }
}
