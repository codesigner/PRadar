using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;

namespace PRadar;

internal readonly record struct DockContact(uint Id, double X, double Y);

// Mirrors Swipe.swift. Only keep the two origins for the active gesture.
internal sealed class DockSwipe
{
    private readonly Dictionary<uint, DockContact> origins = new();
    private long start, last;
    private bool blocked, paired;

    public bool? Sample(IReadOnlyList<DockContact> fingers, long now)
    {
        if (fingers.Count == 0 || now - last > 1000)
        {
            origins.Clear();
            blocked = paired = false;
        }
        last = now;
        if (blocked || fingers.Count == 0) return null;
        if (fingers.Count > 2 || fingers.Any(f => f.X is < 0 or > 1 || f.Y is < 0 or > 1))
        {
            blocked = true;
            return null;
        }
        if (origins.Count == 0) start = now;
        foreach (var f in fingers) origins.TryAdd(f.Id, f);
        if (origins.Count > 2 || now - start > 750 ||
            (paired && fingers.Count != 2) || (!paired && now - start > 200))
        {
            blocked = true;
            return null;
        }
        if (fingers.Count != 2 || origins.Count != 2 || fingers[0].Id == fingers[1].Id) return null;
        paired = true;
        var a = origins[fingers[0].Id];
        var b = origins[fingers[1].Id];
        double dx = fingers[0].X - a.X, du = fingers[1].X - b.X;
        double vertical = Math.Max(Math.Abs(fingers[0].Y - a.Y), Math.Abs(fingers[1].Y - b.Y));
        if (vertical > 0.14) { blocked = true; return null; }
        if (Math.Min(a.X, b.X) <= 0.055 && Math.Max(a.X, b.X) <= 0.19 &&
            Math.Min(dx, du) > Math.Max(0.085, vertical))
        {
            blocked = true;
            return true;
        }
        if (-Math.Max(dx, du) > Math.Max(0.11, vertical))
        {
            blocked = true;
            return false;
        }
        return null;
    }
}

// Subscribe only to touchpad digitizers (usage page 13, usage 5).
// Use the device's HID descriptor, not manufacturer-specific packet offsets.
// Both parallel and hybrid Precision Touchpad reports are supported.
internal sealed class DockTouchpad
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Device
    {
        public ushort Page, Usage;
        public uint Flags;
        public nint Target;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawDevice
    {
        public nint Handle;
        public uint Type;
    }

    [StructLayout(LayoutKind.Explicit, Size = 72)]
    private struct ValueCaps
    {
        [FieldOffset(0)] public ushort Page;
        [FieldOffset(6)] public ushort Link;
        [FieldOffset(8)] public ushort LinkUsage;
        [FieldOffset(10)] public ushort LinkPage;
        [FieldOffset(12)] public byte Range;
        [FieldOffset(40)] public int Min;
        [FieldOffset(44)] public int Max;
        [FieldOffset(56)] public ushort Usage;
        [FieldOffset(58)] public ushort UsageMax;
        public bool Axis(ushort usage) => Page == 1 && Min < Max &&
            (Usage == usage || (Range != 0 && usage >= Usage && usage <= UsageMax));
        public double Normalize(uint v) => (v - (double)Min) / (Max - (double)Min);
    }

    [DllImport("user32")] private static extern bool RegisterRawInputDevices(ref Device d, uint count, uint size);
    [DllImport("user32")] private static extern uint GetRawInputDeviceList([Out] RawDevice[]? devices, ref uint count, uint size);
    [DllImport("user32")] private static extern uint GetRawInputData(nint input, uint command, [Out] byte[]? data, ref uint size, uint header);
    [DllImport("user32")] private static extern uint GetRawInputDeviceInfoW(nint device, uint command, [Out] byte[]? data, ref uint size);
    [DllImport("hid")] private static extern int HidP_GetCaps(byte[] pre, [Out] ushort[] caps);
    [DllImport("hid")] private static extern int HidP_GetValueCaps(int type, [Out] ValueCaps[] caps, ref ushort count, byte[] pre);
    [DllImport("hid")] private static extern int HidP_GetUsageValue(int type, ushort page, ushort link, ushort usage, out uint value, byte[] pre, byte[] report, uint size);
    [DllImport("hid")] private static extern int HidP_GetUsages(int type, ushort page, ushort link, [Out] ushort[] usages, ref uint count, byte[] pre, byte[] report, uint size);

    private sealed class Pad
    {
        private readonly byte[] pre;
        private readonly DockSwipe swipe = new();
        private readonly List<(ushort Link, ValueCaps X, ValueCaps Y)> channels = new();
        private readonly List<DockContact> fingers = new();
        private readonly ushort[] usages = new ushort[32];
        private uint remaining;
        public bool Supported => channels.Count > 0;

        public Pad(byte[] descriptor, ValueCaps[] caps)
        {
            pre = descriptor;
            foreach (var group in caps.Where(c => c.LinkPage == 13 && c.LinkUsage == 34).GroupBy(c => c.Link))
            {
                var x = group.FirstOrDefault(c => c.Axis(48));
                var y = group.FirstOrDefault(c => c.Axis(49));
                if (x.Max > x.Min && y.Max > y.Min) channels.Add((group.Key, x, y));
            }
        }

        public bool? Read(byte[] report)
        {
            uint size = (uint)report.Length;
            bool Read(ushort page, ushort link, ushort usage, out uint v) =>
                HidP_GetUsageValue(0, page, link, usage, out v, pre, report, size) >= 0;
            if (!Read(13, 0, 0x54, out uint count) || count > 32) return null;
            if (count > 0)
            {
                fingers.Clear();
                remaining = count;
            }
            foreach (var channel in channels)
            {
                if (remaining == 0) break;
                remaining--;
                uint n = (uint)usages.Length;
                if (HidP_GetUsages(0, 13, channel.Link, usages, ref n, pre, report, size) < 0 || n > usages.Length ||
                    Array.IndexOf(usages, (ushort)0x42, 0, (int)n) < 0) continue; // tip switch
                if (Read(13, channel.Link, 0x51, out uint id) &&
                    Read(1, channel.Link, 48, out uint x) && Read(1, channel.Link, 49, out uint y))
                    fingers.Add(new(id, channel.X.Normalize(x), channel.Y.Normalize(y)));
            }
            if (remaining != 0) return null;
            var action = swipe.Sample(fingers, Environment.TickCount64);
            fingers.Clear();
            return action;
        }
    }

    private static Pad? Identify(nint device)
    {
        uint size = 0;
        if (GetRawInputDeviceInfoW(device, 0x20000005, null, ref size) != 0 || size is 0 or > 1048576) return null;
        var descriptor = new byte[size];
        if (GetRawInputDeviceInfoW(device, 0x20000005, descriptor, ref size) != descriptor.Length) return null;
        var caps = new ushort[32];
        if (HidP_GetCaps(descriptor, caps) < 0 || caps[0] != 5 || caps[1] != 13) return null;
        ushort count = caps[24];
        if (count is 0 or > 1024) return null;
        var values = new ValueCaps[count];
        if (HidP_GetValueCaps(0, values, ref count, descriptor) < 0) return null;
        return new Pad(descriptor, values);
    }

    private readonly Dictionary<nint, Pad?> pads = new();
    public bool Enabled { get; private set; }

    public bool Available()
    {
        if (!Enabled) return false;
        if (pads.Values.Any(p => p?.Supported == true)) return true;
        uint count = 0, size = (uint)Marshal.SizeOf<RawDevice>();
        if (GetRawInputDeviceList(null, ref count, size) != 0 || count is 0 or > 4096) return false;
        var devices = new RawDevice[count];
        uint n = GetRawInputDeviceList(devices, ref count, size);
        if (n > devices.Length) return false;
        for (int i = 0; i < n; i++)
        {
            var d = devices[i];
            if (d.Type != 2) continue;
            // RID_DEVICE_INFO_HID. Filter digitizers before loading any descriptor.
            var info = new byte[32];
            uint length = 32;
            BitConverter.TryWriteBytes(info, length);
            if (GetRawInputDeviceInfoW(d.Handle, 0x2000000b, info, ref length) != info.Length ||
                BitConverter.ToUInt16(info, 20) != 13 || BitConverter.ToUInt16(info, 22) != 5) continue;
            if (Identify(d.Handle) is { Supported: true } pad)
            {
                pads[d.Handle] = pad;
                return true;
            }
        }
        return false;
    }

    public bool Set(nint target)
    {
        pads.Clear();
        var d = new Device { Page = 13, Usage = 5, Target = target, Flags = target == 0 ? 1u : 0x2100u };
        Enabled = RegisterRawInputDevices(ref d, 1, (uint)Marshal.SizeOf<Device>()) && target != 0;
        return Enabled;
    }

    public void Forget(nint device) => pads.Remove(device);

    public bool? Input(nint input)
    {
        if (!Enabled) return null;
        uint size = 0, header = (uint)(8 + 2 * IntPtr.Size);
        if (GetRawInputData(input, 0x10000003, null, ref size, header) != 0 || size < header + 8 || size > 65536) return null;
        var data = new byte[size];
        if (GetRawInputData(input, 0x10000003, data, ref size, header) != data.Length || BitConverter.ToUInt32(data) != 2) return null;
        var device = IntPtr.Size == 8 ? (nint)BitConverter.ToInt64(data, 8) : BitConverter.ToInt32(data, 8);
        if (!pads.TryGetValue(device, out var pad)) pads[device] = pad = Identify(device);
        if (pad == null) return null;
        int len = BitConverter.ToInt32(data, (int)header), n = BitConverter.ToInt32(data, (int)header + 4);
        int offset = (int)header + 8;
        if (len <= 0 || n <= 0 || n > (data.Length - offset) / len) return null;
        var report = new byte[len];
        bool? first = null;
        for (int i = 0; i < n; i++, offset += len)
        {
            Buffer.BlockCopy(data, offset, report, 0, len);
            // Later reports in the same WM_INPUT packet may release both
            // fingers. The next gesture must not inherit a blocked stroke.
            if (pad.Read(report) is bool action) first ??= action;
        }
        return first;
    }
}
