// GS.Shadow.Folder.exe — запускает окно программы (SecretFolders.ps1) без консоли.
// Права администратора скрипт запрашивает сам (нужны для подключения виртуальных дисков).
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("GS.Shadow.Folder")]
[assembly: AssemblyProduct("GS.Shadow.Folder")]
[assembly: AssemblyCompany("Grubaka")]
[assembly: AssemblyVersion(BuildInfo.AssemblyVersion)]
[assembly: AssemblyFileVersion(BuildInfo.AssemblyVersion)]
[assembly: AssemblyInformationalVersion(BuildInfo.Version)]

static class Program
{
    [STAThread]
    static void Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "SecretFolders.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("Переустановите GS.Shadow.Folder: файл приложения отсутствует.", "GS.Shadow.Folder",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        var psi = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
            "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"");
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        Process.Start(psi);
    }
}
