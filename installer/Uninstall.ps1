#Requires -Version 5.1
[CmdletBinding()]
param([switch]$RemoveVMsAndData)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

function Get-HyperPanelInstallRoot {
    return (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'HyperPanel')
}

function Get-HyperPanelLocalRoot {
    return (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'HyperPanel')
}

function Get-TailscaleExecutable {
    return (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Tailscale\tailscale.exe')
}

function Get-ScExecutable {
    $systemRoot = $env:SystemRoot
    if (![string]::IsNullOrWhiteSpace($systemRoot)) {
        $candidate = Join-Path $systemRoot 'System32\sc.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return 'sc.exe'
}

function Test-IsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Invoke-ProcessCapture {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Arguments = '',
        [int]$TimeoutSeconds = 120
    )
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (!$process.Start()) { throw "Не удалось запустить $FilePath." }
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        $milliseconds = if ($TimeoutSeconds -gt 0) { $TimeoutSeconds * 1000 } else { -1 }
        if (!$process.WaitForExit($milliseconds)) {
            try { $process.Kill() } catch {}
            try { $process.WaitForExit() } catch {}
            throw "Команда $FilePath не завершилась вовремя."
        }
        $process.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            StandardOutput = [string]$outTask.Result
            StandardError = [string]$errTask.Result
        }
    } finally { $process.Dispose() }
}

function Test-HyperPanelDataPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path -notmatch '^[A-Z]:\\HyperPanelData\\?$') { return $false }
    try { return ([IO.Path]::GetFullPath($Path).TrimEnd('\') -match '^[A-Z]:\\HyperPanelData$') } catch { return $false }
}

function Test-PathWithin {
    param([string]$Path, [string]$Root)
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($Root)) { return $false }
    try {
        $fullPath = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
        $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    } catch { return $false }
    if ([string]::Equals($fullPath, $fullRoot, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    foreach ($separator in @('\', '/')) {
        if ($fullPath.StartsWith($fullRoot + $separator, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Assert-DataRootPath {
    param([string]$DataRoot, [string]$Root)
    if ([string]::IsNullOrWhiteSpace($DataRoot)) { return }
    if (!(Test-HyperPanelDataPath $DataRoot)) { throw 'Недопустимый путь HyperPanelData.' }
    $data = $DataRoot.TrimEnd('\')
    if ($Root) {
        $install = $Root.TrimEnd('\', '/')
        if ([string]::Equals($data, $install, [StringComparison]::OrdinalIgnoreCase) -or
            (Test-PathWithin -Path $Root -Root $data)) {
            throw 'Каталог установки и каталог данных пересекаются.'
        }
    }
}

function Get-DataRootFromOwner {
    param([Parameter(Mandatory)][string]$Root)
    $owner = Join-Path $Root 'owner.txt'
    if (!(Test-Path -LiteralPath $owner -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $owner -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Файл owner.txt является ссылкой.' }
    $raw = $null
    foreach ($line in [IO.File]::ReadAllLines($owner)) {
        $parts = $line.Split([char[]]@('='), 2)
        if ($parts.Count -eq 2 -and $parts[0] -ceq 'HYPERPANEL_DATA') { $raw = $parts[1]; break }
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    if (!(Test-HyperPanelDataPath $raw)) { throw 'В owner.txt указан недопустимый путь HyperPanelData.' }
    return $raw.TrimEnd('\')
}

function Assert-PlainDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (!(Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Небезопасный каталог: $Path"
    }
}

function Assert-PlainTree {
    param([Parameter(Mandatory)][string]$Path)
    $rootItem = Get-Item -LiteralPath $Path -Force
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Путь является ссылкой: $Path" }
    if (!$rootItem.PSIsContainer) { return }
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $dirItem = Get-Item -LiteralPath $dir -Force
        if ($dirItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Путь является ссылкой: $dir" }
        foreach ($child in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Внутри найден ссылочный объект: $($child.FullName)"
            }
            if ($child.PSIsContainer) { $stack.Push($child.FullName) }
        }
    }
}

function Remove-PlainTree {
    param([Parameter(Mandatory)][string]$Path)
    if (!(Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Путь является ссылкой: $Path" }
    if ($item.PSIsContainer) {
        Assert-PlainTree -Path $Path
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    } else {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
    if (Test-Path -LiteralPath $Path) { throw "Не удалось удалить: $Path" }
}

function Write-UninstallLog {
    param([string]$Message)
    [Console]::Out.WriteLine($Message)
}

function Add-UninstallWarning {
    param($Warnings, [string]$Message)
    if ($null -ne $Warnings) { $Warnings.Add($Message) }
    Write-UninstallLog ('ВНИМАНИЕ: ' + $Message)
}

function Add-UninstallFailure {
    param($Failures, [string]$Message)
    if ($null -ne $Failures) { $Failures.Add($Message) }
    Write-UninstallLog ('ОШИБКА: ' + $Message)
}

function Invoke-UninstallStep {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][scriptblock]$Action,
        $Warnings,
        $Failures
    )
    Write-UninstallLog $Title
    try { $null = & $Action $Warnings $Failures }
    catch { Add-UninstallFailure $Failures $_.Exception.Message }
}

function Get-PanelService {
    $services = @(Get-CimInstance Win32_Service -Filter "Name='HyperPanel'" -ErrorAction SilentlyContinue)
    if ($services.Count -eq 0) { return $null }
    if ($services.Count -gt 1) { throw 'Найдено несколько служб HyperPanel.' }
    return $services[0]
}

function Stop-PanelService {
    param([Parameter(Mandatory)]$Service)
    if ($Service.State -eq 'Stopped') { return }
    try {
        Stop-Service -Name 'HyperPanel' -Force -ErrorAction Stop
    } catch {
        $current = Get-PanelService
        if ($current -and $current.State -ne 'Stopped') { throw }
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ([DateTime]::UtcNow -lt $deadline) {
        $current = Get-PanelService
        if (!$current -or $current.State -eq 'Stopped') { return }
        Start-Sleep -Milliseconds 500
    }
    throw 'Служба HyperPanel не остановилась за 30 секунд.'
}

function Remove-PanelServiceRegistration {
    $result = Invoke-ProcessCapture -FilePath (Get-ScExecutable) -Arguments 'delete HyperPanel'
    if ($result.ExitCode -ne 0 -and $result.ExitCode -ne 1060 -and $result.ExitCode -ne 1072) {
        $message = ($result.StandardError + ' ' + $result.StandardOutput).Trim()
        throw ('Не удалось удалить службу HyperPanel: ' + $message)
    }
    for ($i = 0; $i -lt 30; $i++) {
        if (!(Get-PanelService)) { return }
        Start-Sleep -Milliseconds 500
    }
    throw 'Служба HyperPanel всё ещё зарегистрирована.'
}

function Get-ComputedServiceSid {
    param([Parameter(Mandatory)][string]$Name)
    $sha1 = [Security.Cryptography.SHA1]::Create()
    try {
        $bytes = [Text.Encoding]::Unicode.GetBytes($Name.ToUpperInvariant())
        $hash = $sha1.ComputeHash($bytes)
        $parts = @()
        for ($i = 0; $i -lt 5; $i++) { $parts += [BitConverter]::ToUInt32($hash, $i * 4) }
        return 'S-1-5-80-' + ($parts -join '-')
    } finally { $sha1.Dispose() }
}

function Get-PanelServiceAccountSid {
    try {
        $sid = ([Security.Principal.NTAccount]'NT SERVICE\HyperPanel').Translate([Security.Principal.SecurityIdentifier])
        if ($sid) { return $sid.Value }
    } catch {}
    try {
        $result = Invoke-ProcessCapture -FilePath (Get-ScExecutable) -Arguments 'showsid HyperPanel'
        if ($result.ExitCode -eq 0) {
            $text = $result.StandardOutput
            if ($text -match '(S-1-5-80(?:-\d+){5})') { return $Matches[1] }
        }
    } catch {}
    return (Get-ComputedServiceSid 'HyperPanel')
}

function Get-HyperVAdministratorsGroup {
    try {
        $sid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-578')
        return (Get-LocalGroup -SID $sid -ErrorAction Stop)
    } catch { return $null }
}

function Get-HyperVGroupMembers {
    param([Parameter(Mandatory)]$Group)
    return @(Get-LocalGroupMember -Group $Group -ErrorAction Stop)
}

function Get-MemberSid {
    param($Member)
    if ($null -eq $Member) { return '' }
    if ($Member.PSObject.Properties['SID'] -and $Member.SID) { return [string]$Member.SID.Value }
    return ''
}

function Get-MemberName {
    param($Member)
    if ($null -eq $Member) { return '' }
    if ($Member.PSObject.Properties['Name'] -and $Member.Name) { return [string]$Member.Name }
    return ''
}

function Test-GroupMemberMatches {
    param($Entry, [string[]]$Sids, [string[]]$Names)
    $entrySid = Get-MemberSid $Entry
    $entryName = Get-MemberName $Entry
    if (!$entrySid -and $entryName -match '^S-1-5-') { $entrySid = $entryName }
    if ($entrySid -and $entrySid -in $Sids) { return $true }
    if ($entryName -and $entryName -in $Names) { return $true }
    return $false
}

function Remove-HyperVGroupMember {
    param(
        [Parameter(Mandatory)]$Group,
        [object[]]$Candidates,
        [string[]]$Sids,
        [string[]]$Names
    )
    $removed = $false
    foreach ($candidate in @($Candidates)) {
        if ($null -eq $candidate) { continue }
        try {
            Remove-LocalGroupMember -Group $Group -Member $candidate -ErrorAction Stop
            $removed = $true
        } catch {}
    }
    $members = $null
    try { $members = @(Get-HyperVGroupMembers -Group $Group) } catch { $members = $null }
    if ($null -ne $members) {
        foreach ($entry in $members) {
            if (Test-GroupMemberMatches -Entry $entry -Sids $Sids -Names $Names) {
                throw 'Не удалось удалить учётную запись из группы Hyper-V Administrators.'
            }
        }
        return
    }
    if (!$removed) { throw 'Не удалось удалить учётную запись из группы Hyper-V Administrators.' }
}

function Remove-HyperVAdministratorsMembership {
    param([string]$Sid)
    $group = Get-HyperVAdministratorsGroup
    if (!$group) { return }
    $names = @('NT SERVICE\HyperPanel', 'HyperPanel')
    $sids = @()
    if (![string]::IsNullOrWhiteSpace($Sid)) { $sids += $Sid }
    $computed = Get-ComputedServiceSid 'HyperPanel'
    if ($computed -and $computed -notin $sids) { $sids += $computed }
    $members = $null
    try { $members = @(Get-HyperVGroupMembers -Group $group) } catch { $members = $null }
    $candidates = @()
    if ($null -ne $members) {
        $found = $false
        foreach ($member in $members) {
            if (Test-GroupMemberMatches -Entry $member -Sids $sids -Names $names) {
                $found = $true
                $candidates += $member
            }
        }
        if (!$found) { return }
        $candidates += $sids
        $candidates += $names
    } else {
        # Enumeration can fail when the group already contains an orphaned service SID.
        $candidates += $sids
        $candidates += $names
    }
    Remove-HyperVGroupMember -Group $group -Candidates $candidates -Sids $sids -Names $names
}

function Get-AgentTask {
    $tasks = @(Get-ScheduledTask -TaskName 'HyperPanel Desktop Agent' -ErrorAction SilentlyContinue)
    if ($tasks.Count -eq 0) { return $null }
    if ($tasks.Count -gt 1) { throw 'Найдено несколько задач HyperPanel Desktop Agent.' }
    return $tasks[0]
}

function Stop-AgentTask {
    param([Parameter(Mandatory)]$Task)
    if ($Task.State -eq 'Running') {
        Stop-ScheduledTask -InputObject $Task -ErrorAction Stop
    }
}

function Remove-AgentTask {
    param([Parameter(Mandatory)]$Task)
    Unregister-ScheduledTask -InputObject $Task -Confirm:$false -ErrorAction Stop
}

function Remove-RtcFirewallRule {
    $rules = @(Get-NetFirewallRule -Name 'HyperPanel-RTC-Tailscale' -ErrorAction SilentlyContinue)
    if ($rules.Count -gt 0) {
        Remove-NetFirewallRule -Name 'HyperPanel-RTC-Tailscale' -ErrorAction Stop
    }
}

function Select-HyperPanelProcesses {
    param([object[]]$Processes, [string]$Root)
    $result = @()
    if (!$Processes -or [string]::IsNullOrWhiteSpace($Root)) { return $result }
    $trimmed = $Root.TrimEnd('\', '/')
    $nodeExe = $null
    $cut = $trimmed.LastIndexOfAny([char[]]@('\', '/'))
    if ($cut -gt 0) {
        $programs = $trimmed.Substring(0, $cut).Replace('/', '\').TrimEnd('\')
        $nodeExe = $programs + '\nodejs\node.exe'
    }
    foreach ($process in $Processes) {
        if (!$process -or !$process.ProcessId) { continue }
        $name = [string]$process.Name
        $executable = [string]$process.ExecutablePath
        $command = [string]$process.CommandLine
        $ours = $false
        if ($executable -and (Test-PathWithin -Path $executable -Root $trimmed)) {
            $ours = $true
        } elseif ($name -ieq 'node.exe' -and $nodeExe -and $executable -and
                  [string]::Equals($executable, $nodeExe, [StringComparison]::OrdinalIgnoreCase) -and
                  $command -match '^\s*"?[^"]*node\.exe"?\s+(?:server|tailnet)\.mjs\s*$') {
            # The service starts these two with relative script names and WorkingDirectory = Root.
            $ours = $true
        } elseif ($command -and (
            $command.IndexOf($trimmed + '\', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $command.IndexOf($trimmed + '/', [StringComparison]::OrdinalIgnoreCase) -ge 0)) {
            $ours = $true
        } elseif ($command -and $command -match 'scripts[\\/]hyperv-worker\.ps1' -and
                  $command -match 'hyperpanel-[0-9a-f]{32}') {
            $ours = $true
        }
        if ($ours -and $name -in @('node.exe', 'pwsh.exe', 'HyperPanelService.exe', 'hp-rtc.exe', 'ffmpeg.exe')) {
            $result += $process
        }
    }
    return $result
}

function Stop-HyperPanelProcesses {
    param([Parameter(Mandatory)][string]$Root)
    $processes = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    foreach ($process in @(Select-HyperPanelProcesses -Processes $processes -Root $Root)) {
        if ($process.ProcessId -eq $PID) { continue }
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
    }
    for ($i = 0; $i -lt 10; $i++) {
        $remaining = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
        $still = @(Select-HyperPanelProcesses -Processes $remaining -Root $Root | Where-Object { $_.ProcessId -ne $PID })
        if ($still.Count -eq 0) { return }
        Start-Sleep -Milliseconds 300
    }
    $ids = ($still | ForEach-Object { [string]$_.ProcessId }) -join ', '
    throw "Не удалось завершить процессы HyperPanel: $ids"
}

function Read-TailscaleServeStatus {
    param([Parameter(Mandatory)][string]$Tailscale)
    $result = Invoke-ProcessCapture -FilePath $Tailscale -Arguments 'serve status --json'
    $text = $result.StandardOutput.Trim()
    $errorText = $result.StandardError.Trim()
    if ($result.ExitCode -ne 0) {
        if (($text + ' ' + $errorText) -match 'No serve config') { return $null }
        throw 'Не удалось прочитать конфигурацию Tailscale Serve.'
    }
    if ([string]::IsNullOrWhiteSpace($text) -or $text -ceq 'No serve config') {
        if ($errorText -match 'No serve config') { return $null }
        return $null
    }
    return $text
}

function Disable-TailscaleServeRoot {
    param([Parameter(Mandatory)][string]$Tailscale, [Parameter(Mandatory)][int]$Port)
    $result = Invoke-ProcessCapture -FilePath $Tailscale -Arguments ("serve --https={0} --set-path=/ off" -f $Port)
    if ($result.ExitCode -ne 0) {
        $message = ($result.StandardError + ' ' + $result.StandardOutput).Trim()
        throw $message
    }
}

function Get-HyperPanelServeTargets {
    param($Config)
    $targets = New-Object 'System.Collections.Generic.List[object]'
    if (!$Config) { return @() }
    $webProperty = $Config.PSObject.Properties['Web']
    if (!$webProperty -or !$webProperty.Value) { return @() }
    foreach ($webEntry in @($webProperty.Value.PSObject.Properties)) {
        $server = $webEntry.Value
        if (!$server) { continue }
        $handlersProperty = $server.PSObject.Properties['Handlers']
        if (!$handlersProperty -or !$handlersProperty.Value) { continue }
        $rootHandler = $handlersProperty.Value.PSObject.Properties['/']
        if (!$rootHandler -or !$rootHandler.Value) { continue }
        $proxyProperty = $rootHandler.Value.PSObject.Properties['Proxy']
        if (!$proxyProperty -or !$proxyProperty.Value) { continue }
        $proxy = ([string]$proxyProperty.Value).TrimEnd('/')
        if ($proxy -notin @('http://127.0.0.1:5188', 'http://localhost:5188')) { continue }
        $hostPort = [string]$webEntry.Name
        $index = $hostPort.LastIndexOf(':')
        if ($index -le 0) { continue }
        $port = 0
        if (![int]::TryParse($hostPort.Substring($index + 1), [ref]$port)) { continue }
        if ($port -lt 1 -or $port -gt 65535) { continue }
        $targets.Add([pscustomobject]@{ HostPort = $hostPort; Port = $port })
    }
    return $targets.ToArray()
}

function Remove-TailscaleServeRoute {
    param($Warnings)
    $tailscale = Get-TailscaleExecutable
    if ([string]::IsNullOrWhiteSpace($tailscale) -or !(Test-Path -LiteralPath $tailscale -PathType Leaf)) {
        return
    }
    try {
        $beforeText = Read-TailscaleServeStatus -Tailscale $tailscale
    } catch {
        Add-UninstallWarning $Warnings ('Не удалось проверить Tailscale Serve: ' + $_.Exception.Message)
        return
    }
    if ([string]::IsNullOrWhiteSpace($beforeText)) { return }
    try {
        $config = $beforeText | ConvertFrom-Json
    } catch {
        Add-UninstallWarning $Warnings 'Не удалось разобрать конфигурацию Tailscale Serve.'
        return
    }
    $targets = @(Get-HyperPanelServeTargets -Config $config)
    if ($targets.Count -eq 0) { return }
    foreach ($port in @($targets | Select-Object -ExpandProperty Port -Unique)) {
        try {
            Disable-TailscaleServeRoot -Tailscale $tailscale -Port $port
        } catch {
            Add-UninstallWarning $Warnings ("Не удалось удалить маршрут Tailscale Serve на порту ${port}: " + $_.Exception.Message)
        }
    }
    try {
        $afterText = Read-TailscaleServeStatus -Tailscale $tailscale
        if (![string]::IsNullOrWhiteSpace($afterText)) {
            $afterConfig = $afterText | ConvertFrom-Json
            $remaining = @(Get-HyperPanelServeTargets -Config $afterConfig)
            if ($remaining.Count -gt 0) {
                $ports = (@($remaining | ForEach-Object { $_.Port } | Sort-Object -Unique)) -join ', '
                Add-UninstallWarning $Warnings ("Маршрут Tailscale Serve всё ещё указывает на HyperPanel (порты: ${ports}).")
            }
        }
    } catch {
        Add-UninstallWarning $Warnings ('Не удалось проверить удаление маршрута Tailscale Serve: ' + $_.Exception.Message)
    }
}

function Get-HyperVVirtualMachines {
    return @(Get-VM -ErrorAction Stop)
}

function Get-ManagedVirtualMachines {
    param([string]$DataRoot, [object[]]$VirtualMachines)
    $result = @()
    if ([string]::IsNullOrWhiteSpace($DataRoot) -or !$VirtualMachines) { return $result }
    $vmRoot = Join-Path $DataRoot 'VMs'
    foreach ($machine in $VirtualMachines) {
        if (!$machine) { continue }
        $location = $null
        if ($machine.PSObject.Properties['ConfigurationLocation']) { $location = $machine.ConfigurationLocation }
        $path = $null
        if ($machine.PSObject.Properties['Path']) { $path = $machine.Path }
        if ((Test-PathWithin -Path $location -Root $vmRoot) -or (Test-PathWithin -Path $path -Root $vmRoot)) {
            $result += $machine
        }
    }
    return $result
}

function Stop-ManagedVirtualMachine {
    param([Parameter(Mandatory)]$VM)
    if ($VM.State -ne 'Off') {
        Stop-VM -VM $VM -TurnOff -Force -Confirm:$false -ErrorAction Stop
    }
}

function Remove-ManagedVirtualMachine {
    param([Parameter(Mandatory)]$VM)
    Remove-VM -VM $VM -Force -Confirm:$false -ErrorAction Stop
}

function Get-ManagedHyperVSwitches {
    return @(Get-VMSwitch -ErrorAction Stop | Where-Object { $_.Notes -eq 'HyperPanel' })
}

function Get-SwitchConnectedAdapters {
    param([Parameter(Mandatory)]$Switch)
    return @(Get-VM -ErrorAction Stop | Get-VMNetworkAdapter -ErrorAction Stop | Where-Object { $_.SwitchName -eq $Switch.Name })
}

function Remove-ManagedHyperVSwitch {
    param([Parameter(Mandatory)]$Switch)
    Remove-VMSwitch -VMSwitch $Switch -Force -Confirm:$false -ErrorAction Stop
}

function Get-VirtualMachineDataUsers {
    param([Parameter(Mandatory)][string]$DataRoot, [object[]]$VirtualMachines)
    $users = @()
    foreach ($machine in $VirtualMachines) {
        if (!$machine) { continue }
        $location = $null
        $path = $null
        if ($machine.PSObject.Properties['ConfigurationLocation']) { $location = $machine.ConfigurationLocation }
        if ($machine.PSObject.Properties['Path']) { $path = $machine.Path }
        if ((Test-PathWithin -Path $location -Root $DataRoot) -or (Test-PathWithin -Path $path -Root $DataRoot)) {
            $users += [string]$machine.Name
            continue
        }
        $drives = @()
        try { $drives += @(Get-VMHardDiskDrive -VM $machine -ErrorAction SilentlyContinue) } catch {}
        try { $drives += @(Get-VMDvdDrive -VM $machine -ErrorAction SilentlyContinue) } catch {}
        foreach ($drive in $drives) {
            $drivePath = $null
            if ($drive -and $drive.PSObject.Properties['Path']) { $drivePath = $drive.Path }
            if ($drivePath -and (Test-PathWithin -Path ([string]$drivePath) -Root $DataRoot)) {
                $users += [string]$machine.Name
                break
            }
        }
    }
    return @($users | Select-Object -Unique)
}

function Remove-HyperPanelVirtualization {
    param([Parameter(Mandatory)][string]$DataRoot, $Warnings, $Failures)
    Assert-PlainDirectory -Path $DataRoot
    if (!(Test-Path -LiteralPath $DataRoot)) { return }
    $machines = @(Get-HyperVVirtualMachines)
    $managed = @(Get-ManagedVirtualMachines -DataRoot $DataRoot -VirtualMachines $machines)
    foreach ($machine in $managed) {
        try {
            Write-UninstallLog ('Удаление ВМ: ' + $machine.Name)
            Stop-ManagedVirtualMachine -VM $machine
            Remove-ManagedVirtualMachine -VM $machine
        } catch {
            Add-UninstallFailure $Failures ("Не удалось удалить ВМ «$($machine.Name)»: " + $_.Exception.Message)
        }
    }
    foreach ($switch in @(Get-ManagedHyperVSwitches)) {
        try {
            $connected = @(Get-SwitchConnectedAdapters -Switch $switch)
        } catch {
            Add-UninstallFailure $Failures ("Не удалось проверить коммутатор «$($switch.Name)»: " + $_.Exception.Message)
            continue
        }
        if ($connected.Count -gt 0) {
            Add-UninstallWarning $Warnings ("Коммутатор Hyper-V «$($switch.Name)» используется другими ВМ и сохранён.")
            continue
        }
        try {
            Write-UninstallLog ('Удаление коммутатора Hyper-V: ' + $switch.Name)
            Remove-ManagedHyperVSwitch -Switch $switch
        } catch {
            Add-UninstallFailure $Failures ("Не удалось удалить коммутатор «$($switch.Name)»: " + $_.Exception.Message)
        }
    }
    $remaining = @(Get-HyperVVirtualMachines)
    $users = @(Get-VirtualMachineDataUsers -DataRoot $DataRoot -VirtualMachines $remaining)
    if ($users.Count -gt 0) {
        Add-UninstallWarning $Warnings ("Каталог данных $DataRoot используется другими виртуальными машинами (" + ($users -join ', ') + ') и сохранён.')
        return
    }
    Write-UninstallLog ('Удаление данных HyperPanel: ' + $DataRoot)
    Remove-PlainTree -Path $DataRoot
}

function Test-HyperPanelTempArtifactName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    return ($Name -match '^hyperpanel-[0-9a-f]{32}\.error\.txt$' -or
        $Name -match '^hyperpanel-seed-[0-9a-f]{32}$' -or
        $Name -match '^HyperPanel-[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\.exe$')
}

function Get-HyperPanelTempArtifactPaths {
    param([string]$InstallRoot)
    $result = @()
    $roots = New-Object 'System.Collections.Generic.List[string]'
    $temp = [IO.Path]::GetTempPath()
    if (![string]::IsNullOrWhiteSpace($temp)) { $roots.Add($temp.TrimEnd('\', '/')) }
    if (![string]::IsNullOrWhiteSpace($env:WINDIR)) {
        $systemTemp = Join-Path $env:WINDIR 'Temp'
        if (!$roots.Contains($systemTemp)) { $roots.Add($systemTemp) }
    }
    foreach ($dir in $roots) {
        if (!(Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($entry in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
            if (Test-HyperPanelTempArtifactName -Name $entry.Name) { $result += $entry.FullName }
        }
    }
    if (![string]::IsNullOrWhiteSpace($InstallRoot)) {
        $programs = Split-Path -Parent $InstallRoot
        if ($programs -and (Test-Path -LiteralPath $programs -PathType Container)) {
            $entries = @(Get-ChildItem -LiteralPath $programs -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^HyperPanelSetup-[0-9a-f]{32}$' })
            foreach ($entry in $entries) { $result += $entry.FullName }
        }
    }
    return $result
}

function Remove-HyperPanelTempArtifacts {
    param([string]$InstallRoot, $Warnings)
    foreach ($path in @(Get-HyperPanelTempArtifactPaths -InstallRoot $InstallRoot)) {
        try {
            Remove-PlainTree -Path $path
        } catch {
            Add-UninstallWarning $Warnings ("Не удалось удалить временный файл ${path}: " + $_.Exception.Message)
        }
    }
}

function Assert-PanelServiceOwnership {
    param($Service, [Parameter(Mandatory)][string]$Root)
    if (!$Service) { return }
    $expectedPath = Join-Path $Root 'HyperPanelService.exe'
    $actual = ([string]$Service.PathName).Trim()
    $allowed = @(
        ('"' + $expectedPath + '"'),
        $expectedPath
    )
    $matched = $false
    foreach ($candidate in $allowed) {
        if ([string]::Equals($actual, $candidate, [StringComparison]::OrdinalIgnoreCase)) { $matched = $true; break }
    }
    if (!$matched) {
        throw "Служба HyperPanel указывает на другой файл: $actual"
    }
}

function Invoke-HyperPanelUninstall {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowNull()][string]$DataRoot,
        [switch]$RemoveVMsAndData
    )
    if ([string]::IsNullOrWhiteSpace($Root)) { throw 'Не указан каталог установки.' }
    try { $Root = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/') } catch { throw 'Недопустимый путь установки.' }
    if (!$PSBoundParameters.ContainsKey('DataRoot')) {
        $DataRoot = Get-DataRootFromOwner -Root $Root
    }
    if (![string]::IsNullOrWhiteSpace($DataRoot)) { $DataRoot = $DataRoot.TrimEnd('\', '/') }
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $failures = New-Object 'System.Collections.Generic.List[string]'

    # All conflict checks happen before the first mutation.
    if (Test-Path -LiteralPath $Root) { Assert-PlainDirectory -Path $Root }
    Assert-DataRootPath -DataRoot $DataRoot -Root $Root
    if ($RemoveVMsAndData -and $DataRoot -and (Test-Path -LiteralPath $DataRoot)) {
        Assert-PlainDirectory -Path $DataRoot
    }
    $localRoot = Get-HyperPanelLocalRoot
    if ($localRoot -and (Test-Path -LiteralPath $localRoot)) { Assert-PlainDirectory -Path $localRoot }
    $service = Get-PanelService
    Assert-PanelServiceOwnership -Service $service -Root $Root
    $serviceSid = Get-PanelServiceAccountSid

    Invoke-UninstallStep -Title 'Удаление задачи агента рабочего стола...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        $task = Get-AgentTask
        if ($task) {
            Stop-AgentTask -Task $task
            Remove-AgentTask -Task $task
        }
    }

    Invoke-UninstallStep -Title 'Удаление правила брандмауэра...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        Remove-RtcFirewallRule
    }

    Invoke-UninstallStep -Title 'Удаление маршрута Tailscale Serve...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        Remove-TailscaleServeRoute -Warnings $warnings
    }

    Invoke-UninstallStep -Title 'Остановка службы HyperPanel...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        $current = Get-PanelService
        if ($current) { Stop-PanelService -Service $current }
    }

    Invoke-UninstallStep -Title 'Удаление членства в Hyper-V Administrators...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        Remove-HyperVAdministratorsMembership -Sid $serviceSid
    }

    Invoke-UninstallStep -Title 'Удаление службы HyperPanel...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        if (Get-PanelService) { Remove-PanelServiceRegistration }
    }

    Invoke-UninstallStep -Title 'Завершение оставшихся процессов HyperPanel...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        Stop-HyperPanelProcesses -Root $Root
    }

    if ($RemoveVMsAndData) {
        Invoke-UninstallStep -Title 'Удаление виртуальных машин и данных HyperPanel...' -Warnings $warnings -Failures $failures -Action {
            param($warnings, $failures)
            if ($DataRoot) {
                Remove-HyperPanelVirtualization -DataRoot $DataRoot -Warnings $warnings -Failures $failures
            } else {
                Add-UninstallWarning $warnings 'Путь HyperPanelData не найден; виртуальные машины и данные не удалялись.'
            }
        }
    } elseif ($DataRoot -and (Test-Path -LiteralPath $DataRoot)) {
        Write-UninstallLog ('Данные HyperPanel сохранены: ' + $DataRoot)
    }

    Invoke-UninstallStep -Title 'Удаление локальных данных...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        if ($localRoot -and (Test-Path -LiteralPath $localRoot)) { Remove-PlainTree -Path $localRoot }
    }

    Invoke-UninstallStep -Title 'Удаление временных файлов...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        Remove-HyperPanelTempArtifacts -InstallRoot $Root -Warnings $warnings
    }

    Invoke-UninstallStep -Title 'Удаление файлов программы...' -Warnings $warnings -Failures $failures -Action {
        param($warnings, $failures)
        if (Test-Path -LiteralPath $Root) { Remove-PlainTree -Path $Root }
    }

    return [pscustomobject]@{
        Warnings = @($warnings)
        Failures = @($failures)
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }
try {
    if (!(Test-IsAdministrator)) { throw 'Запустите uninstall.exe или PowerShell от имени администратора.' }
    $installRoot = Get-HyperPanelInstallRoot
    $ownerDataRoot = Get-DataRootFromOwner -Root $installRoot
    $result = Invoke-HyperPanelUninstall -Root $installRoot -DataRoot $ownerDataRoot -RemoveVMsAndData:$RemoveVMsAndData
    if (@($result.Failures).Count -gt 0) {
        Write-UninstallLog 'Удаление HyperPanel завершено с ошибками.'
        exit 1
    }
    if (@($result.Warnings).Count -gt 0) {
        Write-UninstallLog 'HyperPanel удалён с замечаниями.'
    } else {
        Write-UninstallLog 'HyperPanel удалён.'
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
