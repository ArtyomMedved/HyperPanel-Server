using System;
using System.IO;
static class PlanTests {
    static int checks;
    static void Check(bool test){checks++;if(!test)throw new Exception("Unexpected installation plan");}
    static void Refuses(Func<string> action,string reason){
        try{action();}catch(InvalidOperationException e){Check(e.Message.Contains(reason));return;}
        throw new Exception("Expected refusal");
    }
    static void Main(){
        Check(InstallPlan.Options(false,false,false,false,"D",true)==" -Drive D -Desktop");
        Check(InstallPlan.Options(false,false,false,false,"C",false)==" -Drive C");
        Check(InstallPlan.Options(true,true,true,true,"",true)==" -Resume");
        Refuses(()=>InstallPlan.Options(true,false,true,false,"",true),"изменилось");
        Refuses(()=>InstallPlan.Options(false,true,true,true,"D",false),"изменилось");
        Refuses(()=>InstallPlan.Options(false,false,true,true,"D",false),"Папка сервера");
        Refuses(()=>InstallPlan.Options(false,false,false,true,"D",true),"другой диск");
        Refuses(()=>InstallPlan.Options(false,false,false,false,"",false),"NTFS");
        Check(InstallPlan.RequireVersion(true,"PowerShell 7.4.0\r\n")=="7.4.0");
        Check(InstallPlan.RequireVersion(true,"PowerShell 7.10.1")=="7.10.1");
        Check(InstallPlan.RequireVersion(false,"v24.0.0")=="24.0.0");
        Check(InstallPlan.RequireVersion(false,"v25.1.0")=="25.1.0");
        Refuses(()=>InstallPlan.RequireVersion(true,"PowerShell 7.3.12"),"Обновите PowerShell до 7.4");
        Refuses(()=>InstallPlan.RequireVersion(false,"v23.12.1"),"Обновите Node.js до 24.0");
        Refuses(()=>InstallPlan.RequireVersion(false,"v24.0.0-rc.1"),"определить");
        Refuses(()=>InstallPlan.RequireVersion(true,""),"определить");
        Refuses(()=>InstallPlan.RequireVersion(false,"v24.0.0\nextra"),"определить");
        Refuses(()=>InstallPlan.RequireVersion(true,"v24.0.0"),"определить");
        string root=AppDomain.CurrentDomain.BaseDirectory;
        string missing=Path.Combine(root,Guid.NewGuid().ToString("N")+".exe");
        Check(InstallPlan.CheckRuntime(root,missing,true,false)==null);
        Check(InstallPlan.CheckRuntime(root,missing,false,false)==null);
        Refuses(()=>InstallPlan.CheckRuntime(root,missing,true,true),"PowerShell 7.4+");
        Refuses(()=>InstallPlan.CheckRuntime(root,missing,false,true),"Node.js 24+");

        // Test the runner's tools without installing packages or touching the service.
        if(Environment.OSVersion.Platform==PlatformID.Win32NT &&
           Environment.GetEnvironmentVariable("GITHUB_ACTIONS")=="true"){
            string shell=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                                      @"PowerShell\7\pwsh.exe");
            string node=InstallPlan.Run(root,shell,
                "-NoProfile -NonInteractive -Command \"(Get-Command node.exe -CommandType Application | Select-Object -First 1).Source\"",null,15000);
            Console.WriteLine("PowerShell "+InstallPlan.CheckRuntime(root,shell,true,true));
            Console.WriteLine("Node.js "+InstallPlan.CheckRuntime(root,node,false,true)+" with SQLite");
        }
        Console.WriteLine(checks+" installer checks passed");
    }
}
