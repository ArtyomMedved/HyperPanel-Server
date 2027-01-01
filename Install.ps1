#Requires -Version 7.4
[CmdletBinding()]
param([ValidatePattern('^[a-zA-Z]$')][string]$Drive='C',[switch]$Desktop,[switch]$CheckOnly,[string]$FFmpeg,[switch]$Wizard)
$ErrorActionPreference='Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {throw 'Windows x64 required'}
$dest="$env:ProgramFiles\HyperPanel"
$data="${Drive}:\HyperPanelData"
$ts="$env:ProgramFiles\Tailscale\tailscale.exe"
$node="$env:ProgramFiles\nodejs\node.exe"
$compiler="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
foreach($tool in $ts,$node,$compiler,"$env:ProgramFiles\PowerShell\7\pwsh.exe"){
 if(!(Test-Path -LiteralPath $tool -PathType Leaf)){throw "Missing $tool"}
}
& $node -e "require('node:sqlite'); if (+process.versions.node.split('.')[0]<24) process.exit(1)"
if($LASTEXITCODE){throw 'Node.js 24+ required'}
if(!(Test-Path -LiteralPath "$PSScriptRoot\uninstall.exe" -PathType Leaf)){throw 'Missing uninstall.exe'}
Import-Module Hyper-V
$info=& $ts status --json | ConvertFrom-Json
$name=$info.Self.DNSName.TrimEnd('.').ToLowerInvariant()
$login=$info.User.PSObject.Properties[[string]$info.Self.UserID].Value.LoginName
if($info.BackendState -ne 'Running' -or $name -notmatch '^[a-z0-9.-]+\.ts\.net$' -or !$login -or $login -match '[\r\n]'){throw 'Sign in to Tailscale with an untagged device'}
if((Get-Volume -DriveLetter $Drive).FileSystem -ne 'NTFS' -or [IO.DriveInfo]::new("${Drive}:\").DriveType -ne 'Fixed'){throw 'Local NTFS drive required'}
$build=Join-Path ([IO.Path]::GetTempPath()) ("HyperPanel-"+[guid]::NewGuid()+'.exe')
try {
 & $compiler /nologo /target:exe /platform:x64 /r:System.ServiceProcess.dll "/out:$build" "$PSScriptRoot\scripts\HyperPanelService.cs"
 if($LASTEXITCODE){throw 'Service compilation failed'}
 if($CheckOnly){Write-Host 'Prerequisites and service build OK. No installation.';return}
 $user=[Security.Principal.WindowsIdentity]::GetCurrent()
 if(!([Security.Principal.WindowsPrincipal]::new($user)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Run PowerShell 7 as Administrator'}
 if((Test-Path -LiteralPath $dest) -or (Test-Path -LiteralPath $data) -or (Get-Service HyperPanel -ErrorAction SilentlyContinue)){throw 'Fresh installation only. Existing files or service detected.'}
 if(Get-NetTCPConnection -State Listen | Where-Object LocalPort -In 5187,5188,5191){throw 'HyperPanel port is already in use'}
 if($Desktop -and ((Get-ScheduledTask -TaskName 'HyperPanel Desktop Agent' -ErrorAction SilentlyContinue) -or (Test-Path "$env:LOCALAPPDATA\HyperPanel\agent.json"))){throw 'Existing agent detected'}
 $null=Get-VMHost
 Write-Host "New service HyperPanel (Hyper-V Administrators), data $data, server $name, desktop agent $Desktop"
 if($Wizard){
   $password=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine()))
   if($password.Length -lt 20 -or $password.Length -gt 128 -or [string]::IsNullOrWhiteSpace($password)){throw 'Invalid password'}
 } else {
 if((Read-Host 'Type INSTALL to continue') -cne 'INSTALL'){return}
 $password=Read-Host 'New HyperPanel password (20+ characters)' -MaskInput
 if($password.Length -lt 20 -or $password -cne (Read-Host 'Repeat password' -MaskInput)){throw 'Invalid length or passwords differ'}
 }
 $null=New-Item $dest -ItemType Directory
 foreach($pattern in '*.mjs','*.js','*.css','*.html','*.png','*.webmanifest'){
   Get-ChildItem -LiteralPath $PSScriptRoot -Filter $pattern -File | Copy-Item -Destination $dest
 }
 foreach($folder in 'scripts','rtc','mac-client'){Copy-Item -LiteralPath "$PSScriptRoot\$folder" -Destination $dest -Recurse}
 Copy-Item -LiteralPath "$PSScriptRoot\uninstall.exe" -Destination "$dest\uninstall.exe"
 Copy-Item -LiteralPath $build -Destination "$dest\HyperPanelService.exe"
 if($FFmpeg){
   Copy-Item -LiteralPath $FFmpeg -Destination "$dest\rtc\ffmpeg.exe"
   $null=New-NetFirewallRule -Name 'HyperPanel-RTC-Tailscale' -DisplayName 'HyperPanel WebRTC Tailscale' -Program "$dest\rtc\hp-rtc.exe" -Direction Inbound -Protocol UDP -LocalPort 52100-52115 -InterfaceAlias Tailscale -RemoteAddress '100.64.0.0/10' -Action Allow
 }
 $account='NT SERVICE\HyperPanel'
 & sc.exe create HyperPanel binPath= ('"'+$dest+'\HyperPanelService.exe"') start= auto obj= $account DisplayName= 'HyperPanel Server'
 if($LASTEXITCODE){throw 'Service registration failed'}
 $sid=([Security.Principal.NTAccount]$account).Translate([Security.Principal.SecurityIdentifier])
 $group=Get-LocalGroup -SID S-1-5-32-578
 Add-LocalGroupMember -Group $group -Member $sid.Value
 foreach($path in "$dest\State",$data){
   $null=New-Item -ItemType Directory -Path $path
   & icacls.exe $path /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' ($account+':(OI)(CI)M') | Out-Null
   if($LASTEXITCODE){throw "ACL failed for $path"}
 }
 foreach($folder in 'VMs','Disks','ISO','GuestSeed','Backups'){$null=New-Item -Path "$data\$folder" -ItemType Directory}
 $state="$dest\State\HyperPanel"
 $null=New-Item -Path "$state\lan" -ItemType Directory -Force
 @{password=$password}|ConvertTo-Json|Set-Content "$state\lan\config.json" -Encoding utf8NoBOM
 @("HYPERPANEL_TAILNET_HOST=$name","HYPERPANEL_TAILNET_OWNER=$login","HYPERPANEL_DATA=$data","HYPERPANEL_MACHINE=$env:COMPUTERNAME")|Set-Content "$dest\owner.txt" -Encoding utf8NoBOM
 if($Desktop){
   $key=[Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
   @{key=$key}|ConvertTo-Json|Set-Content "$state\agent.json" -Encoding utf8NoBOM
   $a=New-ScheduledTaskAction -Execute "$env:ProgramFiles\PowerShell\7\pwsh.exe" -Argument ('-NoProfile -WindowStyle Hidden -File "'+$dest+'\scripts\start-agent.ps1"') -WorkingDirectory $dest
   $t=New-ScheduledTaskTrigger -AtLogOn -User $user.Name
   $p=New-ScheduledTaskPrincipal -UserId $user.Name -LogonType Interactive -RunLevel Highest
   $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]::Zero) -MultipleInstances IgnoreNew
   $null=Register-ScheduledTask -TaskName 'HyperPanel Desktop Agent' -Action $a -Trigger $t -Principal $p -Settings $settings
   Start-ScheduledTask -TaskName 'HyperPanel Desktop Agent'
 }
 Start-Service HyperPanel
 Start-Sleep 4
 if((Get-Service HyperPanel).Status -ne 'Running'){throw 'Check State\service.log'}
 if($Wizard){
   Set-Content "$dest\State\setup.pending" -Value $name
   return
 }
 Write-Host 'Verify Tailscale Serve status, then publish to your tailnet:'
 Write-Host 'tailscale serve --bg http://127.0.0.1:5188'
 Write-Host "Client address: $name   Login: hyperpanel"
} finally {if(Test-Path -LiteralPath $build){Remove-Item -LiteralPath $build}}
