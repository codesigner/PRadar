using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using static PRadar.Ui;

namespace PRadar;

internal sealed partial class Inbox : UserControl
{
    // The Python feed uses stable, language-independent identifiers for these events.
    const string Direct = "个人邀请", Team = "团队邀请", Repeat = "重新评审", Mention = "评论提及";
    static readonly string[] Kinds = [Direct, Team, Repeat, Mention];
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };
    static string KindName(string kind) => T(kind switch
    {
        Direct => "Direct request", Team => "Team request", Repeat => "Re-review", Mention => "Mention", _ => "All types"
    });
    static string Label(Source s) => $"@{s.Login} · {s.Host}";
    static string Platform(Source s) => s.Host == "github.com" ? "GitHub" : "Gitea";
    static long Now => DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    static DateTime Local(long time) => DateTimeOffset.FromUnixTimeSeconds(Math.Clamp(time, 0, 253402214400)).LocalDateTime;

    sealed class Info
    {
        public string? Avatar { get; set; }
        public long? Additions { get; set; }
        public long? Deletions { get; set; }
        public long? ChangedFiles { get; set; }
    }

    sealed class Item
    {
        public string Id { get; set; } = "";
        public string Repo { get; set; } = "";
        public string Title { get; set; } = "";
        public string Author { get; set; } = "";
        public string Actor { get; set; } = "";
        public string Target { get; set; } = "";
        public string Kind { get; set; } = "";
        public string State { get; set; } = "";
        public string Url { get; set; } = "";
        public int Number { get; set; }
        public long Time { get; set; }
        public long Updated { get; set; }
        public bool Answered { get; set; }
        public bool Personal { get; set; }
        public bool Reviewed { get; set; }
        public string[] Groups { get; set; } = [];
        public string? Excerpt { get; set; }
        public Info? Card { get; set; }

        internal Source Owner = null!;
        internal JsonElement Raw;
        internal bool Roster;
        internal string Project => Owner.Id + "/" + Repo;
        internal string Pr => Project + "#" + Number;
        internal Item[] Members = [];
        // The OS replaces a review toast for this PR, while activation still identifies
        // the newest individual event and the exact set of invitations on that card.
        internal Notice Notification()
        {
            string stableId = Kind == Mention ? Id : $"{Owner.Id}/review:{Repo}#{Number}";
            string[] members = Members.Select(m => m.Id).Order(StringComparer.Ordinal).ToArray();
            var lines = new List<string>
            {
                Title, $"{Relation} · {Platform(Owner)} · {Local(Time):g}", Label(Owner)
            };
            if (!string.IsNullOrEmpty(Excerpt)) lines.Add(Excerpt);
            if (!string.IsNullOrEmpty(Actor) && Actor != Author) lines.Add(T("Author") + " " + Author);
            if (State == "closed") lines.Add(T("Closed"));
            return new Notice(Id, $"{Caption} · {Repo} #{Number}", string.Join("\n", lines), stableId, members);
        }

        internal bool SameCard(Item prior) =>
            Id == prior.Id && Owner.Login == prior.Owner.Login && Owner.Host == prior.Owner.Host &&
            Members.Length == prior.Members.Length && JsonElement.DeepEquals(Raw, prior.Raw) &&
            Members.Zip(prior.Members).All(pair => JsonElement.DeepEquals(pair.First.Raw, pair.Second.Raw));
        internal string[] Types => Kinds.Where(k => Members.Any(m => m.Kind == k)).ToArray();
        internal string Caption => string.Join(" · ", Types.Select(KindName));
        internal string Relation => string.Join(" · ", Members.Select(m =>
            (string.IsNullOrEmpty(m.Actor) ? Author : m.Actor) + (string.IsNullOrEmpty(m.Target) ? "" : " → " + m.Target)));
        internal long Score(long now) => (Types.Contains(Mention) ? 0 : Types.Contains(Repeat) ? 2 :
            Types.Contains(Direct) ? 4 : 6) - Math.Max(0, now - Time) / 86400;

        internal Uri? Trusted(string? raw, bool avatar = false)
        {
            string host = avatar && Owner.Host == "github.com" ? "avatars.githubusercontent.com" : Owner.Host;
            return Uri.TryCreate(raw, UriKind.Absolute, out var uri) && uri.Scheme == "https" &&
                uri.UserInfo.Length == 0 && Uri.TryCreate("https://" + host, UriKind.Absolute, out var origin) &&
                uri.Authority.Equals(origin.Authority, StringComparison.OrdinalIgnoreCase) ? uri : null;
        }
    }

    sealed class History
    {
        public HashSet<string> Read { get; set; } = [];
        public HashSet<string> Done { get; set; } = [];
        public HashSet<string> Muted { get; set; } = [];
        public Dictionary<string, long> Until { get; set; } = [];
        public int Sort { get; set; }

        static string FileName => Path.Combine(Ui.Data, "inbox.json");

        internal static History Load()
        {
            try { return JsonSerializer.Deserialize<History>(File.ReadAllText(FileName)) ?? new(); }
            catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
        }

        internal void Save()
        {
            try
            {
                Directory.CreateDirectory(Ui.Data);
                File.WriteAllText(FileName + ".tmp", JsonSerializer.Serialize(this));
                File.Move(FileName + ".tmp", FileName, true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                MessageBox.Show(e.Message, "PRadar", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }
    }

    readonly Accounts accounts;
    readonly History history = History.Load();
    readonly List<Item> events = [], roster = [];
    HashSet<string> knownAccounts = [];
    List<Item> rows = [];
    enum Queue { Pending, Done, Snoozed, All }
    Queue tab;
    bool reviews;
    string? account, platform, repo, kind;
    public int Count => Pending.Count;
    public bool HasUnread => events.Any(Unread);
    public string Status => Count == 0 ? "idle" :
        events.Any(e => Active(e) && Unread(e) && e.Kind == Mention) ? "mention" :
        events.Any(e => Active(e) && Unread(e) && (e.Types.Contains(Direct) || e.Types.Contains(Repeat))) ? "direct" : "pending";
    public event Action? Changed;
    public event Action? ReminderDue;
    public event Action? RetryRequested;
    public IReadOnlyList<Notice> Pending { get; private set; } = [];

    bool Handled(Item e) => e.Answered || e.Members.All(m => history.Done.Contains(m.Id));
    bool Snoozed(Item e) => !Handled(e) && e.Members.All(m => history.Done.Contains(m.Id) || history.Until.ContainsKey(m.Id));
    bool Active(Item e) => !Handled(e) && !Snoozed(e) && !history.Muted.Contains(e.Project);
    bool Unread(Item e) => !Handled(e) && e.Members.Any(m => !history.Done.Contains(m.Id) && !history.Read.Contains(m.Id));
    bool Matches(Source s) => (account == null || account == s.Id) && (platform == null || platform == Platform(s));
    bool VisibleRow(Item e) => Matches(e.Owner) && (repo == null || repo == e.Repo) && !history.Muted.Contains(e.Project);

    Item[] ReadItems(Source source, bool review)
    {
        if (source.Snapshot is not { ValueKind: JsonValueKind.Object } value ||
            !value.TryGetProperty(review ? "roster" : "items", out var data) || data.ValueKind != JsonValueKind.Array)
            return [];
        List<Item> items = [];
        foreach (var entry in data.EnumerateArray())
        {
            try
            {
                if (entry.Deserialize<Item>(Json) is not { } item || item.Number <= 0 || string.IsNullOrEmpty(item.Repo)) continue;
                item.Owner = source;
                item.Raw = entry;
                item.Roster = review;
                item.Id = review ? item.Pr : source.Id + "/" + item.Id;
                if (review) item.Time = item.Updated;
                items.Add(item);
            }
            catch (JsonException) { /* Keep displaying the other PRs if one record is malformed. */ }
        }
        return items.ToArray();
    }

    public void Refresh()
    {
        var currentAccounts=accounts.Sources.Select(s=>s.Id).ToHashSet();
        var removed=knownAccounts.Except(currentAccounts).ToArray();
        knownAccounts=currentAccounts;
        foreach(var id in removed)
        {
            bool Belongs(string key)=>key.StartsWith(id+"/",StringComparison.Ordinal);
            history.Done.RemoveWhere(Belongs);
            history.Read.RemoveWhere(Belongs);
            history.Muted.RemoveWhere(Belongs);
            foreach(var key in history.Until.Keys.Where(Belongs).ToArray())history.Until.Remove(key);
        }
        if(removed.Length>0)history.Save();
        events.Clear();
        roster.Clear();
        foreach (var source in accounts.Sources)
        {
            var raw = ReadItems(source, false);
            foreach (var note in raw.Where(e => e.Kind == Mention))
            {
                note.Members = [note];
                events.Add(note);
            }
            // Direct and team requests share a card. Leave individual IDs intact so that
            // a later request for the same PR can reopen a completed or deferred group.
            foreach (var group in raw.Where(e => e.Kind != Mention).GroupBy(e => e.Pr))
            {
                bool answered = group.All(e => e.Answered);
                var current = group.Where(e => e.Answered == answered)
                    .OrderBy(e => e.Kind == Direct ? 0 : 1).ThenBy(e => e.Target, StringComparer.Ordinal)
                    .ThenBy(e => e.Id, StringComparer.Ordinal).ToArray();
                var latest = current.OrderByDescending(e => e.Time).ThenByDescending(e => e.Id, StringComparer.Ordinal).First();
                latest.Members = current;
                events.Add(latest);
            }
            roster.AddRange(ReadItems(source, true));
        }
        if ((account != null || platform != null) && !accounts.Sources.Any(Matches))
            account = platform = repo = null;
        foreach (var key in details.Where(p => p.Value.Expires <= Now ||
            !accounts.Sources.Any(s => p.Key.StartsWith(s.Id + "/", StringComparison.Ordinal))).Select(p => p.Key).ToArray())
            details.Remove(key);
        Rebuild(sync: true);
    }

    void Rebuild(bool save = false, bool sync = false)
    {
        if (save) history.Save();
        Pending = events.Where(Active).OrderByDescending(e => e.Time).ThenByDescending(e => e.Id, StringComparer.Ordinal)
            .Select(e => e.Notification()).ToArray();
        Render(sync);
        Changed?.Invoke();
    }

    (List<Item> pending, List<Item> reviews) Filter()
    {
        long now = Now;
        var result = events.Where(e => VisibleRow(e) && (kind == null || e.Types.Contains(kind)) && (tab switch
        {
            Queue.Pending => Active(e), Queue.Done => Handled(e), Queue.Snoozed => Snoozed(e), _ => true
        }));
        var sorted = history.Sort == 2
            ? result.OrderBy(e => e.Time).ThenBy(e => e.Id, StringComparer.Ordinal)
            : result.OrderBy(e => history.Sort == 1 ? e.Score(now) : 0)
                .ThenBy(e => history.Sort == 3 ? e.Repo : "", StringComparer.Ordinal)
                .ThenByDescending(e => e.Time).ThenByDescending(e => e.Id, StringComparer.Ordinal);
        var busy = events.Where(e => !Handled(e)).Select(e => e.Pr).ToHashSet();
        var other = roster.Where(e => VisibleRow(e) && !busy.Contains(e.Pr)).OrderByDescending(e => e.Time);
        return (sorted.ToList(), other.ToList());
    }

    public void MarkAllRead()
    {
        history.Read.UnionWith(events.SelectMany(e => e.Members).Select(m => m.Id));
        Rebuild(true);
    }

    void Read(Item item, bool read)
    {
        foreach (var m in item.Members)
            if (read) history.Read.Add(m.Id); else history.Read.Remove(m.Id);
        Rebuild(true);
    }

    void Toggle(Item item)
    {
        if (item.Answered || item.Roster) return;
        bool undo = Handled(item);
        foreach (var m in item.Members)
        {
            history.Read.Add(m.Id);
            history.Until.Remove(m.Id);
            if (undo) history.Done.Remove(m.Id); else history.Done.Add(m.Id);
        }
        Rebuild(true);
    }

    void Defer(Item item, DateTimeOffset? until)
    {
        // A custom time picker can outlive a sync. Metadata edits are harmless,
        // but a new invitation must never inherit the old group's reminder.
        var current = events.FirstOrDefault(e => e.Id == item.Id);
        if (current == null || Handled(current) ||
            !current.Members.Select(m => m.Id).ToHashSet().SetEquals(item.Members.Select(m => m.Id))) return;
        foreach (var m in item.Members)
            if (until == null) history.Until.Remove(m.Id);
            else history.Until[m.Id] = until.Value.ToUnixTimeSeconds();
        Rebuild(true);
    }

    public void Tick()
    {
        long now = Now;
        var due = history.Until.Where(x => x.Value <= now).Select(x => x.Key).ToHashSet();
        if (due.Count == 0)
        {
            foreach (var (label, time) in times) label.Text = When(time);
            return;
        }
        var waking = events.Where(e => Snoozed(e) && e.Members.Any(m => due.Contains(m.Id))).ToArray();
        foreach (string key in due) history.Until.Remove(key);
        if (waking.Any(Active)) ReminderDue?.Invoke();
        Rebuild(true);
    }

    public void Snooze(string id)
    {
        if (events.FirstOrDefault(e => e.Id == id && Active(e)) is { } item) Defer(item, DateTimeOffset.Now.AddHours(1));
    }

    public void Done(string id)
    {
        if (events.FirstOrDefault(e => e.Id == id && Active(e)) is { } item) Toggle(item);
    }

    public void Open(string id)
    {
        if (events.FirstOrDefault(e => e.Id == id) is { } item) OpenItem(item);
    }

    void OpenItem(Item item)
    {
        if (item.Trusted(item.Url) is not { } link) return;
        try
        {
            Process.Start(new ProcessStartInfo(link.AbsoluteUri) { UseShellExecute = true });
            if (!item.Roster) Read(item, true);
        }
        catch (System.ComponentModel.Win32Exception e) { MessageBox.Show(e.Message, "PRadar"); }
    }

    public FrameworkElement MutedSettings()
    {
        StackPanel panel = new();
        void Fill()
        {
            panel.Children.Clear();
            foreach (var project in history.Muted.Order())
            {
                var source = accounts.Sources.FirstOrDefault(s => project.StartsWith(s.Id + "/", StringComparison.Ordinal));
                string name = source == null ? project : Label(source) + " · " + project[(source.Id.Length + 1)..];
                Button unmute = new() { Content = T("Unmute"), Padding = new Thickness(8, 3, 8, 3) };
                unmute.Click += (_, _) => { history.Muted.Remove(project); Rebuild(true); Fill(); };
                panel.Children.Add(Line(Text(name, 12), unmute));
            }
            if (history.Muted.Count == 0) panel.Children.Add(Text(Ui.Zh ? "—" : "None", 12, Muted));
        }
        Fill();
        return panel;
    }
}
