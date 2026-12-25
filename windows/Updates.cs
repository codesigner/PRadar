using System;
using System.Diagnostics;
using System.Linq;
using System.Net.Http;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using static PRadar.Ui;

namespace PRadar;

partial class Shell
{
    const string Project="https://github.com/codesigner/PRadar";
    static string VersionName=>typeof(Shell).Assembly.GetName().Version!.ToString(3);
    static readonly HttpClient client=new(new HttpClientHandler { AllowAutoRedirect=false, UseCookies=false })
        { Timeout=TimeSpan.FromSeconds(15), MaxResponseContentBufferSize=2_000_000 };
    bool checking;
    string message="";
    Action? updateAbout;

    static string Download(string tag) => tag.StartsWith('v') && Version.TryParse(tag[1..],out var v)
        && v.Build>=0 && v.Revision==-1 && tag=="v"+v.ToString(3)
        ? $"{Project}/releases/download/{tag}/PRadar-{v}-win-x64-Setup.exe" : Project+"/releases";

    static string Notes(JsonElement release)
    {
        if(!release.TryGetProperty("body",out var body) || body.ValueKind!=JsonValueKind.String)return "";
        var text=body.GetString()!.Trim();
        if(text.Length<=850)return text;
        return text[..(char.IsHighSurrogate(text[849])?849:850)]+"…";
    }

    static string Release(JsonElement release)
    {
        var tag=release.GetProperty("tag_name").GetString();
        if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean() ||
            tag is not {Length:>1} || tag[0]!='v' || !Version.TryParse(tag[1..],out var v) ||
            v.Build<0 || v.Revision!=-1 || "v"+v.ToString(3)!=tag) throw new FormatException();
        return v>Version.Parse(VersionName) && release.GetProperty("assets").EnumerateArray().Any(
            a=>a.GetProperty("name").GetString()==$"PRadar-{v}-win-x64-Setup.exe") ? tag : "";
    }
    async Task CheckUpdates(bool manual)
    {
        if(checking || Demo) return;
        checking=true;
        message="…";
        updateAbout?.Invoke();
        try
        {
            using var req=new HttpRequestMessage(HttpMethod.Get,"https://api.github.com/repos/codesigner/PRadar/releases/latest");
            req.Headers.UserAgent.ParseAdd("PRadar/"+VersionName);
            using var result=await client.SendAsync(req);
            result.EnsureSuccessStatusCode();
            var release=JsonSerializer.Deserialize<JsonElement>(await result.Content.ReadAsByteArrayAsync());
            var tag=Release(release);
            Prefs.Update=manual || tag!=Prefs.Skip ? tag : "";
            Prefs.ReleaseNotes=Prefs.Update!=""?Notes(release):"";
            message=tag!=""?"":T("Up to date");
        }
        catch(Exception e) when (e is not OutOfMemoryException) { message=T("Could not check for updates"); }
        finally
        {
            checking=false;
            if(!quitting){
                Prefs.NextCheck=DateTime.UtcNow.AddDays(1);
                SavePrefs();
                updateAbout?.Invoke();
                Update();
            }
        }
    }

    static void Launch(string url)
    {
        try { Process.Start(new ProcessStartInfo(url){UseShellExecute=true}); }
        catch(System.ComponentModel.Win32Exception e) { MessageBox.Show(e.Message,"PRadar"); }
    }
}
