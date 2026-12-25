using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using static PRadar.Ui;

namespace PRadar;

// All account state changes run on the dispatcher. A login is committed when
// the worker returns the verified identity, before the first (possibly slow) sync.
internal sealed partial class Accounts : IDisposable
{
    private readonly Dictionary<string, JsonElement> sessions = new();
    private readonly Dictionary<string, Source> sources = new();
    private readonly CancellationTokenSource shutdown = new();
    private readonly Dictionary<string, CancellationTokenSource> requests = new();
    private readonly Dictionary<string, CancellationTokenSource> previewLifetimes = new();
    private CancellationTokenSource? authorization;
    private readonly string vault = Path.Combine(Data, "accounts.dpapi");
    private readonly string cache = Path.Combine(Data, "Inbox");
    private bool locked, demo;
    private AccountDialog? dialog;
    internal event Action<AccountDialog?>? PageChanged;
    internal event Action? Authenticated;
    internal bool Showing => dialog!=null;
    internal bool Locked => locked;
    internal bool Working => dialog?.Working==true;
    internal void Back() => dialog?.Close();
    internal void WorkingChanged(AccountDialog page)
    {
        if (dialog == page) Changed?.Invoke();
    }
    public event Action? Changed;
    internal bool Refreshing => requests.Count > 0;
    public bool Busy => Refreshing || authorization != null;
    public IReadOnlyList<Source> Sources => sources.Values.ToArray();

    public Accounts()
    {
        LoadPreferences();
        try
        {
            if (!File.Exists(vault)) return;
            var bytes = ProtectedData.Unprotect(File.ReadAllBytes(vault), null, DataProtectionScope.CurrentUser);
            try
            {
                var records = JsonSerializer.Deserialize<Dictionary<string, JsonElement>>(bytes)
                    ?? throw new InvalidDataException();
                foreach (var (id, auth) in records)
                {
                    if (Id(auth) != id) throw new InvalidDataException();
                    sessions.Add(id, auth);
                    sources.Add(id, new(id, Str(auth, "host"), Str(auth, "username"), ReadCache(id), ""));
                }
            }
            finally { CryptographicOperations.ZeroMemory(bytes); }
        }
        catch
        {
            // Do not replace a vault that cannot be opened by this Windows user.
            locked = true;
            sessions.Clear();
            sources.Clear();
        }
    }

    internal static string Str(JsonElement obj, string key) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var val)
            && val.ValueKind == JsonValueKind.String ? val.GetString()! : "";

    private static string Id(JsonElement auth)
    {
        string host = Str(auth, "host");
        long uid = auth.GetProperty("uid").GetInt64();
        if (uid <= 0 || (host != "github.com" && AccountDialog.Server(host) != host)
            || string.IsNullOrEmpty(Str(auth, "username"))) throw new InvalidDataException();
        return host + "-" + uid.ToString(System.Globalization.CultureInfo.InvariantCulture);
    }

    private static string FileName(string id) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(id))).ToLowerInvariant() + ".json";

    private JsonElement? ReadCache(string id)
    {
        try
        {
            var obj = JsonSerializer.Deserialize<JsonElement>(File.ReadAllBytes(Path.Combine(cache, FileName(id))));
            if (Str(obj, "account") == id) return obj;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        return null;
    }

    private static void WriteAtomic(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temp, bytes);
            File.Move(temp, path, true);
        }
        finally { File.Delete(temp); }
    }

    private void Commit(string id, JsonElement? auth)
    {
        if (locked || demo) throw new InvalidOperationException();
        var next = new Dictionary<string, JsonElement>(sessions);
        if (auth is JsonElement value) next[id] = value;
        else next.Remove(id);
        WriteProtected(vault, next);
        if (previewLifetimes.Remove(id, out var previous))
        {
            previous.Cancel();
            previous.Dispose();
        }
        if (auth is JsonElement saved)
        {
            sessions[id] = saved;
            sources[id] = new(id, Str(saved, "host"), Str(saved, "username"),
                sources.GetValueOrDefault(id)?.Snapshot, "");
        }
        else
        {
            sessions.Remove(id);
            sources.Remove(id);
        }
    }

    internal void Disconnect(string id)
    {
        Commit(id, null);
        if (requests.Remove(id, out var sync)) sync.Cancel();
        foreach (var directory in new[] { cache, Path.Combine(Data, "Cache") })
        {
            try { File.Delete(Path.Combine(directory, FileName(id))); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        Changed?.Invoke();
    }

    public void Demo(IReadOnlyList<Source> samples)
    {
        demo = true;
        sessions.Clear();
        sources.Clear();
        foreach (var sample in samples) sources[sample.Id] = sample;
        Changed?.Invoke();
    }

    public void Start(Window owner)
    {
        if (demo) return;
        if (locked || sources.Count == 0) Show(owner);
        else _ = RefreshAsync();
    }

    public void Show(Window owner)
    {
        if (demo) return;
        if(dialog!=null)return;
        dialog=new AccountDialog(this,locked);
        dialog.Closed+=()=>{ dialog=null; PageChanged?.Invoke(null); };
        PageChanged?.Invoke(dialog);
    }

    public void Dispose()
    {
        if (shutdown.IsCancellationRequested) return;
        shutdown.Cancel();
        dialog?.Abort();
        foreach (var lifetime in previewLifetimes.Values) lifetime.Dispose();
        previewLifetimes.Clear();
        shutdown.Dispose();
    }

    public Task RefreshAsync()
    {
        if (demo || locked || shutdown.IsCancellationRequested) return Task.CompletedTask;
        return Task.WhenAll(sessions.Keys.ToArray().Where(id => !requests.ContainsKey(id)).Select(RefreshOne));
    }

    private async Task RefreshOne(string id)
    {
        using var request = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
        requests[id] = request;
        var host = sources[id].Host;
        sources[id] = sources[id] with { Error = "" };
        Changed?.Invoke();
        try
        {
            await Sync(new { host, session = sessions[id] }, host, id, null, request.Token);
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (!request.IsCancellationRequested && sources.TryGetValue(id, out var account))
                sources[id] = account with { Error = Message(e) };
        }
        finally
        {
            if (requests.GetValueOrDefault(id) == request) requests.Remove(id);
            Changed?.Invoke();
        }
    }

    internal async Task Login(object config, string host, AccountDialog view, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if (demo || locked || shutdown.IsCancellationRequested) return;
        using var request = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
        using var manual = cancellation.Register(request.Cancel);
        authorization?.Cancel();
        authorization = request;
        string? connected = null;
        Changed?.Invoke();
        try
        {
            await Sync(config, host, null, view, request.Token, id =>
            {
                // Once verified, the worker belongs to this account. Closing
                // the form or starting another login must not stop its sync.
                manual.Dispose();
                connected = id;
                authorization = null;
                if (requests.TryGetValue(id, out var previous)) previous.Cancel();
                requests[id] = request;
                RememberServer(sessions[id]);
                if (dialog == view) view.Abort();
                Authenticated?.Invoke();
            });
        }
        catch (Exception ex) when (connected != null)
        {
            if (!request.IsCancellationRequested && sources.TryGetValue(connected, out var account))
                sources[connected] = account with { Error = Message(ex) };
        }
        finally
        {
            if (authorization == request) authorization = null;
            if (connected != null && requests.GetValueOrDefault(connected) == request) requests.Remove(connected);
            Changed?.Invoke();
        }
    }

    private async Task Sync(object config, string host, string? id, AccountDialog? view, CancellationToken cancel,
        Action<string>? verified = null)
    {
        object key=new();
        Report(key,Describe("account",0,0));
        try {
        var snapshot = await Run(config, async (obj, input) =>
        {
            cancel.ThrowIfCancellationRequested();
            if (obj.TryGetProperty("progress", out _))
            {
                var current=Describe(Str(obj,"progress"),SyncLog.Number(obj,"done"),SyncLog.Number(obj,"total"));
                Report(key,current);
                view?.Progress(current.Text,current.Done,current.Total);
            }
            else if (obj.TryGetProperty("session", out var auth))
            {
                var who = Id(auth);
                if (host != Str(auth, "host") || (id != null && id != who)) throw new InvalidDataException();
                Commit(who, auth);
                if (id == null)
                {
                    verified?.Invoke(who);
                    view = null;
                }
                id = who;
                Changed?.Invoke();
            }
            else if (view != null && obj.TryGetProperty("url", out _))
                view.Authorize(host, Str(obj, "url"), Str(obj, "code"));
            else if (view != null && obj.TryGetProperty("next_otp", out _))
            {
                string next = await view.NextCode(cancel);
                await input.WriteLineAsync(next);
            }
        }, cancel);
        cancel.ThrowIfCancellationRequested();
        if (id == null || !snapshot.TryGetProperty("snapshot", out var data) || Str(data, "account") != id)
            throw new InvalidDataException();
        string problem = Str(data, "error");
        if (problem == "partial")
        {
            problem = T("PRs that failed to load: %ld. Retrying automatically.").Replace("%ld", data.GetProperty("failedCount").ToString());
            if(Str(data,"detailError") is {Length:>0} error) problem+=" "+Problem(error);
        }
        else if (problem.Length > 0) problem = Problem(problem);
        sources[id] = sources[id] with { Login = Str(data, "login"), Snapshot = data, Error = problem };
        try { WriteAtomic(Path.Combine(cache, FileName(id)), JsonSerializer.SerializeToUtf8Bytes(data)); }
        catch(Exception e) when(e is IOException or UnauthorizedAccessException) {
            sources[id]=sources[id] with {Error=Problem("cache")};
            new SyncLog(JsonSerializer.SerializeToElement(config)).End("cache");
        }
        } finally {Report(key,null);}
    }

    public async Task<JsonElement?> PreviewAsync(string id, string repo, int number)
    {
        if (!sessions.TryGetValue(id, out var session) || shutdown.IsCancellationRequested) return null;
        try
        {
            if (!previewLifetimes.TryGetValue(id, out var lifetime))
                previewLifetimes[id] = lifetime = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(75));
            var result = await Run(new { preview = repo, number, session }, null, timeout.Token);
            return !timeout.IsCancellationRequested && sessions.ContainsKey(id) ? result : null;
        }
        catch { return null; }
    }

    internal bool IsCli(string id) => sessions[id].TryGetProperty("cli_user", out _);

    static async Task<JsonElement> Worker(JsonElement config, Func<JsonElement, StreamWriter, Task>? update, CancellationToken cancel,SyncLog log)
    {
        cancel.ThrowIfCancellationRequested();
        var root = AppContext.BaseDirectory;
        var info = new ProcessStartInfo(Path.Combine(root, "python", "python.exe"))
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = root,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8
        };
        foreach (var arg in new[] { "-E", "-s", "-B", "-X", "utf8", Path.Combine(root, "feed.py") })
            info.ArgumentList.Add(arg);
        using var proc = Process.Start(info) ?? throw new IOException();
        static void Stop(Process child)
        {
            try { if (!child.HasExited) child.Kill(true); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception or AggregateException) { }
        }
        using var stop = cancel.Register(() => Stop(proc));
        try
        {
            proc.BeginErrorReadLine(); // Keep the pipe drained without exposing request details.
            var payload=config.Deserialize<Dictionary<string,JsonElement>>()!;
            payload["progress"]=JsonSerializer.SerializeToElement(true);
            await proc.StandardInput.WriteLineAsync(JsonSerializer.Serialize(payload));
            JsonElement last = default;
            while (await proc.StandardOutput.ReadLineAsync(cancel) is { } line)
            {
                cancel.ThrowIfCancellationRequested();
                var obj = JsonSerializer.Deserialize<JsonElement>(line);
                if(obj.TryGetProperty("diagnostic",out _)){ log.Diagnostic(obj);continue; }
                if(obj.TryGetProperty("progress",out _)){
                    log.Stage(Str(obj,"progress"),SyncLog.Number(obj,"done"),SyncLog.Number(obj,"total"));
                    if(update!=null)await update(obj,proc.StandardInput);
                    continue;
                }
                if (obj.TryGetProperty("failure", out _)) throw new AccountFailure(SyncLog.Code(Str(obj, "failure")));
                if (obj.TryGetProperty("session", out _) || obj.TryGetProperty("url", out _) || obj.TryGetProperty("next_otp", out _))
                {
                    if (update == null) throw new InvalidDataException();
                    await update(obj, proc.StandardInput);
                }
                else last = obj;
            }
            await proc.WaitForExitAsync(cancel);
            cancel.ThrowIfCancellationRequested();
            if (proc.ExitCode != 0 || last.ValueKind != JsonValueKind.Object) throw new AccountFailure("worker");
            return last;
        }
        finally { Stop(proc); }
    }

    internal static string Message(Exception e) => e switch
    {
        AccountFailure failure => Problem(failure.Message),
        InvalidDataException or JsonException => Problem("invalid_response"),
        System.ComponentModel.Win32Exception or IOException => Problem("worker"),
        UnauthorizedAccessException or CryptographicException => T("Cannot access the local token file. Check its permissions."),
        _ => Problem("unexpected")
    };
    private static string Problem(string code) => T(code switch
    {
        "cli_missing" => "CLI not found. Install gh or gt and restart PRadar.",
        "cli_launch" => Local("Windows could not start the CLI. Check its installation.","Windows 无法启动命令行工具，请检查安装。","Windows 無法啟動命令列工具，請檢查安裝。"),
        "cli_timeout" => "The CLI timed out. Retry when the connection is stable.",
        "cli_identity" => "The active CLI account changed. Switch back or reconnect.",
        "cli_auth" => "CLI authentication failed. Sign in again using gh or gt.",
        "cli" or "cli_failed" => Local("CLI request failed. Retry or see the diagnostic log in Settings.","命令行请求失败，请重试或在设置中查看诊断日志。","命令列請求失敗，請重試或在設定中查看診斷記錄。"),
        "timeout" => "Server response timed out. Retry later.",
        "tls" => "TLS connection failed. Check the server certificate.",
        "dns" => "Cannot resolve server name. Check DNS or VPN.",
        "connection" => "Connection failed. Check your network or VPN.",
        "server_error" => "Server error (5xx). Retry later.",
        "not_found" => "Resource unavailable (404). Check the address and access.",
        "invalid_response" => Local("Unexpected response format. See diagnostic log.","返回数据格式异常，请查看诊断日志。","回應資料格式異常，請查看診斷記錄。"),
        "cache" => "Cannot read or save the local cache. Check disk space and file access.",
        "worker" => "Sync process failed. Check the bundled Python files.",
        "request" => Local("API request failed. See diagnostic log.","API 请求失败，请查看诊断日志。","API 請求失敗，請查看診斷記錄。"),
        "otp" => "Gitea requires a valid two-factor code. Enter a fresh six-digit code.",
        "scope" => "This Gitea instance rejected the requested read-only permissions. Try browser sign-in.",
        "password_endpoint" => "Gitea could not find the user or token endpoint (404). Check the server and username.",
        "password_redirect" => "The server redirected password sign-in. Check the hostname or use browser sign-in for SSO.",
        "credentials" => "Check your Gitea username or email, password and two-factor code.",
        "password_disabled" => "Gitea could not create a read-only token. Try browser sign-in or use a token under Advanced.",
        "token" => "Check the Gitea token and its permissions.",
        "client" => "Browser sign-in is unavailable in this build.",
        "auth" => "Authorization expired or declined. Sign in again.",
        "access" => "Check repository and organization access.",
        "rate" => "API rate limit reached. Will retry automatically.",
        "incomplete" => "GitHub search results were incomplete.",
        "network" => "Sync failed. Check your network connection.",
        _ => Local("Sync failed. See the diagnostic log in Settings.","同步失败，请在设置中查看诊断日志。","同步失敗，請在設定中查看診斷記錄。")
    });
}

internal sealed class AccountFailure(string code) : Exception(code);
