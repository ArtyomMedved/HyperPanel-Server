#Requires -Version 7.4
# Offline tests. Never call Windows services, Task Scheduler or a live agent.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../installer/Desktop.ps1') -Mode Status

function Assert-True([bool]$ok, [string]$message) {
    if (!$ok) { throw $message }
}

function Fail-Once($stage) {
    if ($script:fault -eq $stage) {
        $script:fault = $null
        throw 'Simulated failure'
    }
}

function Resolve-LocalDesktopSid($account) {
    if (!$script:localSid) { throw 'Unknown account' }
    return $script:localSid
}

function Test-PanelInstallation($c) { return $script:installed }
function Test-DesktopPort { return $script:occupied -or $script:scheduled.State -eq 'Running' }
function Get-DesktopTask($c) {
    if ($script:scheduled) { Fail-Once 'AfterRegistration' }
    return $script:scheduled
}

function Register-DesktopTask($c) {
    $script:mutations++
    Fail-Once 'Register'
    if ($script:scheduled) { throw 'Duplicate registration' }
    $script:scheduled = @{
        TaskName=$c.Task; TaskPath='\'; State='Ready'
        Principal=@{UserId='Owner'; RunLevel='Limited'; LogonType='Interactive'}
        Actions=@{Execute=$c.Shell; Arguments=$c.Arguments; WorkingDirectory=$c.Root}
        Triggers=@{CimClass=@{CimClassName='MSFT_TaskLogonTrigger'}; UserId=$c.User.Name; Enabled=$true}
        Settings=@{MultipleInstances='IgnoreNew'}
    }
}

function Set-DesktopTask($c,$operation) {
    $script:mutations++
    $task = Get-DesktopTask $c
    Assert-True ($task -and (Test-DesktopTask $c $task)) 'Unexpected task mutation'
    Fail-Once $operation
    switch ($operation) {
        'Start'   { $script:scheduled.State = 'Running' }
        'Stop'    { $script:scheduled.State = 'Ready' }
        'Disable' { $script:scheduled.State = 'Disabled' }
        'Enable'  { $script:scheduled.State = 'Ready' }
        'Remove'  { $script:scheduled = $null }
        default   { throw 'Unexpected operation' }
    }
}

function Wait-DesktopState($c,$expected) {
    if ($script:fault -eq 'ReplaceKey') {
        [IO.File]::WriteAllText($c.LocalKey,('y' * 80))
        Fail-Once 'ReplaceKey'
    }
    Fail-Once "Wait$expected"
    if ($expected -eq 'On' -and $script:scheduled.State -eq 'Running') { return }
    if ($expected -eq 'Disabled' -and $script:scheduled.State -eq 'Disabled') { return }
    throw 'Unexpected task state'
}

function Check($action,$expected,[switch]$ReadOnly) {
    $before = $script:mutations
    $result = @(Invoke-DesktopChange $c $action)
    Assert-True ($result.Count -eq 1 -and $result[0] -ceq $expected) "Expected $expected for $action ($script:scenario)"
    if ($ReadOnly) { Assert-True ($before -eq $script:mutations) "Unexpected mutation ($script:scenario)" }
    foreach ($path in $protected.Keys) {
        Assert-True ((Get-FileHash -LiteralPath $path).Hash -eq $protected[$path]) "Changed panel data ($script:scenario)"
    }
}

$base = [IO.Directory]::CreateTempSubdirectory('hyperpanel tests ')
try {
    $installed = $true
    $occupied = $false
    $scheduled = $null
    $mutations = 0
    $fakeUser = @{Name=([Environment]::MachineName + '\Owner'); User=@{Value='S-1-5-21-123'}}
    $localSid = $fakeUser.User.Value
    $c = New-DesktopContext (Join-Path $base.FullName 'Program Files') (Join-Path $base.FullName 'Local') $fakeUser
    foreach ($dir in @((Join-Path $c.Root 'scripts'),(Join-Path $c.State 'lan'),(Split-Path $c.Node),(Split-Path $c.Shell))) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    foreach ($name in 'server.mjs','agent.mjs','session-agent.mjs','host-desktop.mjs',
            'scripts/start-agent.ps1','scripts/host-desktop.ps1','scripts/HyperPanelService.cs') {
        $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "../$name"))
        [IO.File]::WriteAllText((Join-Path $c.Root $name),$source.Replace("`r`n","`n"))
    }
    foreach ($path in $c.Node,$c.Shell,(Join-Path $c.Root 'HyperPanelService.exe')) {
        [IO.File]::WriteAllText($path,'fixture')
    }
    $protected = @{}
    $data = [IO.Directory]::CreateDirectory((Join-Path $base.FullName 'Data/Disks'))
    $fixtures = @{
        (Join-Path $c.Root 'owner.txt') = "HYPERPANEL_DATA=$($data.Parent.FullName)"
        (Join-Path $c.State 'lan/config.json') = (@{password=[guid]::NewGuid().ToString()} | ConvertTo-Json)
        (Join-Path $data.FullName 'guest.vhdx') = 'fixture'
    }
    foreach ($path in $fixtures.Keys) {
        [IO.File]::WriteAllText($path,$fixtures[$path])
        $protected[$path] = (Get-FileHash -LiteralPath $path).Hash
    }

    $scenario = 'preconditions'
    Check Status Off -ReadOnly
    $installed = $false
    Check Enable Incomplete -ReadOnly
    $installed = $true
    $pending = Join-Path $c.Root 'State/setup.pending'
    [IO.File]::WriteAllText($pending,'pending')
    Check Enable Incomplete -ReadOnly
    [IO.File]::Delete($pending)
    $agentFile = Join-Path $c.Root 'agent.mjs'
    $original = [IO.File]::ReadAllText($agentFile)
    [IO.File]::AppendAllText($agentFile,'// incompatible')
    Check Enable Unsupported -ReadOnly
    [IO.File]::WriteAllText($agentFile,$original)
    $occupied = $true
    Check Enable Busy -ReadOnly
    $occupied = $false

    $scenario = 'partial installation'
    [IO.File]::WriteAllText($c.Active,'partial')
    Check Enable Conflict -ReadOnly
    Assert-True ([IO.File]::ReadAllText($c.Active) -ceq 'partial') 'Overwrote partial file'
    [IO.File]::Delete($c.Active)

    foreach ($scenario in 'Register','AfterRegistration','Start','WaitOn') {
        $fault = $scenario
        Check Enable RolledBack
        Assert-True (!$fault) "Fault was not reached ($scenario)"
        Check Status Off -ReadOnly
    }

    $scenario = 'concurrent profile modification'
    $null = [IO.Directory]::CreateDirectory($c.ProfileDir)
    $unrelated = Join-Path $c.ProfileDir 'preferences.json'
    [IO.File]::WriteAllText($unrelated,'{}')
    $protected[$unrelated] = (Get-FileHash -LiteralPath $unrelated).Hash
    $fault = 'ReplaceKey'
    Check Enable Repair
    Assert-True (!$fault -and !$scheduled -and ![IO.File]::Exists($c.Active)) 'Incomplete rollback of owned resources'
    Assert-True ([IO.File]::ReadAllText($c.LocalKey) -ceq ('y' * 80)) 'Removed concurrently replaced file'
    Check Status Conflict -ReadOnly
    [IO.File]::Delete($c.LocalKey)
    Check Status Off -ReadOnly

    $scenario = 'enabled'
    Check Enable On
    Check Status On -ReadOnly
    Check Enable On -ReadOnly
    $keyHash = (Get-FileHash -LiteralPath $c.Active).Hash

    $scenario = 'idle'
    $scheduled.State = 'Ready'
    Check Status Idle -ReadOnly
    Check Enable On
    $scenario = 'foreign task'
    $scheduled.Principal.UserId = 'LAB\Other'
    Check Disable Conflict -ReadOnly
    foreach ($id in $fakeUser.User.Value,$fakeUser.Name,'owner') {
        $scheduled.Principal.UserId = $id
        Check Status On -ReadOnly
    }
    foreach ($id in 'Other','FOREIGN\Owner','S-1-5-21-999') {
        $scheduled.Principal.UserId = $id
        Check Disable Conflict -ReadOnly
    }
    $scheduled.Principal.UserId = 'Owner'
    $scenario = 'unverified local SID'
    foreach ($localSid in 'S-1-5-21-999',$null) {
        Check Disable Conflict -ReadOnly
    }
    $localSid = $fakeUser.User.Value
    $scenario = 'short trigger'
    $scheduled.Triggers.UserId = 'Owner'
    Check Disable Conflict -ReadOnly
    $scenario = 'domain user with same short name'
    $originalName = $fakeUser.Name
    $fakeUser.Name = 'FOREIGN\Owner'
    $scheduled.Triggers.UserId = $fakeUser.Name
    Check Disable Conflict -ReadOnly
    $fakeUser.Name = $originalName
    $scheduled.Triggers.UserId = $originalName
    $scenario = 'foreign profile'
    [IO.File]::WriteAllText($c.LocalKey,('x' * 80))
    Check Disable Conflict -ReadOnly
    Assert-True ([IO.File]::ReadAllText($c.LocalKey) -ceq ('x' * 80)) 'Overwrote foreign profile'
    [IO.File]::Copy($c.Active,$c.LocalKey,$true)

    foreach ($scenario in 'Stop','Disable','WaitDisabled') {
        $fault = $scenario
        Check Disable RolledBack
        Assert-True (!$fault) "Fault was not reached ($scenario)"
        Check Status On -ReadOnly
    }

    $scenario = 'disabled'
    Check Disable Disabled
    Check Status Disabled -ReadOnly
    Check Disable Disabled -ReadOnly
    Assert-True ((Get-FileHash -LiteralPath $c.Inactive).Hash -eq $keyHash) 'Changed disabled key'
    foreach ($scenario in 'Enable','Start','WaitOn') {
        $fault = $scenario
        Check Enable RolledBack
        Assert-True (!$fault) "Fault was not reached ($scenario)"
        Check Status Disabled -ReadOnly
    }
    $scenario = 'reactivation'
    Check Enable On
    Check Status On -ReadOnly
    Assert-True ((Get-FileHash -LiteralPath $c.Active).Hash -eq $keyHash) 'Changed reactivated key'
    'Desktop maintenance tests passed'
} finally {
    $base.Delete($true)
}
