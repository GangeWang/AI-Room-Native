using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>The full-body portrait on a member card, like macOS StudioPortrait:
/// the artwork fits the frame from the top, then the card's portrait scale and
/// shift are applied and the frame clips the rest. The crop lives in layout
/// (explicit size plus margin) — a RenderTransform under a clip renders
/// nothing here.</summary>
public sealed class StudioCardPortrait : Grid, IStudioArtRequester
{
    MemberLook? card;
    int request;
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

    public async void Set(ArtStore art, MemberLook look)
    {
        var mine = ++request;
        card = look;
        InvalidateRender();
        var picture = await art.Portrait(look);
        if (mine != request) return;
        data = picture;
        mask = look.Portrait is null && look.Art is { } file
            ? ArtStore.Image(System.IO.Path.GetFileNameWithoutExtension(file) + "-mask.png") : null;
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
            color = StudioColors.Orange;
        }

        if (ShowRelief)
        {
            var surface = StudioTheme.Brush(this, "StudioSurfaceBrush");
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
            var scale = card?.Scale ?? 1;
            var (offsetX, offsetY) = (card?.OffsetX ?? 0, card?.OffsetY ?? 0);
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
                Margin = new Thickness((frameWidth * offsetX + shiftX) * 2, inset + frameHeight * offsetY + shiftY, 0, 0),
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
