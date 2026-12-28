$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$os = Get-CimInstance Win32_OperatingSystem
$iso = (Join-Path $env:HYPERPANEL_DATA 'ISO')
$result = [ordered]@{
    hostName = $env:COMPUTERNAME
    os = $os.Caption
    memory = $os.TotalVisibleMemorySize * 1024
    free = $os.FreePhysicalMemory * 1024
    disks = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID,Size,FreeSpace)
    consoleListener = 2179 -in [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port
    vmconnect = Test-Path "$env:SystemRoot\System32\vmconnect.exe"
    freeRdp = [bool](Get-Command wfreerdp.exe -ErrorAction SilentlyContinue)
    library = $iso
    images = $null
    isoError = $null
}
try {
    $result.images = @(Get-ChildItem -LiteralPath $iso -File -Filter '*.iso' | Select-Object Name,Length)
} catch { $result.isoError = $_.Exception.Message }
$result | ConvertTo-Json -Depth 4 -Compress
