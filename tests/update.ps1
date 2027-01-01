#Requires -Version 7.4
# Offline. No Windows services, credentials, elevated operations or real installations.
param([string]$Beta2Zip)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../installer/Update.ps1') -Mode Apply

function Check($condition, $reason) {
    if (!$condition) { throw $reason }
}
function ExpectFailure([scriptblock]$action) {
    try { $null = & $action } catch { return }
    throw 'Expected a refusal.'
}
function Test-UpdateService($root) { return $script:stopped }
function Verify-Version($index) {
    foreach ($name in $manifest.Keys) {
        Check ((Get-UpdateHash (Join-Path $root $name)) -eq $manifest[$name][$index]) "Wrong version of $name"
    }
    foreach ($path in $preserved) {
        Check ([IO.File]::ReadAllText($path) -ceq 'untouched') 'Modified existing installation'
    }
}

$base = [IO.Directory]::CreateTempSubdirectory('HyperPanel update ')
try {
    $root = Join-Path $base.FullName 'HyperPanel'
    $payload = Join-Path $base.FullName 'Server beta.3.1'
    $manifest = Get-UpdateManifest
    if ($Beta2Zip) {
        $zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Beta2Zip).Path)
    }
    foreach ($dir in $root,$payload) { $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'scripts')) }
    $null = [IO.Directory]::CreateDirectory((Join-Path $root 'State/HyperPanel/lan'))
    $preserved = foreach ($name in 'HyperPanelService.exe','owner.txt','State/HyperPanel/lan/config.json',
            'State/HyperPanel/agent.json','scripts/start-agent.ps1','other.txt') {
        $path = Join-Path $root $name
        [IO.File]::WriteAllText($path,'untouched')
        $path
    }
    foreach ($name in $manifest.Keys) {
        $path = Join-Path $root $name
        if ($Beta2Zip) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($name), $path)
        } else {
            [IO.File]::WriteAllText($path, "original $name")
            $manifest[$name][0] = Get-UpdateHash $path
        }
        $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "../$name"))
        [IO.File]::WriteAllText((Join-Path $payload $name),$text.Replace("`r`n","`n"))
    }
    function Get-UpdateManifest { return $script:manifest }
    Verify-Version 0
    $stopped = $false
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    $stopped = $true
    $pending = Join-Path $root 'State/setup.pending'
    [IO.File]::WriteAllText($pending,'pending')
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    [IO.File]::Delete($pending)
    $source = Join-Path $payload 'server.mjs'
    $original = [IO.File]::ReadAllBytes($source)
    [IO.File]::AppendAllText($source, 'altered')
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    [IO.File]::WriteAllBytes($source, $original)
    $live = Join-Path $root 'server.mjs'
    $old = [IO.File]::ReadAllBytes($live)
    [IO.File]::WriteAllText($live,'custom')
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    Check ([IO.File]::ReadAllText($live) -ceq 'custom') 'Overwrote modified files'
    [IO.File]::WriteAllBytes($live,$old)
    Verify-Version 0

    # Inject a failure after two replacements, but allow recovery.
    $realCopy = ${function:Copy-UpdateFile}
    function Copy-UpdateFile($source,$target,$expected,$previous) {
        if ($previous -and ++$script:replacements -eq 3) { throw 'Copy failure' }
        & $script:realCopy $source $target $expected $previous
    }
    $replacements = 0
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    Check ($replacements -eq 5) 'Did not reverse both completed replacements'
    Verify-Version 0
    Check ((Invoke-PanelUpdate $root $payload Apply) -eq 'Updated') 'Update failed'
    Check ((Invoke-PanelUpdate $root $payload Apply) -eq 'AlreadyCurrent') 'Duplicate update'
    Verify-Version 1
    $replacements = 0
    ExpectFailure { Invoke-PanelUpdate $root $payload Rollback }
    Verify-Version 1
    $backup = Join-Path $root 'Backup-beta.2/server.mjs'
    [IO.File]::AppendAllText($backup, 'altered')
    ExpectFailure { Invoke-PanelUpdate $root $payload Rollback }
    Verify-Version 1
    [IO.File]::WriteAllBytes($backup,$old)
    Check ((Invoke-PanelUpdate $root $payload Rollback) -eq 'Restored') 'Rollback failed'
    Verify-Version 0
    Check ((Invoke-PanelUpdate $root $payload Rollback) -eq 'AlreadyCurrent') 'Duplicate rollback'

    [IO.File]::Copy($source,$live,$true)
    ExpectFailure { Invoke-PanelUpdate $root $payload Apply }
    Check ((Invoke-PanelUpdate $root $payload Rollback) -eq 'Restored') 'Partial recovery failed'
    Verify-Version 0
    'Update and rollback checks passed'
} finally {
    if ($Beta2Zip -and $zip) { $zip.Dispose() }
    $base.Delete($true)
}
