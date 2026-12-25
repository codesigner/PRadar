using System;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using System.Windows.Media;
using static PRadar.Ui;

namespace PRadar;

partial class Accounts
{
    internal void TestRetry()
    {
        if (!Test || !demo) throw new InvalidOperationException();
        Report(this, Describe("retrying", 1, 2));
    }

    // Exercise the real account->inbox progress wiring without launching a worker.
    internal void TestProgress(bool active)
    {
        if(!Test || !demo)throw new InvalidOperationException();
        if(active){
            requests.Add("fixture",new());
            Changed?.Invoke();
            Report(this,Describe("details",7,20));
        }
        else {
            requests["fixture"].Dispose();
            requests.Remove("fixture");
            Report(this,null);
            Changed?.Invoke();
        }
    }
}

partial class Shell
{
    static Source[] Samples()
    {
        long now=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        Source Sample(string host,int number,string repo,string title,string kind,string author,int minutes,string? excerpt=null)
        {
            string id=host+"-1";
            var row=new { id=repo+"#"+number+"/42", kind, repo, number, title, author, actor=author, target="", excerpt,
                state="open", time=now-60*minutes, url=$"https://{host}/{repo}/pull/{number}",
                card=new { additions=number==142?84:32,deletions=number==142?12:8,changed_files=number==142?4:2 } };
            var review=new { repo, number=157, title=Zh?"支持按标签筛选笔记":"Filter notes by label", author="river",
                personal=true,reviewed=true,updated=now-400,url=$"https://{host}/{repo}/pull/157" };
            return new Source(id,host,"alex",JsonSerializer.SerializeToElement(new {account=id,login="alex",updated=now,
                items=new[]{row},roster=number==142?new[]{review}:[]}),"");
        }
        return [
            Sample("github.com",142,"studio/notes",Zh?"离线时保留未发送的草稿":"Keep unsent drafts offline","评论提及","sam",3,
                Zh?"能帮忙确认重连后不会重复发送吗？":"Can you check that reconnecting won't send this twice?"),
            Sample("git.example.org",83,"canvas/desktop",Zh?"修复深色模式下的侧栏对比度":"Fix sidebar contrast in dark mode","重新评审","lee",18)
        ];
    }

    static void Capture(FrameworkElement view,string name)
    {
        var dir=Environment.GetEnvironmentVariable("PRADAR_TEST_OUTPUT");
        if(string.IsNullOrWhiteSpace(dir))return;
        Directory.CreateDirectory(dir);
        view.UpdateLayout();
        var bmp=new RenderTargetBitmap((int)Math.Ceiling((view.ActualWidth+view.Margin.Left+view.Margin.Right)*1.5),
            (int)Math.Ceiling((view.ActualHeight+view.Margin.Top+view.Margin.Bottom)*1.5),144,144,PixelFormats.Pbgra32);
        bmp.Render(view);
        var encoder=new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bmp));
        using var file=File.Create(Path.Combine(dir,name+".png"));
        encoder.Save(file);
    }

    static AccountDialog? FindAccount(DependencyObject root)
    {
        if(root is AccountDialog page)return page;
        for(int i=0;i<VisualTreeHelper.GetChildrenCount(root);i++)
            if(FindAccount(VisualTreeHelper.GetChild(root,i)) is {} match)return match;
        return null;
    }
    async Task Smoke()
    {
        void Assert(bool pass,string name)
        {
            if(!pass)throw new InvalidOperationException(name);
        }
        int code=1;
        try
        {
            DockChecks.Run();
            // External focus changes must not collapse the test window mid-scenario.
            dock.KeepOpen=()=>true;
            await Task.Delay(460);
            Assert(inbox.Count==2 && badge==2 && IsVisible,"Pending");
            Assert(new Options{WorkHours=true,From=21,Until=6}.Quiet(DateTime.Today.AddHours(14)),"Overnight hours");
            Assert(Release(JsonSerializer.SerializeToElement(new {tag_name="v99.0.1",draft=false,prerelease=false,
                assets=new[]{new {name="PRadar-99.0.1-win-x64-Setup.exe"}}}))=="v99.0.1","Release");
            Assert(Download("v99.0.1").EndsWith("/v99.0.1/PRadar-99.0.1-win-x64-Setup.exe") &&
                Download("v99.0.1/../") == Project+"/releases","Windows asset URL");
            Assert(Notes(JsonSerializer.SerializeToElement(new {body=new string('a',852)})).Length==851,"release notes");
            var original=inbox.Pending.Last();
            var group=original with {Members=[..original.Members,original.Id+"/new"]};
            var prior=new Alerts.History {Seen=Alerts.EventKeys(accounts.Sources.Last())};
            Assert(Alerts.Tag(original)==Alerts.Tag(group) && Alerts.Token(original)!=Alerts.Token(group),"stale notification");
            Assert(Alerts.Newest(null,[group])==null && Alerts.Newest(prior,[original])==null &&
                Alerts.Newest(prior,[group])==group,"first sync and newly grouped request");
            var xml=Alerts.Build(original).GetToastContent().GetContent();
            Assert(xml.Contains(Alerts.Token(original)) && xml.Contains("later") && xml.Contains("done"),"notification actions");
            PauseFor(30);
            Assert(Prefs.Quiet(DateTime.Now),"pause");
            PauseFor(0);
            Assert(!Prefs.Quiet(DateTime.Now),"resume");
            Capture((FrameworkElement)Content,"sidebar");
            var samples=accounts.Sources;
            accounts.Demo([]);
            using(var empty=new Accounts())
            {
                empty.PageChanged+=showPage;
                empty.Show(this);
                var login=FindAccount((DependencyObject)Content) ?? throw new InvalidOperationException("embedded accounts");
                Assert(Window.GetWindow(login)==this && !inbox.IsVisible,"In-place account page");
                await Task.Delay(120);
                Capture((FrameworkElement)Content,"accounts");
                login.Abort();
                Assert(inbox.IsVisible,"Back to inbox");
                dock.Open();
            }
            accounts.TestProgress(true);
            Assert(accounts.Progress.Text == T("Checking PRs")+"  7/20","Localized PR progress");
            if (T("Accounts")=="账号") Assert(T("Review list")=="评审清单","Review queue title");
            await Task.Delay(150);
            Assert(Busy && status.Text.Contains("7/20"),"first sync status");
            Capture((FrameworkElement)Content,"progress");
            accounts.TestRetry();
            await Task.Delay(100);
            Assert(Busy && status.Text.Contains(T("Retrying")+"  1/2"),"Transient retry progress");
            Capture((FrameworkElement)Content,"retrying");
            accounts.TestProgress(false);
            accounts.Demo([samples[0] with {Error=Accounts.Message(new AccountFailure("cli_timeout"))},samples[1]]);
            await Task.Delay(100);
            Assert(HasError && inbox.Count==2,"keep cached cards when offline");
            Capture((FrameworkElement)Content,"retry");
            accounts.Demo(samples);
            await Dispatcher.InvokeAsync(inbox.UpdateLayout, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
            for (int i=0;i<50 && Keyboard.Modifiers!=ModifierKeys.None;i++) await Task.Delay(100);
            Assert(inbox.Key(Key.Down),"Keyboard selection");
            // Let BringIntoView and its ScrollChanged event finish before pressing Space.
            await Dispatcher.InvokeAsync(inbox.UpdateLayout, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
            Assert(inbox.IsVisible && inbox.Key(Key.Space),"Keyboard preview shortcut");
            await Task.Delay(240);
            Assert(inbox.PreviewOpen,"Preview");
            inbox.Refresh();
            Assert(inbox.PreviewOpen,"preview stable across refresh");
            Capture(inbox.PreviewContent!,"preview");
            inbox.Key(Key.Escape);
            Assert(!inbox.PreviewOpen,"Close preview");
            inbox.SelectQueue(true);
            Capture((FrameworkElement)Content,"reviews");
            inbox.SelectQueue(false);
            inbox.MarkAllRead();
            Assert(inbox.Count==2 && inbox.Status=="pending","Read state");
            inbox.CheckPicker();
            Assert(inbox.Count==1,"Snooze");
            inbox.Done(inbox.Pending.Single().Id);
            inbox.Refresh();
            Assert(inbox.Count==0,"Done");
            for(int i=0;i<4;i++)
            {
                Settings(i);
                await Task.Delay(90);
                Capture((FrameworkElement)preferences!.Content,"settings"+i);
                preferences.Close();
            }
            dock.Open();
            dock.TogglePin();
            dock.Close();
            await Task.Delay(250);
            Assert(IsVisible && dock.Pinned,"Pin");
            dock.TogglePin();dock.Close();
            await Task.Delay(350);
            Assert(!IsVisible,"Hide");
            dock.Open();await Task.Delay(350);
            Assert(IsVisible,"Reopen");
            inbox.CheckParity();
            code=0;
        }
        catch(Exception ex)
        {
            if(Environment.GetEnvironmentVariable("PRADAR_TEST_OUTPUT") is string path)
                File.WriteAllText(Path.Combine(path,"failure.txt"),ex.ToString());
        }
        finally { Dispose();Application.Current.Shutdown(code); }
    }
}
