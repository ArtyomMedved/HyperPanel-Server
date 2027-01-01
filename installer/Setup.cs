using System;
using System.IO;
using System.Net;
using System.Text;
using System.Drawing;
using System.Diagnostics;
using System.IO.Compression;
using System.Security.Principal;
using System.Runtime.Versioning;
using System.Reflection;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Linq;
[assembly: TargetFramework(".NETFramework,Version=v4.7.1")]
[assembly: AssemblyTitle("HyperPanel Server Setup")]
[assembly: AssemblyVersion("0.3.0.31")]
[assembly: AssemblyInformationalVersion("0.3.0-beta.3.1")]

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
    Label message,description;
    Control[] fields;
    SetupStep step;
    static bool Pending(){return File.Exists(target+@"\State\setup.pending");}
    static bool Installed(){return Directory.Exists(target)||File.Exists(target);}
    bool working, done;
    bool resume {get{return step==SetupStep.Resume;}}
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
        Line(22,"HYPERPANEL    /    SERVER                                    0.3.0   BETA 3.1").ForeColor=mint;
        FormClosing+=(s,e)=>{if(working)e.Cancel=true;};
        if(!Pending() && Directory.Exists(target)){
            DesktopPage();
            return;
        }
        Line(57,"Настроить сервер",54).Font=new Font("Segoe UI",21,FontStyle.Bold);
        description=Line(116,"Подготовка к установке на Windows 11 Pro x64.",58);
        var passwordLabel=Line(184,"Пароль панели · от 20 символов");
        Place(pass,32,214,287,32,""); Place(again,335,214,290,32,"");
        pass.UseSystemPasswordChar=again.UseSystemPasswordChar=true;
        pass.MaxLength=again.MaxLength=128;
        var hint=Line(248,"Повторите пароль. Он нужен для входа с Windows или Mac.");
        hint.ForeColor=Color.LightSteelBlue;
        Place(drive,32,286,590,34,""); drive.DropDownStyle=ComboBoxStyle.DropDownList;
        foreach(var d in DriveInfo.GetDrives()){
            try { if(d.DriveType==DriveType.Fixed && d.IsReady && d.DriveFormat=="NTFS")
                drive.Items.Add(d.Name+"HyperPanelData     ·     свободно "+(d.AvailableFreeSpace>>30)+" ГиБ"); }
            catch(IOException){}
        }
        if(drive.Items.Count>0)drive.SelectedIndex=0;
        Place(agent,32,332,592,36,"Разрешить просмотр и управление рабочим столом этого ПК");
        fields=new Control[]{passwordLabel,pass,again,hint,drive,agent};
        foreach(var field in fields)field.Visible=false;
        message=Line(384,"",70);
        message.ForeColor=Color.LightSteelBlue;
        Place(bar,32,459,590,6,"");
        Place(go,32,485,590,51,"Установить"); go.FlatStyle=FlatStyle.Flat; go.BackColor=mint;
        go.ForeColor=BackColor; go.Font=new Font(Font,FontStyle.Bold);
        go.Click+=Start;
        go.Enabled=false;
        Shown+=async (s,e)=>await CheckFeature(false);
    }
    enum DesktopMode { Status, Enable, Disable }
    DesktopMode nextDesktopAction;
    Button refreshDesktop;
    Label desktopState;

    void DesktopPage(){
        Text="HyperPanel Server  •  Рабочий стол";
        Line(57,"Рабочий стол этого ПК",54).Font=new Font("Segoe UI",21,FontStyle.Bold);
        Line(116,"Панель уже установлена. Здесь можно настроить агент рабочего стола для текущей учётной записи Windows.",64);
        desktopState=Line(190,"Проверяем состояние агента…",42);
        desktopState.Font=new Font(Font,FontStyle.Bold);
        desktopState.ForeColor=mint;
        message=Line(236,"",82);
        message.ForeColor=Color.LightSteelBlue;
        Line(328,"Агент позволяет владельцу панели видеть экран этого ПК и управлять мышью и клавиатурой, в том числе в окнах с правами администратора. После включения он запускается при входе в Windows. Пароль панели, сеть и виртуальные машины сохраняются.",112);
        Place(bar,32,454,590,6,"");
        refreshDesktop=Place(new Button(),32,483,220,50,"Проверить снова");
        refreshDesktop.FlatStyle=FlatStyle.Flat;
        Place(go,266,483,356,50,"Изменить настройку");
        go.FlatStyle=FlatStyle.Flat;
        go.BackColor=mint; go.ForeColor=BackColor; go.Font=new Font(Font,FontStyle.Bold);
        refreshDesktop.Enabled=go.Enabled=false;
        Shown+=async (s,e)=>await UpdateDesktop(DesktopMode.Status);
        refreshDesktop.Click+=async (s,e)=>await UpdateDesktop(DesktopMode.Status);
        go.Click+=async (s,e)=>{
            var mode=nextDesktopAction;
            if(working || mode==DesktopMode.Status)return;
            string question=mode==DesktopMode.Enable
                ? "Включить просмотр и управление этим ПК? Агент запустится сейчас и при следующих входах в Windows с правами администратора."
                : "Отключить агент? Текущий доступ к рабочему столу прервётся, автоматический запуск прекратится.";
            if(MessageBox.Show(this,question,"Рабочий стол HyperPanel",MessageBoxButtons.YesNo,
                MessageBoxIcon.Warning,MessageBoxDefaultButton.Button2)==DialogResult.Yes)
                await UpdateDesktop(mode);
        };
    }

    static string DesktopOperation(DesktopMode mode){
        if(File.Exists(target+@"\State\setup.pending") || !Directory.Exists(target))return "Incomplete";
        try{CheckRuntime(true,true);}catch(Exception){return "Runtime";}
        string temp=Path.Combine(root,"HyperPanelSetup-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temp);
        try{
            Extract(temp);
            return Run(shell,"-NoLogo -NoProfile -NonInteractive -File \""+temp+"\\Desktop.ps1\" -Mode "+mode,null,120000);
        }finally{
            try{Directory.Delete(temp,true);}catch(IOException){}catch(UnauthorizedAccessException){}
        }
    }

    async Task UpdateDesktop(DesktopMode mode){
        if(working)return;
        working=true;
        refreshDesktop.Enabled=go.Enabled=false;
        go.Text="Изменить настройку";
        nextDesktopAction=DesktopMode.Status;
        desktopState.Text=mode==DesktopMode.Status?"Проверяем состояние агента…":"Применяем настройку…";
        message.Text="";
        bar.Style=ProgressBarStyle.Marquee;
        string state;
        try{state=await Task.Run(()=>DesktopOperation(mode));}
        catch(Exception){state="Error";}
        finally{working=false;refreshDesktop.Enabled=true;bar.Style=ProgressBarStyle.Blocks;}

        desktopState.Text="Изменение недоступно";
        switch(state){
            case "Off":
            case "Disabled":
                desktopState.Text="Рабочий стол отключён";
                message.Text="Доступ к рабочему столу можно включить отдельно. Для управления виртуальными машинами агент не нужен.";
                go.Text="Включить рабочий стол";
                nextDesktopAction=DesktopMode.Enable;
                break;
            case "On":
            case "Idle":
                desktopState.Text="Рабочий стол включён";
                message.Text=state=="On"?"Агент запущен в сеансе Windows.":"Агент настроен, но сейчас не запущен. Войдите в Windows заново и проверьте состояние.";
                go.Text="Отключить рабочий стол";
                nextDesktopAction=DesktopMode.Disable;
                break;
            case "Unsupported": message.Text="Версия или состав файлов сервера не соответствует поддерживаемой сборке. Используйте совместимый мастер.";break;
            case "Incomplete": message.Text="Не удалось подтвердить установку. Проверьте службу и файлы HyperPanel. Если установка не завершена, откройте мастер заново.";break;
            case "Conflict": message.Text="Задача агента или файлы профиля не соответствуют этой установке и учётной записи. Проверьте, под кем выполнен вход в Windows.";break;
            case "Runtime": message.Text="Проверьте установку PowerShell 7.4 или новее в стандартной папке.";break;
            case "Busy": message.Text="Мастер уже работает или локальный порт 5191 занят. Повторите проверку позже.";break;
            case "RolledBack": message.Text="Не удалось применить изменение. Прежняя настройка восстановлена. Проверьте состояние ещё раз.";break;
            case "Repair": message.Text="Не удалось восстановить прежнее состояние. Проверьте агент и его задачу в планировщике Windows. Не удаляйте файлы вручную.";break;
            default: message.Text="Не удалось подтвердить состояние агента. Проверьте установку HyperPanel и повторите проверку.";break;
        }
        go.Enabled=nextDesktopAction!=DesktopMode.Status;
    }
    static string ReadFeature(){
        return Run(sys+@"\WindowsPowerShell\v1.0\powershell.exe","-NoProfile -NonInteractive -Command \"$ErrorActionPreference='Stop'; (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All).State.ToString()\"");
    }
    static void EnableFeature(){
        InstallPlan.Run(root,sys+@"\dism.exe","/Online /Enable-Feature /FeatureName:Microsoft-Hyper-V /All /NoRestart",
            timeout:1200000,allowRestartRequired:true);
    }
    void ShowStep(SetupStep next){
        step=next;
        bool install=step==SetupStep.Install;
        if(!install){pass.Clear();again.Clear();}
        foreach(var field in fields)field.Visible=field.Enabled=install;
        AcceptButton=step==SetupStep.Enable?null:go;
        switch(step){
            case SetupStep.Install:
                description.Text="Мастер установит недостающие Node.js, PowerShell 7 и Tailscale, настроит службу и HTTPS для владельца в Tailscale.";
                message.Text="Для новой установки на Windows 11 Pro x64. Служба получит права управления всеми ВМ.";
                go.Text="Установить";
                pass.Select();
                break;
            case SetupStep.Resume:
                description.Text="Осталось настроить Tailscale Serve и проверить HTTPS.";
                message.Text="Пароль уже сохранён. Повторно вводить его не нужно.";
                go.Text="Завершить подключение";
                break;
            case SetupStep.Enable:
                description.Text="Для работы с виртуальными машинами требуется Hyper-V. Сейчас этот компонент Windows выключен.";
                message.Text="После включения перезагрузите Windows вручную и снова откройте мастер. Пароль понадобится только после перезагрузки.";
                go.Text="Включить Hyper-V";
                break;
            case SetupStep.Restart:
                description.Text="Для завершения изменений Hyper-V требуется перезагрузка.";
                message.Text="Сохраните работу, перезагрузите Windows вручную и снова откройте мастер.";
                go.Text="Закрыть";
                break;
            case SetupStep.Blocked:
                description.Text="Папка сервера уже существует.";
                message.Text="Проверьте службу HyperPanel. Обновление поверх существующей установки пока недоступно. Не удаляйте данные вручную.";
                go.Text="Закрыть";
                break;
            case SetupStep.Retry:
                description.Text="Не удалось проверить состояние Hyper-V.";
                message.Text="Проверьте доступность компонента Hyper-V в вашей редакции Windows и повторите проверку.";
                go.Text="Проверить снова";
                break;
        }
    }
    async Task CheckFeature(bool enable){
        working=true;
        go.Enabled=false;
        bar.Style=ProgressBarStyle.Marquee;
        message.Text=enable?"Включение Hyper-V. Дождитесь завершения…":"Проверка Hyper-V…";
        try{
            ShowStep(await Task.Run(()=>enable
                ?InstallPlan.EnableHyperV(Pending(),ReadFeature,EnableFeature,Installed())
                :InstallPlan.Preflight(Pending(),ReadFeature,Installed())));
        }catch(Exception ex){
            ShowStep(SetupStep.Retry);
            description.Text="Не удалось включить Hyper-V.";
            MessageBox.Show(this,ex.Message,"HyperPanel",MessageBoxButtons.OK,MessageBoxIcon.Warning);
        }finally{
            working=false;
            go.Enabled=true;
            bar.Style=ProgressBarStyle.Blocks;
        }
    }
    void Progress(string s){
        Invoke((Action)(()=>message.Text=s));
    }
    static string Run(string exe,string args,string input=null,int timeout=180000){
        return InstallPlan.Run(root,exe,args,input,timeout);
    }
    static readonly PackageDownload shellMsi=new PackageDownload("PowerShell 7","https://github.com/PowerShell/PowerShell/releases/download/v7.6.11/PowerShell-7.6.11-win-x64.msi","630c66f5d33cc658b30a3d1df597da9a02324a8704f4a912d20a99a09ab9db87");
    static readonly PackageDownload nodeMsi=new PackageDownload("Node.js","https://nodejs.org/dist/v24.24.0/node-v24.24.0-x64.msi","50f26ad6f4edf20c2e85800d344addc9c8173b174c2920cb926d4514282622c6");
    static readonly PackageDownload tsMsi=new PackageDownload("Tailscale","https://pkgs.tailscale.com/stable/tailscale-setup-1.106.6-amd64.msi","9b7bef47bc3b6eb717118fc591413321eb0737c59b801c5347ec71dd25cab38b");
    void Package(PackageDownload package,string path){
        if(File.Exists(path))return;
        string name=package.Name;
        Progress("Загрузка и проверка "+name+"…");
        string file=package.Download(folder);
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
        foreach(string key in new[]{"Install.ps1","Configure.ps1","Desktop.ps1","Update.ps1","Uninstall.ps1","uninstall.exe","rtc/hp-rtc.exe","scripts/HyperPanelService.cs","server.mjs"})
            if(!File.Exists(Path.Combine(dest,key)))throw new InvalidDataException(key);
    }
    static void CheckRuntime(bool powershell,bool required){
        InstallPlan.CheckRuntime(root,powershell?shell:node,powershell,required);
    }

    string Install(string letter,bool desktop,string password){
        string options=InstallPlan.Options(resume,Pending(),Installed(),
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
                Package(shellMsi,shell);
                Package(nodeMsi,node);
                CheckRuntime(true,true);
                CheckRuntime(false,true);
                Package(tsMsi,ts);
            }
            Progress("Войдите в Tailscale через значок на панели задач. Если откроется браузер, подтвердите доступ. Ожидание до 5 минут…");
            return Run(shell,"-NoLogo -NoProfile -NonInteractive -File \""+folder+"\\Configure.ps1\""+options,
                resume?null:Convert.ToBase64String(Encoding.UTF8.GetBytes(password)),420000);
        }finally{try{Directory.Delete(folder,true);}catch(IOException){}catch(UnauthorizedAccessException){}}
    }
    async void Start(object sender,EventArgs e){
        if(working)return;
        if(done || step==SetupStep.Restart || step==SetupStep.Blocked){Close();return;}
        if(step==SetupStep.Enable || step==SetupStep.Retry){
            await CheckFeature(step==SetupStep.Enable);
            return;
        }
        if(!resume && (drive.SelectedIndex<0||pass.Text.Length<20||String.IsNullOrWhiteSpace(pass.Text)||pass.Text!=again.Text)){
            message.Text="Выберите диск NTFS и дважды введите одинаковый пароль от 20 символов.";return;
        }
        var letter=resume?"":drive.Text.Substring(0,1);
        var desktop=!resume && agent.Checked;
        var password=resume?null:pass.Text;
        working=true; go.Enabled=pass.Enabled=again.Enabled=drive.Enabled=agent.Enabled=false;
        bar.Style=ProgressBarStyle.Marquee;
        try{
            if(!resume){
                message.Text="Проверка Hyper-V…";
                var current=await Task.Run(()=>InstallPlan.Preflight(Pending(),ReadFeature,Installed()));
                if(current!=SetupStep.Install){ShowStep(current);return;}
            }
            string result=await Task.Run(()=>Install(letter,desktop,password));
            string host=result.Split('\n').Last().Trim();
            if(!System.Text.RegularExpressions.Regex.IsMatch(host,@"^[a-z0-9.-]+\.ts\.net$"))throw new Exception("Не удалось подтвердить адрес сервера.");
            done=true; pass.Clear();again.Clear();
            message.Text="Скопируйте адрес в клиент HyperPanel для Windows или Mac.";
            var address=Place(new TextBox(),32,414,590,30,host);address.ReadOnly=true;address.BringToFront();
            go.Text="Готово";
        }catch(Exception ex){
            ShowStep(Pending()?SetupStep.Resume:SetupStep.Retry);
            description.Text="Установка не завершена.";
            message.Text=resume?"Повторите подключение.":"Проверьте сообщение и повторите проверку перед установкой.";
            MessageBox.Show(this,ex.Message,"HyperPanel",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            if(resume)go.Text="Повторить";
        }finally{working=false;go.Enabled=true;bar.Style=ProgressBarStyle.Blocks;bar.Value=done?100:0;}
    }
    // Use this executable's own framework defaults, without elevation or MSI execution.
    static int CheckDownloads(){
        Console.WriteLine("Framework: "+AppDomain.CurrentDomain.SetupInformation.TargetFrameworkName);
        Console.WriteLine("SecurityProtocol: "+ServicePointManager.SecurityProtocol);
        string tmp=Path.Combine(Path.GetTempPath(),Guid.NewGuid().ToString("N"));
        try{
            Directory.CreateDirectory(tmp);
            foreach(var package in new[]{shellMsi,nodeMsi,tsMsi}){
                package.Download(tmp);
                Console.WriteLine(package.Name+" SHA-256 OK");
            }
            return 0;
        }catch(InvalidOperationException ex){
            Console.Error.WriteLine(ex.Message);
            return 1;
        }catch(Exception){
            Console.Error.WriteLine("Не удалось выполнить проверку загрузки MSI.");
            return 1;
        }finally{
            try{if(Directory.Exists(tmp))Directory.Delete(tmp,true);}
            catch(IOException){Console.Error.WriteLine("Не удалось удалить временные файлы.");}
            catch(UnauthorizedAccessException){Console.Error.WriteLine("Не удалось удалить временные файлы.");}
        }
    }
    [STAThread] static int Main(string[] args){
        if(args.Length==1 && args[0]=="--check-downloads")return CheckDownloads();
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
