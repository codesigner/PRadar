using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;

namespace PRadar;

public record Source(string Id, string Host, string Login, JsonElement? Snapshot, string Error);
public record Notice(string Id, string Title, string Body, string StableId, string[] Members);

sealed class Options
{
    public int Interval { get; set; } = 60;
    public bool Hover { get; set; } = true;
    public bool Avatars { get; set; } = true;
    public bool Weekdays { get; set; }
    public bool WorkHours { get; set; }
    public int From { get; set; } = 9;
    public int Until { get; set; } = 18;
    public DateTime Pause { get; set; }
    public bool Alerts { get; set; } = true;
    public bool Automatic { get; set; } = true;
    public string Skip { get; set; } = "";
    public string Update { get; set; } = "";
    public string ReleaseNotes { get; set; } = "";
    public DateTime NextCheck { get; set; }

    public bool Quiet(DateTime now)
    {
        if (now < Pause || Weekdays && now.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday) return true;
        if (!WorkHours) return false;
        return From < Until ? now.Hour < From || now.Hour >= Until : now.Hour < From && now.Hour >= Until;
    }
}

static class Ui
{
    public static bool Demo { get; private set; }
    public static bool Test { get; private set; }
    public static bool Dark { get; private set; }
    public static bool Zh { get; private set; }
    public static bool Busy { get; set; }
    public static bool Hover => Prefs.Hover;
    public static bool Avatars => Prefs.Avatars;
    public static string Data { get; private set; } = "";
    public static Options Prefs { get; private set; } = new();
    static readonly Dictionary<string,string> Labels = new();
    public static string T(string key) => Labels.GetValueOrDefault(key, key);
    public static Brush Surface => Dark ? ColorBrush(36,36,39) : ColorBrush(241,241,243);
    public static Brush Ink => Dark ? Brushes.WhiteSmoke : ColorBrush(32,32,35);
    public static Brush Dim => Dark ? Brushes.Silver : Brushes.DimGray;
    public static Brush Line => ColorBrush(0,0,0,Dark ? (byte)70 : (byte)24);
    public static Brush ColorBrush(byte r,byte g,byte b,byte a=255) => new SolidColorBrush(Color.FromArgb(a,r,g,b));
    public static JsonElement? DemoPreview => !Demo ? null : JsonSerializer.SerializeToElement(new {
        summary = Zh ? "断网后，编辑器会把草稿保存在本机。恢复连接后，将最新的版本发出。\n\n新增了两项测试，覆盖断网和重新打开应用的情况。" :
          "When offline, the editor saves a draft locally. After reconnecting, it sends the latest version.\n\nTwo new tests cover network loss and reopening the app.",
        approvals=2, changes=0, ci="success"
    });

    public static void Init(string[] args)
    {
        Test = Array.Exists(args,a=>a=="--smoke-test");
        Demo = Test || Array.Exists(args,a=>a=="--demo");
        Data = Demo ? Directory.CreateTempSubdirectory("PRadar-").FullName :
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"PRadar");
        Directory.CreateDirectory(Data);
        Prefs = Read<Options>("settings.json") ?? new();
        if (Prefs.Interval is not (30 or 60 or 180 or 300)) Prefs.Interval=60;
        var lang = CultureInfo.CurrentUICulture.Name;
        foreach (var arg in args)
            if (arg is "--zh-Hans" or "--zh-Hant" or "--en") lang=arg[2..];
        Zh = lang.StartsWith("zh",StringComparison.OrdinalIgnoreCase);
        Dark = Array.Exists(args,a=>a=="--dark") || !Array.Exists(args,a=>a=="--light") &&
            Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize","AppsUseLightTheme",1) is 0;
        if (!Zh) return;
        var table = lang is "zh-TW" or "zh-HK" or "zh-MO" or "zh-Hant" ? "zh-Hant" : "zh-Hans";
        foreach (var line in File.ReadLines(Path.Combine(AppContext.BaseDirectory,"Resources",table+".lproj","Localizable.strings")))
        {
            var parts=line.TrimEnd(';').Split(" = ",2);
            if (parts.Length==2 && parts[0].StartsWith('"'))
                Labels[JsonSerializer.Deserialize<string>(parts[0])!] = JsonSerializer.Deserialize<string>(parts[1])!;
        }
    }

    public static TItem? Read<TItem>(string name) where TItem:class
    {
        try { return JsonSerializer.Deserialize<TItem>(File.ReadAllText(Path.Combine(Data,name))); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return null; }
    }
    public static void Save(string name, object model)
    {
        var path=Path.Combine(Data,name);
        File.WriteAllText(path+".tmp",JsonSerializer.Serialize(model));
        File.Move(path+".tmp",path,true);
    }
    public static void SavePrefs() => Save("settings.json",Prefs);
}
