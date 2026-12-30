# PowerShell 7. No elevation, Hyper-V, storage module or actual host queries.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/vm-settings.ps1')

$panelRoot = 'D:\HyperPanelData'
$panelDisks = 'D:\HyperPanelData\Disks'
$ramKiB = 4096 * 1024 + 900
$diskFree = 19GB + 900MB
$otherFree = 10GB
$writes = 0

function Get-CimInstance {
    [CmdletBinding()]param($ClassName, $Property)
    if (!$ramKiB -or $ClassName -ne 'Win32_OperatingSystem') { throw 'No memory data' }
    @{ TotalVisibleMemorySize = $ramKiB; FreePhysicalMemory = 128 }
}
function Assert-PanelFolder($path) {
    if ($path -notin $panelRoot, $panelDisks) { throw 'Unexpected folder' }
}
function Get-Volume {
    [CmdletBinding()]param($DriveLetter, $FilePath)
    if ($DriveLetter -eq 'D') { return @{ SizeRemaining = $diskFree } }
    if ($FilePath -eq 'E:\Mount\Test.vhdx') { return @{ SizeRemaining = $otherFree } }
    throw 'Missing volume'
}
function Set-VMMemory { $script:writes++ }
function Set-VMProcessor { $script:writes++ }
function Check($actual, $expected) {
    if ($actual -ne $expected) { throw "Expected $expected, got $actual." }
}
function Reject([scriptblock]$action) {
    try { & $action } catch {
        if ($_.Exception.Message -notmatch '^(Проверь|Размер диска|Число vCPU|Память при запуске|Минимальная память|Максимальная память)') { throw }
        return
    }
    throw "Accepted an invalid request: $action"
}

Check (Get-PanelCpuLimit 1 128) 64
Check (Get-PanelCpuLimit 1 4) 4
Check (Get-PanelCpuLimit 2 128) 128
$vm = @{ Generation = 1; State = 'Off' }
Reject { Invoke-MachineSettings $vm @{ action = 'cpu'; settings = @{ count = 65L; maximum = 100L } } }
Check (Get-PanelMemoryMiB) 4096
Assert-PanelMemory 512L $true 32L 4096L -Create
Assert-PanelMemory 4096L $false -Create
Reject { Assert-PanelMemory 511L $false -Create }
Reject { Assert-PanelMemory 4097L $false -Create }
Reject { Assert-PanelMemory 512L $true 513L 1024L -Create }
Reject { Assert-PanelMemory 512L $true 32L 511L -Create }
Reject { Assert-PanelMemory 512L $true 32L 4097L -Create }
Reject { Assert-PanelMemory 512L $true -Create }
Reject { Assert-PanelMemory 512.25 $false -Create }
$change = @{ action = 'memory'; settings = @{ startup = 4096L; dynamic = $true; minimum = 32L; maximum = 4096L } }
Invoke-MachineSettings $vm $change
Check $writes 1
$ramKiB = 2048 * 1024
Reject { Invoke-MachineSettings $vm $change }
Check $writes 1
$ramKiB = 2097152L * 1024
Assert-PanelMemory 8192L $true 32L 1048576L -Create
Assert-PanelMemory 32768L $false
Reject { Assert-PanelMemory 8193L $false -Create }
Reject { Assert-PanelMemory 32769L $false }
Reject { Assert-PanelMemory 128L $true 32L 1048577L }
$ramKiB = $null
Check (Get-PanelMemoryMiB) 0
Reject { Assert-PanelMemory 512L $false -Create }

Check (Get-PanelDiskLimitGiB) 19
Assert-PanelDiskSize 19L
Reject { Assert-PanelDiskSize 20L }
Reject { Assert-PanelDiskSize 7L }
$diskFree = 4TB
Check (Get-PanelDiskLimitGiB) 2048
$diskFree = $null
Check (Get-PanelDiskLimitGiB) 0
Reject { Assert-PanelDiskSize 8L }
$vhd = @{ Path = 'E:\Mount\Test.vhdx'; FileSize = 9GB; Size = 16GB }
Check (Get-PanelDiskLimitGiB $vhd) 19
Assert-PanelDiskSize 19L $vhd
Reject { Assert-PanelDiskSize 20L $vhd }
$vhd.FileSize = 17GB
Check (Get-PanelDiskLimitGiB $vhd) 26
$vhd.Path = 'F:\Absent.vhdx'
Check (Get-PanelDiskLimitGiB $vhd) 0
Reject { Assert-PanelDiskSize 17L $vhd }
'Resource limit checks passed'
