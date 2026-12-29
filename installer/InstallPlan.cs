using System;
using System.Diagnostics;
using System.IO;
using System.Text;

internal enum SetupStep { Install, Resume, Enable, Restart, Retry, Blocked }

internal static class InstallPlan {
    internal static SetupStep Preflight(bool pending,Func<string> read,bool installed=false){
        if(pending)return SetupStep.Resume;
        if(installed)return SetupStep.Blocked;
        string state;
        try{state=read();}
        catch(Exception){return SetupStep.Retry;}
        switch(state){
            case "Enabled": return SetupStep.Install;
            case "Disabled": return SetupStep.Enable;
            case "EnablePending":
            case "DisablePending": return SetupStep.Restart;
            default: return SetupStep.Retry;
        }
    }

    // Recheck on click. Another installer or Windows Update may have changed the state.
    internal static SetupStep EnableHyperV(bool pending,Func<string> read,Action enable,bool installed=false){
        var step=Preflight(pending,read,installed);
        if(step!=SetupStep.Enable)return step;
        enable();
        return SetupStep.Restart;
    }

    internal static string Run(string root,string exe,string args,string input=null,int timeout=180000,bool allowRestartRequired=false){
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
            if(p.ExitCode==3010 && allowRestartRequired)return output.Result.Trim();
            if(p.ExitCode==3010)throw new Exception("Перезагрузите Windows и снова откройте мастер.");
            if(p.ExitCode!=0){
                string error=errors.Result.Trim();
                if(error.Length>550)error=error.Substring(0,550);
                throw new Exception(Path.GetFileName(exe)+" ("+p.ExitCode+") "+error);
            }
            return output.Result.Trim();
        }
    }

    internal static string CheckRuntime(string root,string path,bool powershell,bool required){
        string name=powershell?"PowerShell 7.4+":"Node.js 24+";
        if(!File.Exists(path)){
            if(!required)return null;
            throw new InvalidOperationException("Для продолжения установите "+name+" в стандартную папку.");
        }
        string output;
        try{output=Run(root,path,"--version",null,15000);}
        catch(Exception ex){throw new InvalidOperationException("Не удалось запустить "+name+". Проверьте установку.",ex);}
        string version=RequireVersion(powershell,output);
        if(!powershell){
            try{Run(root,path,"-e \"require('node:sqlite')\"",null,15000);}
            catch(Exception ex){throw new InvalidOperationException("Нужен Node.js 24+ с поддержкой SQLite. Проверьте установку Node.js.",ex);}
        }
        return version;
    }

    internal static string RequireVersion(bool powershell,string output){
        string name=powershell?"PowerShell":"Node.js";
        string prefix=powershell?"PowerShell ":"v";
        Version minimum=powershell?new Version(7,4):new Version(24,0);
        string value=(output??"").Trim();
        Version version;
        if(!value.StartsWith(prefix,StringComparison.Ordinal) ||
            !Version.TryParse(value.Substring(prefix.Length),out version) ||
            version.Build<0 || version.Revision>=0 || value!=prefix+version.ToString())
            throw new InvalidOperationException("Не удалось определить версию "+name+". Установите стабильную версию "+minimum+" или новее.");
        if(version<minimum)
            throw new InvalidOperationException("Обнаружен "+name+" "+version+". Обновите "+name+" до "+minimum+" или новее и снова откройте мастер.");
        return version.ToString();
    }

    // Resume uses the installed configuration. Never reuse the contents of the disabled fields.
    internal static string Options(bool resume,bool pending,bool installed,bool occupied,string disk,bool desktop){
        if(resume!=pending)
            throw new InvalidOperationException("Состояние установки изменилось. Закройте мастер и откройте его снова.");
        if(resume)return " -Resume";
        if(installed)
            throw new InvalidOperationException("Папка сервера уже существует. Проверьте состояние службы HyperPanel. Обновление поверх существующей установки пока недоступно. Не удаляйте данные вручную.");
        if(String.IsNullOrEmpty(disk)||disk[0]<'A'||disk[0]>'Z')
            throw new InvalidOperationException("Выберите локальный диск NTFS.");
        if(occupied)
            throw new InvalidOperationException("На диске "+disk[0]+": уже есть HyperPanelData. Выберите другой диск.");
        return " -Drive "+disk[0]+(desktop?" -Desktop":"");
    }
}
