using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using static PRadar.Ui;

namespace PRadar;

internal sealed partial class Accounts
{
    public event Action? ProgressChanged;
    readonly Dictionary<object,(string Text,int Done,int Total)> stages=new();
    public (string Text,int Done,int Total) Progress {get;private set;}=(T("Syncing…"),0,0);
    internal static string Local(string en,string cn,string tw)=>!Zh?en:T("Accounts")=="账号"?cn:tw;
    internal static (string Text,int Done,int Total) Describe(string stage,int done,int total)
    {
        string label=stage switch {
            "teams"=>T("Loading teams"),
            "requested"=>T("Finding review requests"),
            "reviewed"=>T("Finding reviewed PRs"),
            "mentions"=>T("Finding mentions"),
            "details"=>T("Checking PRs"),
            "retrying"=>T("Retrying") + $"  {done}/{total}",
            "saving"=>T("Saving results"),
            "account"=>T("Checking account"),
            _=>T("Syncing…")
        };
        if(stage!="details" || total<=0)return (label,0,0);
        done=Math.Clamp(done,0,total);
        return ($"{label}  {done}/{total}",done,total);
    }
    void Report(object key,(string Text,int Done,int Total)? value)
    {
        if(value.HasValue) stages[key]=value.Value;
        else stages.Remove(key);
        Progress=value ?? (stages.Count>0 ? stages.Values.Last() : (T("Syncing…"),0,0));
        ProgressChanged?.Invoke();
    }

    internal static async Task<JsonElement> Run(object config, Func<JsonElement, StreamWriter, Task>? update, CancellationToken cancel)
    {
        var request=JsonSerializer.SerializeToElement(config);
        var log=new SyncLog(request);
        try {
            var result=await Worker(request,update,cancel,log);
            if(result.TryGetProperty("snapshot",out var data)){
                string err=Str(data,"error");
                log.End(err,data.GetProperty("items").GetArrayLength(),data.GetProperty("roster").GetArrayLength(),SyncLog.Number(data,"failedCount"));
            } else log.End("");
            return result;
        }
        catch(Exception e) {
            log.End(e switch {
                AccountFailure f=>f.Message,OperationCanceledException=>"cancelled",
                JsonException or InvalidDataException=>"invalid_response",
                CryptographicException or UnauthorizedAccessException=>"vault",
                _=>"worker"});
            throw;
        }
    }
}
