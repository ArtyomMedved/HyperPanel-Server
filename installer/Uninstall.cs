using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.Versioning;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
[assembly: TargetFramework(".NETFramework,Version=v4.7.1")]
[assembly: AssemblyTitle("HyperPanel Server Uninstall")]
[assembly: AssemblyDescription("Удаление HyperPanel Server")]
[assembly: AssemblyVersion("0.3.0.31")]
[assembly: AssemblyInformationalVersion("0.3.0-beta.3.1")]

class UninstallForm : Form {
    readonly string scriptPath;
    readonly CheckBox removeData = new CheckBox();
    readonly Button go = new Button();
    readonly Button cancel = new Button();
    readonly ProgressBar bar = new ProgressBar();
    readonly TextBox log = new TextBox();
    Label message;
    bool working, finished;

    static Color HexColor(string hex) {
        return System.Drawing.Color.FromArgb(
            Convert.ToInt32(hex.Substring(0, 2), 16),
            Convert.ToInt32(hex.Substring(2, 2), 16),
            Convert.ToInt32(hex.Substring(4, 2), 16));
    }

    T Place<T>(T c, int x, int y, int w, int h, string title) where T : Control {
        c.SetBounds(x, y, w, h);
        c.Text = title;
        Controls.Add(c);
        return c;
    }

    Label Line(int y, int height, string text) {
        var label = Place(new Label(), 32, y, 592, height, text);
        return label;
    }

    public UninstallForm(string scriptPath) {
        this.scriptPath = scriptPath;
        Text = "HyperPanel Server  •  Удаление";
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Font = new Font("Segoe UI", 10);
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(660, 620);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = System.Drawing.Color.FromArgb(14, 24, 37);
        ForeColor = System.Drawing.Color.White;

        Line(22, 24, "HYPERPANEL    /    SERVER                                    УДАЛЕНИЕ").ForeColor =
            System.Drawing.Color.FromArgb(118, 230, 210);
        Line(57, 48, "Удаление HyperPanel Server").Font =
            new Font("Segoe UI", 21, FontStyle.Bold);
        Line(114, 86,
            "Будут удалены служба HyperPanel, задача агента рабочего стола, правило брандмауэра, " +
            "маршрут Tailscale Serve, членство в Hyper-V Administrators, файлы программы и локальные данные.\r\n" +
            "Виртуальные машины, диски и папка HyperPanelData по умолчанию сохраняются.");

        removeData.SetBounds(32, 208, 592, 38);
        removeData.Text = "Также удалить виртуальные машины HyperPanel и папку HyperPanelData";
        removeData.ForeColor = System.Drawing.Color.FromArgb(255, 208, 139);
        Controls.Add(removeData);

        var note = Line(250, 40,
            "При удалении данных будут удалены только ВМ HyperPanel. Чужие ВМ, диски и подключённые коммутаторы Hyper-V сохраняются.");
        note.Font = new Font("Segoe UI", 9);
        note.ForeColor = System.Drawing.Color.LightSteelBlue;

        message = Line(298, 44, "Нажмите «Удалить», чтобы продолжить.");
        message.Font = new Font(Font, FontStyle.Bold);
        message.ForeColor = System.Drawing.Color.FromArgb(118, 230, 210);

        bar.SetBounds(32, 348, 590, 6);
        bar.Visible = false;
        Controls.Add(bar);

        log.SetBounds(32, 366, 590, 170);
        log.Multiline = true;
        log.ReadOnly = true;
        log.WordWrap = true;
        log.ScrollBars = ScrollBars.Vertical;
        log.BackColor = System.Drawing.Color.FromArgb(9, 18, 29);
        log.ForeColor = System.Drawing.Color.FromArgb(215, 225, 238);
        log.Font = new Font("Consolas", 9);
        log.Text = "Журнал удаления появится здесь.";
        log.TabStop = false;
        Controls.Add(log);

        cancel.SetBounds(32, 552, 180, 48);
        cancel.Text = "Отмена";
        cancel.FlatStyle = FlatStyle.Flat;
        cancel.BackColor = System.Drawing.Color.FromArgb(24, 38, 58);
        cancel.FlatAppearance.BorderColor = System.Drawing.Color.FromArgb(62, 84, 110);
        cancel.Click += delegate { Close(); };
        Controls.Add(cancel);

        go.SetBounds(224, 552, 398, 48);
        go.Text = "Удалить";
        go.FlatStyle = FlatStyle.Flat;
        go.BackColor = HexColor("76E6D2");
        go.ForeColor = BackColor;
        go.Font = new Font(Font, FontStyle.Bold);
        go.FlatAppearance.BorderSize = 0;
        go.Click += StartUninstall;
        Controls.Add(go);
        AcceptButton = cancel;
        CancelButton = cancel;
        ActiveControl = cancel;

        FormClosing += (s, e) => { if (working) e.Cancel = true; };
    }

    void SetLog(string text, bool error) {
        log.ForeColor = error
            ? System.Drawing.Color.FromArgb(255, 180, 160)
            : System.Drawing.Color.FromArgb(215, 225, 238);
        log.Text = text;
        log.SelectionStart = log.TextLength;
        log.ScrollToCaret();
    }

    void Finish(string status, string text, bool error) {
        working = false;
        finished = true;
        bar.Style = ProgressBarStyle.Blocks;
        bar.Visible = false;
        removeData.Enabled = false;
        cancel.Visible = false;
        message.Text = status;
        message.ForeColor = error
            ? System.Drawing.Color.FromArgb(255, 180, 160)
            : System.Drawing.Color.FromArgb(118, 230, 210);
        SetLog(text, error);
        go.Enabled = true;
        go.Text = "Закрыть";
        AcceptButton = go;
    }

    async void StartUninstall(object sender, EventArgs e) {
        if (working) return;
        if (finished) { Close(); return; }
        bool removeVms = removeData.Checked;
        if (removeVms && MessageBox.Show(this,
                "Удалить виртуальные машины HyperPanel, их диски и папку HyperPanelData?\r\n\r\n" +
                "Это действие необратимо. Виртуальные машины и диски, не принадлежащие HyperPanel, сохранятся.",
                "Удаление данных HyperPanel", MessageBoxButtons.YesNo, MessageBoxIcon.Warning,
                MessageBoxDefaultButton.Button2) != DialogResult.Yes) {
            return;
        }

        working = true;
        go.Enabled = false;
        cancel.Enabled = false;
        removeData.Enabled = false;
        bar.Style = ProgressBarStyle.Marquee;
        bar.Visible = true;
        message.Text = removeVms ? "Удаление HyperPanel, ВМ и данных…" : "Удаление HyperPanel…";
        message.ForeColor = System.Drawing.Color.FromArgb(118, 230, 210);
        log.ForeColor = System.Drawing.Color.FromArgb(215, 225, 238);
        log.Text = "Выполняется удаление. Не закрывайте окно…";

        string powershell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(powershell)) {
            Finish("Не удалось запустить удаление.", "Не найден Windows PowerShell 5.1: " + powershell, true);
            return;
        }
        if (!File.Exists(scriptPath)) {
            Finish("Не удалось запустить удаление.", "Не найден встроенный скрипт удаления: " + scriptPath, true);
            return;
        }
        try {
            ScriptResult result = await Task.Run(() => RunScript(powershell, scriptPath, removeVms));
            string output = result.Output.Trim();
            if (output.Length == 0) output = result.ExitCode == 0 ? "Удаление завершено." : "Скрипт завершился с ошибкой.";
            if (result.ExitCode == 0) {
                Finish("Удаление завершено.", output, false);
            } else {
                Finish("Удаление завершено с ошибками. Проверьте журнал.", output, true);
            }
        } catch (Exception ex) {
            Finish("Не удалось запустить удаление.", ex.Message, true);
        }
    }

    class ScriptResult {
        public int ExitCode;
        public string Output;
    }

    static ScriptResult RunScript(string powershell, string script, bool removeVms) {
        string arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + script + "\"";
        if (removeVms) arguments += " -RemoveVMsAndData";
        var info = new ProcessStartInfo(powershell, arguments) {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = new UTF8Encoding(false),
            StandardErrorEncoding = new UTF8Encoding(false),
            WindowStyle = ProcessWindowStyle.Hidden,
            WorkingDirectory = Path.GetDirectoryName(script)
        };
        var output = new StringBuilder();
        object gate = new object();
        DataReceivedEventHandler receive = delegate(object sender, DataReceivedEventArgs e) {
            if (e.Data == null) return;
            lock (gate) { output.AppendLine(e.Data); }
        };
        using (var process = new Process { StartInfo = info }) {
            process.OutputDataReceived += receive;
            process.ErrorDataReceived += receive;
            if (!process.Start()) throw new InvalidOperationException("Не удалось запустить Windows PowerShell.");
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            process.WaitForExit();
            string text;
            lock (gate) { text = output.ToString(); }
            return new ScriptResult { ExitCode = process.ExitCode, Output = text };
        }
    }
}

static class Program {
    static bool IsAdministrator() {
        try {
            return new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator);
        } catch { return false; }
    }

    static int CheckScript() {
        using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Uninstall.ps1")) {
            if (stream == null) {
                Console.Error.WriteLine("Missing embedded Uninstall.ps1");
                return 1;
            }
            using (var reader = new StreamReader(stream, Encoding.UTF8, true)) {
                string script = reader.ReadToEnd();
                if (!script.StartsWith("#Requires -Version 5.1", StringComparison.Ordinal) ||
                    !script.Contains("function Invoke-HyperPanelUninstall") ||
                    !script.Contains("[switch]$RemoveVMsAndData")) {
                    Console.Error.WriteLine("Invalid embedded Uninstall.ps1");
                    return 1;
                }
            }
        }
        return 0;
    }

    static void SafeDelete(string directory) {
        try {
            if (Directory.Exists(directory)) Directory.Delete(directory, true);
        } catch { }
    }

    static int Launch() {
        string tempDir = Path.Combine(Path.GetTempPath(), "HyperPanel-Uninstall-" + Guid.NewGuid().ToString("N"));
        try {
            Directory.CreateDirectory(tempDir);
            string copy = Path.Combine(tempDir, "uninstall.exe");
            File.Copy(Application.ExecutablePath, copy, true);
            string script = Path.Combine(tempDir, "Uninstall.ps1");
            using (Stream resource = Assembly.GetExecutingAssembly().GetManifestResourceStream("Uninstall.ps1")) {
                if (resource == null) throw new InvalidOperationException("В uninstall.exe не встроен скрипт удаления.");
                using (FileStream file = File.Create(script)) resource.CopyTo(file);
            }
            var info = new ProcessStartInfo(copy) {
                UseShellExecute = true,
                Arguments = "--run",
                WorkingDirectory = tempDir
            };
            if (!IsAdministrator()) info.Verb = "runas";
            Process.Start(info);
            return 0;
        } catch (Win32Exception ex) {
            SafeDelete(tempDir);
            if (ex.NativeErrorCode == 1223) {
                MessageBox.Show("Для удаления HyperPanel нужны права администратора.", "HyperPanel",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return 1;
            }
            MessageBox.Show(ex.Message, "HyperPanel", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        } catch (Exception ex) {
            SafeDelete(tempDir);
            MessageBox.Show(ex.Message, "HyperPanel", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static void ScheduleCleanup(string directory) {
        try {
            string escaped = directory.Replace("'", "''");
            string command =
                "Start-Sleep -Milliseconds 800; " +
                "for ($i = 0; $i -lt 20; $i++) { try { " +
                "if (!(Test-Path -LiteralPath '" + escaped + "')) { break }; " +
                "Remove-Item -LiteralPath '" + escaped + "' -Recurse -Force -ErrorAction Stop; break " +
                "} catch { Start-Sleep -Milliseconds 250 } }";
            string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(command));
            string powershell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            Process.Start(new ProcessStartInfo(powershell,
                "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + encoded) {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = Path.GetTempPath()
            });
        } catch { }
    }

    static int RunFromTemp(string directory) {
        try {
            if (!IsAdministrator()) {
                MessageBox.Show("Запустите uninstall.exe от имени администратора.", "HyperPanel",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }
            string script = Path.Combine(directory, "Uninstall.ps1");
            if (!File.Exists(script)) {
                MessageBox.Show("Не найден встроенный скрипт удаления. Запустите uninstall.exe ещё раз.", "HyperPanel",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
            Application.EnableVisualStyles();
            Application.Run(new UninstallForm(script));
            return 0;
        } catch (Exception ex) {
            MessageBox.Show(ex.Message, "HyperPanel", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        } finally {
            ScheduleCleanup(directory);
        }
    }

    [STAThread]
    static int Main(string[] args) {
        if (args.Length == 1 && args[0] == "--check") return CheckScript();
        if (args.Length == 1 && args[0] == "--run") {
            string directory = Path.GetDirectoryName(Application.ExecutablePath);
            if (string.IsNullOrEmpty(directory) ||
                !Path.GetFileName(directory).StartsWith("HyperPanel-Uninstall-", StringComparison.OrdinalIgnoreCase)) {
                MessageBox.Show("Недопустимый режим запуска uninstall.exe.", "HyperPanel",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
            return RunFromTemp(directory);
        }
        return Launch();
    }
}
