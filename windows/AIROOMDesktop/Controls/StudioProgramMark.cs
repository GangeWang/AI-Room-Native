using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Color = Windows.UI.Color;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace AIROOM.Desktop.Controls;

/// <summary>The tile with a program's model mark, drawn like macOS `ExecutorLogo` so it stays
/// sharp at any size. The colors are the marks' own and do not follow the theme. It only
/// repeats the program's name, which is written beside it.</summary>
public sealed class StudioProgramMark : Grid
{
    public StudioProgramMark() => AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);

    /// <summary>`program` is the core's name of it, such as "Claude Code".</summary>
    public void Set(string program, double size)
    {
        (Width, Height) = (size, size);
        Children.Clear();
        var (top, bottom) = program switch
        {
            "Codex" => (Rgb(0x33, 0x33, 0x38), Rgb(0x0F, 0x0F, 0x12)),
            "DeepSeek Harness" => (Rgb(0x66, 0x85, 0xFF), Rgb(0x40, 0x5C, 0xED)),
            "Antigravity" => (Rgb(0x21, 0x26, 0x3D), Rgb(0x0F, 0x12, 0x21)),
            "ZCode" => (Rgb(0x3D, 0x5C, 0xF2), Rgb(0x1A, 0x29, 0x8C)),
            "Claude Code" => (Rgb(0xE3, 0x87, 0x66), Rgb(0xC7, 0x63, 0x45)),
            _ => (Rgb(0x8E, 0x8E, 0x93), Rgb(0x6C, 0x6C, 0x70)),
        };
        Children.Add(new Border { CornerRadius = new CornerRadius(size * 0.26), Background = Gradient(top, bottom, new Point(0, 1)) });
        var mark = new Canvas { Width = 100, Height = 100 };
        var white = new SolidColorBrush(Microsoft.UI.Colors.White);
        switch (program)
        {
            case "Claude Code": Spark(mark, new SolidColorBrush(Rgb(0xFC, 0xF5, 0xE8))); break;
            case "Codex": Knot(mark, white); break;
            case "DeepSeek Harness":
                mark.Children.Add(Shape("M10,52 C12,34 30,22 50,24 C64,25 72,33 76,42 C82,38 84,28 86,20 C90,24 95,28 94,34 C93,44 86,52 80,56 C74,70 60,79 46,78 C26,78 10,68 10,52 Z", white));
                var eye = new Ellipse { Width = 7, Height = 7, Fill = new SolidColorBrush(Rgb(0x4D, 0x6B, 0xF5)) };
                Canvas.SetLeft(eye, 26.5);
                Canvas.SetTop(eye, 42.5);
                mark.Children.Add(eye);
                break;
            case "Antigravity":
                var colors = Gradient(Rgb(0x4A, 0x8F, 0xFA), Rgb(0xDB, 0x6E, 0x85), new Point(1, 1));
                colors.GradientStops.Add(new GradientStop { Offset = 0.5, Color = Rgb(0x94, 0x75, 0xDB) });
                mark.Children.Add(Shape("M50,4 Q55,45 96,50 Q55,55 50,96 Q45,55 4,50 Q45,45 50,4 Z", colors));
                break;
            case "ZCode":
                var z = Shape("M22,24 L78,24 L24,76 L80,76", null);
                (z.Stroke, z.StrokeThickness, z.StrokeLineJoin) = (white, 15, PenLineJoin.Round);
                z.StrokeStartLineCap = z.StrokeEndLineCap = PenLineCap.Round;
                mark.Children.Add(z);
                break;
            default:
                var question = new TextBlock { Text = "?", FontSize = 80, Width = 100, TextAlignment = TextAlignment.Center, Foreground = white };
                mark.Children.Add(question);
                break;
        }
        Children.Add(new Viewbox { Width = size * 0.64, Height = size * 0.64, Child = mark });
    }

    static Color Rgb(byte red, byte green, byte blue) => Color.FromArgb(255, red, green, blue);

    static LinearGradientBrush Gradient(Color from, Color to, Point end)
    {
        var brush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = end };
        brush.GradientStops.Add(new GradientStop { Offset = 0, Color = from });
        brush.GradientStops.Add(new GradientStop { Offset = 1, Color = to });
        return brush;
    }

    static Path Shape(string data, Brush? fill) =>
        new() { Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data), Fill = fill };

    /// <summary>Twelve slightly uneven rays around a small disc.</summary>
    static void Spark(Canvas mark, Brush fill)
    {
        double[] lengths = [49, 40, 46, 37, 50, 41, 45, 36, 48, 39, 47, 35];
        double[] jitter = [0, 4, -3, 5, -2, 3, -4, 2, 3, -3, 4, -2];
        for (var i = 0; i < lengths.Length; i++)
        {
            var turn = (i * 30 + jitter[i]) * Math.PI / 180;
            Point At(double x, double y) => new(50 + x * Math.Cos(turn) - y * Math.Sin(turn), 50 + x * Math.Sin(turn) + y * Math.Cos(turn));
            const double foot = 2.2, tip = 4.4;
            var end = -lengths[i] + tip;
            var ray = new PathFigure { StartPoint = At(-foot, 0), IsClosed = true };
            ray.Segments.Add(new LineSegment { Point = At(-tip, end) });
            ray.Segments.Add(new ArcSegment { Point = At(tip, end), Size = new Size(tip, tip), SweepDirection = SweepDirection.Clockwise });
            ray.Segments.Add(new LineSegment { Point = At(foot, 0) });
            var geometry = new PathGeometry();
            geometry.Figures.Add(ray);
            mark.Children.Add(new Path { Data = geometry, Fill = fill });
        }
        var middle = new Ellipse { Width = 12, Height = 12, Fill = fill };
        Canvas.SetLeft(middle, 44);
        Canvas.SetTop(middle, 44);
        mark.Children.Add(middle);
    }

    /// <summary>Six bands turned 60° apart, without the Mac drawing's weaving: at these sizes
    /// the gaps would be less than a pixel.</summary>
    static void Knot(Canvas mark, Brush stroke)
    {
        for (var k = 0; k < 6; k++)
        {
            var turn = k * Math.PI / 3;
            Point At(double x, double y) => new(50 + x * Math.Cos(turn) - y * Math.Sin(turn), 50 + x * Math.Sin(turn) + y * Math.Cos(turn));
            var band = new PathFigure { StartPoint = At(0, 12.7), IsClosed = false };
            band.Segments.Add(new LineSegment { Point = At(-11, 6.4) });
            band.Segments.Add(new LineSegment { Point = At(-11, -15.6) });
            band.Segments.Add(new ArcSegment { Point = At(40.6, -15.6), Size = new Size(25.8, 25.8), SweepDirection = SweepDirection.Clockwise });
            var geometry = new PathGeometry();
            geometry.Figures.Add(band);
            mark.Children.Add(new Path
            {
                Data = geometry, Stroke = stroke, StrokeThickness = 6.8,
                StrokeLineJoin = PenLineJoin.Round, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
            });
        }
    }
}
