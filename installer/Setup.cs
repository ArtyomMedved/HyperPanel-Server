using System;
using System.IO;
using System.Net;
using System.Text;
using System.Drawing;
using System.Diagnostics;
using System.IO.Compression;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Reflection;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Linq;
[assembly: AssemblyTitle("HyperPanel Server Setup")]
[assembly: AssemblyVersion("0.3.0.2")]
[assembly: AssemblyInformationalVersion("0.3.0-beta.2")]

class Setup : Form {
    static readonly string root = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
    static readonly string sys = Environment.SystemDirectory;
    static readonly string shell = root + @"\PowerShell\7\pwsh.exe";
    static readonly string ts = root + @"\Tailscale\tailscale.exe";
    static readonly string node = root + @"\nodejs\node.exe";
    static readonly string target = root + @"\HyperPanel";
    static readonly Color mint = Color.FromArgb(118,230,210);
    TextBox pass = new TextBox(), again = new TextBox();
    ComboBox drive = new ComboBox();
    CheckBox agent = new CheckBox();
    Button go = new Button();
    ProgressBar bar = new ProgressBar();
    Label message;
    bool working, done, resume;
    string folder;
    T Place<T>(T c,int x,int y,int w,int h,string title) where T:Control {
        c.SetBounds(x,y,w,h); c.Text=title; Controls.Add(c); return c;
    }
    Label Line(int y,string s,int height=30) {
        return Place(new Label(),32,y,592,height,s);
    }
    Setup(){
        Text="HyperPanel Server  •  Установка";
        Icon=Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Font=new Font("Segoe UI",10); AutoScaleDimensions=new SizeF(96,96); AutoScaleMode=AutoScaleMode.Dpi;
        ClientSize=new Size(660,565); FormBorderStyle=FormBorderStyle.FixedDialog;
        MaximizeBox=false; StartPosition=FormStartPosition.CenterScreen;
        BackColor=Color.FromArgb(14,24,37); ForeColor=Color.White;
        Line(22,"HYPERPANEL    /    SERVER                                    0.3.0   BETA 2").ForeColor=mint;
        Line(57,"Настроить сервер",54).Font=new Font("Segoe UI",21,FontStyle.Bold);
        Line(116,"Мастер включит Hyper-V, установит недостающие Node.js, PowerShell 7 и Tailscale, настроит службу и HTTPS для владельца в Tailscale.",58);
        Line(184,"Пароль панели · от 20 символов");
        Place(pass,32,214,287,32,""); Place(again,335,214,290,32,"");
        pass.UseSystemPasswordChar=again.UseSystemPasswordChar=true;
        pass.MaxLength=again.MaxLength=128;
        Line(248,"Повторите пароль. Он нужен для входа с Windows или Mac.").ForeColor=Color.LightSteelBlue;
        Place(drive,32,286,590,34,""); drive.DropDownStyle=ComboBoxStyle.DropDownList;
        foreach(var d in DriveInfo.GetDrives()){
            try { if(d.DriveType==DriveType.Fixed && d.IsReady && d.DriveFormat=="NTFS")
                drive.Items.Add(d.Name+"HyperPanelData     ·     свободно "+(d.AvailableFreeSpace>>30)+" ГиБ"); }
            catch(IOException){}
        }
        if(drive.Items.Count>0)drive.SelectedIndex=0;
        Place(agent,32,332,592,36,"Разрешить просмотр и управление рабочим столом этого ПК");
        message=Line(384,"Для новой установки на Windows 11 Pro x64. Служба получит права управления всеми ВМ. Может потребоваться перезагрузка.",70);
        message.ForeColor=Color.LightSteelBlue;
        Place(bar,32,459,590,6,"");
        Place(go,32,485,590,51,"Установить"); go.FlatStyle=FlatStyle.Flat; go.BackColor=mint;
        go.ForeColor=BackColor; go.Font=new Font(Font,FontStyle.Bold);
        go.Click+=Start; AcceptButton=go;
        FormClosing+=(s,e)=>{if(working)e.Cancel=true;};
        resume=File.Exists(target+@"\State\setup.pending");
        if(resume){
            go.Text="Завершить подключение";
            message.Text="Осталось настроить Tailscale Serve и проверить HTTPS. Пароль уже сохранён.";
            pass.Enabled=again.Enabled=agent.Enabled=drive.Enabled=false;
        }
    }
    void Progress(string s){
        Invoke((Action)(()=>message.Text=s));
    }
    static string Run(string exe,string args,string input=null,int timeout=180000){
        var info=new ProcessStartInfo(exe,args){
            CreateNoWindow=true,UseShellExecute=false,RedirectStandardInput=true,
            RedirectStandardOutput=true,RedirectStandardError=true,StandardOutputEncoding=Encoding.UTF8,
            StandardErrorEncoding=Encoding.UTF8,WorkingDirectory=root
        };
        using(var p=Process.Start(info)){
            var output=p.StandardOutput.ReadToEndAsync(); var errors=p.StandardError.ReadToEndAsync();
            if(input!=null)p.StandardInput.WriteLine(input);
            p.StandardInput.Close();
            if(!p.WaitForExit(timeout)){p.Kill();throw new Exception("Превышено время ожидания "+Path.GetFileName(exe));}
            if(p.ExitCode==3010)throw new Exception("Перезагрузите Windows и снова откройте мастер.");
            if(p.ExitCode!=0){
                string error=errors.Result.Trim();
                if(error.Length>550)error=error.Substring(0,550);
                throw new Exception(Path.GetFileName(exe)+" ("+p.ExitCode+") "+error);
            }
            return output.Result.Trim();
        }
    }
    static string Hash(string file){
        using(var h=SHA256.Create())using(var f=File.OpenRead(file))
            return BitConverter.ToString(h.ComputeHash(f)).Replace("-","").ToLowerInvariant();
    }
    void Package(string name,string url,string digest,string path){
        if(File.Exists(path))return;
        Progress("Загрузка и проверка "+name+"…");
        string file=Path.Combine(folder,Path.GetFileName(url));
        using(var web=new WebClient())web.DownloadFile(url,file);
        if(Hash(file)!=digest)throw new Exception("Не совпала контрольная сумма "+name+". Установка остановлена.");
        Progress("Установка "+name+"…");
        Run(sys+@"\msiexec.exe","/i \""+file+"\" /quiet /norestart",null,900000);
        if(!File.Exists(path))throw new Exception("Не найден "+path+". Проверьте путь установки "+name+".");
    }
    static void Extract(string dest){
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("server.zip"))
        using(var zip=new ZipArchive(stream,ZipArchiveMode.Read)){
            foreach(var file in zip.Entries){
                string path=Path.GetFullPath(Path.Combine(dest,file.FullName));
                if(!path.StartsWith(dest+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase))throw new InvalidDataException();
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                file.ExtractToFile(path);
            }
        }
        foreach(string key in new[]{"Install.ps1","Configure.ps1","rtc/hp-rtc.exe","scripts/HyperPanelService.cs","server.mjs"})
            if(!File.Exists(Path.Combine(dest,key)))throw new InvalidDataException(key);
    }
    static void CheckRuntime(bool powershell,bool required){
        string path=powershell?shell:node;
        string name=powershell?"PowerShell 7.4+":"Node.js 24+";
        if(!File.Exists(path)){
            if(!required)return;
            throw new InvalidOperationException("Для продолжения установите "+name+" в стандартную папку.");
        }
        string output;
        try{output=Run(path,"--version",null,15000);}
        catch(Exception ex){throw new InvalidOperationException("Не удалось запустить "+name+". Проверьте установку.",ex);}
        InstallPlan.RequireVersion(powershell,output);
        if(!powershell){
            try{Run(path,"-e \"require('node:sqlite')\"",null,15000);}
            catch(Exception ex){throw new InvalidOperationException("Нужен Node.js 24+ с поддержкой SQLite. Проверьте установку Node.js.",ex);}
        }
    }

    string Install(string letter,bool desktop,string password){
        string options=InstallPlan.Options(resume,File.Exists(target+@"\State\setup.pending"),
            Directory.Exists(target)||File.Exists(target),
            !resume && (Directory.Exists(letter+@":\HyperPanelData")||File.Exists(letter+@":\HyperPanelData")),
            letter,desktop);
        Progress("Проверка PowerShell и Node.js…");
        CheckRuntime(true,resume);
        CheckRuntime(false,resume);
        folder=Path.Combine(root,"HyperPanelSetup-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try{
            Extract(folder);
            if(!resume){
                Progress("Проверка Hyper-V…");
                string state=Run(sys+@"\WindowsPowerShell\v1.0\powershell.exe","-NoProfile -NonInteractive -Command \"$ErrorActionPreference='Stop'; (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All).State.ToString()\"");
                if(state!="Enabled"){
                    if(state=="Disabled"){
                        Progress("Включение Hyper-V. Дождитесь завершения…");
                        Run(sys+@"\dism.exe","/Online /Enable-Feature /FeatureName:Microsoft-Hyper-V /All /NoRestart",null,1200000);
                    }
                    throw new Exception("Перезагрузите Windows и снова откройте мастер. Для Hyper-V нужна виртуализация в UEFI.");
                }
                Package("PowerShell 7","https://github.com/PowerShell/PowerShell/releases/download/v7.6.11/PowerShell-7.6.11-win-x64.msi","630c66f5d33cc658b30a3d1df597da9a02324a8704f4a912d20a99a09ab9db87",shell);
                Package("Node.js","https://nodejs.org/dist/v24.24.0/node-v24.24.0-x64.msi","50f26ad6f4edf20c2e85800d344addc9c8173b174c2920cb926d4514282622c6",node);
                CheckRuntime(true,true);
                CheckRuntime(false,true);
                Package("Tailscale","https://pkgs.tailscale.com/stable/tailscale-setup-1.106.6-amd64.msi","9b7bef47bc3b6eb717118fc591413321eb0737c59b801c5347ec71dd25cab38b",ts);
            }
            Progress("Войдите в Tailscale через значок на панели задач. Если откроется браузер, подтвердите доступ. Ожидание до 5 минут…");
            return Run(shell,"-NoLogo -NoProfile -NonInteractive -File \""+folder+"\\Configure.ps1\""+options,
                resume?null:Convert.ToBase64String(Encoding.UTF8.GetBytes(password)),420000);
        }finally{try{Directory.Delete(folder,true);}catch(IOException){}}
    }
    async void Start(object sender,EventArgs e){
        if(done){Close();return;}
        if(!resume && (drive.SelectedIndex<0||pass.Text.Length<20||String.IsNullOrWhiteSpace(pass.Text)||pass.Text!=again.Text)){
            message.Text="Выберите диск NTFS и дважды введите одинаковый пароль от 20 символов.";return;
        }
        var letter=resume?"":drive.Text.Substring(0,1);
        var desktop=!resume && agent.Checked;
        var password=resume?null:pass.Text;
        working=true; go.Enabled=pass.Enabled=again.Enabled=drive.Enabled=agent.Enabled=false;
        bar.Style=ProgressBarStyle.Marquee;
        try{
            string result=await Task.Run(()=>Install(letter,desktop,password));
            string host=result.Split('\n').Last().Trim();
            if(!System.Text.RegularExpressions.Regex.IsMatch(host,@"^[a-z0-9.-]+\.ts\.net$"))throw new Exception("Не удалось подтвердить адрес сервера.");
            done=true; pass.Clear();again.Clear();
            message.Text="Скопируйте адрес в клиент HyperPanel для Windows или Mac.";
            var address=Place(new TextBox(),32,414,590,30,host);address.ReadOnly=true;address.BringToFront();
            go.Text="Готово";
        }catch(Exception ex){
            resume=File.Exists(target+@"\State\setup.pending");
            message.Text="Установка не завершена. "+(resume?"Повторите подключение.":"Проверьте сообщение и повторите попытку.");
            MessageBox.Show(this,ex.Message,"HyperPanel",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            pass.Enabled=again.Enabled=drive.Enabled=agent.Enabled=!resume; go.Text="Повторить";
        }finally{working=false;go.Enabled=true;bar.Style=ProgressBarStyle.Blocks;bar.Value=done?100:0;}
    }
    [STAThread] static int Main(string[] args){
        if(args.Length==1 && args[0]=="--check"){
            string tmp=Path.Combine(Path.GetTempPath(),Guid.NewGuid().ToString("N"));
            try{Extract(tmp);return 0;}finally{if(Directory.Exists(tmp))Directory.Delete(tmp,true);}
        }
        Application.EnableVisualStyles();
        try{
            if(!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)){
                Process.Start(new ProcessStartInfo(Application.ExecutablePath){UseShellExecute=true,Verb="runas"});return 0;
            }
            Application.Run(new Setup()); return 0;
        }catch(Exception e){MessageBox.Show(e.Message,"HyperPanel");return 1;}
    }
}
