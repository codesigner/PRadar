using System;
using System.Drawing;

namespace PRadar;

// Runs in --smoke-test without registering input, reserving any part of
// the real desktop, or changing any other application's window placement.
internal static class DockChecks
{
    public static void Run()
    {
        static void Assert(bool condition, string test)
        {
            if (!condition) throw new InvalidOperationException("Dock check: " + test);
        }

        var screen = new Rectangle(-1920, 0, 1920, 1080);
        Rectangle Drawer(string side, bool mini = false, double position = .5) =>
            Dock.Drawer(screen, 1, side, mini, false, 245, 900, position);
        Assert(Drawer("left") == new Rectangle(-1916, 8, 245, 1064), "negative screen origin");
        Assert(Drawer("right", true).Right == -54, "rail clearance");
        Assert(Drawer("top", false, 2).Right == -8, "right clamping");
        Assert(Drawer("bottom", true, -1) == new Rectangle(-1912, 126, 245, 900), "bottom rail");
        Assert(Dock.Drawer(screen, 1.5, "right", false, true, 1500, 0, 0).Left == -1584, "pin leaves space");
        Assert(Dock.Drawer(screen, 1.5, "right", false, false, 160, 0, 0, 240).Width == 360, "account form width");
        Assert(Dock.Drawer(screen, 1.5, "top", false, false, 160, 400, 0, 240).Width == 360, "horizontal account form");
        var small = new Rectangle(0, 0, 300, 345);
        Assert(small.Contains(Dock.Drawer(small, 1.5, "bottom", true, false, 245, 480, .5)), "small work area");
        var at = Dock.RelativeX(screen, 1.5, -563, 305);
        Assert(Dock.Drawer(screen, 1.5, "bottom", false, false, 305 / 1.5, 400, at).Left == -563, "resize preserves opposite edge");
        Assert(Dock.Nearest(screen, new(-900, 100), 1) == null, "cancel drag");
        Assert(Dock.Nearest(screen, new(-900, 100), 1.5) == "top", "high-DPI drop");
        Assert(Dock.Nearest(screen, new(-10, 1040), 1) == "right", "corner drop");

        Rectangle Fit(Rectangle frame, int boundary = -1660, bool left = true) =>
            DockRoom.Adjust(screen, screen, frame, boundary, left);
        Assert(Fit(new(-1920, 0, 1850, 900)) == new Rectangle(-1660, 0, 1660, 900), "fit to left");
        Assert(Fit(new(-800, 0, 800, 900), -300, false) == new Rectangle(-1100, 0, 800, 900), "fit to right");
        var spanning = new Rectangle(-400, 0, 1850, 900);
        Assert(Fit(spanning) == spanning, "leave other monitor alone");

        // Keep the same traces and outcomes as TestSwipe.swift.
        static bool? Swipe(double x, double y, double u, double v, double z = .5, long ms = 200)
        {
            var recognizer = new DockSwipe();
            recognizer.Sample([new(0, x, .5), new(1, y, .5)], 0);
            return recognizer.Sample([new(0, u, z), new(1, v, z)], ms);
        }
        Assert(Swipe(.02,.13,.21,.32) == true, "open");
        Assert(Swipe(.13,.02,.23,.12) == true, "reverse finger order");
        Assert(Swipe(.08,.16,.4,.48) == null, "not at edge");
        Assert(Swipe(.4,.5,.72,.82) == null, "middle swipe");
        Assert(Swipe(.01,.35,.21,.55) == null, "fingers too far apart");
        Assert(Swipe(.01,.12,.15,.26,.83) == null, "vertical drag");
        Assert(Swipe(.01,.12,.15,.26,.5,950) == null, "timeout");
        Assert(Swipe(.01,.12,.3,.14) == null, "pinch");
        Assert(Swipe(.6,.7,.43,.53) == false, "close");
        Assert(Swipe(-.01,.05,.21,.32) == null, "invalid device coordinate");

        var s = new DockSwipe();
        s.Sample([new(0,.01,.5)], 0);
        Assert(s.Sample([new(0,.41,.5)], 100) == null, "single finger");
        s.Sample([],200);
        s.Sample([new(0,.01,.5),new(1,.1,.5),new(2,.2,.5)],300);
        Assert(s.Sample([new(0,.25,.5),new(1,.35,.5)],400) == null, "third finger");
        s.Sample([],500);
        s.Sample([new(0,.02,.5)],600);
        s.Sample([new(0,.05,.5),new(1,.15,.5)],680);
        Assert(s.Sample([new(1,.3,.5),new(0,.2,.5)],800) == true, "track contact identity");
        Assert(s.Sample([new(0,.4,.5),new(1,.5,.5)],900) == null, "fire once");
        s.Sample([new(0,.02,.5),new(1,.11,.5)],2000);
        Assert(s.Sample([new(0,.12,.5),new(1,.21,.5)],2200) == true, "device wake without release");
        s.Sample([],2300);
        s.Sample([new(0,.02,.5)],2400);
        s.Sample([new(0,.05,.5),new(1,.15,.5)],2650);
        Assert(s.Sample([new(1,.3,.5),new(0,.2,.5)],2800) == null, "second contact too late");
    }
}
