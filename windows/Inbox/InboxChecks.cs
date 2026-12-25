using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Text.Json;
using KeyCode = System.Windows.Input.Key;

namespace PRadar;

internal sealed partial class Inbox
{
    internal void CheckPicker()
    {
        if (!Ui.Test || !Ui.Demo) throw new InvalidOperationException("Smoke tests only");
        PickTime(rows[0]);
        if (!picking || !Key(KeyCode.Escape) || picking) throw new InvalidOperationException("Picker escape");
        PickTime(rows[0]);
        var area = (StackPanel)((Border)picker!.Child).Child;
        var date = area.Children.OfType<DatePicker>().Single();
        var accept = area.Children.OfType<Panel>().SelectMany(p => p.Children.OfType<Button>()).Single(b => b.IsDefault);
        date.SelectedDate = null;
        if (accept.IsEnabled) throw new InvalidOperationException("Missing date accepted");
        date.SelectedDate = DateTime.Today.AddDays(1);
        if (!accept.IsEnabled) throw new InvalidOperationException("Future date rejected");
        accept.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        if (picking) throw new InvalidOperationException("Picker still open");
    }

    // Exercise the real grouped feed, actions and persistence only inside the
    // smoke run's disposable data directory. No account or network is needed.
    internal void CheckParity()
    {
        if (!Ui.Test || !Ui.Demo) throw new InvalidOperationException("Smoke tests only");
        static void Check(bool result, string message)
        {
            if (!result) throw new InvalidOperationException("Inbox: " + message);
        }

        long now = Now;
        object Entry(string id, string type, int seconds, bool answered = false) => new
        {
            id, kind = type, repo = "project/code", number = 47, title = "Update parser", actor = "sam",
            author = "lee", target = type == Team ? "Alpha" : "alex", time = now - seconds, answered,
            excerpt = type == Mention ? "Can you review this?" : null
        };
        Source Snapshot(string id, params object[] items) => new(id, "git.example.test", "alex",
            JsonSerializer.SerializeToElement(new
            {
                account = id, updated = now, items,
                roster = new[] { new { repo = "project/code", number = 47, title = "Update parser", updated = now } }
            }), "");
        const string a = "git.example.test-101", b = "git.example.test-102";
        var team = Entry("team", Team, 120);
        var direct = Entry("direct", Direct, 100);
        var repeat = Entry("repeat", Repeat, 50);
        var mention = Entry("note", Mention, 200);
        using var sources = new Accounts();
        var test = new Inbox(sources, dock);
        void Apply(params Source[] data) { sources.Demo(data); test.Refresh(); }

        Apply(Snapshot(a, team));
        var prior = test.Pending.Single();
        test.Done(prior.Id);
        Check(test.Count == 0 && test.Filter().reviews.Count == 1, "handled PR returns to roster");
        Apply(Snapshot(a, team, direct, mention), Snapshot(b, team));
        Check(test.Count == 3 && test.Filter().reviews.Count == 0, "independent mentions and accounts");
        var merged = test.Pending.Single(n => n.StableId == prior.StableId);
        Check(merged.Id == a + "/direct" && merged.Members.SequenceEqual([a + "/direct", a + "/team"]) &&
            merged.Body.Contains("Alpha") && merged.Body.Contains("lee"), "grouped toast and newest activation");
        Check(test.Pending.Select(n => n.StableId).Distinct().Count() == 3, "account-scoped toast IDs");
        test.Done(prior.Id);
        Check(test.Count == 3, "ignore replaced action");
        test.account = a;
        test.kind = Team;
        Check(test.Filter().pending.Single().Id == merged.Id && test.Count == 3, "filters do not affect badge");
        test.kind = null;
        test.history.Sort = 1;
        Check(test.Filter().pending.First().Kind == Mention, "smart priority");
        test.history.Sort = 2;
        Check(test.Filter().pending.First().Kind == Mention, "oldest first");
        test.history.Sort = 0;
        test.ResetFilters();
        test.MarkAllRead();
        Check(!test.HasUnread && test.Count == 3, "read preserves pending");
        test.Snooze(merged.Id);
        Check(test.Count == 2 && History.Load().Until.ContainsKey(merged.Id), "persistent snooze");
        int reminders = 0;
        test.ReminderDue += () => reminders++;
        test.history.Until[merged.Id] = now - 1;
        test.Tick();
        test.Tick();
        Check(test.Count == 3 && reminders == 1, "wake once");
        test.Snooze(merged.Id);
        Apply(Snapshot(a, team, direct, repeat, mention), Snapshot(b, team));
        var reopened = test.Pending.Single(n => n.StableId == prior.StableId);
        Check(reopened.Id == a + "/repeat" && test.Count == 3 && test.HasUnread, "new request overrides snooze");
        test.Snooze(reopened.Id);
        test.history.Muted.Add(a + "/project/code");
        test.history.Until[reopened.Id] = now - 1;
        test.Tick();
        Check(reminders == 1 && test.Count == 1 && test.Pending[0].Id == b + "/team", "muted reminder and account isolation");
        test.history.Muted.Clear();
        Apply(Snapshot(a, Entry("old", Team, 400, true), repeat, mention));
        Check(test.Pending.First().Members.SequenceEqual([a + "/repeat"]), "older answered requests excluded");
        test.Key(KeyCode.Down);
        test.Key(KeyCode.D);
        test.Key(KeyCode.D, repeat: true);
        Check(test.Count == 1 && test.selected == a + "/note", "selection advances once after D");
    }
}
