using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace AIROOMApp.Controls;

/// <summary>The full-body portrait on a member card, like macOS StudioPortrait:
/// the artwork fits the frame from the top, then the card's portrait scale and
/// shift are applied and the frame clips the rest. The crop lives in layout
/// (explicit size plus margin) — a RenderTransform under a clip renders
/// nothing here.</summary>
public sealed class StudioCardPortrait : Grid, IStudioArtRequester
{
    MemberCard? card;
    byte[]? data;
    byte[]? mask;
    double frameWidth;

    public bool ShowRelief { get; init; }

    public StudioCardPortrait()
    {
        SizeChanged += (_, args) =>
        {
            frameWidth = args.NewSize.Width;
            InvalidateRender();
        };
    }

    public void Set(MemberCard member, byte[]? portrait)
    {
        card = member;
        data = portrait;
        var artName = member.Look?.Art ?? MemberTemplate.BuiltIn(member.Agent)?.Art;
        mask = member.Portrait is null && artName is not null
            ? Services.StudioAssets.Image(System.IO.Path.GetFileNameWithoutExtension(artName) + "-mask.png") : null;
        InvalidateRender();
    }

    public void InvalidateRender()
    {
        Children.Clear();
        var frameHeight = Height is > 0 ? Height : 190;
        if (frameWidth <= 0) return;
        Clip = new RectangleGeometry { Rect = new Rect(0, 0, frameWidth, frameHeight) };

        var color = card is null ? default : StudioColors.ParseHex(card.Color);
        if (color == default)
        {
            color = card is { } member && member.Agent == MemberID.Codex
                ? StudioColors.Violet : StudioColors.Orange;
        }

        if (ShowRelief)
        {
            var surface = (Brush)Application.Current.Resources["StudioSurfaceBrush"];
            Children.Add(new Rectangle { Fill = surface });
            var tint = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(0, 1) };
            tint.GradientStops.Add(new GradientStop { Offset = 0, Color = StudioColors.WithAlpha(color, 102) });
            tint.GradientStops.Add(new GradientStop { Offset = 1, Color = StudioColors.WithAlpha(color, 42) });
            Children.Add(new Rectangle { Fill = tint });
            var engraving = new Canvas { IsHitTestVisible = false };
            var lineFill = new SolidColorBrush(StudioColors.WithAlpha(Microsoft.UI.Colors.White, 14));
            for (double x = -frameHeight; x < frameWidth; x += 7)
            {
                engraving.Children.Add(new Line
                {
                    X1 = x, Y1 = frameHeight, X2 = x + frameHeight, Y2 = 0,
                    Stroke = lineFill, StrokeThickness = 0.6,
                });
            }
            Children.Add(engraving);
        }

        var art = data is null ? null : StudioArt.FullImage(data, this, mask);
        if (art is { } image)
        {
            var scale = card?.PortraitScale ?? 1;
            var offset = card?.PortraitOffsetValue?.Clamped ?? new PortraitOffset(0, 0);
            var inset = ShowRelief ? 10 : 0;
            var fit = Math.Min(Math.Max(1, frameWidth - inset * 2) / image.Width,
                Math.Max(1, frameHeight - inset) / image.Height);
            Image Place(ImageSource source, double shiftX, double shiftY) => new()
            {
                Source = source,
                Width = image.Width * fit * scale,
                Height = image.Height * fit * scale,
                Stretch = Stretch.Fill,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness((frameWidth * offset.X + shiftX) * 2, inset + frameHeight * offset.Y + shiftY, 0, 0),
            };
            if (ShowRelief && image.Relief is { } relief)
                Children.Add(Place(relief, image.Width * fit * 0.075, 2));
            Children.Add(Place(image.Source, 0, 0));
        }
        else
        {
            var name = card?.Name ?? "";
            Children.Add(new TextBlock
            {
                Text = name.Length > 0 ? char.ToUpperInvariant(name[0]).ToString() : "?",
                FontSize = 72,
                FontWeight = Microsoft.UI.Text.FontWeights.Bold,
                Foreground = new SolidColorBrush(color),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            });
        }
    }
}
