#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('Apply','Rollback')][string]$Mode)
$ErrorActionPreference = 'Stop'

# Only the changed application files. The service, RTC, agent and state stay in place.
function Get-UpdateManifest {
    # SHA-256 from the published beta.2 Setup payload and the beta.3.1 ZIP, respectively.
    [ordered]@{
        'app.js' = @(
            '09777073eac6a6f48b9c142e222a4dcb39426a1050bfb75f5a237d08f39d1d30',
            '66cfa2dd43f60cff523c33c89232adf3ae30d33e70a80268becf940e266749eb')
        'console.html' = @(
            'b32f994eba4c993527e7a9cadccbe5c4513c282779741fdee3b835c43a66e035',
            'c14033bedc81ecf8c327dc652cbbcdd97b4ba67abbb15634e58a6a7f7dc8ec87')
        'console.js' = @(
            'c549526bfd740ec0c3fe934fefeb2c32c7bcdd5986b20d66b72f94cc6c7a24e6',
            'bfa4402b10d987494ffc3d9a69b5ec5a672054a36d93a14ff8b940ebf0dcead8')
        'desktop-auth.mjs' = @(
            '075ccc5da5f36cd928f9c98eca25a0cb4201813e95bf8ae46a9e9c65458dceb4',
            '1e36ffffaccd690e53300b7e8ee34681c7b7462e5b51822b2d123eb5f692bd93')
        'host-monitor.js' = @(
            'e1b24b3eb48c18a9ebe210a8e7693f526d37dd63b455ca6764ee015c2b13726e',
            '6fa217af4422876574cac051b0f8d824cf91be5b3fb9437e83332479ff1e8679')
        'monitoring.mjs' = @(
            '32f37ca37a20a67e591b689d80b408557589026fcf932a354255ce593e932f9a',
            'd7251adb0a96e6b23c027ce992a91a60fc2a0756fb37c849f1dcbb37012ccbcd')
        'panel.css' = @(
            '45716e3ad8cc2c4f52e1d53d1f1e6c7eae8a2702e12023d2500758c34af49a80',
            '178fc490a0696c1472b123eb6d3ff8403941ebbd6fd5d64e099ca67adfd41a17')
        'panel.js' = @(
            'c723a99ce1b15592bab58b9e0a18f50e832476ca8310c32dbd8679e4b3e6d9ff',
            'd1b33c43a40fd76bb10abc5d11ccc3508ee298a7c0d291984b9610060fe059f0')
        'scripts/hyperv-worker.ps1' = @(
            'b4aae157ff66bbccb45ef6c75bbdb86216b9b58d654630f34f816e33c81238c2',
            '5f6b569430b411428497a94dd56880d324e1516176b0bfc9521109209370a725')
        'scripts/vm-settings.ps1' = @(
            '443fb0b6df9a6d0ce1d75fb202e4f393adb2b83fa1cb93b04aefb512286863fa',
            '2ae46eb2cd0bf85dd1d1b47747ccbd10dc8c83e3d272b6bbcf5f4775bf4c712e')
        'server.mjs' = @(
            '1a4ede4edfbc40a63527fbc33441502f3d3fdcca8eef66b6c8a6cb787a9eb9c9',
            '6e65f71d716b62dc6c41ddd7d211ce41f4af416215b1cc7f6caf0abd92c7d4ea')
        'vm.js' = @(
            '91dcdd51e3b795fb82634edcf2d2433b358a2fcb968286b00d29b58354fa94bf',
            '13086ad7e2b731d27b82504360e50b7e6cdc738a76fb33499d206fcf66d2d3f2')
    }
}

function Test-UpdateService($root) {
    $service = Get-CimInstance Win32_Service -Filter "Name='HyperPanel'"
    return ($service -and $service.State -eq 'Stopped' -and
        $service.StartName -eq 'NT SERVICE\HyperPanel' -and
        $service.PathName -eq ('"' + (Join-Path $root 'HyperPanelService.exe') + '"'))
}

function Assert-PlainPath($path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force
    if ($item.PSIsContainer -ne $directory -or $item.LinkType -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Обновление не поддерживает ссылки и нестандартные пути.'
    }
}

function Get-UpdateHash($path) {
    Assert-PlainPath $path $false
    (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}

function Copy-UpdateFile($source, $target, $expected, $previous) {
    # Stage in the destination directory. Never install unverified bytes.
    $temp = Join-Path (Split-Path -LiteralPath $target) ([guid]::NewGuid().ToString() + '.tmp')
    [IO.File]::Copy($source, $temp)
    try {
        if ((Get-UpdateHash $temp) -ne $expected) { throw 'Неверная контрольная сумма копии.' }
        if ($previous) {
            if ((Get-UpdateHash $target) -ne $previous) { throw 'Файл был изменён во время обновления.' }
            [IO.File]::Replace($temp, $target, [NullString]::Value)
        } else {
            [IO.File]::Move($temp, $target)
        }
    } finally { [IO.File]::Delete($temp) }
}

function Invoke-PanelUpdate($root, $payload, [ValidateSet('Apply','Rollback')]$operation) {
    if (!(Test-UpdateService $root)) { throw 'Остановите штатную службу HyperPanel перед обновлением или возвратом.' }
    foreach ($dir in '.', 'scripts', 'State', 'State/HyperPanel', 'State/HyperPanel/lan') {
        Assert-PlainPath (Join-Path $root $dir) $true
    }
    foreach ($file in 'HyperPanelService.exe', 'owner.txt', 'State/HyperPanel/lan/config.json') {
        Assert-PlainPath (Join-Path $root $file) $false
    }
    if (Test-Path -LiteralPath (Join-Path $root 'State/setup.pending')) { throw 'Сначала завершите установку.' }

    $files = Get-UpdateManifest
    $backup = Join-Path $root 'Backup-beta.2'
    $apply = $operation -eq 'Apply'
    $desired = [int]$apply
    $changes = @()
    foreach ($name in $files.Keys) {
        $hash = Get-UpdateHash (Join-Path $root $name)
        if ($hash -notin $files[$name]) { throw "Неподдерживаемый или изменённый файл $name." }
        if ($hash -ne $files[$name][$desired]) { $changes += $name }
    }
    if (!$changes.Count) { return 'AlreadyCurrent' }
    if ($apply -and $changes.Count -ne $files.Count) {
        throw 'Смешанная версия. Выполните Rollback перед повтором.'
    }

    # Validate both sets before touching the installation. Recovery also supports
    # a previous interrupted update if every live file is a known version.
    foreach ($dir in $payload,(Join-Path $payload 'scripts')) { Assert-PlainPath $dir $true }
    foreach ($name in $files.Keys) {
        if ((Get-UpdateHash (Join-Path $payload $name)) -ne $files[$name][1]) {
            throw "Файл $name не соответствует пакету beta.3.1."
        }
    }
    foreach ($dir in $backup,(Join-Path $backup 'scripts')) {
        if ($apply -and !(Test-Path -LiteralPath $dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
        Assert-PlainPath $dir $true
    }
    foreach ($name in $files.Keys) {
        $copy = Join-Path $backup $name
        if ($apply -and !(Test-Path -LiteralPath $copy)) {
            Copy-UpdateFile (Join-Path $root $name) $copy $files[$name][0] $null
        }
        if ((Get-UpdateHash $copy) -ne $files[$name][0]) { throw "Неверная резервная копия $name." }
    }

    $sources = @($backup,$payload)
    $original = 1 - $desired
    $done = @()
    try {
        foreach ($name in $changes) {
            if (!(Test-UpdateService $root)) { throw 'Служба больше не остановлена.' }
            Copy-UpdateFile (Join-Path $sources[$desired] $name) (Join-Path $root $name) $files[$name][$desired] $files[$name][$original]
            $done += $name
        }
        foreach ($name in $files.Keys) {
            if ((Get-UpdateHash (Join-Path $root $name)) -ne $files[$name][$desired]) { throw 'Ошибка итоговой проверки.' }
        }
    } catch {
        foreach ($name in $done) {
            if (!(Test-UpdateService $root)) { throw 'Остановите службу и выполните Rollback.' }
            Copy-UpdateFile (Join-Path $sources[$original] $name) (Join-Path $root $name) $files[$name][$original] $files[$name][$desired]
        }
        throw
    }
    if ($apply) { return 'Updated' }
    return 'Restored'
}

if ($MyInvocation.InvocationName -eq '.') { return }
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64' -or
    ![Environment]::Is64BitProcess -or !([Security.Principal.WindowsPrincipal]::new(
        [Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Запустите PowerShell 7 x64 от имени администратора Windows.'
}
$lock = [Threading.Mutex]::new($false,'Global\HyperPanel.DesktopMaintenance')
$held = $false
try {
    try { $held = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (!$held) { throw 'Уже идёт обслуживание HyperPanel.' }
    Invoke-PanelUpdate (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'HyperPanel') $PSScriptRoot $Mode
} finally {
    if ($held) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
