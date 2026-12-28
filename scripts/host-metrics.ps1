param([switch]$TestNative)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Read-Counter($class, $properties) {
    if ($TestNative -and $class -like "Win32_Perf*") { return }
    try { Get-CimInstance -ClassName $class -Property $properties -OperationTimeoutSec 3 }
    catch { }
}

$cpu = @(Read-Counter 'Win32_PerfFormattedData_Counters_ProcessorInformation' @('Name','PercentProcessorTime'))
if (-not $cpu.Count) {
    $cpu = @(Read-Counter 'Win32_PerfFormattedData_PerfOS_Processor' @('Name','PercentProcessorTime'))
}
$threads = @($cpu | Where-Object Name -Match '^\d+(,\d+)?$' |
    Sort-Object { [int]($_.Name -split ',')[0] }, { [int]($_.Name -split ',')[-1] })
$processor = Read-Counter 'Win32_Processor' @('Name','NumberOfCores','NumberOfLogicalProcessors') | Select-Object -First 1
$ram = Read-Counter 'Win32_PerfFormattedData_PerfOS_Memory' @(
    'AvailableBytes','CommittedBytes','CommitLimit','CacheBytes','FreeAndZeroPageListBytes',
    'StandbyCacheCoreBytes','StandbyCacheNormalPriorityBytes','StandbyCacheReserveBytes',
    'ModifiedPageListBytes','PoolPagedBytes','PoolNonpagedBytes','PagesInputPersec','PagesOutputPersec'
)

$disks = @(Read-Counter 'Win32_PerfFormattedData_PerfDisk_PhysicalDisk' @('Name','PercentIdleTime','DiskReadBytesPersec','DiskWriteBytesPersec') |
    Where-Object Name -ne '_Total' | ForEach-Object {
        @{ name = $_.Name; load = [Math]::Clamp(100 - [int]$_.PercentIdleTime,0,100)
            read = $_.DiskReadBytesPersec; write = $_.DiskWriteBytesPersec }
    })
$interfaces = @(Read-Counter 'Win32_PerfFormattedData_Tcpip_NetworkInterface' @('Name','CurrentBandwidth','BytesReceivedPersec','BytesSentPersec') |
    Where-Object { $_.CurrentBandwidth -gt 0 } | ForEach-Object {
        @{ name = $_.Name; speed = $_.CurrentBandwidth; received = $_.BytesReceivedPersec; sent = $_.BytesSentPersec }
    } | Sort-Object { $_.received + $_.sent } -Descending)

$processes = @(Read-Counter 'Win32_PerfFormattedData_PerfProc_Process' @('Name','IDProcess','WorkingSetPrivate','PercentProcessorTime','IODataBytesPersec') |
    Where-Object { $_.IDProcess -gt 0 } | ForEach-Object {
        @{ name = $_.Name; pid = $_.IDProcess; memory = $_.WorkingSetPrivate
            cpu = [Math]::Round([Math]::Min(100, $_.PercentProcessorTime / [Environment]::ProcessorCount),1)
            io = $_.IODataBytesPersec }
    })

$gpus = @()
$nvidia = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if (-not $nvidia) {
    $candidate = Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $nvidia = Get-Item -LiteralPath $candidate }
}
if ($nvidia) {
    $exe = if ($nvidia -is [IO.FileInfo]) { $nvidia.FullName } else { $nvidia.Source }
    $gpus = @(& $exe '--query-gpu=name,utilization.gpu,temperature.gpu,memory.used,memory.total' '--format=csv,noheader,nounits' 2>$null |
        ConvertFrom-Csv -Header name,load,temperature,used,total | ForEach-Object {
            @{ name = $_.name.Trim()
                load = if ($_.load.Trim() -match '^\d+$') { [int]$_.load }
                temperature = if ($_.temperature.Trim() -match '^\d+(\.\d+)?$') { [double]::Parse($_.temperature,[Globalization.CultureInfo]::InvariantCulture) }
                used = if ($_.used.Trim() -match '^\d+$') { [long]$_.used * 1MB }
                total = if ($_.total.Trim() -match '^\d+$') { [long]$_.total * 1MB } }
        })
}
if (-not $gpus.Count) {
    $controllers = @(Read-Counter 'Win32_VideoController' @('Name'))
    $gpus = @($controllers | ForEach-Object { @{ name = $_.Name } })
}
$engines = @(Read-Counter 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine' @('Name','UtilizationPercentage') |
    Where-Object { $_.Name -match 'engtype_(.+)$' } |
    Group-Object { ($_.Name -split 'engtype_',2)[1] } | ForEach-Object {
        $largest = $_.Group | Group-Object { $_.Name -replace '^pid_\d+_', '' } |
            ForEach-Object { ($_.Group | Measure-Object UtilizationPercentage -Sum).Sum } |
            Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
        @{ name = $_.Name; load = [Math]::Min(100, $largest) }
    })

$sample = @{
    time = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    cpu = @{ name = $processor.Name; cores = $processor.NumberOfCores; threads = $processor.NumberOfLogicalProcessors
        load = ($cpu | Where-Object Name -eq '_Total').PercentProcessorTime
        logical = @($threads | ForEach-Object { $_.PercentProcessorTime }) }
    memory = @{
        available = $ram.AvailableBytes; committed = $ram.CommittedBytes; limit = $ram.CommitLimit
        free = $ram.FreeAndZeroPageListBytes; modified = $ram.ModifiedPageListBytes; cache = $ram.CacheBytes
        standby = if ($null -ne $ram.StandbyCacheCoreBytes) {
            [long]$ram.StandbyCacheCoreBytes + [long]$ram.StandbyCacheNormalPriorityBytes + [long]$ram.StandbyCacheReserveBytes
        }
        paged = $ram.PoolPagedBytes; nonpaged = $ram.PoolNonpagedBytes
        pagesIn = $ram.PagesInputPersec; pagesOut = $ram.PagesOutputPersec
    }
    disks = $disks; network = $interfaces; gpus = $gpus; engines = $engines
    processes = @(
        @('cpu','memory','io') | ForEach-Object { $key = $_; $processes | Sort-Object { $_[$key] } -Descending | Select-Object -First 30 } |
            Sort-Object { $_.pid } -Unique
    )
}
if (!$sample.cpu.logical.Count -or $null -eq $sample.cpu.load -or $null -eq $sample.memory.available -or
    !$sample.disks.Count -or !$sample.network.Count -or !$sample.processes.Count) {
    try {
        . "$PSScriptRoot/metrics-native.ps1"
        Update-NativeMetrics $sample
    } catch { [Console]::Error.WriteLine($_.Exception.Message) }
}
$sample | ConvertTo-Json -Depth 5 -Compress
