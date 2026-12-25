using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Screen = System.Windows.Forms.Screen;
using CursorPos = System.Windows.Forms.Cursor;
using Pixel = System.Drawing.Point;
using Box = System.Drawing.Rectangle;

namespace PRadar;

internal sealed partial class Dock : IDisposable
{
    private sealed class Layout
    {
        public string Display { get; set; } = "pointer";
        public string Locked { get; set; } = "";
        public bool Pinned { get; set; }
        public bool Compact { get; set; }
        public bool Drag { get; set; } = true;
        public bool Hover { get; set; } = true;
        public bool PerDisplay { get; set; } = true;
        public bool Gestures { get; set; } = true;
        public string Hotkey { get; set; } = "Alt+R";
        public Dictionary<string, string> Sides { get; set; } = new();
        public Dictionary<string, double> Widths { get; set; } = new();
        public Dictionary<string, double> Heights { get; set; } = new();
        public Dictionary<string, double> Positions { get; set; } = new();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public DockRoom.NativeRect Bounds, Work;
        public uint Flags;
    }
    [DllImport("user32")] private static extern nint MonitorFromPoint(Pixel pt, uint flags);
    [DllImport("user32")] private static extern bool GetMonitorInfoW(nint monitor, ref MonitorInfo info);
    [DllImport("shcore")] private static extern int GetDpiForMonitor(nint monitor, int type, out uint x, out uint y);
    [DllImport("user32")] private static extern bool RegisterHotKey(nint h, int id, uint modifiers, uint key);
    [DllImport("user32")] private static extern bool UnregisterHotKey(nint h, int id);
    [DllImport("user32", CharSet = CharSet.Unicode)] private static extern int RegisterWindowMessage(string message);
    [DllImport("user32")] private static extern short GetAsyncKeyState(int key);
    private readonly int taskbarCreated = RegisterWindowMessage("TaskbarCreated");
    private readonly DockRoom room = new();
    private readonly DockTouchpad touch = new();
    private readonly Window window;
    private Layout prefs;
    private readonly DispatcherTimer tick = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private readonly string file = Path.Combine(Ui.Data, "dock.json");
    private bool disposed, shown, hovering, waitingForExit, reposition, accountPage;
    private static readonly string[] Sides = ["left", "right", "top", "bottom"];
    private static readonly string[] Hotkeys = ["Alt+R", "Alt+P", "Ctrl+Alt+R", "Ctrl+Alt+P", "Ctrl+Shift+R", "Ctrl+Shift+P"];
    private nint hwnd;
    private int generation;
    private long lastInside, lastArrange, entered, lastCheck, deactivatedAt = -1000;
    private Screen screen = Screen.PrimaryScreen!;
    private Box work, frame, edge;
    private double scale;
    private int Px(double dip) => (int)Math.Round(dip * scale);
    private string Key(Screen s) => prefs.PerDisplay ? s.DeviceName : "shared";
    private string PositionKey(string side, Screen s) => side + "." + Key(s);
    public string Side { get; private set; } = "left";
    public bool Integrate { get; init; } = !Ui.Demo;
    public bool Compact => prefs.Compact;
    public bool IsDragging => drag != null;
    public bool Pinned => prefs.Pinned;
    public bool CanPin => Side is "left" or "right";
    public bool ShortcutUnavailable { get; private set; }
    private double MinimumWidth => accountPage ? 240 : 160;
    public event Action? Changed;
    public event Action<int>? RailSelected;
    public event Action? DismissPreview;
    public Func<bool>? KeepOpen { get; set; }
    public Func<bool>? PreviewOpen { get; set; }
    public Func<bool>? Authorizing { get; set; }

    public void SetAccountPage(bool showing)
    {
        if (accountPage == showing || disposed) return;
        accountPage = showing;
        // Expand a narrow drawer for forms without replacing the user's saved width.
        if (hwnd != 0 && prefs.Widths.GetValueOrDefault(screen.DeviceName, 245) < 240)
            Place(screen);
    }

    public Dock(Window window)
    {
        this.window = window;
        try
        {
            prefs = JsonSerializer.Deserialize<Layout>(File.ReadAllText(file)) ?? new();
            if (prefs.Locked == null || prefs.Sides == null || prefs.Widths == null || prefs.Heights == null ||
                prefs.Positions == null || prefs.Hotkey == null) prefs = new();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { prefs = new(); }
    }

    private void Save()
    {
        try
        {
            if (!Integrate) return;
            Directory.CreateDirectory(Ui.Data);
            File.WriteAllText(file + ".tmp", JsonSerializer.Serialize(prefs));
            File.Move(file + ".tmp", file, true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    public void Start()
    {
        if (hwnd != 0 || disposed) return;
        if (!Integrate) prefs = new();
        window.WindowStartupLocation = WindowStartupLocation.Manual;
        window.ResizeMode = ResizeMode.NoResize;
        window.Topmost = true;
        window.ShowActivated = false;
        hwnd = new WindowInteropHelper(window).EnsureHandle();
        HwndSource.FromHwnd(hwnd)?.AddHook(Message);
        window.Deactivated += Deactivated;
        window.PreviewMouseLeftButtonDown += Down;
        window.PreviewMouseMove += Move;
        window.PreviewMouseLeftButtonUp += Up;
        window.LostMouseCapture += Lost;
        window.PreviewKeyDown += Cancel;
        window.Loaded += AttachResizeMarks;
        window.MouseLeave += (_, _) => { if (drag == null) ClearCursor(); };
        SetHotkey();
        if (Integrate && prefs.Gestures) touch.Set(hwnd);
        tick.Tick += Tick;
        tick.Start();
        Place(SelectScreen());
        if (Pinned && !Compact) Show(false);
        else ShowHandle();
    }

    private void Deactivated(object? sender, EventArgs e)
    {
        int current = generation;
        window.Dispatcher.InvokeAsync(() =>
        {
            if (!disposed && current == generation && !window.IsActive && !Busy() && !hovering &&
                shown && (!Pinned || Compact))
            {
                deactivatedAt = Environment.TickCount64;
                Close();
            }
        }, DispatcherPriority.Background);
    }

    private bool Busy() => drag != null || Mouse.Captured != null ||
        (window.IsActive && Keyboard.FocusedElement is TextBoxBase or PasswordBox) ||
        window.OwnedWindows.OfType<Window>().Any(w => w.IsVisible) ||
        Authorizing?.Invoke() == true || KeepOpen?.Invoke() == true;

    private void SetHotkey()
    {
        UnregisterHotKey(hwnd, 1);
        if (!Integrate) return;
        string key = prefs.Hotkey;
        uint modifiers = key.StartsWith("Ctrl+Shift") ? 6u : key.StartsWith("Ctrl+Alt") ? 3u : 1u;
        bool conflict = key.Length != 0 && (!Hotkeys.Contains(key) || !RegisterHotKey(hwnd, 1, modifiers | 0x4000, key[^1]));
        if (ShortcutUnavailable == conflict) return;
        ShortcutUnavailable = conflict;
        Changed?.Invoke();
    }

    private nint Message(nint handle, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (disposed) return 0;
        if (taskbarCreated != 0 && msg == taskbarCreated && Pinned)
        {
            room.Stop(wait: false);
            reposition = true;
        }
        switch (msg)
        {
            case 0x0312 when wParam == 1: Toggle(); handled = true; break;
            case 0x007e: // WM_DISPLAYCHANGE
                if (drag != null) FinishDrag(false, repositioning: true);
                reposition = true;
                break;
            case 0x001a: // WM_SETTINGCHANGE
            case 0x8154 when wParam == 1: // ABN_POSCHANGED
                reposition = true;
                break;
            case 0x00fe: touch.Forget(lParam); break;
            case 0x00ff:
                if (touch.Input(lParam) is bool open)
                {
                    if (open && (!shown || hovering)) Open();
                    else if (!open && !Busy()) Close();
                }
                break;
        }
        return 0;
    }

    private Screen SelectScreen()
    {
        var id = prefs.Display == "pointer" && (Pinned || Compact) && prefs.Locked.Length > 0
            ? prefs.Locked : prefs.Display;
        if (id == "pointer") return Screen.FromPoint(CursorPos.Position);
        return Screen.AllScreens.FirstOrDefault(s => s.DeviceName == id) ?? Screen.PrimaryScreen!;
    }

    private (Box Work, double Scale) Measure(Screen s)
    {
        var h = MonitorFromPoint(s.Bounds.Location, 2);
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        var area = GetMonitorInfoW(h, ref info) ? info.Work.Rect : s.WorkingArea;
        var dpi = GetDpiForMonitor(h, 0, out uint x, out _) == 0 && x > 0 ? x / 96d : 1;
        return (room.Usable(s.Bounds, area), dpi);
    }

    internal static Box Drawer(Box area, double scale, string side, bool mini, bool pin,
        double width, double height, double position, double minimumWidth = 160)
    {
        int P(double dip) => (int)Math.Round(dip * scale);
        bool horizontal = side is "top" or "bottom";
        int gap = P(4), inset = P(8), offset = mini ? P(50) : 0;
        int available = Math.Max(1, area.Width - (horizontal ? 2 * inset : 2 * gap + offset));
        int widthLimit = !horizontal && pin && !mini ? Math.Min(available, Math.Max(P(minimumWidth), available - P(220))) : available;
        int w = Math.Min(Math.Max(P(minimumWidth), P(width)), widthLimit);
        if (horizontal)
        {
            int free = Math.Max(1, area.Height - 2 * gap - offset);
            int h = Math.Min(Math.Max(P(300), P(height)), Math.Min(free, Math.Max(P(300), free - P(60))));
            int x = area.Left + inset + (int)Math.Round((area.Width - 2 * inset - w) * Math.Clamp(position, 0, 1));
            return new(x, side == "top" ? area.Top + gap + offset : area.Bottom - gap - offset - h, w, h);
        }
        return new(side == "left" ? area.Left + gap + offset : area.Right - gap - offset - w,
            area.Top + inset, w, Math.Max(1, area.Height - 2 * inset));
    }

    private Box DrawerFor(Screen s, string side, double? position = null)
    {
        var (area, dpi) = Measure(s);
        return Drawer(area, dpi, side, Compact, Pinned,
            prefs.Widths.GetValueOrDefault(s.DeviceName, 245),
            prefs.Heights.GetValueOrDefault(s.DeviceName, area.Height * .85 / dpi),
            position ?? prefs.Positions.GetValueOrDefault(PositionKey(side, s), .5), MinimumWidth);
    }

    private static void Align(Window panel, Box rect, double dpi)
    {
        panel.Width = rect.Width / dpi;
        panel.Height = rect.Height / dpi;
        var helper = new WindowInteropHelper(panel);
        DockRoom.SetWindowPos(helper.EnsureHandle(), 0, rect.X, rect.Y, rect.Width, rect.Height, 0x14);
    }

    private void Place(Screen target)
    {
        var oldSide = Side;
        bool leftDisplay = screen.DeviceName != target.DeviceName;
        Side = prefs.Sides.GetValueOrDefault(Key(target), "left");
        if (!Sides.Contains(Side)) Side = "left";
        if (oldSide != Side || leftDisplay || !Pinned) room.Stop(wait: false);
        screen = target;
        if (Pinned && !CanPin) { prefs.Pinned = false; Save(); }
        (work, scale) = Measure(screen);
        frame = DrawerFor(screen, Side);
        Align(window, frame, scale);
        int thick = Px(Compact ? 46 : 12), length = Px(Compact ? 176 : 64), gap = Compact ? Px(4) : 0;
        if (CanPin)
            edge = new(Side == "left" ? work.Left + gap : work.Right - gap - thick,
                Compact ? work.Top + Px(8) : work.Top + (work.Height - length) / 2, thick, length);
        else
            edge = new(Math.Clamp(frame.Left + (frame.Width - length) / 2, work.Left, Math.Max(work.Left, work.Right - length)),
                Side == "top" ? work.Top + gap : work.Bottom - gap - thick, length, thick);
        if (oldSide != Side || grip.Content == null || gripCompact != Compact) BuildHandle();
        Align(grip, edge, scale);
        if (Integrate && Pinned && drag == null)
        {
            int width = (Compact ? edge.Width : frame.Width) + Px(8);
            var strip = new Box(Side == "left" ? work.Left : work.Right - width, work.Top, width, work.Height);
            room.Reserve(Compact ? new WindowInteropHelper(grip).Handle : hwnd, screen.Bounds, strip, Side == "left");
            lastArrange = 0;
        }
        if (oldSide != Side || leftDisplay)
        {
            marks?.InvalidateVisual();
            Changed?.Invoke();
        }
    }

    private void Tick(object? sender, EventArgs e)
    {
        if (disposed || drag != null) return;
        long now = Environment.TickCount64;
        var p = CursorPos.Position;
        if (reposition || now - lastCheck >= (!shown && !Compact && prefs.Display == "pointer" ? 200 : 600))
        {
            lastCheck = now;
            var target = !shown || reposition ? SelectScreen() : screen;
            if (reposition || target.DeviceName != screen.DeviceName || Measure(target) != (work, scale))
                Place(target);
            reposition = false;
        }
        bool pressed = GetAsyncKeyState(1) < 0;
        if (Integrate && Pinned) room.TrackDrag(pressed);
        if (Integrate && Pinned && now - lastArrange >= 500 && !pressed)
        {
            lastArrange = now;
            var occupied = Compact ? edge : frame;
            room.Arrange(screen.Bounds, work, Side == "left" ? occupied.Right + Px(4) : occupied.Left - Px(4), Side == "left");
        }
        if (!shown && grip.IsVisible && (Compact || prefs.Hover))
        {
            if (!edge.Contains(p)) { waitingForExit = false; entered = 0; }
            else if (!waitingForExit && !pressed)
            {
                if (entered == 0) entered = now;
                else if (now - entered >= (Compact ? 120 : 160)) Show(false);
            }
        }
        if (shown && (hovering || Compact))
        {
            if (Box.Inflate(frame, Px(4), Px(4)).Contains(p) || (Compact && edge.Contains(p)) ||
                pressed || Busy() || PreviewOpen?.Invoke() == true) lastInside = now;
            else if (now - lastInside >= (Compact ? 300 : 500)) Close();
        }
    }

    private void ShowHandle()
    {
        waitingForExit = edge.Contains(CursorPos.Position);
        entered = 0;
        if (!grip.IsVisible) grip.Show();
        Align(grip, edge, scale);
    }

    private void Animate(bool opening)
    {
        int token = ++generation;
        void Finish()
        {
            if (disposed || token != generation || opening) return;
            window.Hide();
            ShowHandle();
        }
        if (SystemParameters.ClientAreaAnimation && window.Content is FrameworkElement surface)
        {
            bool alongX = CanPin;
            double offset = (alongX ? frame.Width : frame.Height) / scale * (Side is "left" or "top" ? -1 : 1);
            var shift = new TranslateTransform();
            surface.RenderTransform = shift;
            var duration = TimeSpan.FromMilliseconds(220);
            var animation = new DoubleAnimation(opening ? offset : 0, opening ? 0 : offset, duration)
            { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } };
            animation.Completed += (_, _) => Finish();
            shift.BeginAnimation(alongX ? TranslateTransform.XProperty : TranslateTransform.YProperty, animation);
            window.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(opening ? .1 : 1, opening ? 1 : .1, duration));
        }
        else
        {
            window.BeginAnimation(UIElement.OpacityProperty, null);
            if (window.Content is FrameworkElement content) content.RenderTransform = Transform.Identity;
            Finish();
        }
    }

    private void Show(bool focus)
    {
        if (disposed) return;
        bool opening = !shown;
        shown = true;
        hovering = !focus && !Pinned;
        lastInside = Environment.TickCount64;
        if (!Compact) grip.Hide();
        Place(focus ? SelectScreen() : screen);
        if (Compact && !grip.IsVisible) ShowHandle();
        if (!window.IsVisible) window.Show();
        Align(window, frame, scale);
        if (opening) Animate(true);
        if (focus) window.Activate();
    }

    public void Open() => Show(true);
    public void Toggle() { if (shown && (!Pinned || Compact)) Close(); else Open(); }
    public void ToggleFromTray()
    {
        // Clicking the notification area may deactivate the drawer on mouse down
        // before NotifyIcon delivers the click on mouse up. Avoid reopening it.
        if (!shown && Environment.TickCount64 - deactivatedAt < 500) { deactivatedAt = -1000; return; }
        Toggle();
    }

    public void Close()
    {
        if (!shown || (Pinned && !Compact) || drag != null || disposed) return;
        shown = hovering = false;
        DismissPreview?.Invoke();
        Animate(false);
    }

    public void TogglePin()
    {
        if (!CanPin) return;
        prefs.Pinned = !Pinned;
        prefs.Locked = Pinned || Compact ? screen.DeviceName : "";
        hovering = false;
        Save();
        Place(screen);
        if (Pinned && !shown && !Compact) Show(false);
        Changed?.Invoke();
    }

    public void Expand()
    {
        prefs.Compact = false;
        if (!Pinned) prefs.Locked = "";
        Save();
        Open();
        Changed?.Invoke();
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        tick.Stop();
        room.Stop();
        if (hwnd != 0)
        {
            UnregisterHotKey(hwnd, 1);
            if (touch.Enabled) touch.Set(0);
            HwndSource.FromHwnd(hwnd)?.RemoveHook(Message);
        }
        landing?.Close();
        grip.Close();
    }
}
