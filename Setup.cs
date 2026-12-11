// GS.Shadow.Folder-Setup.exe — установщик и обновлятор.
//   Без параметров: окно установки.
//   /update "<папка>": тихое обновление из программы — ждёт её закрытия, ставит файлы и запускает снова.
// Профили (ProgramData\GS.SPY) и хранилища (GS.SPY.Data на дисках) установщик не трогает.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Management;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("GS.Shadow.Folder Setup")]
[assembly: AssemblyProduct("GS.Shadow.Folder")]
[assembly: AssemblyCompany("Grubaka")]
[assembly: AssemblyVersion(BuildInfo.AssemblyVersion)]
[assembly: AssemblyFileVersion(BuildInfo.AssemblyVersion)]
[assembly: AssemblyInformationalVersion(BuildInfo.Version)]

static class Installer
{
    public const string AppName = "GS.Shadow.Folder";
    public const string LauncherName = "GS.Shadow.Folder.exe";
    public static readonly string Company = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Grubaka");
    public static readonly string DefaultDir = Path.Combine(Company, AppName);
    // Старая версия под прежним именем — её заменяем
    public static readonly string OldDir = Path.Combine(Company, "GS.SHADOW");
    static readonly string[] OldFiles = { "GS.SHADOW.exe", "GS.SPY.exe", "SecretFolders.ps1", "Vault.psm1", "ProfileCrypto.cs", "VirtualDisk.cs",
        "GS.SHADOW-Character.png", "GS.SecretFolder-Detective-Safe.png", "Self-test.log", "SelfTest.ps1" };

    // Пусто — папка подходит; иначе — почему нет
    public static string CheckDir(string dir)
    {
        if (string.IsNullOrWhiteSpace(dir) || !Path.IsPathRooted(dir)) return "Укажите полный путь к папке.";
        try { dir = Path.GetFullPath(dir.Trim()).TrimEnd('\\'); } catch { return "Неверный путь к папке."; }
        if (dir.StartsWith(@"\\")) return "Выберите папку на локальном диске.";
        var drive = new DriveInfo(Path.GetPathRoot(dir));
        if (drive.DriveType != DriveType.Fixed) return "Выберите папку на локальном диске.";
        if (string.Equals(Path.GetPathRoot(dir).TrimEnd('\\'), dir, StringComparison.OrdinalIgnoreCase)) return "Выберите папку внутри диска.";
        if (dir.IndexOf(@"\GS.SPY.Data", StringComparison.OrdinalIgnoreCase) >= 0) return "Выберите папку установки вне каталога хранилищ.";
        for (var p = dir; p != null && p.Length > 3; p = Path.GetDirectoryName(p))
            if (Directory.Exists(p) && (File.GetAttributes(p) & FileAttributes.ReparsePoint) != 0)
                return "Выберите папку без символических ссылок в пути.";
        return null;
    }

    // Запущенные окна программы (любая установка): powershell с SecretFolders.ps1
    public static int RunningCount()
    {
        int n = 0;
        try
        {
            using (var s = new ManagementObjectSearcher("SELECT CommandLine FROM Win32_Process WHERE Name = 'powershell.exe'"))
                foreach (ManagementObject mo in s.Get())
                {
                    var cl = Convert.ToString(mo["CommandLine"]);
                    if (cl.IndexOf("SecretFolders.ps1", StringComparison.OrdinalIgnoreCase) >= 0) n++;
                }
        }
        catch { }
        return n;
    }

    // Ждём, пока программа закроется; если не закрылась — просим пользователя
    public static bool WaitAppClosed(IWin32Window owner, int waitSeconds)
    {
        for (int i = 0; i < waitSeconds * 2 && RunningCount() > 0; i++) Thread.Sleep(500);
        while (RunningCount() > 0)
        {
            var r = MessageBox.Show(owner, AppName + " сейчас открыт.\n\nОтключите хранилища и закройте окно программы, затем нажмите «Повторить».",
                AppName, MessageBoxButtons.RetryCancel, MessageBoxIcon.Warning);
            if (r != DialogResult.Retry) return false;
        }
        return true;
    }

    public static void Install(string dir)
    {
        dir = Path.GetFullPath(dir.Trim()).TrimEnd('\\');
        Directory.CreateDirectory(dir);
        using (var s = typeof(Installer).Assembly.GetManifestResourceStream("payload.zip"))
        using (var zip = new ZipArchive(s, ZipArchiveMode.Read))
            foreach (var e in zip.Entries)
            {
                if (string.IsNullOrEmpty(e.Name)) continue;
                var target = Path.GetFullPath(Path.Combine(dir, e.FullName));
                if (!target.StartsWith(dir + "\\", StringComparison.OrdinalIgnoreCase)) continue;
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                var tmp = target + ".new";
                e.ExtractToFile(tmp, true);
                if (File.Exists(target)) File.Delete(target);
                File.Move(tmp, target);
            }
        // Под старым именем запускатель больше не нужен
        foreach (var old in new[] { "GS.SHADOW.exe", "GS.SPY.exe" })
            try { var p = Path.Combine(dir, old); if (File.Exists(p)) File.Delete(p); } catch { }
        RemoveOldInstall(dir);
        CreateShortcuts(Path.Combine(dir, LauncherName));
    }

    // Старая установка GS.SHADOW: удаляем только её известные файлы и пустую папку
    static void RemoveOldInstall(string newDir)
    {
        if (string.Equals(OldDir.TrimEnd('\\'), newDir, StringComparison.OrdinalIgnoreCase) || !Directory.Exists(OldDir)) return;
        foreach (var f in OldFiles) try { var p = Path.Combine(OldDir, f); if (File.Exists(p)) File.Delete(p); } catch { }
        try { foreach (var d in Directory.GetDirectories(OldDir, "self-test-*")) Directory.Delete(d, true); } catch { }
        try { if (Directory.GetFileSystemEntries(OldDir).Length == 0) Directory.Delete(OldDir); } catch { }
    }

    static IEnumerable<string> ShortcutDirs()
    {
        yield return Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory);
        yield return Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms);
        yield return Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        yield return Environment.GetFolderPath(Environment.SpecialFolder.Programs);
    }

    static void CreateShortcuts(string launcher)
    {
        var shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic sh = shell;
        // Убираем ярлыки старых имён
        foreach (var d in ShortcutDirs())
            foreach (var name in new[] { "GS.SHADOW.lnk", "GS.SPY.lnk" })
                try { var p = Path.Combine(d, name); if (File.Exists(p)) File.Delete(p); } catch { }
        int made = 0;
        foreach (var d in new[] { Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory),
                                  Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms) })
        {
            if (string.IsNullOrEmpty(d)) continue;
            var path = Path.Combine(d, AppName + ".lnk");
            if (File.Exists(path) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) throw new Exception("Путь к ярлыку занят символической ссылкой.");
            dynamic lnk = sh.CreateShortcut(path);
            lnk.TargetPath = launcher;
            lnk.WorkingDirectory = Path.GetDirectoryName(launcher);
            lnk.IconLocation = launcher + ",0";
            lnk.Description = AppName + " — зашифрованные хранилища";
            lnk.Save();
            made++;
        }
        if (made == 0) throw new Exception("Windows не вернула путь к папке ярлыков.");
    }

    public static void Launch(string dir)
    {
        var exe = Path.Combine(dir, LauncherName);
        Process.Start(new ProcessStartInfo(exe) { WorkingDirectory = dir, UseShellExecute = true });
    }
}

class SetupWindow : Form
{
    static readonly Color Bg = Color.FromArgb(21, 15, 32), Card = Color.FromArgb(35, 20, 52), Text1 = Color.FromArgb(245, 235, 255),
        Muted = Color.FromArgb(200, 176, 221), Accent = Color.FromArgb(228, 182, 255), Btn = Color.FromArgb(66, 41, 93), BtnHi = Color.FromArgb(138, 63, 196);
    readonly TextBox folder = new TextBox();
    readonly Button install, launch, close, browse;
    readonly Label status = new Label();
    string installedDir;

    Button MakeButton(string text, bool primary)
    {
        var b = new Button { Text = text, FlatStyle = FlatStyle.Flat, BackColor = primary ? BtnHi : Btn, ForeColor = Text1, AutoSize = true,
            Padding = new Padding(10, 4, 10, 4), Cursor = Cursors.Hand, Margin = new Padding(0, 0, 8, 0) };
        b.FlatAppearance.BorderColor = Color.FromArgb(118, 84, 151);
        return b;
    }

    public SetupWindow()
    {
        Text = Installer.AppName + " — установка";
        Font = new Font("Segoe UI", 10f);
        BackColor = Bg; ForeColor = Text1;
        FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(620, 330);
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        var title = new Label { Text = Installer.AppName, Font = new Font("Segoe UI", 24f, FontStyle.Bold), ForeColor = Accent, AutoSize = true, Location = new Point(24, 16) };
        var ver = new Label { Text = "Версия " + BuildInfo.Version, ForeColor = Muted, AutoSize = true, Location = new Point(28, 62) };
        var about = new Label { Text = "Зашифрованные хранилища для Windows. Каждое открывается своим паролем как отдельный диск.",
            ForeColor = Muted, Location = new Point(28, 88), Size = new Size(570, 40) };
        var cap = new Label { Text = "Папка установки", AutoSize = true, Location = new Point(28, 134) };
        folder.Location = new Point(28, 158); folder.Width = 470; folder.BackColor = Card; folder.ForeColor = Text1; folder.BorderStyle = BorderStyle.FixedSingle;
        folder.Text = Installer.DefaultDir;
        browse = MakeButton("Обзор…", false); browse.Location = new Point(506, 154);
        browse.Click += delegate
        {
            using (var d = new FolderBrowserDialog { Description = "Выберите папку, в которую установить " + Installer.AppName })
                if (d.ShowDialog(this) == DialogResult.OK) { folder.Text = d.SelectedPath; Refresh2(); }
        };
        folder.TextChanged += delegate { Refresh2(); };

        var note = new Label { Text = "Профили и хранилища лежат отдельно от программы — установка и обновление их не затрагивают.",
            ForeColor = Muted, Location = new Point(28, 192), Size = new Size(570, 40) };
        status.Location = new Point(28, 232); status.Size = new Size(570, 40); status.ForeColor = Accent;

        var bar = new FlowLayoutPanel { Location = new Point(24, 278), Size = new Size(580, 44), BackColor = Bg };
        install = MakeButton("Установить", true);
        launch = MakeButton("Запустить", false); launch.Enabled = false;
        close = MakeButton("Закрыть", false);
        install.Click += delegate { DoInstall(); };
        launch.Click += delegate { Installer.Launch(installedDir); Close(); };
        close.Click += delegate { Close(); };
        bar.Controls.AddRange(new Control[] { install, launch, close });

        Controls.AddRange(new Control[] { title, ver, about, cap, folder, browse, note, status, bar });
        Refresh2();
    }

    void Refresh2()
    {
        var dir = folder.Text.Trim();
        bool exists = false;
        try { exists = File.Exists(Path.Combine(dir, "SecretFolders.ps1")); } catch { }
        install.Text = exists ? "Обновить" : "Установить";
        status.Text = !exists && Directory.Exists(Installer.OldDir)
            ? "Найдена прежняя версия GS.SHADOW — она будет заменена. Ваши хранилища и пароли останутся."
            : "";
    }

    void DoInstall()
    {
        var dir = folder.Text.Trim();
        var why = Installer.CheckDir(dir);
        if (why != null) { MessageBox.Show(this, why, Installer.AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
        if (!Installer.WaitAppClosed(this, 0)) return;
        bool update = File.Exists(Path.Combine(dir, "SecretFolders.ps1"));
        try
        {
            Cursor = Cursors.WaitCursor;
            Installer.Install(dir);
            installedDir = Path.GetFullPath(dir).TrimEnd('\\');
            status.Text = (update ? Installer.AppName + " обновлён." : Installer.AppName + " установлен.") + " Ярлыки — на рабочем столе и в меню «Пуск».";
            launch.Enabled = true; install.Enabled = false;
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, "Не удалось установить:\n" + ex.Message, Installer.AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
        finally { Cursor = Cursors.Default; }
    }
}

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        if (args.Length >= 2 && args[0] == "/update")
        {
            // Обновление из программы: она уже закрывается
            var dir = args[1].Trim().Trim('"').TrimEnd('\\');
            try
            {
                if (Installer.CheckDir(dir) != null || !File.Exists(Path.Combine(dir, "SecretFolders.ps1"))) dir = Installer.DefaultDir;
                if (!Installer.WaitAppClosed(null, 60)) return;
                Installer.Install(dir);
                Installer.Launch(dir);
            }
            catch (Exception ex)
            {
                MessageBox.Show("Не удалось обновить " + Installer.AppName + ":\n" + ex.Message, Installer.AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            return;
        }
        Application.Run(new SetupWindow());
    }
}
