using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;
using static PRadar.Ui;

namespace PRadar;

sealed partial class Shell : Window, IDisposable
{
    readonly Accounts accounts = new();
    readonly Dock dock;
    readonly Inbox inbox;
    readonly Forms.NotifyIcon tray = new();
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };
    readonly TextBlock status = new() { FontSize=11, Foreground=Dim, VerticalAlignment=VerticalAlignment.Center, TextTrimming=TextTrimming.CharacterEllipsis };
    readonly TextBlock title = new() { Text="PRadar", FontWeight=FontWeights.Bold, FontSize=16, VerticalAlignment=VerticalAlignment.Center };
    readonly Button pin, hide, more, refresh, settings, conflict, back;
    readonly Image logo=new() { Width=23, Height=23,Margin=new(0,0,7,0) };
    readonly Border updateDot=new() { Width=7,Height=7,Background=Brushes.DarkOrange,CornerRadius=new(4),
        HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Top,IsHitTestVisible=false,Margin=new(0,5,1,0) };
    AccountDialog? accountPage;
    bool refreshing;
    readonly Alerts notices;
    ContextMenu? menu;
    DateTime nextSync;
    int badge = -1;
    bool quitting;
    Window? preferences;
    readonly Drawing.Icon owl = new(Path.Combine(AppContext.BaseDirectory,"PRadar.ico"),32,32);

    [STAThread]
    static int Main(string[] args)
    {
        Init(args);
        using var signal = new EventWaitHandle(false,EventResetMode.AutoReset,
            @"Local\PRadar." + (Demo ? Guid.NewGuid().ToString() : System.Security.Principal.WindowsIdentity.GetCurrent().User!.Value),out var first);
        if (!first) { signal.Set(); return 0; }
        var app = new Application { ShutdownMode=ShutdownMode.OnExplicitShutdown };
#pragma warning disable WPF0001
        app.ThemeMode=Dark ? ThemeMode.Dark : ThemeMode.Light;
#pragma warning restore WPF0001
        using var shell = new Shell();
        app.MainWindow = shell;
        var listener=ThreadPool.RegisterWaitForSingleObject(signal,(_,_)=>app.Dispatcher.InvokeAsync(shell.dock.Open),null,Timeout.Infinite,false);
        app.Startup += (_,_) => shell.Start(args);
        app.SessionEnding += (_,_) => shell.Dispose();
        try { return app.Run(); }
        finally { listener.Unregister(null); }
    }

    static Button Tool(string glyph,string tip,Action click)
    {
        var label=new TextBlock { FontFamily=new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize=14,
            Text=glyph,HorizontalAlignment=HorizontalAlignment.Center, VerticalAlignment=VerticalAlignment.Center };
        var box=new Border { Background=Brushes.Transparent, Child=label, CornerRadius=new(5), Width=24,Height=26 };
        var button=new Button { Content=box, ToolTip=T(tip), Cursor=Cursors.Hand, Focusable=false,
            Template=new ControlTemplate(typeof(Button)) { VisualTree=new FrameworkElementFactory(typeof(ContentPresenter)) } };
        AutomationProperties.SetName(button,T(tip));
        box.MouseEnter+=(_,_)=>box.Background=Line;
        box.MouseLeave+=(_,_)=>box.Background=Brushes.Transparent;
        button.Click+=(_,_)=>click();
        return button;
    }

    public Shell()
    {
        Title="PRadar";
        ShowInTaskbar=false;
        WindowStyle=WindowStyle.None;
        ResizeMode=ResizeMode.NoResize;
        Width=245; Height=640;
        AllowsTransparency=true;
        Background=Brushes.Transparent; Foreground=Ink;
        UseLayoutRounding=true;
        Icon=new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory,"Resources","GitEye.png")));
        dock=new Dock(this) { Integrate=!Demo };
        inbox=new Inbox(accounts,dock);
        notices=new Alerts(inbox);
        dock.KeepOpen=()=>menu?.IsOpen==true || inbox.IsOverPopup;
        dock.DismissPreview+=inbox.DismissPreview;
        dock.PreviewOpen=()=>inbox.PreviewOpen;
        dock.Authorizing=()=>accounts.Working;
        notices.Fresh+=inbox.ShowCurrent;
        notices.Present+=dock.Open;
        inbox.RetryRequested+=Sync;
        var panel=new DockPanel();
        Content=new Border { Background=Surface,CornerRadius=new(14),BorderBrush=Line,BorderThickness=new(1),Padding=new(8,0,8,0),Child=panel };
        var head=new DockPanel { Height=43,Background=Brushes.Transparent };
        DockPanel.SetDock(head,System.Windows.Controls.Dock.Top);
        panel.Children.Add(head);
        logo.Source=Icon;
        head.Children.Add(logo);
        back=new Button { Content=new Viewbox { StretchDirection=StretchDirection.DownOnly,
            Child=new TextBlock {Text="‹  "+T("Back to inbox"),FontSize=13,FontWeight=FontWeights.SemiBold} },
            MaxWidth=122,Height=29,Padding=new(8,3,8,3),Foreground=Brushes.White,Background=Brushes.DodgerBlue,
            ToolTip=T("Back to inbox"),Cursor=Cursors.Hand,Visibility=Visibility.Collapsed };
        AutomationProperties.SetName(back,T("Back to inbox"));
        back.Click+=(_,_)=>ReturnToInbox();
        head.Children.Add(back);
        head.MouseLeftButtonDown+=(_,e)=>dock.BeginDrag(e);
        pin=Tool("\uE718","Pin sidebar",dock.TogglePin);
        hide=Tool("","Hide sidebar (Esc)",dock.Close);
        ((Border)hide.Content).Child=new System.Windows.Shapes.Path {
            Data=Geometry.Parse("M 7,1 L 2,6 L 7,11 M 13,1 L 8,6 L 13,11"),
            Width=15,Height=12,Stroke=Dim,StrokeThickness=1.4,StrokeLineJoin=PenLineJoin.Round,
            RenderTransformOrigin=new(.5,.5),VerticalAlignment=VerticalAlignment.Center,
            HorizontalAlignment=HorizontalAlignment.Center
        };
        more=Tool("\uE712","More",Menu);
        conflict=Tool("\uE765","Shortcut unavailable. Choose another combination.",()=>Settings(0));
        conflict.Foreground=Brushes.DarkOrange;
        conflict.Visibility=Visibility.Collapsed;
        void OnRight(DockPanel p, FrameworkElement element)
        {
            DockPanel.SetDock(element,System.Windows.Controls.Dock.Right);
            p.Children.Add(element);
        }
        OnRight(head,more); OnRight(head,hide); OnRight(head,pin); OnRight(head,conflict);
        head.Children.Add(title);
        var foot=new DockPanel { Height=34 };
        var bottom=new Border { Child=foot, BorderThickness=new(0,1,0,0), BorderBrush=Line };
        DockPanel.SetDock(bottom,System.Windows.Controls.Dock.Bottom);
        panel.Children.Add(bottom);
        settings=Tool("\uE713","Settings",()=>Settings());
        refresh=Tool("\uE72C","Refresh",Sync);
        OnRight(foot,new Grid {Children={settings,updateDot}}); OnRight(foot,refresh);
        status.MouseLeftButtonDown+=(_,_)=>ManageAccounts();
        status.Cursor=Cursors.Hand;
        foot.Children.Add(status);
        var body=new Grid();
        body.Children.Add(inbox);
        panel.Children.Add(body);
        void Page(AccountDialog? page) {
            if(quitting)return;
            inbox.DismissPreview();
            accountPage=page;
            dock.SetAccountPage(page!=null);
            if(body.Children.Count>1)body.Children.RemoveAt(1);
            inbox.Visibility=page==null?Visibility.Visible:Visibility.Collapsed;
            if(page!=null) {
                page.MaxWidth=540;
                body.Children.Add(page);
            }
            Header();
            Keyboard.Focus(this);
        }
        showPage=Page;
        accounts.PageChanged+=Page;
        accounts.Authenticated+=()=>{if(!quitting){inbox.SelectQueue(false);dock.Open();}};
        accounts.ProgressChanged+=()=>{
            if(accounts.Busy)status.Text=accounts.Progress.Text;
            if(accounts.Busy)status.ToolTip=status.Text;
        };
        accounts.Changed+=()=>{
            if(quitting)return;
            if(refreshing && !accounts.Refreshing)nextSync=DateTime.UtcNow.AddSeconds(Prefs.Interval);
            refreshing=accounts.Refreshing;
            Busy=accounts.Busy; inbox.Refresh();
        };
        dock.Changed+=Update;
        dock.RailSelected+=index=>{ if(index==2) ManageAccounts(); else if(!accounts.Working && accounts.Sources.Count>0) {accounts.Back(); inbox.SelectQueue(index==1);} };
        inbox.Changed+=Update;
        PreviewKeyDown+=(_,e)=>{
            if(dock.IsDragging || menu?.IsOpen==true)return;
            if (Keyboard.Modifiers==ModifierKeys.Control && e.Key==Key.OemComma) { Settings(); e.Handled=true; }
            else if (Keyboard.Modifiers==ModifierKeys.Control && e.Key==Key.R) { if(!e.IsRepeat)Sync(); e.Handled=true; }
            else if(accounts.Showing) {
                if(e.Key==Key.Escape && !accounts.Working) {
                    if(accounts.Sources.Count>0)ReturnToInbox();else dock.Close();
                    e.Handled=true;
                }
            }
            else if(e.OriginalSource is System.Windows.Controls.Primitives.TextBoxBase or PasswordBox)return;
            else if (Keyboard.Modifiers==ModifierKeys.None) {
                e.Handled=inbox.Key(e.Key,e.IsRepeat);
                if (!e.Handled && e.Key==Key.Escape) { dock.Close(); e.Handled=true; }
            }
        };
        IsVisibleChanged+=(_,_)=>{ if(!IsVisible){inbox.DismissPreview(); inbox.ResetSelection();} };
        SizeChanged+=(_,_)=>{ Header(); UpdateStatus(); };
        Closing+=(_,e)=>{ if(!quitting){e.Cancel=true; dock.Close();} };
        timer.Tick+=(_,_)=>{
            inbox.Tick();
            if(DateTime.UtcNow>=nextSync) Sync();
            inbox.SetRetryTime(nextSync);
            CheckPause();
            if(!Demo && Prefs.Automatic && DateTime.UtcNow>=Prefs.NextCheck) _=CheckUpdates(false);
        };
    }

    readonly Action<AccountDialog?> showPage;
    void Header()
    {
        bool canReturn=accountPage!=null && accounts.Sources.Count>0 && !accounts.Working;
        back.Visibility=canReturn?Visibility.Visible:Visibility.Collapsed;
        back.MaxWidth=Math.Clamp(ActualWidth-(dock.ShortcutUnavailable?123:99),65,122);
        logo.Visibility=canReturn?Visibility.Collapsed:Visibility.Visible;
        title.Visibility=canReturn || ActualWidth<240?Visibility.Collapsed:Visibility.Visible;
        conflict.Visibility=dock.ShortcutUnavailable?Visibility.Visible:Visibility.Collapsed;
        title.FontSize=ActualWidth>=320?18:16;
    }
    void ReturnToInbox()
    {
        if(accounts.Working)return;
        accounts.Back();
        inbox.SelectQueue(false);
    }
    void ManageAccounts()
    {
        if(Demo)return;
        preferences?.Close();
        dock.Open();
        accounts.Show(this);
    }
    void PowerChanged(object sender,PowerModeChangedEventArgs e)
    {
        if(e.Mode==PowerModes.Resume)Dispatcher.InvokeAsync(()=>{
            if(quitting)return;
            inbox.Tick();
            Sync();
        });
    }
    void Start(string[] args)
    {
        dock.Start();
        tray.MouseClick+=(_,e)=>Dispatcher.InvokeAsync(()=>{
            if (e.Button==Forms.MouseButtons.Left) dock.ToggleFromTray();
            else if (e.Button==Forms.MouseButtons.Right) Menu(true);
        });
        if(Demo) accounts.Demo(Samples());
        inbox.Refresh();
        tray.Visible=!Test;
        if (Demo || accounts.Sources.Count==0 && !dock.Compact) dock.Open();
        accounts.Start(this);
        if(!Demo) {
            SystemEvents.PowerModeChanged+=PowerChanged;
            if(Prefs.Automatic && DateTime.UtcNow>=Prefs.NextCheck)_=CheckUpdates(false);
        }
        nextSync=DateTime.UtcNow.AddSeconds(Prefs.Interval);
        timer.Start();
        if(Test) _=Smoke();
    }

    void Sync()
    {
        nextSync=DateTime.UtcNow.AddSeconds(Prefs.Interval);
        if(!quitting) _=accounts.RefreshAsync();
    }

    bool HasError=>accounts.Locked || accounts.Sources.Any(s=>!string.IsNullOrEmpty(s.Error));
    void UpdateStatus()
    {
        if(quitting) return;
        var errors=accounts.Sources.Where(s=>!string.IsNullOrEmpty(s.Error)).Select(s=>s.Login+" · "+s.Error).ToList();
        if(accounts.Locked)errors.Add(T("Cannot access the local token file. Check its permissions."));
        long synced=0;
        foreach (var s in accounts.Sources)
            if (s.Snapshot is {} snapshot && snapshot.TryGetProperty("updated",out var time) && time.TryGetInt64(out long seconds))
                synced=Math.Max(synced,seconds);
        var last=synced is >0 and <=253402300799 ? T("Last sync")+" "+DateTimeOffset.FromUnixTimeSeconds(synced).ToLocalTime().ToString("T") : T("Accounts");
        status.Text=Busy?accounts.Progress.Text:synced is >0 and <=253402300799 && ActualWidth<240?
            DateTimeOffset.FromUnixTimeSeconds(synced).ToLocalTime().ToString("t"):
            synced==0 && errors.Count>0?T("Waiting to retry"):last;
        status.ToolTip=Busy?status.Text:string.Join("\n",errors.Prepend(last));
        status.Foreground=!Busy && errors.Count>0?Brushes.IndianRed:Dim;
    }
    void Update()
    {
        if(quitting)return;
        UpdateStatus();
        refresh.IsEnabled=!Busy && !accounts.Locked;
        Header();
        inbox.SetRetryTime(nextSync);
        updateDot.Visibility=Prefs.Update!=""?Visibility.Visible:Visibility.Collapsed;
        settings.ToolTip=Prefs.Update!=""?T("Get update")+" · "+Prefs.Update:T("Settings");
        pin.Visibility=dock.CanPin?Visibility.Visible:Visibility.Collapsed;
        pin.Foreground=dock.Pinned?Brushes.DodgerBlue:Ink;
        pin.ToolTip=T(dock.Pinned?"Unpin sidebar":"Pin sidebar");
        AutomationProperties.SetName(pin,(string)pin.ToolTip);
        hide.Visibility=dock.Pinned?Visibility.Collapsed:Visibility.Visible;
        ((Border)hide.Content).Child.RenderTransform=new RotateTransform(dock.Side switch {
            "right"=>180,"top"=>90,"bottom"=>270,_=>0 });
        dock.SetStatus(inbox.Count,HasError?"error":inbox.Status);
        if(badge!=inbox.Count)
        {
            badge=inbox.Count;
            tray.Text=T("PRadar · %ld pending").Replace("%ld",badge.ToString());
            var prev=tray.Icon;
            tray.Icon=MakeBadge(badge);
            prev?.Dispose();
        }
        if(!Demo) notices.Reconcile(accounts.Sources);
    }

    [System.Runtime.InteropServices.DllImport("user32")] static extern bool DestroyIcon(nint handle);
    Drawing.Icon MakeBadge(int count)
    {
        if(count==0) return (Drawing.Icon)owl.Clone();
        using var bitmap=owl.ToBitmap();
        using var g=Drawing.Graphics.FromImage(bitmap);
        g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        var text=count>99?"99+":count.ToString();
        using var font=new Drawing.Font("Segoe UI",text.Length>2?11:15,Drawing.FontStyle.Bold,Drawing.GraphicsUnit.Pixel);
        g.FillEllipse(Drawing.Brushes.Crimson,8,10,24,22);
        using var align=new Drawing.StringFormat { Alignment=Drawing.StringAlignment.Center, LineAlignment=Drawing.StringAlignment.Center };
        g.DrawString(text,font,Drawing.Brushes.White,new Drawing.RectangleF(7,9,26,23),align);
        var handle=bitmap.GetHicon();
        try { return (Drawing.Icon)Drawing.Icon.FromHandle(handle).Clone(); }
        finally { DestroyIcon(handle); }
    }

    void Menu()=>Menu(false);
    void Menu(bool fromTray)
    {
        menu=new ContextMenu { PlacementTarget=fromTray?null:more, Placement=fromTray?
            System.Windows.Controls.Primitives.PlacementMode.MousePoint:System.Windows.Controls.Primitives.PlacementMode.Bottom };
        void Add(string key,Action action,bool enabled=true)
        {
            var item=new MenuItem { Header=T(key), IsEnabled=enabled };
            item.Click+=(_,_)=>Dispatcher.InvokeAsync(action);
            menu.Items.Add(item);
        }
        if(fromTray) Add("Show or hide PRadar",dock.Toggle);
        Add("Accounts",ManageAccounts,!Demo);
        Add("Settings",()=>{dock.Open();Settings();});
        if(Prefs.Update!="") Add("Get update",()=>{dock.Open();Settings(3);});
        menu.Items.Add(new Separator());
        if(Prefs.Pause>DateTime.Now) Add(T("Resume now")+" · "+Prefs.Pause.ToString("t"),()=>PauseFor(0));
        else
        {
            var pause=new MenuItem {Header=T("Pause notifications")};
            foreach(int minutes in new[]{30,60})
            {
                var option=new MenuItem {Header=T(minutes==30?"30 minutes":"1 hour")};
                option.Click+=(_,_)=>PauseFor(minutes);
                pause.Items.Add(option);
            }
            menu.Items.Add(pause);
        }
        Add("Mark all as read",inbox.MarkAllRead,inbox.HasUnread);
        Add(Prefs.Alerts?"Notification settings":"Enable desktop notifications",NotificationPreferences);
        if(fromTray)Add("Refresh",Sync,!Busy);
        menu.Items.Add(new Separator());
        Add("Quit",()=>{Dispose();Application.Current.Shutdown();});
        menu.IsOpen=true;
    }

    void NotificationPreferences()
    {
        if(!Prefs.Alerts || !notices.Available) {dock.Open(); Settings(2);}
        else Launch("ms-settings:notifications");
    }

    void PauseFor(int minutes)
    {
        Prefs.Pause=minutes==0?DateTime.MinValue:DateTime.Now.AddMinutes(minutes);
        SavePrefs();
        pauseChanged?.Invoke();
    }

    void CheckPause()
    {
        if(Prefs.Pause!=DateTime.MinValue && Prefs.Pause<=DateTime.Now)PauseFor(0);
    }

    public void Dispose()
    {
        if(quitting) return;
        quitting=true;
        if(!Demo)SystemEvents.PowerModeChanged-=PowerChanged;
        timer.Stop();
        tray.Visible=false;
        tray.Icon?.Dispose();
        tray.Dispose();
        owl.Dispose();
        notices.Dispose();
        dock.Dispose();
        accounts.Dispose();
    }
}
