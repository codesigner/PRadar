using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading.Tasks;

namespace PRadar;

// AppBars reserve the strip for maximized windows. For ordinary, resizable
// windows record the applied and original rectangles and respect later moves.
internal sealed class DockRoom
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct NativeRect
    {
        public int Left, Top, Right, Bottom;
        public readonly Rectangle Rect => Rectangle.FromLTRB(Left, Top, Right, Bottom);
        public NativeRect(Rectangle r) => (Left, Top, Right, Bottom) = (r.Left, r.Top, r.Right, r.Bottom);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct AppBar
    {
        public uint Size;
        public nint Window;
        public uint Callback, Edge;
        public NativeRect Bounds;
        public nint Param;
    }

    private delegate bool Enumerator(nint hwnd, nint unused);
    [DllImport("shell32")] private static extern nuint SHAppBarMessage(uint message, ref AppBar data);
    [DllImport("user32")] private static extern bool EnumWindows(Enumerator callback, nint unused);
    [DllImport("user32")] private static extern bool IsWindowVisible(nint hwnd);
    [DllImport("user32")] private static extern bool IsIconic(nint hwnd);
    [DllImport("user32")] private static extern bool IsZoomed(nint hwnd);
    [DllImport("user32")] private static extern bool IsHungAppWindow(nint hwnd);
    [DllImport("user32")] private static extern nint GetForegroundWindow();
    [DllImport("user32")] private static extern nint GetWindow(nint hwnd, uint cmd);
    [DllImport("user32")] private static extern int GetWindowLongW(nint hwnd, int index);
    [DllImport("user32")] private static extern uint GetWindowThreadProcessId(nint hwnd, out uint pid);
    [DllImport("user32")] private static extern bool GetWindowRect(nint hwnd, out NativeRect rect);
    [DllImport("dwmapi")] private static extern int DwmGetWindowAttribute(nint hwnd, int attr, out int value, int size);
    [DllImport("user32")] internal static extern bool SetWindowPos(nint hwnd, nint insertAfter, int x, int y, int cx, int cy, uint flags);

    private AppBar bar;
    private bool registered;
    private Rectangle reserved, requested, monitor;
    private readonly record struct Key(nint Handle, uint Pid);
    private readonly record struct Move(Rectangle Original, Rectangle Applied, Rectangle Target);
    private readonly Dictionary<Key, Move> moved = new();
    private readonly HashSet<Key> manual = new();
    private (Key Key, Rectangle Before)? dragging;
    private Task pending = Task.CompletedTask;
    private bool active;

    // All changes to ordinary app windows are serialized off the dispatcher.
    // Registering the shell AppBar stays on the thread that owns its HWND.
    private void Enqueue(Action action) =>
        pending = pending.ContinueWith(_ => action(), TaskScheduler.Default);

    public void TrackDrag(bool down)
    {
        if (down && dragging == null)
        {
            var handle = GetForegroundWindow();
            GetWindowThreadProcessId(handle, out uint pid);
            if (pid != Environment.ProcessId && Normal(handle) && GetWindowRect(handle, out var start))
                dragging = (new(handle, pid), start.Rect);
        }
        else if (!down && dragging is { } drag)
        {
            dragging = null;
            GetWindowThreadProcessId(drag.Key.Handle, out uint pid);
            if (pid == drag.Key.Pid && GetWindowRect(drag.Key.Handle, out var current) && current.Rect != drag.Before)
            {
                active = true;
                Enqueue(() =>
                {
                    manual.Add(drag.Key);
                    moved.Remove(drag.Key);
                });
            }
        }
    }

    public Rectangle Usable(Rectangle screen, Rectangle work)
    {
        if (!registered || monitor != screen) return work;
        if (bar.Edge == 0 && work.Left == reserved.Right)
            return Rectangle.FromLTRB(reserved.Left, work.Top, work.Right, work.Bottom);
        if (bar.Edge == 2 && work.Right == reserved.Left)
            return Rectangle.FromLTRB(work.Left, work.Top, reserved.Right, work.Bottom);
        return work;
    }

    public void Reserve(nint handle, Rectangle display, Rectangle strip, bool left)
    {
        uint edge = left ? 0u : 2u;
        if (registered && (monitor != display || bar.Edge != edge || bar.Window != handle)) Unregister();
        // Explorer may trim the rectangle to leave room for another AppBar.
        // Comparing its returned rectangle with our request can cause a
        // repeated ABN_POSCHANGED -> ABM_SETPOS cycle.
        if (registered && requested == strip) return;
        if (!registered)
        {
            bar = new() { Window = handle, Callback = 0x8154, Size = (uint)Marshal.SizeOf<AppBar>(), Edge = edge };
            registered = SHAppBarMessage(0, ref bar) != 0;
            if (!registered) return;
        }
        monitor = display;
        bar.Bounds = new(display);
        if (SHAppBarMessage(2, ref bar) == 0) { Unregister(); return; }
        if (left) bar.Bounds.Right = bar.Bounds.Left + strip.Width;
        else bar.Bounds.Left = bar.Bounds.Right - strip.Width;
        if (SHAppBarMessage(3, ref bar) == 0) { Unregister(); return; }
        reserved = bar.Bounds.Rect;
        requested = strip;
    }

    internal static Rectangle Adjust(Rectangle display, Rectangle work, Rectangle frame, int boundary, bool left)
    {
        var intersection = Rectangle.Intersect(display, frame);
        if (!frame.IntersectsWith(work) ||
            (long)intersection.Width * intersection.Height * 2 <= (long)frame.Width * frame.Height) return frame;
        if (left && frame.Left < boundary && work.Right - boundary >= 220)
            return new(boundary, frame.Y, Math.Min(frame.Width, work.Right - boundary), frame.Height);
        if (!left && frame.Right > boundary && boundary - work.Left >= 220)
        {
            int width = Math.Min(frame.Width, boundary - work.Left);
            return new(boundary - width, frame.Y, width, frame.Height);
        }
        return frame;
    }

    private static bool Normal(nint h)
    {
        // Exclude dialogs, owned/tool windows, minimized and maximized windows,
        // non-resizable popups, and apps on other virtual desktops.
        if (!IsWindowVisible(h) || IsZoomed(h) || IsIconic(h) || GetWindow(h, 4) != 0) return false;
        if ((GetWindowLongW(h, -16) & 0xc40000) != 0xc40000 || (GetWindowLongW(h, -20) & 0x80) != 0) return false;
        return !IsHungAppWindow(h) && DwmGetWindowAttribute(h, 14, out int cloaked, 4) == 0 && cloaked == 0;
    }

    private static bool Place(nint handle, Rectangle r) =>
        SetWindowPos(handle, 0, r.X, r.Y, r.Width, r.Height, 0x14); // no Z order / focus change

    public void Arrange(Rectangle screen, Rectangle work, int boundary, bool left)
    {
        if (!pending.IsCompleted) return;
        active = true;
        Enqueue(() => Apply(screen, work, boundary, left));
    }

    internal void WaitForPlacement() => pending.GetAwaiter().GetResult();

    private void Apply(Rectangle screen, Rectangle work, int boundary, bool left)
    {
        var live = new HashSet<Key>();
        EnumWindows((h, _) =>
        {
            GetWindowThreadProcessId(h, out uint pid);
            if (pid == Environment.ProcessId) return true;
            var key = new Key(h, pid);
            live.Add(key);
            if (manual.Contains(key) || !Normal(h) || !GetWindowRect(h, out var bounds)) return true;
            var current = bounds.Rect;
            if (current.Contains(screen)) return true;
            var original = current;
            bool tracked = moved.TryGetValue(key, out var entry);
            if (tracked)
            {
                if (entry.Applied != current)
                {
                    manual.Add(key);
                    moved.Remove(key);
                    return true;
                }
                original = entry.Original;
            }
            var target = Adjust(screen, work, original, boundary, left);
            // Some apps enforce a larger minimum size. Do not fight them on
            // every scan when neither the drawer nor the window has changed.
            if (tracked && entry.Target == target) return true;
            if (target == current && original == current) moved.Remove(key);
            if (target != current && Place(h, target) && GetWindowRect(h, out var result))
            {
                if (result.Right > work.Right && left && result.Rect.Width <= work.Width)
                {
                    var fixedWidth = result.Rect;
                    fixedWidth.X = work.Right - fixedWidth.Width;
                    Place(h, fixedWidth);
                    if (!GetWindowRect(h, out result)) return true;
                }
                moved[key] = new(original, result.Rect, target);
            }
            return true;
        }, 0);
        manual.IntersectWith(live);
        foreach (var key in new List<Key>(moved.Keys))
            if (!live.Contains(key)) moved.Remove(key);
    }

    private void Unregister()
    {
        if (registered)
        {
            registered = false;
            SHAppBarMessage(1, ref bar);
        }
    }

    public void Stop(bool wait = true)
    {
        Unregister();
        dragging = null;
        if (active)
        {
            active = false;
            Enqueue(Restore);
        }
        if (wait) WaitForPlacement();
    }

    private void Restore()
    {
        foreach (var (key, move) in moved)
        {
            GetWindowThreadProcessId(key.Handle, out uint pid);
            if (pid == key.Pid && Normal(key.Handle) && GetWindowRect(key.Handle, out var actual) &&
                actual.Rect == move.Applied)
                Place(key.Handle, move.Original);
        }
        manual.Clear();
        moved.Clear();
    }
}
