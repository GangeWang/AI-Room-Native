using System.Runtime.CompilerServices;
using System.Numerics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.UI.ViewManagement;

namespace AIROOM.Desktop.Controls;

internal static class StudioMotion
{
    static readonly UISettings Settings = new();
    static readonly ConditionalWeakTable<FrameworkElement, Storyboard> Transitions = new();
    static volatile bool animationsEnabled = Settings.AnimationsEnabled;

    static StudioMotion() => Settings.AnimationsEnabledChanged += (sender, _) => animationsEnabled = sender.AnimationsEnabled;

    internal static bool Enabled => animationsEnabled;

    internal static void PressCard(FrameworkElement card, bool pressed)
    {
        if (!Enabled)
        {
            card.ScaleTransition = null;
            card.Scale = Vector3.One;
            card.Opacity = pressed ? 0.75 : 1;
            return;
        }
        card.Opacity = 1;
        card.CenterPoint = new((float)card.ActualWidth / 2, (float)card.ActualHeight / 2, 0);
        card.ScaleTransition ??= new Vector3Transition { Duration = TimeSpan.FromMilliseconds(160) };
        card.Scale = pressed ? new Vector3(0.98f, 0.98f, 1) : Vector3.One;
    }

    internal static void PulseWhileLoaded(FrameworkElement ring)
    {
        var transform = new ScaleTransform();
        ring.RenderTransformOrigin = new(0.5, 0.5);
        ring.RenderTransform = transform;
        var storyboard = new Storyboard { RepeatBehavior = RepeatBehavior.Forever };
        void Add(DependencyObject target, string property, double from, double to)
        {
            var animation = new DoubleAnimation { From = from, To = to,
                Duration = new Duration(TimeSpan.FromMilliseconds(1100)),
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseOut } };
            Storyboard.SetTarget(animation, target);
            Storyboard.SetTargetProperty(animation, property);
            storyboard.Children.Add(animation);
        }
        Add(ring, nameof(UIElement.Opacity), 0.48, 0);
        Add(transform, nameof(ScaleTransform.ScaleX), 1, 2.15);
        Add(transform, nameof(ScaleTransform.ScaleY), 1, 2.15);

        void Update()
        {
            storyboard.Stop();
            if (ring.IsLoaded && Enabled) storyboard.Begin();
        }
        void OnSystemMotionChanged(UISettings sender, object args) => ring.DispatcherQueue.TryEnqueue(Update);
        ring.Loaded += (_, _) =>
        {
            Settings.AnimationsEnabledChanged += OnSystemMotionChanged;
            Update();
        };
        ring.Unloaded += (_, _) =>
        {
            Settings.AnimationsEnabledChanged -= OnSystemMotionChanged;
            storyboard.Stop();
        };
    }

    internal static void RevealDetail(FrameworkElement element) => Reveal(element, 180, 0.56);

    internal static void RevealTab(FrameworkElement element, int previous, int current) =>
        Reveal(element, 220, 0.44, x: Math.Sign(current - previous) * 28);

    internal static void RevealMessage(FrameworkElement element)
    {
        if (!Enabled) return;
        if (element.IsLoaded) Reveal(element, 200, 0.35, y: 12);
        else element.Loaded += OnLoaded;

        void OnLoaded(object sender, RoutedEventArgs args)
        {
            element.Loaded -= OnLoaded;
            Reveal(element, 200, 0.35, y: 12);
        }
    }

    static void Reveal(FrameworkElement element, int milliseconds, double startOpacity, double x = 0, double y = 0)
    {
        if (Transitions.TryGetValue(element, out var previous))
        {
            previous.Stop();
            Transitions.Remove(element);
        }
        if (!element.IsLoaded || !Enabled) return;

        var opacity = element.Opacity;
        var storyboard = new Storyboard { FillBehavior = FillBehavior.Stop };

        void AddAnimation(DependencyObject target, string property, double from, double to)
        {
            var animation = new DoubleAnimationUsingKeyFrames
            {
                Duration = new Duration(TimeSpan.FromMilliseconds(milliseconds)),
                FillBehavior = FillBehavior.Stop,
            };
            animation.KeyFrames.Add(new DiscreteDoubleKeyFrame { KeyTime = KeyTime.FromTimeSpan(TimeSpan.Zero), Value = from });
            animation.KeyFrames.Add(new SplineDoubleKeyFrame
            {
                KeyTime = KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(milliseconds)), Value = to,
                KeySpline = new KeySpline { ControlPoint1 = new(0.23, 1), ControlPoint2 = new(0.32, 1) },
            });
            Storyboard.SetTarget(animation, target);
            Storyboard.SetTargetProperty(animation, property);
            storyboard.Children.Add(animation);
        }

        AddAnimation(element, nameof(UIElement.Opacity), opacity * startOpacity, opacity);
        if ((x != 0 || y != 0) && element.RenderTransform is null or TranslateTransform)
        {
            var transform = element.RenderTransform as TranslateTransform ?? new TranslateTransform();
            element.RenderTransform = transform;
            if (x != 0) AddAnimation(transform, nameof(TranslateTransform.X), transform.X + x, transform.X);
            if (y != 0) AddAnimation(transform, nameof(TranslateTransform.Y), transform.Y + y, transform.Y);
        }

        Transitions.Add(element, storyboard);
        storyboard.Begin();
    }
}

internal sealed class StudioMessageArrival
{
    Guid? thread;
    HashSet<Guid> previous = [];

    internal HashSet<Guid> Update(Guid? currentThread, IEnumerable<Guid> entries)
    {
        var current = entries.ToHashSet();
        var arrivals = thread == currentThread && currentThread.HasValue ? current.Except(previous).ToHashSet() : [];
        thread = currentThread;
        previous = current;
        return arrivals;
    }
}
