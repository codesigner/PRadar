using System;
using System.IO;
using System.Runtime.InteropServices;

namespace PRadar;

// Only called in response to the Open at login checkbox.
static class Startup
{
    static string Link => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup),"PRadar.lnk");
    public static bool Enabled
    {
        get => File.Exists(Link);
        set
        {
            if(Ui.Demo || value==Enabled) return;
            if(!value) { File.Delete(Link); return; }
            var type=Type.GetTypeFromProgID("WScript.Shell",true)!;
            dynamic shell=Activator.CreateInstance(type)!;
            try
            {
                dynamic shortcut=shell.CreateShortcut(Link);
                try
                {
                    shortcut.TargetPath=Environment.ProcessPath!;
                    shortcut.Arguments="--startup";
                    shortcut.WorkingDirectory=AppContext.BaseDirectory;
                    shortcut.Description="PRadar";
                    shortcut.Save();
                }
                finally { Marshal.ReleaseComObject(shortcut); }
            }
            finally { Marshal.ReleaseComObject(shell); }
        }
    }
}
