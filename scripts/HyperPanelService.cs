using System;
using System.IO;
using System.Diagnostics;
using System.ServiceProcess;
using System.Runtime.InteropServices;
using System.Threading;
using System.Collections.Generic;

class HyperPanelService : ServiceBase {
    static readonly string root=AppDomain.CurrentDomain.BaseDirectory;
    static readonly string state=Path.Combine(root,"State");
    static readonly string shell=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"PowerShell","7","pwsh.exe");
    static readonly string node=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"nodejs","node.exe");
    IntPtr job;
    volatile bool stopping;
    [DllImport("kernel32.dll")] static extern IntPtr CreateJobObject(IntPtr a,string b);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr h,int cls,IntPtr ptr,int size);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr h,IntPtr p);
    static void Log(string msg){
        try{lock(root){File.AppendAllText(Path.Combine(state,"service.log"),DateTime.Now.ToString("s")+" "+msg+Environment.NewLine);}}catch{}
    }
    Process Launch(string exe,string args){
        var info=new ProcessStartInfo(exe,args){WorkingDirectory=root,UseShellExecute=false,CreateNoWindow=true,RedirectStandardError=true};
        var child=new Process{StartInfo=info};
        child.ErrorDataReceived+=(s,e)=>{if(e.Data!=null)Log(e.Data);};
        child.Start();child.BeginErrorReadLine();
        return child;
    }
    protected override void OnStart(string[] args){
        job=CreateJobObject(IntPtr.Zero,null);
        var limits=new byte[144]; // x64 JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        limits[17]=0x20;
        var buffer=Marshal.AllocHGlobal(limits.Length);
        Marshal.Copy(limits,0,buffer,limits.Length);
        if(!SetInformationJobObject(job,9,buffer,limits.Length)||!AssignProcessToJobObject(job,Process.GetCurrentProcess().Handle))throw new Exception("Job setup failed");
        Marshal.FreeHGlobal(buffer);
        Environment.SetEnvironmentVariable("LOCALAPPDATA",state);
        Environment.SetEnvironmentVariable("HYPERPANEL_PWSH",shell);
        Environment.SetEnvironmentVariable("HYPERPANEL_SERVICE","1");
        foreach(var line in File.ReadAllLines(Path.Combine(root,"owner.txt"))){
            var pair=line.Split(new[]{'='},2);
            if(pair.Length==2)Environment.SetEnvironmentVariable(pair[0],pair[1]);
        }
        var pipe="hyperpanel-"+Guid.NewGuid().ToString("N");
        var frame="hyperpanel-"+Guid.NewGuid().ToString("N");
        Environment.SetEnvironmentVariable("HYPERPANEL_PIPE",pipe);
        Environment.SetEnvironmentVariable("HYPERPANEL_FRAME_PIPE",frame);
        var command="-NoProfile -NonInteractive -File scripts\\hyperv-worker.ps1 -PipeName "+pipe+" -FramePipe "+frame+" -ParentId "+Process.GetCurrentProcess().Id;
        new Thread(()=>{
            try{
                var children=new[]{Launch(shell,command),Launch(node,"server.mjs"),Launch(node,"tailnet.mjs")};
                Log("Started in session "+Process.GetCurrentProcess().SessionId);
                while(!stopping){
                    foreach(var child in children)if(child.HasExited&&!stopping)throw new Exception(child.StartInfo.FileName+" exited "+child.ExitCode);
                    Thread.Sleep(1500);
                }
            }catch(Exception e){Log(e.Message);Environment.Exit(1);}
        }){IsBackground=true}.Start();
    }
    protected override void OnStop(){stopping=true;Log("Stopped");}
    static void Main(){Run(new HyperPanelService{ServiceName="HyperPanel"});}
}
