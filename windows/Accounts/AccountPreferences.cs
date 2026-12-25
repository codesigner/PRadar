using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using static PRadar.Ui;

namespace PRadar;

internal sealed partial class Accounts
{
    // Keep the most recently authenticated host and its public registration
    // across sign-out. Neither a password nor a session is stored here.
    private sealed class LoginPreferences
    {
        public bool OfferedCli { get; set; }
        public string LastServer { get; set; } = "";
        public Dictionary<string, string> Clients { get; set; } = new();
    }

    private readonly string preferenceFile = Path.Combine(Data, "login-options.dpapi");
    private LoginPreferences preferences = new();

    private static void WriteProtected(string path, object value)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(value);
        try { WriteAtomic(path, ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser)); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private void LoadPreferences()
    {
        try
        {
            if (!File.Exists(preferenceFile)) return;
            var bytes = ProtectedData.Unprotect(File.ReadAllBytes(preferenceFile), null, DataProtectionScope.CurrentUser);
            try
            {
                if (JsonSerializer.Deserialize<LoginPreferences>(bytes) is { Clients: not null, LastServer: not null } saved)
                    preferences = saved;
            }
            finally { CryptographicOperations.ZeroMemory(bytes); }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException or JsonException)
        {
            // This optional history must never block access to the session vault.
        }
    }

    private void SavePreferences()
    {
        try { WriteProtected(preferenceFile, preferences); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException) { }
    }

    internal bool OfferCli()
    {
        if (preferences.OfferedCli || demo || locked) return false;
        preferences.OfferedCli = true;
        SavePreferences();
        return sources.Count == 0;
    }

    internal string LastServer => AccountDialog.Server(preferences.LastServer) ??
        Sources.LastOrDefault(source => source.Host != "github.com")?.Host ?? "";

    internal string Client(string host)
    {
        var id = preferences.Clients.GetValueOrDefault(host);
        if (!string.IsNullOrEmpty(id) && Regex.IsMatch(id, @"\A[a-zA-Z0-9._~-]{1,128}\z")) return id;
        return sessions.Values.Where(a => Str(a, "host") == host)
            .Select(a => Str(a, "client_id")).LastOrDefault(c => c.Length > 0) ?? "";
    }

    private void RememberServer(JsonElement auth)
    {
        preferences.OfferedCli = true;
        string host = Str(auth, "host");
        if (host != "github.com")
        {
            preferences.LastServer = host;
            string id = Str(auth, "client_id");
            if (id.Length > 0) preferences.Clients[host] = id;
        }
        SavePreferences();
    }
}
