#Requires -Version 7.4
param([ValidatePattern('^[A-Z]$')][string]$Drive,[switch]$Desktop,[switch]$Resume)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$ts="$env:ProgramFiles\Tailscale\tailscale.exe"
$pending="$env:ProgramFiles\HyperPanel\State\setup.pending"
function Get-ServeConfig {
    $result=& $ts serve status --json
    if($LASTEXITCODE -ne 0 -or !$result){throw 'Не удалось прочитать конфигурацию Tailscale Serve.'}
    return ($result | ConvertFrom-Json -AsHashtable)
}
function Test-EmptyConfig($config){
    return ($null -eq $config -or ($config -is [Collections.IDictionary] -and $config.Count -eq 0))
}
function Test-PanelConfig($config,$hostname){
    if(!$config -or !$config.Web -or $config.AllowFunnel){return $false}
    return $config.Web["${hostname}:443"].Handlers['/'].Proxy -eq 'http://127.0.0.1:5188'
}
function Enable-PanelServe {
    $info=[Diagnostics.ProcessStartInfo]::new($ts,'serve --bg http://127.0.0.1:5188')
    $info.UseShellExecute=$false
    $info.RedirectStandardOutput=$info.RedirectStandardError=$true
    $info.CreateNoWindow=$true
    $process=[Diagnostics.Process]::Start($info)
    try{
        $lines=@($process.StandardOutput.ReadLineAsync(),$process.StandardError.ReadLineAsync())
        $until=[datetime]::UtcNow.AddSeconds(150)
        $opened=$false
        while(!$process.WaitForExit(200)){
            if([datetime]::UtcNow -gt $until){throw 'Подтвердите Serve в Tailscale и повторите подключение.'}
            for($i=0;$i -lt 2;$i++){
                if(!$lines[$i] -or !$lines[$i].IsCompleted){continue}
                $line=$lines[$i].Result
                if($null -eq $line){$lines[$i]=$null;continue}
                if(!$opened -and $line -match 'https://login\.tailscale\.com/[^\s]+'){
                    Start-Process -FilePath $Matches[0]
                    $opened=$true
                }
                $lines[$i]=if($i -eq 0){$process.StandardOutput.ReadLineAsync()}else{$process.StandardError.ReadLineAsync()}
            }
        }
        if($process.ExitCode){throw 'Проверьте разрешение на HTTPS и Serve в Tailscale.'}
    }finally{if(!$process.HasExited){$process.Kill()};$process.Dispose()}
}
try {
    $until=[datetime]::UtcNow.AddSeconds(210)
    do{
        $status=& $ts status --json 2>$null | ConvertFrom-Json
        if($status.BackendState -eq 'Running'){break}
        if([datetime]::UtcNow -gt $until){throw 'Откройте Tailscale, войдите в аккаунт и нажмите «Повторить».'}
        Start-Sleep 2
    }while($true)
    $name=$status.Self.DNSName.TrimEnd('.').ToLowerInvariant()
    if($name -notmatch '^[a-z0-9.-]+\.ts\.net$' -or $status.Self.Tags){throw 'Используйте личное устройство Tailscale с MagicDNS без тегов.'}
    $config=Get-ServeConfig
    if(!(Test-EmptyConfig $config) -and !($Resume -and (Test-PanelConfig $config $name))){
        throw 'Tailscale Serve уже настроен для другого приложения. Мастер сохранил его настройки.'
    }
    if(!$Resume){
        & "$PSScriptRoot\Install.ps1" -Wizard -Drive $Drive -Desktop:$Desktop
    }
    if((Get-Content -LiteralPath $pending -Raw).Trim() -ne $name){throw 'Имя устройства изменилось. Войдите в исходную сеть.'}
    if((Get-Service HyperPanel).Status -ne 'Running'){throw 'Служба HyperPanel остановлена. Проверьте State\service.log.'}
    if(Test-EmptyConfig (Get-ServeConfig)){Enable-PanelServe}
    if(!(Test-PanelConfig (Get-ServeConfig) $name)){throw 'Не удалось подтвердить маршрут HTTPS.'}
    for($i=0;$i -lt 8;$i++){
        try{
            $response=Invoke-WebRequest -Uri "https://$name/desktop/ready.png" -TimeoutSec 4 -MaximumRedirection 0
            if($response.StatusCode -eq 200 -and $response.Headers['Content-Type'] -contains 'image/png'){
                Remove-Item -LiteralPath $pending
                Write-Output $name
                exit 0
            }
        }catch{}
        Start-Sleep 1
    }
    throw 'Служба установлена. Проверьте MagicDNS и HTTPS в Tailscale, затем нажмите «Повторить».'
}catch{[Console]::Error.WriteLine($_.Exception.Message);exit 1}
