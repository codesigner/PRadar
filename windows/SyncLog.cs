using System;
using System.Diagnostics;
using System.IO;
using System.Text.Json;

namespace PRadar;

// Every field comes from an allowlist or a number. Do not log request payloads,
// user/server names, CLI output, exception messages, links or PR contents.
internal sealed class SyncLog
{
    static readonly object Gate = new();
    public static string DirectoryPath => Path.Combine(Ui.Data,"Logs");
    const long Limit = 512 * 1024;
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly string run = Guid.NewGuid().ToString("N")[..10];
    string stage = "start";
    public string Transport { get; }
    public static int Number(JsonElement obj,string key) =>
        obj.TryGetProperty(key,out var n) && n.ValueKind==JsonValueKind.Number && n.TryGetInt32(out var value) ? value : 0;

    public SyncLog(JsonElement config)
    {
        var auth=config.TryGetProperty("session",out var saved)?saved:config;
        string host=Accounts.Str(auth,"host");
        bool github=host=="github.com";
        var discover=Accounts.Str(config,"discover");
        Transport=discover is "gh" or "gt" ? discover : auth.TryGetProperty("cli_user",out _)?
            (github?"gh":"gt") : (github?"github":"gitea");
        string mode=discover!=""?"discovery":config.TryGetProperty("preview",out _)?"preview":
            config.TryGetProperty("login",out _)?"login":"refresh";
        Write($"start mode={mode} via={Transport} version={typeof(SyncLog).Assembly.GetName().Version}");
    }
    public static string Code(string value) => value switch
    {
        "cli" or "cli_missing" or "cli_launch" or "cli_timeout" or "cli_failed" or "cli_auth" or
        "cli_identity" or "timeout" or "dns" or "tls" or "connection" or "server_error" or "invalid_response" or
        "not_found" or "cache" or "request" or "network" or "server" or "auth" or "access" or "rate" or "partial" or
        "credentials" or "otp" or "scope" or "password_endpoint" or "password_redirect" or "password_disabled" or
        "token" or "client" or "discovery" or "incomplete" or "worker" or "vault" or "cancelled" => value,
        _=>"unexpected"
    };
    public void Stage(string name,int done,int total)
    {
        if (name is not ("teams" or "requested" or "reviewed" or "mentions" or "details" or "saving"))return;
        if(stage==name && done!=total && done%10!=0)return;
        stage=name;
        Write($"stage={name} done={done} total={total}");
    }
    public void Diagnostic(JsonElement obj)
    {
        var code=Code(Accounts.Str(obj,"diagnostic"));
        var op=Accounts.Str(obj,"operation");
        if(op is not ("account" or "teams" or "search" or "issues" or "comments" or "timeline" or "reviews" or "detail"))op="transport";
        Write($"warning stage={stage} op={op} code={code} http={Number(obj,"http")} exit={Number(obj,"exit")} page={Number(obj,"page")} pr={Number(obj,"pr")} attempt={Number(obj,"attempt")}");
    }
    public void End(string reason,int items=0,int roster=0,int failed=0) =>
        Write($"end stage={stage} result={(reason==""?"ok":Code(reason))} events={items} roster={roster} failed={failed}");
    void Write(string fields)
    {
        lock(Gate)
        {
            try
            {
                Directory.CreateDirectory(DirectoryPath);
                var path=Path.Combine(DirectoryPath,"sync.log");
                if(File.Exists(path) && new FileInfo(path).Length>=Limit)
                    File.Move(path,Path.Combine(DirectoryPath,"sync.previous.log"),true);
                File.AppendAllText(path,$"{DateTimeOffset.Now:O} run={run} ms={clock.ElapsedMilliseconds} {fields}\n");
            }
            catch(Exception e) when(e is IOException or UnauthorizedAccessException) { }
        }
    }
}
