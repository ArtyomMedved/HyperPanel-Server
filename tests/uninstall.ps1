#Requires -Version 7.4
# Offline tests. Never touch Windows services, Hyper-V, Task Scheduler, Tailscale or real installations.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../installer/Uninstall.ps1')

$script:ProductionDataPathCheck = ${function:Test-HyperPanelDataPath}
$script:ProductionTempArtifactPaths = ${function:Get-HyperPanelTempArtifactPaths}

function Assert-True([bool]$ok, [string]$message) {
    if (!$ok) { throw $message }
}
function Assert-Equal($expected, $actual, [string]$message) {
    if ($expected -ne $actual) { throw "$message (expected '$expected', got '$actual')" }
}
function Assert-Contains($items, [string]$fragment, [string]$message) {
    foreach ($item in @($items)) {
        if ([string]$item -like ("*" + $fragment + "*")) { return }
    }
    throw "$message (no item contains '$fragment'; got: $(@($items) -join ' | '))"
}
function Expect-Failure([scriptblock]$action, [string]$fragment) {
    $failed = $false
    try { $null = & $action } catch {
        $failed = $true
        if ($fragment -and $_.Exception.Message -notlike ("*" + $fragment + "*")) {
            throw "Unexpected error '$($_.Exception.Message)', expected '$fragment'"
        }
    }
    if (!$failed) { throw "Expected failure: $fragment" }
}
function Fail([string]$stage) {
    if ($script:failStages.Contains($stage)) {
        $null = $script:failStages.Remove($stage)
        throw "Simulated failure: $stage"
    }
}

# --- system mocks -----------------------------------------------------------

function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string]$Filter, [string]$Namespace)
    if ($ClassName -eq 'Win32_Service') {
        if ($script:service -and $Filter -eq "Name='HyperPanel'") { return $script:service }
        return @()
    }
    if ($ClassName -eq 'Win32_Process') { return @($script:processes) }
    return @()
}
function Get-ScheduledTask {
    [CmdletBinding()]
    param([string]$TaskName, [string]$TaskPath)
    if ($script:task -and $TaskName -eq 'HyperPanel Desktop Agent') { return $script:task }
    return @()
}
function Stop-ScheduledTask {
    [CmdletBinding()]
    param($InputObject)
    $script:mutations += 'Stop-ScheduledTask'
    Fail 'task-stop'
    $script:task.State = 'Ready'
}
function Unregister-ScheduledTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($InputObject)
    $script:mutations += 'Unregister-ScheduledTask'
    Fail 'task'
    $script:task = $null
}
function Get-NetFirewallRule {
    [CmdletBinding()]
    param([string]$Name)
    if ($script:firewallRules -contains $Name) { return [pscustomobject]@{ Name = $Name } }
    return @()
}
function Remove-NetFirewallRule {
    [CmdletBinding()]
    param([string]$Name)
    $script:mutations += 'Remove-NetFirewallRule'
    Fail 'firewall'
    $script:firewallRules = @($script:firewallRules | Where-Object { $_ -ne $Name })
}
function Get-LocalGroup {
    [CmdletBinding()]
    param($SID)
    if (!$script:group) { return @() }
    $value = if ($SID -is [Security.Principal.SecurityIdentifier]) { $SID.Value } else { [string]$SID }
    if ($value -eq $script:group.SidValue) { return $script:group }
    return @()
}
function Get-LocalGroupMember {
    [CmdletBinding()]
    param($Group)
    if ($script:groupEnumerateAlwaysFails) { throw 'Simulated failure: group-enumerate' }
    Fail 'group-enumerate'
    return @($script:groupMembers)
}
function Remove-LocalGroupMember {
    [CmdletBinding()]
    param($Group, $Member)
    $script:mutations += 'Remove-LocalGroupMember'
    Fail 'group'
    $sid = ''
    $name = ''
    if ($Member -is [string]) {
        if ($Member -match '^S-1-5-') { $sid = $Member } else { $name = $Member }
    } else {
        if ($Member.SID) { $sid = [string]$Member.SID.Value }
        if ($Member.Name) { $name = [string]$Member.Name }
    }
    $before = @($script:groupMembers).Count
    $remaining = @()
    foreach ($entry in @($script:groupMembers)) {
        $entrySid = ''
        if ($entry.SID) { $entrySid = [string]$entry.SID.Value }
        $entryName = [string]$entry.Name
        if (($sid -and $entrySid -eq $sid) -or ($name -and $entryName -ieq $name)) { continue }
        $remaining += $entry
    }
    if ($remaining.Count -eq $before) { throw 'Member not found.' }
    $script:groupMembers = $remaining
}
function Stop-Service {
    [CmdletBinding()]
    param([string]$Name, [switch]$Force)
    $script:mutations += 'Stop-Service'
    Fail 'stop-service'
    if ($script:service -and $script:service.Name -eq $Name) { $script:service.State = 'Stopped' }
}
function Get-VM {
    [CmdletBinding()]
    param()
    return @($script:vms)
}
function Stop-VM {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($VM, [switch]$TurnOff, [switch]$Force)
    $script:mutations += "Stop-VM:$($VM.Name)"
    Fail 'stop-vm'
    $VM.State = 'Off'
}
function Remove-VM {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($VM, [switch]$Force)
    $script:mutations += "Remove-VM:$($VM.Name)"
    Fail 'remove-vm'
    $script:vms = @($script:vms | Where-Object { $_ -ne $VM })
}
function Get-VMSwitch {
    [CmdletBinding()]
    param()
    return @($script:switches)
}
function Get-VMNetworkAdapter {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = $true)]$VM)
    process {
        foreach ($adapter in @($script:adapters)) {
            if ($adapter.VMName -eq $VM.Name) { $adapter }
        }
    }
}
function Remove-VMSwitch {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($VMSwitch, [switch]$Force)
    $script:mutations += "Remove-VMSwitch:$($VMSwitch.Name)"
    Fail 'switch'
    $script:switches = @($script:switches | Where-Object { $_ -ne $VMSwitch })
}
function Get-VMHardDiskDrive {
    [CmdletBinding()]
    param($VM)
    if ($VM -and $VM.Drives) { return @($VM.Drives) }
    return @()
}
function Get-VMDvdDrive {
    [CmdletBinding()]
    param($VM)
    return @()
}
function Stop-Process {
    [CmdletBinding()]
    param([int]$Id, [switch]$Force)
    $script:mutations += "Stop-Process:$Id"
    $script:processes = @($script:processes | Where-Object { $_.ProcessId -ne $Id })
}
function Invoke-ProcessCapture {
    [CmdletBinding()]
    param([string]$FilePath, [string]$Arguments = '', [int]$TimeoutSeconds = 120)
    if ($script:tailscaleExe -and $FilePath -eq $script:tailscaleExe) {
        $script:tailscaleCalls.Add($Arguments)
        if ($Arguments -eq 'serve status --json') {
            if ($script:tailscaleStatusFail) {
                return [pscustomobject]@{ ExitCode = 1; StandardOutput = ''; StandardError = 'failed' }
            }
            return [pscustomobject]@{ ExitCode = 0; StandardOutput = $script:tailscaleConfigText; StandardError = '' }
        }
        if ($Arguments -match '^serve --https=(\d+) --set-path=/ off$') {
            $port = [int]$Matches[1]
            Fail 'tailscale-off'
            if ($script:tailscaleOffFails) {
                return [pscustomobject]@{ ExitCode = 1; StandardOutput = ''; StandardError = 'refused' }
            }
            $script:tailscaleOffCalls += $port
            $script:mutations += "tailscale-off:$port"
            if ($script:tailscaleStates.ContainsKey($port)) {
                $script:tailscaleConfigText = $script:tailscaleStates[$port]
            } else {
                $script:tailscaleConfigText = 'No serve config'
            }
            return [pscustomobject]@{ ExitCode = 0; StandardOutput = ''; StandardError = '' }
        }
        throw "Unexpected Tailscale call: $Arguments"
    }
    if ([IO.Path]::GetFileName($FilePath) -ieq 'sc.exe') {
        if ($Arguments -eq 'showsid HyperPanel') {
            return [pscustomobject]@{ ExitCode = 1; StandardOutput = ''; StandardError = '' }
        }
        if ($Arguments -eq 'delete HyperPanel') {
            $script:mutations += 'sc delete'
            Fail 'sc-delete'
            if ($script:scDeleteExit -ne 0) {
                return [pscustomobject]@{ ExitCode = $script:scDeleteExit; StandardOutput = ''; StandardError = 'Access denied.' }
            }
            $script:service = $null
            return [pscustomobject]@{ ExitCode = 0; StandardOutput = 'SUCCESS'; StandardError = '' }
        }
    }
    throw "Unexpected process call: $FilePath $Arguments"
}

# Test doubles for the environment (replaced again in each fixture).
function Test-HyperPanelDataPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($script:fakeDataRoot) {
        try {
            $full = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
            $root = [IO.Path]::GetFullPath($script:fakeDataRoot).TrimEnd('\', '/')
            return [string]::Equals($full, $root, [StringComparison]::OrdinalIgnoreCase)
        } catch { return $false }
    }
    return (& $script:ProductionDataPathCheck $Path)
}
function Get-HyperPanelTempArtifactPaths {
    param([string]$InstallRoot)
    return @($script:tempArtifacts)
}
function Get-HyperPanelInstallRoot { return $script:installRoot }
function Get-HyperPanelLocalRoot { return $script:localRootValue }
function Get-TailscaleExecutable { return $script:tailscaleExe }
# SecurityIdentifier is Windows-only, so the well-known group lookup is mocked here.
function Get-HyperVAdministratorsGroup { return $script:group }

# --- pure helpers -----------------------------------------------------------

if ($IsWindows) {
    $check = $script:ProductionDataPathCheck
    Assert-True ([bool](& $check 'C:\HyperPanelData')) 'Valid data root rejected'
    Assert-True ([bool](& $check 'd:\hyperpaneldata\')) 'Valid lower-case data root rejected'
    Assert-True (![bool](& $check 'C:\HyperPanelData2')) 'Similar path accepted'
    Assert-True (![bool](& $check 'C:\HyperPanelData\VMs')) 'Subfolder accepted as data root'
    Assert-True (![bool](& $check 'C:\Windows')) 'Foreign folder accepted'
    Assert-True (![bool](& $check '')) 'Empty path accepted'
}
Assert-Equal 'S-1-5-80-517257762-1253276234-605902578-3995580692-1133959824' (Get-ComputedServiceSid 'MyService') 'Wrong service SID'

Assert-True (Test-HyperPanelTempArtifactName ('hyperpanel-seed-' + ('a' * 32))) 'Seed temp folder not recognized'
Assert-True (Test-HyperPanelTempArtifactName ('hyperpanel-' + ('b' * 32) + '.error.txt')) 'Worker error file not recognized'
Assert-True (Test-HyperPanelTempArtifactName 'HyperPanel-12345678-1234-1234-1234-123456789abc.exe') 'Install temp exe not recognized'
Assert-True (!(Test-HyperPanelTempArtifactName 'hyperpanel-seed-short')) 'Bad seed name recognized'
Assert-True (!(Test-HyperPanelTempArtifactName 'HyperPanelSetup-abcdef')) 'Setup folder matched temp file pattern'

$rootPath = 'C:\Program Files\HyperPanel'
$processes = @(
    [pscustomobject]@{ ProcessId = 1; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = '"C:\Program Files\nodejs\node.exe" "C:\Program Files\HyperPanel\server.mjs"' },
    [pscustomobject]@{ ProcessId = 2; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = '"C:\Program Files\nodejs\node.exe" "D:\Other\server.mjs"' },
    [pscustomobject]@{ ProcessId = 3; Name = 'pwsh.exe'; ExecutablePath = 'C:\Program Files\PowerShell\7\pwsh.exe'; CommandLine = 'pwsh -File scripts\hyperv-worker.ps1 -PipeName hyperpanel-0123456789abcdef0123456789abcdef' },
    [pscustomobject]@{ ProcessId = 4; Name = 'hp-rtc.exe'; ExecutablePath = 'C:\Program Files\HyperPanel\rtc\hp-rtc.exe'; CommandLine = '' },
    [pscustomobject]@{ ProcessId = 5; Name = 'explorer.exe'; ExecutablePath = 'C:\Windows\explorer.exe'; CommandLine = '' },
    [pscustomobject]@{ ProcessId = 6; Name = 'pwsh.exe'; ExecutablePath = 'C:\Program Files\PowerShell\7\pwsh.exe'; CommandLine = 'pwsh -File C:\Program Files\HyperPanel\scripts\start-agent.ps1' },
    [pscustomobject]@{ ProcessId = 7; Name = 'pwsh.exe'; ExecutablePath = 'C:\Program Files\PowerShell\7\pwsh.exe'; CommandLine = 'pwsh -File scripts\hyperv-worker.ps1 -PipeName hyperpanel-not-a-guid' },
    [pscustomobject]@{ ProcessId = 8; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = '"C:\Program Files\nodejs\node.exe" server.mjs' },
    [pscustomobject]@{ ProcessId = 9; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = 'node.exe tailnet.mjs' }
)
$selected = @(Select-HyperPanelProcesses -Processes $processes -Root $rootPath | ForEach-Object ProcessId)
Assert-Equal '1,3,4,6,8,9' ($selected -join ',') 'Wrong process selection'

$serveConfig = @'
{"Web":{"/":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}},"host.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}},"host.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://localhost:5188/"}}},"host.ts.net:9443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9999"}}}}}
'@ | ConvertFrom-Json
$serveTargets = @(Get-HyperPanelServeTargets -Config $serveConfig)
Assert-Equal 2 $serveTargets.Count 'Wrong number of HyperPanel Serve targets'
Assert-True (443 -in @($serveTargets | ForEach-Object Port)) 'Port 443 not detected'
Assert-True (8443 -in @($serveTargets | ForEach-Object Port)) 'Port 8443 not detected'

# --- fixtures ---------------------------------------------------------------

$base = [IO.Directory]::CreateTempSubdirectory('hyperpanel uninstall ')
try {
    function New-Fixture([string]$name) {
        $case = Join-Path $base.FullName ($name + '-' + [guid]::NewGuid().ToString('N'))
        $programs = Join-Path $case 'Program Files'
        $install = Join-Path $programs 'HyperPanel'
        $localRoot = Join-Path $case 'LocalAppData\HyperPanel'
        $dataRoot = Join-Path $case 'HyperPanelData'
        $tempDir = Join-Path $case 'TempArtifacts'
        foreach ($dir in @(
            (Join-Path $install 'State\HyperPanel\lan'), (Join-Path $install 'scripts'), (Join-Path $install 'rtc'),
            (Join-Path $localRoot 'guest-access'), (Join-Path $dataRoot 'VMs\vm1'), (Join-Path $dataRoot 'Disks'),
            (Join-Path $dataRoot 'Backups'), $tempDir
        )) { $null = [IO.Directory]::CreateDirectory($dir) }
        foreach ($file in @(
            (Join-Path $install 'server.mjs'), (Join-Path $install 'HyperPanelService.exe'), (Join-Path $install 'uninstall.exe'),
            (Join-Path $install 'State\HyperPanel\lan\config.json'), (Join-Path $install 'State\HyperPanel\agent.json'),
            (Join-Path $install 'scripts\start-agent.ps1'),
            (Join-Path $localRoot 'agent.json'), (Join-Path $localRoot 'metrics.sqlite'),
            (Join-Path $localRoot 'guest-access\11111111-1111-1111-1111-111111111111.json'),
            (Join-Path $dataRoot 'VMs\vm1\config.vmcx'), (Join-Path $dataRoot 'Disks\disk.vhdx'),
            (Join-Path $dataRoot 'Backups\backup.zip'), (Join-Path $dataRoot 'owner-note.txt')
        )) { [IO.File]::WriteAllText($file, 'fixture') }
        $owner = Join-Path $install 'owner.txt'
        [IO.File]::WriteAllText($owner, "HYPERPANEL_DATA=$dataRoot`n")
        $artifacts = @(
            (Join-Path $tempDir ('hyperpanel-seed-' + ('a' * 32))),
            (Join-Path $tempDir ('hyperpanel-' + ('b' * 32) + '.error.txt')),
            (Join-Path $tempDir 'HyperPanel-12345678-1234-1234-1234-123456789abc.exe')
        )
        $null = [IO.Directory]::CreateDirectory($artifacts[0])
        [IO.File]::WriteAllText($artifacts[1], 'error')
        [IO.File]::WriteAllText($artifacts[2], 'exe')
        $tailscale = Join-Path $case 'tailscale.exe'
        [IO.File]::WriteAllText($tailscale, 'fixture')

        $script:installRoot = $install
        $script:programsRoot = $programs
        $script:localRootValue = $localRoot
        $script:fakeDataRoot = $dataRoot
        $script:dataRoot = $dataRoot
        $script:tempArtifacts = $artifacts
        $script:tailscaleExe = $tailscale
        $script:mutations = New-Object 'System.Collections.Generic.List[string]'
        $script:failStages = New-Object 'System.Collections.Generic.HashSet[string]'
        $script:scDeleteExit = 0
        $script:service = @{ Name = 'HyperPanel'; State = 'Running'; PathName = ('"' + (Join-Path $install 'HyperPanelService.exe') + '"') }
        $script:task = @{ TaskName = 'HyperPanel Desktop Agent'; State = 'Running' }
        $script:firewallRules = @('HyperPanel-RTC-Tailscale')
        $serviceSid = Get-ComputedServiceSid 'HyperPanel'
        $script:group = [pscustomobject]@{ Name = 'Hyper-V Administrators'; SidValue = 'S-1-5-32-578' }
        $script:groupMembers = @(
            [pscustomobject]@{ Name = 'NT SERVICE\HyperPanel'; SID = [pscustomobject]@{ Value = $serviceSid } },
            [pscustomobject]@{ Name = 'Owner'; SID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3-1001' } }
        )
        $script:vms = @(
            [pscustomobject]@{ Name = 'vm1'; State = 'Running'; ConfigurationLocation = (Join-Path $dataRoot 'VMs\vm1'); Path = $null; Drives = @() },
            [pscustomobject]@{ Name = 'foreign'; State = 'Off'; ConfigurationLocation = (Join-Path $case 'OtherVMs\foreign'); Path = $null; Drives = @() }
        )
        $script:switches = @(
            [pscustomobject]@{ Name = 'HP-Free'; Notes = 'HyperPanel' },
            [pscustomobject]@{ Name = 'HP-Connected'; Notes = 'HyperPanel' },
            [pscustomobject]@{ Name = 'Other'; Notes = '' }
        )
        $script:adapters = @(
            [pscustomobject]@{ SwitchName = 'HP-Connected'; VMName = 'foreign' }
        )
        $script:processes = @(
            [pscustomobject]@{ ProcessId = 4242; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = ('"C:\Program Files\nodejs\node.exe" "' + (Join-Path $install 'server.mjs') + '"') },
            [pscustomobject]@{ ProcessId = 4343; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = '"C:\Program Files\nodejs\node.exe" "D:\Other\server.mjs"' },
            [pscustomobject]@{ ProcessId = 5555; Name = 'pwsh.exe'; ExecutablePath = 'C:\Program Files\PowerShell\7\pwsh.exe'; CommandLine = 'pwsh -File scripts\hyperv-worker.ps1 -PipeName hyperpanel-0123456789abcdef0123456789abcdef' }
        )
        $script:tailscaleCalls = New-Object 'System.Collections.Generic.List[string]'
        $script:tailscaleOffCalls = @()
        $script:tailscaleStatusFail = $false
        $script:tailscaleOffFails = $false
        $script:tailscaleStates = @{}
        $script:groupEnumerateAlwaysFails = $false
        $script:tailscaleConfigText = '{"Web":{"homepc.tail0b939f.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}}}}'
        $script:tailscaleStates[443] = 'No serve config'

        return [pscustomobject]@{
            Case = $case; Install = $install; Programs = $programs; Local = $localRoot; Data = $dataRoot
            Temp = $artifacts; Tailscale = $tailscale
        }
    }

    function Assert-CoreRemoved($f) {
        Assert-True (!(Test-Path -LiteralPath $f.Install)) 'Install folder remains'
        Assert-True (!(Test-Path -LiteralPath $f.Local)) 'Local data remains'
        Assert-True ($null -eq $script:service) 'Service still registered'
        Assert-True ($null -eq $script:task) 'Agent task remains'
        Assert-Equal 0 @($script:firewallRules).Count 'Firewall rule remains'
        Assert-Equal 1 @($script:groupMembers).Count 'Unexpected group members'
        Assert-Equal 'Owner' $script:groupMembers[0].Name 'Removed wrong group member'
        foreach ($artifact in $f.Temp) { Assert-True (!(Test-Path -LiteralPath $artifact)) "Temp artifact remains: $artifact" }
        Assert-Equal '4343' (@($script:processes | ForEach-Object ProcessId) -join ',') 'Unexpected remaining processes'
    }

    # --- full default uninstall --------------------------------------------
    $f = New-Fixture 'default'
    $result = Invoke-HyperPanelUninstall -Root $f.Install
    Assert-Equal 0 @($result.Failures).Count ('Unexpected failures: ' + (@($result.Failures) -join '; '))
    Assert-Equal 0 @($result.Warnings).Count ('Unexpected warnings: ' + (@($result.Warnings) -join '; '))
    Assert-CoreRemoved $f
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'Disks\disk.vhdx')) 'Data was removed without opt-in'
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'VMs\vm1\config.vmcx')) 'VM files were removed without opt-in'
    Assert-Equal 2 @($script:vms).Count 'VMs changed without opt-in'
    Assert-Equal 3 @($script:switches).Count 'Switches changed without opt-in'
    Assert-True (4242 -in @($script:mutations | Where-Object { $_ -like 'Stop-Process:*' } | ForEach-Object { [int]($_ -replace 'Stop-Process:', '') })) 'Did not stop HyperPanel node process'
    Assert-True (5555 -in @($script:mutations | Where-Object { $_ -like 'Stop-Process:*' } | ForEach-Object { [int]($_ -replace 'Stop-Process:', '') })) 'Did not stop HyperPanel worker'
    Assert-Equal 443 @($script:tailscaleOffCalls)[0] 'Wrong Tailscale port removed'
    Assert-True (!($script:tailscaleCalls -contains 'serve reset')) 'Tailscale serve reset must never be used'
    Assert-Equal 3 @($script:tailscaleCalls).Count 'Unexpected Tailscale calls'
    Assert-True (($script:mutations -join '|') -notmatch 'Stop-VM|Remove-VM|Remove-VMSwitch') 'Touched virtualization without opt-in'

    # Idempotent second run.
    $script:tailscaleCalls.Clear()
    $script:tailscaleOffCalls = @()
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data
    Assert-Equal 0 @($result.Failures).Count ('Second run failures: ' + (@($result.Failures) -join '; '))
    Assert-Equal 0 @($result.Warnings).Count ('Second run warnings: ' + (@($result.Warnings) -join '; '))
    Assert-CoreRemoved $f
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'Disks\disk.vhdx')) 'Second run removed data'
    Assert-Equal 1 @($script:tailscaleCalls | Where-Object { $_ -eq 'serve status --json' }).Count 'Second status check missing'
    Assert-Equal 0 @($script:tailscaleOffCalls).Count 'Second run disabled Tailscale route again'

    # --- uninstall with VMs and data ----------------------------------------
    $f = New-Fixture 'remove-data'
    $script:tailscaleConfigText = 'No serve config'
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data -RemoveVMsAndData
    Assert-Equal 0 @($result.Failures).Count ('Unexpected failures: ' + (@($result.Failures) -join '; '))
    Assert-Contains $result.Warnings 'HP-Connected' 'Connected switch warning missing'
    Assert-CoreRemoved $f
    Assert-True (!(Test-Path -LiteralPath $f.Data)) 'Data folder remains after opt-in removal'
    Assert-Equal 'foreign' (@($script:vms | ForEach-Object Name) -join ',') 'Wrong VMs remain'
    Assert-Contains $script:mutations 'Stop-VM:vm1' 'Running managed VM was not stopped'
    Assert-Contains $script:mutations 'Remove-VM:vm1' 'Managed VM was not removed'
    Assert-Contains $script:mutations 'Remove-VMSwitch:HP-Free' 'Free managed switch was not removed'
    Assert-True (!(($script:mutations -join '|') -match 'Remove-VM:foreign')) 'Foreign VM was removed'
    Assert-True (!(($script:mutations -join '|') -match 'Remove-VMSwitch:HP-Connected')) 'Connected switch was removed'
    Assert-True (!(($script:mutations -join '|') -match 'Remove-VMSwitch:Other')) 'Foreign switch was removed'
    Assert-True (@($script:switches | ForEach-Object Name) -contains 'Other') 'Foreign switch disappeared'
    Assert-True (@($script:switches | ForEach-Object Name) -contains 'HP-Connected') 'Connected switch disappeared'

    # --- data preserved when a foreign VM uses a disk inside HyperPanelData --
    $f = New-Fixture 'foreign-disk'
    $script:tailscaleConfigText = 'No serve config'
    $foreign = $script:vms | Where-Object Name -EQ 'foreign'
    $foreign.Drives = @([pscustomobject]@{ Path = (Join-Path $f.Data 'Disks\disk.vhdx') })
    $script:adapters = @()
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data -RemoveVMsAndData
    Assert-Equal 0 @($result.Failures).Count ('Unexpected failures: ' + (@($result.Failures) -join '; '))
    Assert-Contains $result.Warnings 'используется другими виртуальными машинами' 'Foreign disk user warning missing'
    Assert-CoreRemoved $f
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'Disks\disk.vhdx')) 'Data used by foreign VM was deleted'
    Assert-True (@($script:vms | ForEach-Object Name) -notcontains 'vm1') 'Managed VM registration remains'
    Assert-Equal 'foreign' (@($script:vms | ForEach-Object Name) -join ',') 'Foreign VM was removed'

    # --- failed VM removal preserves data root and records failure -----------
    $f = New-Fixture 'vm-failure'
    $script:tailscaleConfigText = 'No serve config'
    $null = $script:failStages.Add('remove-vm')
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data -RemoveVMsAndData
    Assert-Equal 1 @($result.Failures).Count 'VM removal failure not recorded'
    Assert-Contains $result.Failures 'vm1' 'VM failure does not name the VM'
    Assert-Contains $result.Warnings 'используется другими виртуальными машинами' 'Data root used by remaining VM not protected'
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'Disks\disk.vhdx')) 'Data root deleted after failed VM removal'
    Assert-CoreRemoved $f

    # --- owner missing when data removal requested ---------------------------
    $f = New-Fixture 'missing-owner'
    $script:tailscaleConfigText = 'No serve config'
    [IO.File]::Delete((Join-Path $f.Install 'owner.txt'))
    $result = Invoke-HyperPanelUninstall -Root $f.Install -RemoveVMsAndData
    Assert-Equal 0 @($result.Failures).Count 'Missing owner should be a warning'
    Assert-Contains $result.Warnings 'Путь HyperPanelData не найден' 'Missing owner warning missing'
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Data 'Disks\disk.vhdx')) 'Unknown data root was touched'
    Assert-CoreRemoved $f

    # --- Tailscale focused cases --------------------------------------------
    function New-Warnings { return ,(New-Object 'System.Collections.Generic.List[string]') }
    $f = New-Fixture 'tailscale'
    $tail = Get-TailscaleExecutable
    $warnings = New-Warnings
    $script:tailscaleConfigText = 'No serve config'
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Equal 0 $warnings.Count 'No serve config produced warnings'
    Assert-Equal 1 $script:tailscaleCalls.Count 'No serve config status not checked'
    Assert-Equal 0 $script:tailscaleOffCalls.Count 'Unexpected off command'

    $script:tailscaleConfigText = '{"Web":{"homepc.tail0b939f.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9999"}}}}}'
    $script:tailscaleCalls.Clear()
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Equal 0 $warnings.Count 'Foreign serve config produced warning'
    Assert-Equal 0 $script:tailscaleOffCalls.Count 'Foreign serve config was modified'

    $script:tailscaleCalls.Clear()
    $script:tailscaleOffCalls = @()
    $script:tailscaleStates = @{}
    $script:tailscaleConfigText = '{"Web":{"host.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}},"host.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://localhost:5188/"}}}}}'
    $script:tailscaleStates[443] = '{"Web":{"host.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://localhost:5188/"}}}}}'
    $script:tailscaleStates[8443] = 'No serve config'
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Equal 0 $warnings.Count 'Multi-port removal produced warning'
    Assert-Equal '443,8443' (@($script:tailscaleOffCalls) -join ',') 'Wrong multi-port removal calls'

    $script:tailscaleCalls.Clear()
    $script:tailscaleConfigText = '{"Web":{"host.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}}}}'
    $script:tailscaleStatusFail = $true
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Equal 1 $warnings.Count 'Status failure warning missing'
    Assert-Contains $warnings 'Не удалось проверить Tailscale Serve' 'Status failure text'
    $script:tailscaleStatusFail = $false

    $script:tailscaleOffFails = $true
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Contains $warnings 'Не удалось удалить маршрут Tailscale Serve на порту 443' 'Off failure warning missing'
    $script:tailscaleOffFails = $false
    $script:tailscaleStates = @{ 443 = '{"Web":{"host.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}}}}' }
    $script:tailscaleConfigText = '{"Web":{"host.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:5188"}}}}}'
    Remove-TailscaleServeRoute -Warnings $warnings
    Assert-Contains $warnings 'всё ещё указывает на HyperPanel' 'Post-removal verification warning missing'

    # --- preflight conflicts do not mutate ----------------------------------
    $f = New-Fixture 'conflict-owner'
    [IO.File]::WriteAllText((Join-Path $f.Install 'owner.txt'), "HYPERPANEL_DATA=C:\Windows`n")
    $script:tailscaleConfigText = 'No serve config'
    Expect-Failure { Invoke-HyperPanelUninstall -Root $f.Install } 'Недопустимый путь HyperPanelData'
    Assert-Equal 0 $script:mutations.Count 'Mutation happened before rejecting owner.txt'
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Install 'server.mjs')) 'Install folder changed'
    Assert-True ($null -ne $script:service -and $script:task) 'Service or task changed'
    Assert-True ($script:firewallRules.Count -eq 1) 'Firewall rule changed'

    $f = New-Fixture 'conflict-explicit'
    $script:tailscaleConfigText = 'No serve config'
    Expect-Failure { Invoke-HyperPanelUninstall -Root $f.Install -DataRoot (Join-Path $f.Case 'OtherData') } 'Недопустимый путь HyperPanelData'
    Assert-Equal 0 $script:mutations.Count 'Mutation happened before rejecting explicit data root'

    $f = New-Fixture 'conflict-overlap'
    $script:tailscaleConfigText = 'No serve config'
    $script:fakeDataRoot = $f.Case
    Expect-Failure { Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Case } 'пересекаются'
    Assert-Equal 0 $script:mutations.Count 'Mutation happened before rejecting overlapping paths'
    Assert-True (Test-Path -LiteralPath (Join-Path $f.Install 'server.mjs')) 'Overlapping path deleted files'

    $f = New-Fixture 'conflict-service'
    $script:tailscaleConfigText = 'No serve config'
    $script:service.PathName = '"C:\Other\HyperPanelService.exe"'
    Expect-Failure { Invoke-HyperPanelUninstall -Root $f.Install } 'другой файл'
    Assert-Equal 0 $script:mutations.Count 'Mutation happened before rejecting foreign service'
    Assert-True ($null -ne $script:task -and $script:firewallRules.Count -eq 1) 'Task or firewall changed'

    # --- individual failures do not abort remaining cleanup -----------------
    $f = New-Fixture 'firewall-failure'
    $null = $script:failStages.Add('firewall')
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data
    Assert-Equal 1 @($result.Failures).Count 'Firewall failure not recorded'
    Assert-Contains $result.Failures 'Simulated failure: firewall' 'Firewall failure text'
    Assert-Equal 1 $script:firewallRules.Count 'Firewall rule changed despite failure'
    Assert-True (!(Test-Path -LiteralPath $f.Install)) 'Installation not removed after firewall failure'
    Assert-True ($null -eq $script:service -and $null -eq $script:task) 'Service/task not removed after firewall failure'

    $f = New-Fixture 'service-delete-failure'
    $script:tailscaleConfigText = 'No serve config'
    $script:scDeleteExit = 5
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data
    Assert-Equal 1 @($result.Failures).Count 'Service delete failure not recorded'
    Assert-Contains $result.Failures 'Не удалось удалить службу HyperPanel' 'Service delete failure text'
    Assert-True ($null -ne $script:service) 'Failed service remained deleted'
    Assert-True (!(Test-Path -LiteralPath $f.Install)) 'Cleanup stopped after service failure'

    # --- group membership edge cases ----------------------------------------
    $f = New-Fixture 'orphan-group'
    $script:tailscaleConfigText = 'No serve config'
    $serviceSid = Get-ComputedServiceSid 'HyperPanel'
    $script:groupMembers = @(
        [pscustomobject]@{ Name = $serviceSid; SID = $null },
        [pscustomobject]@{ Name = 'Owner'; SID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3-1001' } }
    )
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data
    Assert-Equal 0 @($result.Failures).Count 'Orphan SID removal failed'
    Assert-Equal 0 @($result.Warnings).Count 'Orphan SID removal warned'
    Assert-Equal 1 @($script:groupMembers).Count 'Orphan SID remained in group'

    $f = New-Fixture 'orphan-enumeration'
    $script:tailscaleConfigText = 'No serve config'
    $serviceSid = Get-ComputedServiceSid 'HyperPanel'
    $script:groupMembers = @(
        [pscustomobject]@{ Name = $serviceSid; SID = [pscustomobject]@{ Value = $serviceSid } },
        [pscustomobject]@{ Name = 'Owner'; SID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3-1001' } }
    )
    # Enumeration keeps failing because of the orphaned SID; direct removal by known SID still works.
    $script:groupEnumerateAlwaysFails = $true
    $result = Invoke-HyperPanelUninstall -Root $f.Install -DataRoot $f.Data
    Assert-Equal 0 @($result.Failures).Count ('Orphan enumeration cleanup failures: ' + (@($result.Failures) -join '; '))
    Assert-Equal 0 @($result.Warnings).Count ('Orphan enumeration cleanup warnings: ' + (@($result.Warnings) -join '; '))
    Assert-Equal 1 @($script:groupMembers).Count 'Orphan SID remained after fallback removal'
    Assert-Equal 'Owner' $script:groupMembers[0].Name 'Fallback removed wrong member'

    'Uninstall tests passed'
} finally {
    $base.Delete($true)
}
