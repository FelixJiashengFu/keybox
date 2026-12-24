using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace KeyBox;

/// <summary>
/// A border whose ends are true half circles at any size. A fixed, oversized CornerRadius does not do that:
/// WPF limits the horizontal and vertical radius separately, which draws pointed, elliptical ends.
/// </summary>
public sealed class Pill : Border
{
    /// <summary>The soft glow a button style asks its template to draw behind the face; null for none.</summary>
    public static readonly DependencyProperty GlowProperty =
        DependencyProperty.RegisterAttached("Glow", typeof(Brush), typeof(Pill), new PropertyMetadata(null));
    public static Brush? GetGlow(DependencyObject o) => (Brush?)o.GetValue(GlowProperty);
    public static void SetGlow(DependencyObject o, Brush? value) => o.SetValue(GlowProperty, value);

    protected override Size ArrangeOverride(Size finalSize)
    {
        var round = new CornerRadius(Math.Min(finalSize.Width, finalSize.Height) / 2);
        if (CornerRadius != round) CornerRadius = round;
        return base.ArrangeOverride(finalSize);
    }
}

/// <summary>Gives a little when pressed and springs back. Stays still when Windows animations are turned off.</summary>
public sealed class Squish : Grid
{
    public static readonly DependencyProperty PressedProperty = DependencyProperty.Register(
        nameof(Pressed), typeof(bool), typeof(Squish), new PropertyMetadata(false, (o, e) => ((Squish)o).Animate((bool)e.NewValue)));

    public bool Pressed { get => (bool)GetValue(PressedProperty); set => SetValue(PressedProperty, value); }

    readonly ScaleTransform scale = new(1, 1);

    public Squish()
    {
        RenderTransform = scale;
        RenderTransformOrigin = new Point(0.5, 0.5);
    }

    void Animate(bool pressed)
    {
        if (!SystemParameters.ClientAreaAnimation) return;
        // Shrink by a few pixels rather than a percentage, or full-width buttons would visibly jump.
        Start(ScaleTransform.ScaleXProperty, ActualWidth, 6);
        Start(ScaleTransform.ScaleYProperty, ActualHeight, 3);

        void Start(DependencyProperty axis, double length, double give) => scale.BeginAnimation(axis, pressed
            ? new DoubleAnimation(1 - Math.Min(0.08, give / Math.Max(1, length)), TimeSpan.FromMilliseconds(80))
                { EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } }
            : new DoubleAnimation(1, TimeSpan.FromMilliseconds(420))
                { EasingFunction = new ElasticEase { EasingMode = EasingMode.EaseOut, Oscillations = 1, Springiness = 4 } });
    }
}
