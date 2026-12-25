using Microsoft.Toolkit.Uwp.Notifications;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Windows;
using static PRadar.Ui;

namespace PRadar;

// One toast per PR for invitations, one per mention. A toast can only mutate the
// exact set of invitations which was shown, including on a cold launch.
sealed class Alerts : IDisposable
{
    internal sealed class History
    {
        public HashSet<string> Seen {get;set;}=new();
        public Dictionary<string,string> Posted {get;set;}=new();
    }
    const string StateFile="toast-history.json";
    readonly Inbox inbox;
    readonly Dictionary<string,History> histories;
    readonly List<(string token,string action)> delayed=new();
    bool registered, waking;
    public bool Available => registered;
    public event Action? Present;
    public event Action? Fresh;

    public Alerts(Inbox model)
    {
        inbox=model;
        histories=Read<Dictionary<string,History>>(StateFile)??new();
        if(Demo)return;
        try { ToastNotificationManagerCompat.OnActivated+=Activated; registered=true; }
        catch(Exception e) when(e is not OutOfMemoryException) { return; }
        // Early local builds did not store member identities. Quietly rebuild its legacy toasts.
        if(Read<Dictionary<string,HashSet<string>>>("notifications.json") is {} legacy)
        {
            foreach(var tags in legacy.Values)
                foreach(var tag in tags) Remove(tag);
            try { File.Delete(Path.Combine(Data,"notifications.json")); }
            catch(Exception e) when(e is IOException or UnauthorizedAccessException) { }
        }
        inbox.ReminderDue+=Wake;
    }

    void Wake()=>waking=true;
    static string Hash(string value)=>Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    internal static string Tag(Notice item)=>Hash(item.StableId)[..16];
    internal static string Token(Notice item)=>Hash(JsonSerializer.Serialize(new {item.Id,item.Members}));
    static string Signature(Notice item)=>Hash(Token(item)+"\n"+item.Title+"\n"+item.Body);

    void Activated(ToastNotificationActivatedEventArgsCompat e)
    {
        Application.Current?.Dispatcher.InvokeAsync(()=>{
            if(!registered)return;
            var args=ToastArguments.Parse(e.Argument);
            if(!args.Contains("id")) { Present?.Invoke(); return; }
            delayed.Add((args["id"],args.Contains("action")?args["action"]:"open"));
            Dispatch();
        });
    }
    void Dispatch()
    {
        if(Busy || delayed.Count==0)return;
        var actions=delayed.ToArray();
        delayed.Clear();
        foreach(var pair in actions)
        {
            if(inbox.Pending.FirstOrDefault(n=>Token(n)==pair.token) is not {} item)
            { Present?.Invoke();continue; }
            switch(pair.action)
            {
                case "open": inbox.Open(item.Id); break;
                case "later": inbox.Snooze(item.Id); break;
                case "done": inbox.Done(item.Id); break;
            }
        }
    }

    static void Remove(string tag)
    {
        try { ToastNotificationManagerCompat.History.Remove(tag,"inbox"); }
        catch(Exception e) when(e is not OutOfMemoryException) { }
    }

    internal static ToastContentBuilder Build(Notice item) => new ToastContentBuilder()
        .AddArgument("id",Token(item)).AddText(item.Title).AddText(item.Body)
        .AddButton(new ToastButton().SetContent(T("Open PR")).AddArgument("action","open"))
        .AddButton(new ToastButton().SetContent(T("In 1 hour")).AddArgument("action","later"))
        .AddButton(new ToastButton().SetContent(T("Mark done")).AddArgument("action","done"));

    internal static HashSet<string> EventKeys(Source source)
    {
        var keys=new HashSet<string>();
        if(source.Snapshot is {} data && data.TryGetProperty("items",out var items) && items.ValueKind==JsonValueKind.Array)
            foreach(var item in items.EnumerateArray())
                if(item.ValueKind==JsonValueKind.Object && item.TryGetProperty("id",out var id) && id.ValueKind==JsonValueKind.String)
                    keys.Add(Hash(source.Id+"/"+id.GetString()));
        return keys;
    }

    // Keep all known event IDs, even for muted, completed and snoozed rows.
    // Reopening a row or unmuting a repository must not announce it as new.
    internal static Notice? Newest(History? previous,IEnumerable<Notice> items) =>
        previous==null?null:items.FirstOrDefault(item=>item.Members.Any(id=>!previous.Seen.Contains(Hash(id))));

    public void Reconcile(IReadOnlyList<Source> sources)
    {
        if(Demo)return;
        bool changed=false, quiet=Prefs.Quiet(DateTime.Now), reminder=waking;
        waking=false;
        foreach(var id in histories.Keys.Union(sources.Select(s=>s.Id)).ToArray())
        {
            var source=sources.FirstOrDefault(s=>s.Id==id);
            histories.TryGetValue(id,out var prev);
            if(source==null)
            {
                if(prev!=null && registered)foreach(var tag in prev.Posted.Keys)Remove(tag);
                changed|=histories.Remove(id);
                continue;
            }
            if(source.Snapshot is not {} snap || !snap.TryGetProperty("updated",out var t) || t.GetInt64()<=0)continue;
            var items=inbox.Pending.Where(n=>n.Id.StartsWith(id+"/",StringComparison.Ordinal)).ToArray();
            var fresh=Newest(prev,items);
            var next=new History { Seen=EventKeys(source) };
            if(fresh!=null && !quiet)Fresh?.Invoke();
            var old=prev?.Posted??new();
            var announce=fresh;
            if(reminder && items.FirstOrDefault(i=>!old.ContainsKey(Tag(i))) is {} due)
            {
                announce=due;
                reminder=false;
            }
            foreach(var item in items.Reverse())
            {
                string tag=Tag(item), signature=Signature(item);
                bool known=old.TryGetValue(tag,out var prior);
                bool alert=announce==item && !quiet;
                if(registered && Prefs.Alerts && !quiet && (prior!=signature || alert))
                {
                    try
                    {
                        Build(item).Show(toast=>{toast.Tag=tag;toast.Group="inbox";toast.SuppressPopup=!alert;});
                    }
                    catch(Exception ex) when(ex is not OutOfMemoryException)
                    {
                        if(known)next.Posted[tag]=prior!;
                        continue;
                    }
                }
                else if(registered && known && (prior!=signature || !Prefs.Alerts))Remove(tag);
                next.Posted[tag]=signature;
            }
            foreach(var tag in old.Keys.Except(next.Posted.Keys))if(registered)Remove(tag);
            if(prev!=null && prev.Seen.SetEquals(next.Seen) && old.Count==next.Posted.Count &&
                next.Posted.All(pair=>old.GetValueOrDefault(pair.Key)==pair.Value))continue;
            histories[id]=next;
            changed=true;
        }
        if(changed)
        {
            try { Save(StateFile,histories); }
            catch(Exception e) when(e is IOException or UnauthorizedAccessException) { }
        }
        Dispatch();
    }

    public void Dispose()
    {
        inbox.ReminderDue-=Wake;
        if(registered)ToastNotificationManagerCompat.OnActivated-=Activated;
        registered=false;
    }
}
