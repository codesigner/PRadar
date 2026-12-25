using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace PRadar;

internal sealed partial class Inbox
{
    static string When(long time)
    {
        long elapsed = Now - time;
        return elapsed < 60 ? T("Now") : elapsed < 3600 ? elapsed / 60 + T("m") :
            elapsed < 86400 ? elapsed / 3600 + T("h") : elapsed / 86400 + T("d");
    }

    TextBlock Timestamp(Item e)
    {
        var block = Text(When(e.Time), 11, Muted);
        block.ToolTip = Local(e.Time).ToString("g");
        times.Add((block, e.Time));
        return block;
    }

    static FrameworkElement Repo(Item e)
    {
        var name = Text(e.Repo, 12, Muted);
        var data = Prefix(Logo(Platform(e.Owner)), Line(name, Text("  #" + e.Number, 12, Muted, true)));
        data.HorizontalAlignment = HorizontalAlignment.Left;
        data.ToolTip = $"{e.Repo} #{e.Number}";
        return data;
    }

    static FrameworkElement? Stats(Item e)
    {
        if (e.Card is not { } card) return null;
        var row = Row();
        if (card.Additions is long added) row.Children.Add(Text($"+{added}   ", 11, Green));
        if (card.Deletions is long removed) row.Children.Add(Text($"−{removed}   ", 11, Red));
        if (card.ChangedFiles is long files)
        {
            row.Children.Add(Glyph("\uE8C8", Muted, 12));
            row.Children.Add(Text("  " + files, 11, Muted));
            row.ToolTip = T("Changed files");
        }
        return row.Children.Count > 0 ? new Viewbox
        {
            StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left, Child = row
        } : null;
    }

    FrameworkElement Badges(Item e)
    {
        var row = Row();
        row.ToolTip = $"{e.Caption} · {e.Relation}";
        if (Unread(e))
            row.Children.Add(new Ellipse { Fill = Accent, Width = 7, Height = 7, ToolTip = T("Unread"), Margin = new(0, 0, 4, 0) });
        var types = e.Types;
        bool compact = Tiny || (types.Length > 1 && Slim) ||
            (types.Length == 3 && (Narrow ? !Ui.Zh : ActualWidth < 560));
        foreach (var type in types)
        {
            var (symbol, color) = type switch
            {
                Direct => ("\uE77B", Ui.Dark ? 0x69B5FFu : 0x0073CBu),
                Team => ("\uE716", Ui.Dark ? 0xCC9CFFu : 0x8852BAu),
                Repeat => ("\uE895", Ui.Dark ? 0xFFB661u : 0xCA6600u),
                _ => ("@", Ui.Dark ? 0x59D7DCu : 0x0B8FA6u)
            };
            var tone = ColorOf(color);
            var body = Row(type == Mention ? Text("@", 13, tone, true) : Glyph(symbol, tone, 12));
            if (!compact) body.Children.Add(Text("  " + KindName(type), 11.5, tone, true));
            row.Children.Add(new Border
            {
                Background = ColorOf(color, Ui.Dark ? (byte)42 : (byte)21), Child = body, CornerRadius = new(13),
                Padding = new(compact ? 5 : 8, 0, compact ? 5 : 8, 0), Height = 23, Margin = new(0, 0, 3, 0)
            });
        }
        return new Viewbox { HorizontalAlignment = HorizontalAlignment.Left, StretchDirection = StretchDirection.DownOnly, Child = row };
    }

    static readonly HttpClient Images = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(8), MaxResponseContentBufferSize = 2_000_000 };
    readonly Dictionary<Uri, Task<ImageSource?>> avatars = [];

    static async Task<ImageSource?> FetchAvatar(Uri url)
    {
        try
        {
            var bytes = await Images.GetByteArrayAsync(url).ConfigureAwait(false);
            using MemoryStream stream = new(bytes);
            BitmapImage image = new();
            image.BeginInit();
            image.StreamSource = stream;
            image.DecodePixelWidth = 48;
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.EndInit();
            image.Freeze();
            return image;
        }
        catch (Exception) { return null; }
    }

    FrameworkElement Author(Item item)
    {
        var name = Text((item.Roster && !Slim ? T("Author") + " " : "@") + item.Author, 12, Muted);
        name.ToolTip = T("Author") + " " + item.Author;
        if (!Ui.Avatars || Tiny) return name;
        var initial = Text(string.IsNullOrEmpty(item.Author) ? "?" : StringInfo.GetNextTextElement(item.Author).ToUpperInvariant(), 10.5, Muted, true);
        initial.TextAlignment = TextAlignment.Center;
        Border circle = new()
        {
            Width = 19, Height = 19, CornerRadius = new(10), Margin = new(0, 0, 5, 0),
            Background = ColorOf(0x418EFF, 42), Child = initial
        };
        if (item.Trusted(item.Card?.Avatar, true) is { } url)
        {
            circle.Loaded += async (_, _) =>
            {
                if (!avatars.TryGetValue(url, out var task))
                {
                    if (avatars.Count >= 180) avatars.Remove(avatars.Keys.First());
                    task = avatars[url] = FetchAvatar(url);
                }
                if (await task is { } bitmap)
                {
                    circle.Child = null;
                    circle.Background = new ImageBrush(bitmap) { Stretch = Stretch.UniformToFill };
                }
            };
        }
        return Prefix(circle, name);
    }

    FrameworkElement Footer(Item item)
    {
        var name = Author(item);
        if (item.Roster) return Line(name, Updated(item));
        if (item.Answered)
        {
            var check = Glyph("\uE930", Green, 16);
            check.ToolTip = T(item.Kind == Mention ? "Handled by approval" : "Review submitted");
            return Line(name, check);
        }
        if (Handled(item)) return Line(name, Icon("\uE7A7", "Reopen", () => Toggle(item)));
        Button? remind = null;
        remind = Icon("\uE823", "Remind me", () => ShowMenu(Reminder(item), remind!), Snoozed(item) ? Brushes.DarkOrange : Ink, 14);
        return Line(name, remind, Icon("\uE930", "Mark done", () => Toggle(item), Muted, 16));
    }

    FrameworkElement Updated(Item item) =>
        Slim ? Timestamp(item) : Row(Text(T("Updated") + "  ", 11, Muted), Timestamp(item));

    FrameworkElement ReviewerLine(Item item)
    {
        var names = item.Personal ? item.Groups.Prepend(T("Direct")) : item.Groups;
        string label = string.Join(" · ", names);
        var tone = item.Groups.Length > 0 ? ColorOf(Ui.Dark ? 0xCC9CFFu : 0x8852BAu) : Accent;
        var source = Prefix(Glyph(item.Groups.Length > 0 ? "\uE716" : "\uE77B", tone, 12), Text("  " + label, 12, tone));
        source.ToolTip = label;
        FrameworkElement result = source;
        if (!Narrow)
        {
            source.MaxWidth = Math.Max(95, (ActualWidth - 110) / 2);
            source.Margin = new(0, 0, 9, 0);
            result = Prefix(source, Author(item));
        }
        if (!item.Reviewed) return result;
        var reviewed = Row(Glyph("\uE930", Green, 12), Text(Slim ? "" : " " + T("Reviewed"), 11, Green));
        reviewed.ToolTip = T("Reviewed");
        reviewed.Margin = new(5, 0, 0, 0);
        return Line(result, reviewed);
    }

    static TextBlock Wrapped(string value, double size, Brush color, bool strong = false, int lines = 0)
    {
        var text = Text(value, size, color, strong);
        text.TextWrapping = TextWrapping.Wrap;
        text.LineHeight = Math.Ceiling(size * 1.4);
        text.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        if (lines > 0) text.MaxHeight = lines * text.LineHeight;
        return text;
    }

    Border Card(Item item)
    {
        StackPanel content = new();
        void Add(FrameworkElement? element)
        {
            if (element == null) return;
            if (content.Children.Count > 0) element.Margin = new(0, Narrow ? 6 : 8, 0, 0);
            content.Children.Add(element);
        }
        var repoLine = Repo(item);
        if (item.State == "closed") repoLine = Line(repoLine, Text(Tiny ? " ×" : "  " + T("Closed"), 11, Muted));
        if (item.Roster) Add(Narrow ? repoLine : Line(repoLine, Updated(item)));
        else if (Narrow)
        {
            Add(Line(Badges(item), Timestamp(item)));
            Add(repoLine);
        }
        else
        {
            repoLine.Margin = new(5, 0, 8, 0);
            Add(Line(Prefix(Badges(item), repoLine), Timestamp(item)));
        }
        var title = Wrapped(item.Title + (Tiny ? "" : "\u00a0↗"), Tiny ? 13 : Narrow ? 14 : 15, Ink, true, Tiny ? 4 : 0);
        var link = ActionButton(title, Tiny ? item.Title + "\n" + item.Excerpt : T("Open in browser"), () => OpenItem(item));
        System.Windows.Automation.AutomationProperties.SetName(link, $"{item.Title} · {item.Repo} #{item.Number}");
        link.MouseEnter += (_, _) => title.Foreground = Accent;
        link.MouseLeave += (_, _) => title.Foreground = Ink;
        Add(link);
        if (item.Roster) Add(ReviewerLine(item));
        else if (!Tiny)
        {
            if (!string.IsNullOrEmpty(item.Excerpt))
                Add(new Border { BorderBrush = ColorOf(0x50BCC9), BorderThickness = new(2, 0, 0, 0), Padding = new(7, 0, 0, 0),
                    Child = Wrapped(item.Excerpt, 12, Muted, false, 3) });
            if (item.Actor != item.Author || item.Kind == Team || item.Members.Length > 1)
            {
                var relation = Wrapped(item.Relation, 11, Muted, false, 2);
                relation.ToolTip = item.Relation;
                Add(relation);
            }
        }
        if (!Tiny || item.Roster) Add(Stats(item));
        if (!item.Roster && accounts.Sources.Count > 1) Add(Text(Label(item.Owner), 10.5, Muted));
        if (!item.Roster && Snoozed(item))
        {
            long wake = item.Members.Where(m => history.Until.ContainsKey(m.Id)).Min(m => history.Until[m.Id]);
            var due = Text("◷  " + Local(wake).ToString("g"), 11, Brushes.DarkOrange);
            due.ToolTip = Local(wake).ToString("f");
            Add(due);
        }
        if (!item.Roster || Narrow) Add(Footer(item));
        var card = new Border
        {
            Child = content, Background = Surface, CornerRadius = new(12), BorderThickness = new(1),
            BorderBrush = item.Id == selected ? Accent : Edge, Padding = new(Slim ? 8 : Narrow ? 11 : 14),
            Margin = new(0, 0, 0, 9)
        };
        card.MouseRightButtonUp += (_, args) => { ShowMenu(CardMenu(item), card, true); args.Handled = true; };
        card.MouseEnter += (_, _) => Schedule(item);
        card.MouseLeave += (_, _) => Leave(item);
        card.MouseLeftButtonDown += (_, _) => Select(item.Id);
        return card;
    }
}
