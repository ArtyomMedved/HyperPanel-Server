#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('Status','Enable','Disable')][string]$Mode)
$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'

function New-DesktopContext($programs, $local, $user) {
    $root = Join-Path $programs 'HyperPanel'
    $state = Join-Path $root 'State/HyperPanel'
    $profileDir = Join-Path $local 'HyperPanel'
    @{
        Root=$root; State=$state; ProfileDir=$profileDir; User=$user
        Task='HyperPanel Desktop Agent'
        Shell=Join-Path $programs 'PowerShell/7/pwsh.exe'
        Node=Join-Path $programs 'nodejs/node.exe'
        Arguments='-NoProfile -WindowStyle Hidden -File "' + (Join-Path $root 'scripts/start-agent.ps1') + '"'
        Active=Join-Path $state 'agent.json'
        Inactive=Join-Path $state 'agent.disabled.json'
        LocalKey=Join-Path $profileDir 'agent.json'
    }
}

function Test-PanelInstallation($c) {
    $service = Get-CimInstance Win32_Service -Filter "Name='HyperPanel'"
    if (!$service -or $service.StartName -ne 'NT SERVICE\HyperPanel' -or
        $service.PathName -ne ('"' + (Join-Path $c.Root 'HyperPanelService.exe') + '"') -or
        $service.State -ne 'Running') { return $false }
    # The desktop belongs to the interactive user, not a different UAC account.
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $shells = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sessionId")
    foreach ($shellProcess in $shells) {
        $owner = Invoke-CimMethod -InputObject $shellProcess -MethodName GetOwnerSid
        if ($owner.ReturnValue -eq 0 -and $owner.Sid -eq $c.User.User.Value) { return $true }
    }
    return $false
}

function Test-DesktopVersion($c) {
    # beta.2 has no version marker. Pin the desktop protocol and service files.
    $files = @{
        'server.mjs'=@('1a4ede4edfbc40a63527fbc33441502f3d3fdcca8eef66b6c8a6cb787a9eb9c9','6e65f71d716b62dc6c41ddd7d211ce41f4af416215b1cc7f6caf0abd92c7d4ea')
        'agent.mjs'='d0b5ffe7460a7f7ab081d4f389729ee4988bb9f711626a9e0f9d596034f25c2c'
        'session-agent.mjs'='eb0eed636fa0e916270b6a0613c14664a4e1e3ec4330b251d9c761a35e170b6e'
        'host-desktop.mjs'='c50a02d06d8287169163add9e48a1e5410955509f5f64549c71bf36771803af0'
        'scripts/start-agent.ps1'='629fef4b3683d5fe5534924c50c59fbb8e34fce7656c715098de9b69f56fcd93'
        'scripts/host-desktop.ps1'='51aec4240d0928e39a9037fa1c45e2e8317c4396534e49848ef8fb6c73c6243c'
        'scripts/HyperPanelService.cs'='c176610e7079ebc3efd839d9baab33610460a8abd1342b569b10743356709a52'
    }
    foreach ($name in $files.Keys) {
        $path = Join-Path $c.Root $name
        if (![IO.File]::Exists($path) -or ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -notin $files[$name]) { return $false }
    }
    return $true
}

function Resolve-LocalDesktopSid([string]$account) {
    $local = [Security.Principal.NTAccount]::new([Environment]::MachineName,$account)
    return $local.Translate([Security.Principal.SecurityIdentifier]).Value
}

function Test-DesktopPrincipal($c,[string]$id) {
    if ([string]::IsNullOrWhiteSpace($id)) { return $false }
    if ($id -in @($c.User.User.Value,$c.User.Name)) { return $true }
    # Task Scheduler can return a bare local name even when registered by SID.
    $qualified = [Environment]::MachineName + '\' + $id
    if (![string]::Equals($qualified,$c.User.Name,[StringComparison]::OrdinalIgnoreCase)) { return $false }
    try { return (Resolve-LocalDesktopSid $id) -eq $c.User.User.Value }
    catch { return $false }
}

function Test-DesktopTask($c,$task) {
    $ids = @($c.User.User.Value,$c.User.Name)
    if (@($task.Actions).Count -ne 1 -or @($task.Triggers).Count -ne 1) { return $false }
    $a = @($task.Actions)[0]
    $t = @($task.Triggers)[0]
    return ($task.TaskName -eq $c.Task -and $task.TaskPath -eq '\' -and
        (Test-DesktopPrincipal $c $task.Principal.UserId) -and $task.Principal.RunLevel -eq 'Limited' -and
        $task.Principal.LogonType -eq 'Interactive' -and
        $a.Execute -eq $c.Shell -and
        $a.Arguments -ceq $c.Arguments -and $a.WorkingDirectory -eq $c.Root -and
        $t.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' -and
        $t.UserId -in $ids -and $t.Enabled -and $task.Settings.MultipleInstances -eq 'IgnoreNew')
}

function Get-DesktopTask($c) {
    # Enumeration errors must not be interpreted as an absent registration.
    $tasks = @(Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -EQ $c.Task)
    if ($tasks.Count -gt 1) { throw 'Conflict' }
    if ($tasks.Count) { return $tasks[0] }
}

function Get-DesktopStatus($c) {
    foreach ($dir in @($c.Root,(Join-Path $c.Root 'scripts'),(Join-Path $c.Root 'State'),$c.State,$c.ProfileDir)) {
        if (Test-Path -LiteralPath $dir) {
            $item = Get-Item -LiteralPath $dir -Force
            if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return 'Conflict' }
        }
    }
    if (!(Test-PanelInstallation $c) -or (Test-Path -LiteralPath (Join-Path $c.Root 'State/setup.pending'))) { return 'Incomplete' }
    foreach ($file in @('HyperPanelService.exe','owner.txt','State/HyperPanel/lan/config.json')) {
        if (![IO.File]::Exists((Join-Path $c.Root $file))) { return 'Incomplete' }
    }
    if (!(Test-DesktopVersion $c)) { return 'Unsupported' }
    $task = Get-DesktopTask $c
    foreach ($path in $c.Active,$c.Inactive,$c.LocalKey) {
        if (Test-Path -LiteralPath $path) {
            $item = Get-Item -LiteralPath $path -Force
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                $item.Length -lt 64 -or $item.Length -gt 256) { return 'Conflict' }
        }
    }
    $active = [IO.File]::Exists($c.Active)
    $inactive = [IO.File]::Exists($c.Inactive)
    $localKey = [IO.File]::Exists($c.LocalKey)
    if (!$task -and !$active -and !$inactive -and !$localKey) { return 'Off' }
    if (!$task -or !(Test-DesktopTask $c $task) -or !$localKey -or $active -eq $inactive) { return 'Conflict' }
    $keyPath = if ($active) { $c.Active } else { $c.Inactive }
    if ((Get-FileHash -LiteralPath $keyPath).Hash -ne (Get-FileHash -LiteralPath $c.LocalKey).Hash) { return 'Conflict' }
    try {
        $pair = [IO.File]::ReadAllText($keyPath) | ConvertFrom-Json -AsHashtable
        if ($pair.key -isnot [string] -or $pair.key -notmatch '^[0-9a-f]{64}$') { return 'Conflict' }
    } catch { return 'Conflict' }
    if ($inactive -and $task.State -eq 'Disabled') { return 'Disabled' }
    if (!$active) { return 'Conflict' }
    if ($task.State -eq 'Running') { return 'On' }
    if ($task.State -eq 'Ready') { return 'Idle' }
    return 'Conflict'
}

function Register-DesktopTask($c) {
    $a = New-ScheduledTaskAction -Execute $c.Shell -Argument $c.Arguments -WorkingDirectory $c.Root
    $t = New-ScheduledTaskTrigger -AtLogOn -User $c.User.Name
    $p = New-ScheduledTaskPrincipal -UserId $c.User.Name -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]::Zero) -MultipleInstances IgnoreNew
    # No -Force: another registration taking this name must win the race.
    $null = Register-ScheduledTask -TaskName $c.Task -TaskPath '\' -Action $a -Trigger $t -Principal $p -Settings $settings
}

function Set-DesktopTask($c,$operation) {
    $task = Get-DesktopTask $c
    if (!$task -or !(Test-DesktopTask $c $task)) { throw 'Conflict' }
    switch ($operation) {
        'Start' { Start-ScheduledTask -InputObject $task }
        'Stop' { Stop-ScheduledTask -InputObject $task }
        'Enable' { $null = Enable-ScheduledTask -InputObject $task }
        'Disable' { $null = Disable-ScheduledTask -InputObject $task }
        'Remove' { Unregister-ScheduledTask -InputObject $task -Confirm:$false }
        default { throw 'Invalid operation' }
    }
}

function Test-DesktopPort {
    return [bool]([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() |
        Where-Object Port -EQ 5191)
}

function Wait-DesktopState($c,$expected) {
    for ($i=0; $i -lt 16; $i++) {
        Start-Sleep -Milliseconds 500
        $task = Get-DesktopTask $c
        if (!$task -or !(Test-DesktopTask $c $task)) { throw 'Conflict' }
        if ($expected -eq 'On' -and $task.State -eq 'Running' -and (Test-DesktopPort)) { return }
        if ($expected -eq 'Disabled' -and $task.State -eq 'Disabled' -and !(Test-DesktopPort)) { return }
    }
    throw 'Timeout'
}

function Invoke-DesktopChange($c,$operation) {
    $before = Get-DesktopStatus $c
    $enable = $operation -eq 'Enable'
    if ($enable) {
        if ($before -notin 'Off','Disabled','Idle') { return $before }
        if (Test-DesktopPort) { return 'Busy' }
        if (![IO.File]::Exists($c.Node)) { return 'Incomplete' }
        $expected = 'On'
    } elseif ($operation -eq 'Disable' -and $before -in 'On','Idle') {
        $expected = 'Disabled'
    } else { return $before }

    $created = @()
    $newDir = $registered = $moved = $false
    try {
        if ($before -eq 'Off') {
            if (![IO.Directory]::Exists($c.ProfileDir)) {
                $null = [IO.Directory]::CreateDirectory($c.ProfileDir)
                $newDir = $true
            }
            $key = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
            $bytes = [Text.Encoding]::UTF8.GetBytes((@{key=$key} | ConvertTo-Json -Compress))
            $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
            foreach ($path in $c.LocalKey,$c.Active) {
                $stream = [IO.File]::Open($path,[IO.FileMode]::CreateNew)
                try {
                    $created += $path
                    $stream.Write($bytes,0,$bytes.Length)
                } finally { $stream.Dispose() }
            }
            Register-DesktopTask $c
            $registered = $true
        } elseif ($before -eq 'Disabled') {
            [IO.File]::Move($c.Inactive,$c.Active)
            $moved = $true
            Set-DesktopTask $c Enable
        }
        if ($enable) {
            Set-DesktopTask $c Start
        } else {
            [IO.File]::Move($c.Active,$c.Inactive)
            $moved = $true
            if ($before -eq 'On') { Set-DesktopTask $c Stop }
            Set-DesktopTask $c Disable
        }
        Wait-DesktopState $c $expected
        if ((Get-DesktopStatus $c) -ne $expected) { throw 'Unexpected state' }
        return $expected
    } catch {
        # Only undo our own changes. A replaced task or file needs manual inspection.
        $failed = $false
        try {
            if ($registered -or $moved -or $before -eq 'Idle') {
                $task = Get-DesktopTask $c
                if (!$task -or !(Test-DesktopTask $c $task)) { throw 'Conflict' }
                if ($enable -and $task.State -eq 'Running') { Set-DesktopTask $c Stop }
                if ($registered) { Set-DesktopTask $c Remove }
                if ($moved -and $enable) {
                    if ($task.State -ne 'Disabled') { Set-DesktopTask $c Disable }
                    [IO.File]::Move($c.Active,$c.Inactive)
                    Wait-DesktopState $c Disabled
                } elseif ($moved) {
                    [IO.File]::Move($c.Inactive,$c.Active)
                    if ($task.State -eq 'Disabled') { Set-DesktopTask $c Enable }
                    if ($before -eq 'On' -and $task.State -ne 'Running') {
                        Set-DesktopTask $c Start
                        Wait-DesktopState $c On
                    }
                }
            }
        } catch { $failed = $true }
        foreach ($path in $created) {
            try {
                if ((Get-FileHash -LiteralPath $path).Hash -ne $digest) { throw 'Conflict' }
                [IO.File]::Delete($path)
            } catch { $failed = $true }
        }
        if ($newDir) {
            try { [IO.Directory]::Delete($c.ProfileDir) } catch { $failed = $true }
        }
        if (!$failed -and (Get-DesktopStatus $c) -eq $before) { return 'RolledBack' }
        return 'Repair'
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }
try {
    if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') { return 'Unsupported' }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (!([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        return 'Incomplete'
    }
    $context = New-DesktopContext ([Environment]::GetFolderPath('ProgramFiles')) ([Environment]::GetFolderPath('LocalApplicationData')) $identity
    $mutex = [Threading.Mutex]::new($false,'Global\HyperPanel.DesktopMaintenance')
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { return 'Busy' }
        Invoke-DesktopChange $context $Mode
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
} catch { 'Error' }
