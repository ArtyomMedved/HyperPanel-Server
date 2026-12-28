$vault=(Join-Path $env:HYPERPANEL_DATA 'Backups')
$transfer=$null
function Get-PanelArchives {
    if (!(Test-Path -LiteralPath $vault)) { return }
    foreach($dir in Get-ChildItem -LiteralPath $vault -Directory | Sort-Object Name -Descending){
        if($dir.Name -notmatch '^\d{14}-[a-f0-9]{32}$' -or ($dir.Attributes -band 1024)){continue}
        $meta=Join-Path $dir.FullName 'ready.json'
        if(Test-Path -LiteralPath $meta){
            $info=Get-Content -LiteralPath $meta -Raw | ConvertFrom-Json
            @{id=$dir.Name;name=$info.name;kind=$info.kind;date=$info.date;size=$info.size}
        }
    }
}
function Invoke-PanelArchive($request){
    $s=$request.settings
    if($request.action -eq 'archives'){
        $state=if($transfer){[string]$transfer.State}else{'Idle'}
        return @{items=@(Get-PanelArchives);state=$state;message=[string]$transfer.JobStateInfo.Reason.Message}
    }
    if($transfer){
        if(!$transfer.Finished.WaitOne(0)){throw 'Дождись завершения текущего задания.'}
        Remove-Job -Job $transfer
        $script:transfer=$null
    }
    foreach($folder in $env:HYPERPANEL_DATA,$vault){
        if(!(Test-Path -LiteralPath $folder)){ $null=New-Item -ItemType Directory -Path $folder }
        if((Get-Item -LiteralPath $folder).Attributes -band 1024){throw 'Перенаправление каталога запрещено.'}
    }
    $mode=$s.mode
    if($mode -isnot [string] -or $mode -cnotin 'backup','template','clone','restore'){throw 'Неизвестный тип задания.'}
    if($mode -in 'clone','restore'){
        if($s.name -isnot [string] -or $s.name -notmatch '^[\p{L}\d][\p{L}\d _-]{0,47}$' -or $s.name.EndsWith(' ') -or (Get-VM | Where-Object Name -EQ $s.name)){throw 'Укажи уникальное имя новой ВМ.'}
    }
    if($mode -eq 'restore'){
        if($s.source -isnot [string] -or !(Get-PanelArchives | Where-Object id -EQ $s.source)){throw 'Копия не найдена.'}
        $base=Join-Path $vault $s.source
    }else{
        $vm=Get-VM -Id ([guid]::ParseExact($s.source,'D'))
        if($vm.State -ne 'Off'){throw 'Для согласованного экспорта выключи ВМ.'}
        if($vm.Name -notmatch '^[\p{L}\d][\p{L}\d _-]{0,47}$'){throw 'Проверь имя исходной ВМ.'}
        $base=Join-Path $vault ((Get-Date -Format yyyyMMddHHmmss)+'-'+[guid]::NewGuid().ToString('N'))
    }
    $script:transfer=Start-ThreadJob -ArgumentList $mode,$base,$s.source,$s.name -ScriptBlock {
        param($mode,$base,$source,$name)
        $ErrorActionPreference='Stop'
        Import-Module Hyper-V
        if($mode -ne 'restore'){
            $vm=Get-VM -Id ([guid]$source)
            $sum=(Get-VMHardDiskDrive -VM $vm | Where-Object Path | ForEach-Object {(Get-Item -LiteralPath $_.Path).Length} | Measure-Object -Sum).Sum
            if(([IO.DriveInfo]::new([IO.Path]::GetPathRoot($base))).AvailableFreeSpace -lt ($sum+10GB)){throw 'Недостаточно места с учётом резерва 10 ГиБ.'}
            $null=New-Item -ItemType Directory -Path $base
            Export-VM -VM $vm -Path $base -Confirm:$false
        }
        $files=@(Get-ChildItem -LiteralPath $base -File -Recurse)
        if($files | Where-Object { $_.Attributes -band 1024 }){throw 'Ссылка внутри экспорта.'}
        $configs=@($files | Where-Object { $_.Extension -eq '.vmcx' -and $_.Directory.Name -eq 'Virtual Machines' })
        if($configs.Count -ne 1){throw 'Ожидалась одна конфигурация Hyper-V.'}
        if($mode -ne 'restore'){
            @{name=$vm.Name;date=(Get-Date).ToString('o');kind=$mode;size=($files | Measure-Object Length -Sum).Sum} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $base 'ready.json')
        }
        if($mode -in 'restore','clone'){
            $dest=Join-Path $panelDisks ('Copy-'+[guid]::NewGuid().ToString('N'))
            $null=New-Item -Path $dest -ItemType Directory
            $copy=Import-VM -Path $configs[0].FullName -Copy -GenerateNewId -VirtualMachinePath (Join-Path $env:HYPERPANEL_DATA VMs) -VhdDestinationPath $dest -Confirm:$false
            Set-VM -VM $copy -AutomaticStartAction Nothing
            Get-VMNetworkAdapter -VM $copy | Disconnect-VMNetworkAdapter -Confirm:$false
            Rename-VM -VM $copy -NewName $name
        }
    }
    @{state='Running'}
}
