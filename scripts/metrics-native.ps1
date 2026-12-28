# Windows x64 fallback for service accounts without access to WMI performance classes.
# No driver, elevation, or external process handles are required.
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Net.NetworkInformation;
using Microsoft.Win32.SafeHandles;

public sealed class HostSample {
    [DllImport("ntdll.dll")]
    static extern int NtQuerySystemInformation(int kind, IntPtr buffer, int size, out int used);
    [DllImport("psapi.dll")]
    static extern bool GetPerformanceInfo([Out] byte[] info, int size);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint mode,uint attrs,IntPtr template);
    [DllImport("kernel32.dll")]
    static extern bool DeviceIoControl(SafeFileHandle h,uint code,IntPtr input,int length,[Out] byte[] data,int capacity,out int used,IntPtr asyncPtr);

    public Dictionary<int,long[]> Threads = new();
    public Dictionary<int,long[]> Processes = new();
    public Dictionary<int,string> Names = new();
    public Dictionary<string,long[]> Network = new();
    public Dictionary<int,long[]> Disks = new();
    public Dictionary<string,long> Ram = new();
    public long Time;

    static void Query(int kind,int size,Action<IntPtr,int> read) {
        while(size>0 && size<=67108864) {
            var p=Marshal.AllocHGlobal(size);
            try {
                int status=NtQuerySystemInformation(kind,p,size,out int used);
                if(status==0) { if(used>0 && used<=size) read(p,used); return; }
                if(status!=unchecked((int)0xc0000004)) return;
                size=Math.Max(size*2,used);
            } finally { Marshal.FreeHGlobal(p); }
        }
    }
    static long L(IntPtr p,int offset)=>Marshal.ReadInt64(p,offset);
    static long U(IntPtr p,int offset)=>(uint)Marshal.ReadInt32(p,offset);
    public HostSample(int[] disks) {
        if(IntPtr.Size!=8) return;
        Time=Stopwatch.GetTimestamp();
        // SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION. Kernel time includes idle.
        Query(8,48*256,(p,len)=>{
            for(int i=0;i+48<=len;i+=48) Threads[i/48]=new[]{L(p,i),L(p,i+8)+L(p,i+16)};
        });
        // SYSTEM_PROCESS_INFORMATION, x64 Windows 11. Never open other processes.
        Query(5,2097152,(start,len)=>{
            for(int i=0;i<=len-256;) {
                var p=start+i;
                int next=Marshal.ReadInt32(p), pid=Marshal.ReadInt32(p,80);
                int bytes=(ushort)Marshal.ReadInt16(p,56);
                long pos=L(p,64)-start.ToInt64();
                if(pid>0 && bytes>0 && pos>=0 && pos<=len-bytes) {
                    Names[pid]=Marshal.PtrToStringUni(start+(int)pos,bytes/2);
                    Processes[pid]=new[]{L(p,32),L(p,40)+L(p,48),L(p,8),L(p,232)+L(p,240)};
                }
                if(next<256 || next>len-i) break;
                i+=next;
            }
        });
        byte[] perf=new byte[104];
        if(GetPerformanceInfo(perf,perf.Length)) {
            long page=BitConverter.ToInt64(perf,80);
            if(page>0) {
                string[] fields={"committed","limit",null,null,"available",null,null,"paged","nonpaged"};
                for(int i=0;i<fields.Length;i++) if(fields[i]!=null)
                    Ram[fields[i]]=BitConverter.ToInt64(perf,8+i*8)*page;
            }
        }
        // SYSTEM_MEMORY_LIST_INFORMATION: zero, free, modified, and eight standby lists.
        Query(80,4096,(p,len)=>{
            if(len<104) return;
            long page=Environment.SystemPageSize,standby=0;
            for(int i=0;i<8;i++) standby+=L(p,40+8*i);
            Ram["free"]=(L(p,0)+L(p,8))*page;
            Ram["modified"]=L(p,16)*page;
            Ram["standby"]=standby*page;
        });
        Query(21,4096,(p,len)=>{ if(len>=8) Ram["cache"]=L(p,0); });
        Query(2,4096,(p,len)=>{
            if(len<112) return;
            Ram["pagesIn"]=U(p,80);
            Ram["pagesOut"]=U(p,96);
        });
        try {
            foreach(var nic in NetworkInterface.GetAllNetworkInterfaces()) try {
                if(nic.OperationalStatus!=OperationalStatus.Up || nic.NetworkInterfaceType==NetworkInterfaceType.Loopback) continue;
                var s=nic.GetIPStatistics();
                Network[nic.Name]=new[]{s.BytesReceived,s.BytesSent,nic.Speed};
            } catch(NetworkInformationException) {}
        } catch(NetworkInformationException) {}
        foreach(int id in disks) {
            using var h=CreateFile(@"\\.\PhysicalDrive"+id,0,3,IntPtr.Zero,3,0,IntPtr.Zero);
            byte[] d=new byte[128];
            if(!h.IsInvalid && DeviceIoControl(h,0x70020,IntPtr.Zero,0,d,d.Length,out int used,IntPtr.Zero) && used>=64)
                Disks[id]=new[]{BitConverter.ToInt64(d,0),BitConverter.ToInt64(d,8),BitConverter.ToInt64(d,32),BitConverter.ToInt64(d,56)};
        }
    }
}
"@


function Update-NativeMetrics($sample) {
    $ids = [int[]]@()
    if (!$sample.disks.Count) {
        $ids = [int[]]@(Read-Counter Win32_DiskDrive @('Index') | ForEach-Object { $_.Index })
        if (!$ids.Count) { $ids = [int[]](0..15) }
    }
    $a = [HostSample]::new($ids)
    Start-Sleep -Milliseconds 500
    $b = [HostSample]::new($ids)
    $elapsed = ($b.Time - $a.Time) / [Diagnostics.Stopwatch]::Frequency
    if ($elapsed -le 0) { return }
    function Rate($before,$after) {
        if ($after -ge $before) { [Math]::Round(($after-$before)/$elapsed,1) }
    }
    function Bound($percent) { [Math]::Round([Math]::Clamp([double]$percent,0.0,100.0),1) }
    $loads = @(foreach ($id in ($b.Threads.Keys | Sort-Object)) {
        $x = $a.Threads[$id]; $y = $b.Threads[$id]
        if ($x -and $y[1] -gt $x[1]) { Bound (100*(1-($y[0]-$x[0])/($y[1]-$x[1]))) }
    })
    if ($loads.Count -and $loads.Count -eq $b.Threads.Count) {
        if (!$sample.cpu.logical.Count) { $sample.cpu.logical=$loads }
        if (!$sample.cpu.threads) { $sample.cpu.threads=$loads.Count }
        if ($null -eq $sample.cpu.load) { $sample.cpu.load=[Math]::Round(($loads | Measure-Object -Average).Average,1) }
    }
    foreach ($key in $b.Ram.Keys) {
        if ($null -ne $sample.memory[$key]) { continue }
        if ($key -in 'pagesIn','pagesOut') {
            if ($a.Ram.ContainsKey($key)) { $sample.memory[$key]=Rate $a.Ram[$key] $b.Ram[$key] }
        } else { $sample.memory[$key]=$b.Ram[$key] }
    }
    if (!$sample.disks.Count) {
        $sample.disks = @(foreach ($id in $b.Disks.Keys) {
            $x=$a.Disks[$id]; $y=$b.Disks[$id]
            if (!$x -or $y[3] -le $x[3]) { continue }
            @{name="Диск $id"; read=Rate $x[0] $y[0]; write=Rate $x[1] $y[1]
              load=Bound (100*(1-($y[2]-$x[2])/($y[3]-$x[3])))}
        })
    }
    if (!$sample.network.Count) {
        $sample.network = @(foreach ($key in $b.Network.Keys) {
            $x=$a.Network[$key]; $y=$b.Network[$key]
            if (!$x) { continue }
            @{name=$key; speed=$y[2]; received=Rate $x[0] $y[0]; sent=Rate $x[1] $y[1]}
        })
    }
    if (!$sample.processes.Count) {
        $rows = @(foreach ($id in $b.Processes.Keys) {
            $x=$a.Processes[$id]; $y=$b.Processes[$id]
            if (!$x -or $x[0] -ne $y[0]) { continue }
            @{pid=$id; name=$b.Names[$id]; memory=$y[2]; io=Rate $x[3] $y[3]
              cpu=Bound (($y[1]-$x[1])/($elapsed*100000*[Environment]::ProcessorCount))}
        })
        $sample.processes = @(
            'cpu','memory','io' | ForEach-Object { $key=$_; $rows | Sort-Object { $_[$key] } -Descending | Select-Object -First 30 } |
                Sort-Object { $_.pid } -Unique
        )
    }
    $sample.time=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
}
