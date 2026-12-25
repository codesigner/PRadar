using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Screen = System.Windows.Forms.Screen;
using CursorPos = System.Windows.Forms.Cursor;
using Pixel = System.Drawing.Point;
using Box = System.Drawing.Rectangle;

namespace PRadar;

internal sealed partial class Dock
{
    private sealed record Grab(Pixel Start, Box Frame, string Mode)
    {
        public bool Collapse;
        public bool Moved;
        public string? Target;
        public Screen? Monitor;
        public double? Fraction;
    }

    private Grab? drag;
    private Window? landing;
    private ResizeMarks? marks;

    private sealed class ResizeMarks(FrameworkElement root, Dock owner) : Adorner(root)
    {
        protected override void OnRender(DrawingContext drawing)
        {
            var size = AdornedElement.RenderSize;
            var paint = Ui.ColorBrush(128,128,132,140);
            if (owner.Side != "left") drawing.DrawRoundedRectangle(paint, null, new Rect(3, size.Height/2-23, 3, 46), 1.5, 1.5);
            if (owner.Side != "right") drawing.DrawRoundedRectangle(paint, null, new Rect(size.Width-6, size.Height/2-23, 3, 46), 1.5, 1.5);
            if (!owner.CanPin)
                drawing.DrawRoundedRectangle(paint, null, new Rect(size.Width/2-23, owner.Side == "top" ? size.Height-6 : 3, 46, 3), 1.5, 1.5);
        }
    }

    private void AttachResizeMarks(object sender, RoutedEventArgs e)
    {
        if (marks != null || window.Content is not FrameworkElement root || AdornerLayer.GetAdornerLayer(root) is not { } layer) return;
        marks = new ResizeMarks(root, this) { IsHitTestVisible = false };
        layer.Add(marks);
    }

    private string? ResizeModeAt(Point p)
    {
        if (p.Y > 16 && p.Y < window.ActualHeight - 16)
        {
            // Widen the target around the visible mark without blocking header buttons.
            int band = Math.Abs(p.Y - window.ActualHeight / 2) < 30 ? 12 : 8;
            if (Side != "left" && p.X < band) return "west";
            if (Side != "right" && p.X > window.ActualWidth - band) return "east";
        }
        if (p.X > 14 && p.X < window.ActualWidth - 14)
        {
            if (Side == "bottom" && p.Y < 12) return "north";
            if (Side == "top" && p.Y > window.ActualHeight - 12) return "south";
        }
        return null;
    }

    private void Down(object sender, MouseButtonEventArgs e)
    {
        var resize = ResizeModeAt(e.GetPosition(window));
        if (resize == null) return;
        e.Handled = true;
        if (e.ClickCount == 2)
        {
            if (resize is "west" or "east" && !CanPin)
            {
                int available = resize == "west" ? frame.Right - work.Left - Px(8) : work.Right - Px(8) - frame.Left;
                int width = Math.Min(Px(245), available);
                prefs.Widths[screen.DeviceName] = width / scale;
                prefs.Positions[PositionKey(Side, screen)] = RelativeX(work, scale, resize == "west" ? frame.Right - width : frame.Left, width);
            }
            else if (resize is "west" or "east") prefs.Widths.Remove(screen.DeviceName);
            else prefs.Heights.Remove(screen.DeviceName);
            Save();
            Place(screen);
        }
        else Capture(resize);
    }

    public void BeginDrag(MouseButtonEventArgs e)
    {
        if (e.Handled || !prefs.Drag || e.ChangedButton != MouseButton.Left || drag != null) return;
        for (var element = e.OriginalSource as Visual; element != null; element = VisualTreeHelper.GetParent(element) as Visual)
            if (element is ButtonBase) return;
        Capture("header");
        e.Handled = true;
    }

    private void Capture(string mode)
    {
        if (!window.CaptureMouse()) return;
        window.ToolTip = null;
        drag = new(CursorPos.Position, frame, mode);
    }

    private void ClearCursor()
    {
        window.ForceCursor = false;
        window.Cursor = null;
        window.ToolTip = null;
    }

    private void Move(object sender, MouseEventArgs e)
    {
        var mode = drag?.Mode ?? ResizeModeAt(e.GetPosition(window));
        if (mode == null) { if (window.ForceCursor) ClearCursor(); return; }
        window.ForceCursor = true;
        if (drag == null) window.ToolTip ??= Ui.T("Drag to resize. Double-click to reset.");
        window.Cursor = mode switch
        {
            "header" => Cursors.SizeAll,
            "north" or "south" => Cursors.SizeNS,
            _ => Cursors.SizeWE
        };
        if (drag is not { } grab) return;
        if (e.LeftButton != MouseButtonState.Pressed) { FinishDrag(false); return; }
        var p = CursorPos.Position;
        int dx = p.X - grab.Start.X, dy = p.Y - grab.Start.Y;
        if (!grab.Moved && Math.Sqrt((double)dx * dx + (double)dy * dy) <= Px(mode == "header" ? 5 : 1)) return;
        if (!grab.Moved) DismissPreview?.Invoke();
        grab.Moved = true;
        if (mode == "header") PreviewDrop(grab, p);
        else Resize(grab, dx, dy);
    }

    internal static string? Nearest(Box area, Pixel p, double dpi)
    {
        var edges = new (string Side, int Distance)[]
        {
            ("left", p.X - area.Left), ("right", area.Right - p.X),
            ("top", p.Y - area.Top), ("bottom", area.Bottom - p.Y)
        };
        var nearest = edges.MinBy(edge => edge.Distance);
        return nearest.Distance <= 84 * dpi ? nearest.Side : null;
    }

    internal static double RelativeX(Box area, double dpi, double x, int width)
    {
        var margin = Math.Round(8 * dpi);
        return Math.Clamp((x - area.Left - margin) / Math.Max(1, area.Width - width - 2 * margin), 0, 1);
    }

    private void PreviewDrop(Grab grab, Pixel p)
    {
        var dest = Screen.FromPoint(p);
        var (area, dpi) = Measure(dest);
        var side = dest.Bounds.Contains(p) ? Nearest(area, p, dpi) : null;
        if (!CanPin && screen.DeviceName == dest.DeviceName &&
            Math.Abs(p.Y - grab.Start.Y) < 48 * dpi && side is not ("left" or "right")) side = Side;
        grab.Target = side;
        grab.Monitor = dest;
        grab.Fraction = null;
        if (side is "top" or "bottom")
        {
            var width = DrawerFor(dest, side).Width;
            double grabX = Math.Min(width, (grab.Start.X - grab.Frame.Left) * dpi / scale);
            grab.Fraction = RelativeX(area, dpi, p.X - grabX, width);
            if (!Compact && side == Side && dest.DeviceName == screen.DeviceName)
            {
                landing?.Hide();
                frame = DrawerFor(dest, side, grab.Fraction);
                Align(window, frame, scale);
                return;
            }
        }
        if (frame != grab.Frame)
        {
            frame = grab.Frame;
            Align(window, frame, scale);
        }
        if (side == null)
        {
            int w = (int)Math.Round(104 * dpi), h = (int)Math.Round(42 * dpi);
            Feedback(new Box(p.X-w/2, p.Y-h/2, w, h), dpi, null);
            return;
        }
        Feedback(DrawerFor(dest, side, grab.Fraction), dpi, null);
    }

    private void Feedback(Box rect, double dpi, string? message)
    {
        landing ??= PlainWindow();
        var accent = new SolidColorBrush(Color.FromRgb(25, 130, 240));
        landing.Content = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(55, 25, 130, 240)),
            BorderBrush = accent, BorderThickness = new(2), CornerRadius = new(12),
            Child = message == null ? null : new Border
            {
                Background = accent, CornerRadius = new(8), Padding = new(8), Margin = new(5),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = message, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap,
                    FontWeight = FontWeights.SemiBold, Foreground = Brushes.White }
            }
        };
        Align(landing, rect, dpi);
        if (!landing.IsVisible) landing.Show();
    }

    private void Resize(Grab grab, int dx, int dy)
    {
        var old = grab.Frame;
        bool wide = grab.Mode is "west" or "east";
        int size = grab.Mode switch
        {
            "west" => old.Width - dx, "east" => old.Width + dx,
            "north" => old.Height - dy, _ => old.Height + dy
        };
        int min = Px(wide ? MinimumWidth : 300);
        bool near = !Compact && (CanPin || !wide) && size <= min;
        grab.Collapse = near && size < min - Px(32);
        if (wide && !CanPin)
        {
            int limit = grab.Mode == "west" ? old.Right - work.Left - Px(8) : work.Right - Px(8) - old.Left;
            int w = Math.Clamp(size, min, Math.Max(min, limit));
            frame = new(grab.Mode == "west" ? old.Right - w : old.Left, old.Top, w, old.Height);
        }
        else
        {
            frame = Drawer(work, scale, Side, Compact, Pinned, (wide ? size : old.Width) / scale,
                (wide ? old.Height : size) / scale, RelativeX(work, scale, old.X, old.Width), MinimumWidth);
        }
        Align(window, frame, scale);
        if (near) Feedback(frame, scale, Ui.T(grab.Collapse ? "Release for compact mode" : "Drag farther to collapse"));
        else landing?.Hide();
    }

    private void Cancel(object sender, KeyEventArgs e)
    {
        if (e.Key != System.Windows.Input.Key.Escape || drag == null) return;
        FinishDrag(false);
        e.Handled = true;
    }

    private void Lost(object sender, MouseEventArgs e)
    {
        if (!window.IsMouseCaptured && drag != null) FinishDrag(false);
    }

    private void Up(object sender, MouseButtonEventArgs e)
    {
        if (drag == null) return;
        FinishDrag(true);
        e.Handled = true;
    }

    private void FinishDrag(bool commit, bool repositioning = false)
    {
        if (drag is not { } grab) return;
        drag = null;
        window.ReleaseMouseCapture();
        ClearCursor();
        landing?.Hide();
        if (repositioning) return;
        if (commit && grab.Moved)
        {
            if (grab.Mode == "header")
            {
                if (grab.Target != null && grab.Monitor != null)
                {
                    DockAt(grab.Monitor, grab.Target, grab.Fraction);
                    return;
                }
            }
            else if (grab.Collapse)
            {
                prefs.Compact = true;
                prefs.Locked = screen.DeviceName;
                ++generation;
                shown = hovering = false;
                window.Hide();
                Place(screen);
                ShowHandle();
                Changed?.Invoke();
            }
            else if (grab.Mode is "west" or "east")
            {
                prefs.Widths[screen.DeviceName] = frame.Width / scale;
                if (!CanPin) prefs.Positions[PositionKey(Side, screen)] = RelativeX(work, scale, frame.Left, frame.Width);
            }
            else prefs.Heights[screen.DeviceName] = frame.Height / scale;
            Save();
        }
        Place(screen);
    }

    private void DockAt(Screen target, string side, double? position = null)
    {
        hovering = false;
        DismissPreview?.Invoke();
        if (Pinned || Compact) prefs.Locked = target.DeviceName;
        if (prefs.Display != "pointer" && target.DeviceName != screen.DeviceName) prefs.Display = target.DeviceName;
        if (position.HasValue) prefs.Positions[PositionKey(side, target)] = position.Value;
        prefs.Sides[Key(target)] = side;
        Save();
        Place(target);
    }
}
