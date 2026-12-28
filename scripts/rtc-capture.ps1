param([guid]$Id,[ValidateSet('low','high')][string]$Quality)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\console.ps1"
$out=[Console]::OpenStandardOutput()
$clock=[Diagnostics.Stopwatch]::StartNew()
$next=0
while($true){
    $null=Invoke-ConsoleRequest @{action='streamFrame';id=$Id.ToString();profile=$Quality;output=$out}
    $next=[Math]::Max($next+1000.0/30,$clock.Elapsed.TotalMilliseconds)
    $wait=[int]($next-$clock.Elapsed.TotalMilliseconds)
    if($wait -gt 0){[Threading.Thread]::Sleep($wait)}
}
