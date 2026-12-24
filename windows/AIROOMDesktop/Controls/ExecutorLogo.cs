using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Color = Windows.UI.Color;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace AIROOM.Desktop.Controls;

/// <summary>The mark of the language model a program runs, drawn as `ModelLogos.swift` draws it, so
/// it stays sharp at any size. It only repeats the program's name, so screen readers skip it.</summary>
public sealed partial class ExecutorLogo : Grid
{
    public static readonly DependencyProperty ExecutorProperty = DependencyProperty.Register(
        nameof(Executor), typeof(string), typeof(ExecutorLogo), new PropertyMetadata("", (sender, _) => ((ExecutorLogo)sender).Draw()));
    public static readonly DependencyProperty SizeProperty = DependencyProperty.Register(
        nameof(Size), typeof(double), typeof(ExecutorLogo), new PropertyMetadata(40d, (sender, _) => ((ExecutorLogo)sender).Draw()));

    /// <summary>The program as the host names it, such as `Claude Code`.</summary>
    public string Executor { get => (string)GetValue(ExecutorProperty); set => SetValue(ExecutorProperty, value); }
    public double Size { get => (double)GetValue(SizeProperty); set => SetValue(SizeProperty, value); }

    public ExecutorLogo() => AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);

    void Draw()
    {
        Children.Clear();
        (Width, Height) = (Size, Size);
        var (top, bottom) = Executor switch
        {
            "Claude Code" => (Rgb(0.89, 0.53, 0.40), Rgb(0.78, 0.39, 0.27)),
            "Codex" => (Rgb(0.20, 0.20, 0.22), Rgb(0.06, 0.06, 0.07)),
            "DeepSeek Harness" => (Rgb(0.40, 0.52, 1.0), Rgb(0.25, 0.36, 0.93)),
            "Antigravity" => (Rgb(0.13, 0.15, 0.24), Rgb(0.06, 0.07, 0.13)),
            "ZCode" => (Rgb(0.24, 0.36, 0.95), Rgb(0.10, 0.16, 0.55)),
            _ => (Rgb(0.56, 0.56, 0.58), Rgb(0.40, 0.40, 0.42)),
        };
        var corner = new CornerRadius(Size * 0.26);
        Children.Add(new Border { CornerRadius = corner, Background = Down(top, bottom, 0, Size) });
        Children.Add(new Border { CornerRadius = corner, Background = Down(Color.FromArgb(56, 255, 255, 255), Color.FromArgb(0, 255, 255, 255), 0, Size / 2) });
        var glyph = new Canvas { Width = Size * 0.64, Height = Size * 0.64, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Children.Add(glyph);
        switch (Executor)
        {
            case "Claude Code": Spark(glyph); break;
            // The bands cut into each other. There is no erasing here, so the cut takes the tile's own color at that height.
            case "Codex": Knot(glyph, Down(top, bottom, -Size * 0.18, Size * 0.82)); break;
            case "DeepSeek Harness": Whale(glyph); break;
            case "Antigravity": Star(glyph); break;
            case "ZCode": Letter(glyph); break;
            default:
                Children.Add(new TextBlock
                {
                    Text = "?", FontSize = Size * 0.5, Foreground = White,
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                });
                break;
        }
    }

    static readonly SolidColorBrush White = new(Color.FromArgb(255, 255, 255, 255));

    /// <summary>Claude: a hand-drawn spark of rays that swell toward rounded tips.</summary>
    static void Spark(Canvas glyph)
    {
        double[] lengths = [0.49, 0.40, 0.46, 0.37, 0.50, 0.41, 0.45, 0.36, 0.48, 0.39, 0.47, 0.35];
        double[] jitter = [0, 4, -3, 5, -2, 3, -4, 2, 3, -3, 4, -2];
        var size = glyph.Width;
        var rays = new PathGeometry { FillRule = FillRule.Nonzero };
        double root = size * 0.022, tip = size * 0.044;
        for (var index = 0; index < lengths.Length; index++)
        {
            Point At(double x, double y) => Turned(x, y, index * 30 + jitter[index], size);
            var end = -size * lengths[index] + tip;
            rays.Figures.Add(new PathFigure
            {
                StartPoint = At(-root, 0), IsClosed = true,
                Segments =
                {
                    new LineSegment { Point = At(-tip, end) },
                    new ArcSegment { Point = At(tip, end), Size = new Size(tip, tip), SweepDirection = SweepDirection.Clockwise },
                    new LineSegment { Point = At(root, 0) },
                },
            });
        }
        var fill = new SolidColorBrush(Rgb(0.99, 0.96, 0.91));
        glyph.Children.Add(new Path { Data = rays, Fill = fill });
        glyph.Children.Add(Dot(size * 0.5, size * 0.5, size * 0.12, fill));
    }

    /// <summary>GPT: six bands turned 60° apart. Each runs along one edge of the centre hexagon, folds
    /// at its corner, runs straight out, then swings round a wide half-circle.</summary>
    static void Knot(Canvas glyph, Brush tile)
    {
        const double side = 0.12, join = 0.17, radius = 0.28, line = 0.074, gap = 0.03;
        var s = glyph.Width * 0.92;
        // Where a band lies over the one before it: from 52% of its length on, which is inside the half-circle.
        double fold = side / Math.Cos(Math.PI / 6), straight = side * Math.Tan(Math.PI / 6) + join, round = Math.PI * radius;
        var over = Math.PI * (1 + (0.52 * (fold + straight + round) - fold - straight) / round);
        for (var turn = 0; turn < 6; turn++) { Cover(turn); Band(turn); }
        Cover(0);
        Add(Curve(0), White, line);

        Point At(int turn, double x, double y) => Turned(x * s, y * s, turn * 60, glyph.Width);
        ArcSegment Round(int turn) => new() { Point = At(turn, -side + 2 * radius, -join), Size = new Size(s * radius, s * radius), SweepDirection = SweepDirection.Clockwise };
        PathFigure Curve(int turn) => new()
        {
            StartPoint = At(turn, -side + radius + radius * Math.Cos(over), -join + radius * Math.Sin(over)), Segments = { Round(turn) },
        };
        void Cover(int turn) => Add(Curve(turn), tile, line + gap * 2, PenLineCap.Flat);
        void Band(int turn) => Add(new PathFigure
        {
            StartPoint = At(turn, 0, fold),
            Segments =
            {
                new LineSegment { Point = At(turn, -side, side * Math.Tan(Math.PI / 6)) },
                new LineSegment { Point = At(turn, -side, -join) },
                Round(turn),
            },
        }, White, line);
        void Add(PathFigure figure, Brush brush, double width, PenLineCap cap = PenLineCap.Round) => glyph.Children.Add(new Path
        {
            Data = new PathGeometry { Figures = { figure } }, Stroke = brush, StrokeThickness = s * width,
            StrokeStartLineCap = cap, StrokeEndLineCap = cap, StrokeLineJoin = PenLineJoin.Round,
        });
    }

    /// <summary>DeepSeek: a whale with a curled tail.</summary>
    static void Whale(Canvas glyph)
    {
        var size = glyph.Width;
        Point P(double x, double y) => new(x * size, y * size);
        BezierSegment To(double x, double y, double x1, double y1, double x2, double y2) => new() { Point1 = P(x1, y1), Point2 = P(x2, y2), Point3 = P(x, y) };
        glyph.Children.Add(new Path
        {
            Fill = White,
            Data = new PathGeometry
            {
                Figures =
                {
                    new PathFigure
                    {
                        StartPoint = P(0.10, 0.52), IsClosed = true,
                        Segments =
                        {
                            To(0.50, 0.24, 0.12, 0.34, 0.30, 0.22), To(0.76, 0.42, 0.64, 0.25, 0.72, 0.33), To(0.86, 0.20, 0.82, 0.38, 0.84, 0.28),
                            To(0.94, 0.34, 0.90, 0.24, 0.95, 0.28), To(0.80, 0.56, 0.93, 0.44, 0.86, 0.52), To(0.46, 0.78, 0.74, 0.70, 0.60, 0.79),
                            To(0.10, 0.52, 0.26, 0.78, 0.10, 0.68),
                        },
                    },
                },
            },
        });
        glyph.Children.Add(Dot(size * 0.30, size * 0.46, size * 0.07, new SolidColorBrush(Rgb(0.30, 0.42, 0.96))));
    }

    /// <summary>Gemini: a four-pointed star with softly concave sides.</summary>
    static void Star(Canvas glyph)
    {
        var size = glyph.Width;
        Point P(double x, double y) => new(x * size, y * size);
        QuadraticBezierSegment To(double x, double y, double x1, double y1) => new() { Point1 = P(x1, y1), Point2 = P(x, y) };
        glyph.Children.Add(new Path
        {
            Fill = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0), EndPoint = new Point(1, 1),
                GradientStops =
                {
                    new GradientStop { Color = Rgb(0.29, 0.56, 0.98), Offset = 0 }, new GradientStop { Color = Rgb(0.58, 0.46, 0.86), Offset = 0.5 },
                    new GradientStop { Color = Rgb(0.86, 0.43, 0.52), Offset = 1 },
                },
            },
            Data = new PathGeometry
            {
                Figures =
                {
                    new PathFigure
                    {
                        StartPoint = P(0.5, 0.04), IsClosed = true,
                        Segments = { To(0.96, 0.5, 0.55, 0.45), To(0.5, 0.96, 0.55, 0.55), To(0.04, 0.5, 0.45, 0.55), To(0.5, 0.04, 0.45, 0.45) },
                    },
                },
            },
        });
    }

    /// <summary>GLM: a bold Z drawn as one stroke with rounded corners.</summary>
    static void Letter(Canvas glyph)
    {
        var size = glyph.Width;
        glyph.Children.Add(new Polyline
        {
            Points = { new(0.22 * size, 0.24 * size), new(0.78 * size, 0.24 * size), new(0.24 * size, 0.76 * size), new(0.80 * size, 0.76 * size) },
            Stroke = White, StrokeThickness = size / 0.64 * 0.1, StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
        });
    }

    static Ellipse Dot(double x, double y, double size, Brush fill)
    {
        var dot = new Ellipse { Width = size, Height = size, Fill = fill };
        Canvas.SetLeft(dot, x - size / 2);
        Canvas.SetTop(dot, y - size / 2);
        return dot;
    }

    /// <summary>A point around the middle of a square, turned clockwise.</summary>
    static Point Turned(double x, double y, double degrees, double square)
    {
        var (sin, cos) = Math.SinCos(degrees * Math.PI / 180);
        return new Point(square / 2 + x * cos - y * sin, square / 2 + x * sin + y * cos);
    }

    static LinearGradientBrush Down(Color top, Color bottom, double from, double to) => new()
    {
        MappingMode = BrushMappingMode.Absolute, StartPoint = new Point(0, from), EndPoint = new Point(0, to),
        GradientStops = { new GradientStop { Color = top, Offset = 0 }, new GradientStop { Color = bottom, Offset = 1 } },
    };

    static Color Rgb(double red, double green, double blue) => Color.FromArgb(255, (byte)(red * 255), (byte)(green * 255), (byte)(blue * 255));
}
