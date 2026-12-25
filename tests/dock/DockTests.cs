using System;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Rectangle = System.Drawing.Rectangle;
using Screen = System.Windows.Forms.Screen;

namespace PRadar;

// Exercise the real cross-process Win32 path without changing the taskbar
// work area or including any other window in the simulated display.
internal static class DockTests
{
    private delegate bool Enumerator(nint hwnd, nint unused);
    [DllImport("user32")] private static extern bool EnumWindows(Enumerator callback, nint unused);
    [DllImport("user32")] private static extern bool GetWindowRect(nint handle, out DockRoom.NativeRect rect);
    [DllImport("user32")] private static extern bool PostMessageW(nint hwnd, uint msg, nint wParam, nint lParam);

    private static readonly Rectangle Area = new(-24576, -20200, 1000, 1000);

    private static void Assert(bool condition, string test)
    {
        if (!condition) throw new InvalidOperationException("Window placement check: " + test);
    }

    private static void Child()
    {
        var app = new Application();
        var window = new Window
        {
            WindowStartupLocation = WindowStartupLocation.Manual,
            Left = -15000, Top = -10000, Width = 400, Height = 300,
            Title = "PRadar test fixture", ShowActivated = false
        };
        window.Loaded += (_, _) => Console.WriteLine(new WindowInteropHelper(window).Handle);
        // Always exit even if the parent is interrupted.
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(10) };
        timer.Tick += (_, _) => app.Shutdown();
        timer.Start();
        app.Run(window);
    }

    [STAThread]
    private static void Main(string[] args)
    {
        if (args.Contains("--fixture")) { Child(); return; }
        Assert(!Screen.AllScreens.Any(s => s.Bounds.IntersectsWith(Area)), "test area overlaps physical screen");
        var start = new ProcessStartInfo(Environment.ProcessPath!, "--fixture")
        {
            UseShellExecute = false, RedirectStandardOutput = true, CreateNoWindow = true
        };
        using var process = Process.Start(start)!;
        nint child = (nint)long.Parse(process.StandardOutput.ReadLine()!);
        var room = new DockRoom();
        Rectangle Current()
        {
            Assert(GetWindowRect(child, out var bounds), "read fixture bounds");
            return bounds.Rect;
        }
        void Arrange(int boundary, bool left)
        {
            Assert(EnumWindows((h, _) => h == child || !GetWindowRect(h, out var bounds) ||
                !bounds.Rect.IntersectsWith(Area), 0), "test area must be empty except for fixture");
            room.Arrange(Area, Area, boundary, left);
            room.WaitForPlacement();
        }
        try
        {
            DockRoom.SetWindowPos(child, 0, Area.Left + 10, Area.Top + 40, 800, 600, 0x14);
            Thread.Sleep(200);
            var original = Current();
            Assert(Area.Contains(original), "test window initialization");
            Arrange(Area.Left + 250, true);
            Assert(Current().Left == Area.Left + 250 && Current().Right == Area.Right, "left adjustment");
            Arrange(Area.Left + 54, true);
            Assert(Current().Left == Area.Left + 54 && Current().Width == original.Width, "compact rail restores width");
            Arrange(Area.Left + 250, true);
            Assert(Current().Left == Area.Left + 250 && Current().Right == Area.Right, "expand pinned rail");
            room.Stop();
            Assert(Current() == original, "restore original position and size");
            Arrange(Area.Right - 400, false);
            Assert(Current().Right == Area.Right - 400, "right adjustment");
            DockRoom.SetWindowPos(child, 0, Area.Left + 100, Area.Top + 100, 700, 500, 0x14);
            var manual = Current();
            Arrange(Area.Right - 400, false);
            room.Stop();
            Assert(Current() == manual, "preserve manual changes");
            Console.WriteLine("Cross-process window placement checks passed.");
        }
        finally
        {
            room.Stop();
            PostMessageW(child, 0x10, 0, 0); // WM_CLOSE
            process.WaitForExit(2000);
        }
    }
}
