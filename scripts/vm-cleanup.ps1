# Only disks created for this VM by this worker can be purged.
$panelOwners = Join-Path $env:LOCALAPPDATA 'HyperPanel\vm-owners'

function Assert-PanelFolder($path) {
    $dir = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if (!$dir.PSIsContainer -or ($dir.Attributes -band 1024)) { throw "Небезопасный каталог $path" }
}
function Assert-PanelLocation($config,$name) {
    if ($config.VirtualMachinePath.TrimEnd('\') -ne $panelVMs -or
        $config.VirtualHardDiskPath.TrimEnd('\') -ne $panelDisks) { throw 'Проверь пути Hyper-V.' }
    Assert-PanelFolder $panelRoot
    Assert-PanelFolder $panelVMs
    Assert-PanelFolder $panelDisks
    $path = Join-Path $panelVMs $name
    if (Test-Path -LiteralPath $path) {
        Assert-PanelFolder $path
        foreach ($entry in Get-ChildItem -LiteralPath $path -Force) {
            if ($entry.Name -notin 'Virtual Machines','Snapshots','Smart Paging') { throw "Папка $path уже содержит данные." }
            Assert-PanelFolder $entry.FullName
            if (Get-ChildItem -LiteralPath $entry.FullName -Force) { throw "Папка $path уже содержит данные." }
        }
    }
}
function Get-OwnerPath([guid]$id) { Join-Path $panelOwners "$id.json" }
function Save-PanelOwner($machine,$disk,[switch]$New) {
    $path = Get-OwnerPath $machine.Id
    $null = [IO.Directory]::CreateDirectory($panelOwners)
    Assert-PanelFolder $panelOwners
    if (!$New -and (Test-Path -LiteralPath $path)) {
        $record = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable
    } else {
        $record = @{name=$machine.Name; disks=@(); folder=''}
        if ($New) { $record.folder=$machine.Name }
    }
    if ($disk) {
        $file = Get-Item -LiteralPath $disk
        $record.disks += @{file=$file.Name; created=$file.CreationTimeUtc.Ticks.ToString()}
    }
    $temp = "$path.tmp"
    [IO.File]::WriteAllText($temp,($record | ConvertTo-Json -Depth 5 -Compress))
    [IO.File]::Move($temp,$path,$true)
}

function Get-PanelUsage {
    if ($transfer -and !$transfer.Finished.WaitOne(0)) {throw 'Дождись завершения копирования.'}
    Assert-PanelFolder $panelDisks
    Assert-PanelFolder $panelRoot
    Assert-PanelFolder $panelVMs
    $machines = @(Get-VM -ErrorAction Stop)
    $used = @{}
    $snapshots = @{}
    foreach ($vm in $machines) {
        $points = @(Get-VMSnapshot -VM $vm -ErrorAction Stop)
        $snapshots[$vm.Id.ToString()] = $points.Count
        foreach ($device in @($vm) + $points) {
            foreach ($drive in @($device | Get-VMHardDiskDrive -ErrorAction Stop) + @($device | Get-VMDvdDrive -ErrorAction Stop)) {
                if (!$drive.Path) {continue}
                $p = $drive.Path
                $used[$p] = @($used[$p]) + @($vm.Id.ToString())
                if ($p -match '\.(a?vhdx?|vhds)$') {
                    while ($p) {
                        $vhd = Get-VHD -Path $p -ErrorAction Stop
                        $p = $vhd.ParentPath
                        if ($p) { $used[$p]=@('parent') }
                    }
                }
            }
        }
    }
    # Include offline differencing chains in managed storage.
    foreach ($item in Get-ChildItem -LiteralPath $panelDisks -Force -Recurse -ErrorAction Stop) {
        if ($item.Attributes -band 1024) {throw 'В хранилище есть ссылка. Проверь файлы вручную.'}
        if (!$item.PSIsContainer -and $item.Extension -in '.vhd','.vhdx','.avhd','.avhdx') {
            $parent = (Get-VHD -Path $item.FullName -ErrorAction Stop).ParentPath
            if ($parent) { $used[$parent]=@('parent') }
        }
    }
    return @{machines=$machines; used=$used; snapshots=$snapshots}
}

function Get-PanelPlan([guid]$id,$usage) {
    $key = $id.ToString()
    $machine = $usage.machines | Where-Object Id -EQ $id
    if ($machine -and ($machine.State -ne 'Off' -or $machine.PrimaryOperationalStatus -eq 'InService')) {throw 'Сначала выключи ВМ и дождись завершения операций.'}
    if ($usage.snapshots[$key]) {throw 'Сначала удали контрольные точки и дождись слияния дисков.'}
    $path = Get-OwnerPath $id
    $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    $files = @()
    $kept = @()
    foreach ($entry in $record.disks) {
        if ($entry.file -notmatch '^HyperPanel-[0-9a-f]{32}\.vhdx\z') {throw 'Некорректная запись диска.'}
        $p = Join-Path $panelDisks $entry.file
        if (!(Test-Path -LiteralPath $p)) {continue}
        $item = Get-Item -LiteralPath $p -Force
        if ($item.PSIsContainer -or ($item.Attributes -band 1024) -or $item.LinkType -or $item.CreationTimeUtc.Ticks.ToString() -ne $entry.created) {throw "Файл изменился или является ссылкой: $p"}
        $v = Get-VHD -Path $p -ErrorAction Stop
        if ($v.Attached -or $v.ParentPath -or ($usage.used[$p] | Where-Object {$_ -and $_ -ne $key})) {throw "Диск используется или входит в цепочку: $p"}
        $files += [ordered]@{path=$p; bytes=$item.Length; stamp=$item.LastWriteTimeUtc.Ticks.ToString()}
    }
    if ($machine) {
        foreach ($d in Get-VMHardDiskDrive -VM $machine) {
            if ($d.Path -and $d.Path -notin $files.path) { $kept += $d.Path }
        }
    }
    $seed = Get-PanelSeedPath $id
    if (Test-Path -LiteralPath $seed) {
        Assert-PanelFolder $env:HYPERPANEL_DATA
        Assert-PanelFolder (Join-Path $env:HYPERPANEL_DATA 'GuestSeed')
        $item = Get-Item -LiteralPath $seed -Force
        if ($item.PSIsContainer -or ($item.Attributes -band 1024) -or $item.LinkType -or ($usage.used[$seed] | Where-Object {$_ -and $_ -ne $key})) {throw 'Диск cloud-init используется или защищён.'}
        $files += [ordered]@{path=$seed; bytes=$item.Length; stamp=$item.LastWriteTimeUtc.Ticks.ToString()}
    }
    $name = if ($machine) {$machine.Name} else {$record.name}
    $plan = [ordered]@{id=$key; name=$name; folder=$record.folder; registered=[bool]$machine; files=$files; kept=$kept; bytes=[long](($files | ForEach-Object { $_.bytes } | Measure-Object -Sum).Sum)}
    $raw = [Text.Encoding]::UTF8.GetBytes(($plan | ConvertTo-Json -Depth 5 -Compress))
    $plan.token = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw))
    return $plan
}

function Remove-PanelEmptyFolder($name,$machines) {
    if (!$name -or $name -notmatch '^[\p{L}\d][\p{L}\d _-]{0,47}\z' -or $name -in $machines.Name) {return}
    $dir = Join-Path $panelVMs $name
    if (!(Test-Path -LiteralPath $dir)) {return}
    Assert-PanelFolder $dir
    foreach ($sub in Get-ChildItem -LiteralPath $dir -Force) {
        if ($sub.Name -notin 'Virtual Machines','Snapshots','Smart Paging') {continue}
        Assert-PanelFolder $sub.FullName
        if (!(Get-ChildItem -LiteralPath $sub.FullName -Force)) { [IO.Directory]::Delete($sub.FullName,$false) }
    }
    if (!(Get-ChildItem -LiteralPath $dir -Force)) { [IO.Directory]::Delete($dir,$false) }
    else {throw "Сохранён непустой каталог $dir"}
}

function Invoke-PanelCleanup($request) {
    $usage = Get-PanelUsage
    if ($request.action -eq 'leftovers') {
        $items = @()
        $warnings = @()
        if (Test-Path -LiteralPath $panelOwners) {
            Assert-PanelFolder $panelOwners
            foreach ($entry in Get-ChildItem -LiteralPath $panelOwners -File -Filter '*.json') {
                if ($entry.BaseName -in $usage.machines.Id) {continue}
                try { $items += Get-PanelPlan ([guid]$entry.BaseName) $usage }
                catch { $warnings += $_.Exception.Message }
            }
        }
        return @{items=$items; warnings=$warnings}
    }
    $id = [guid]$request.id
    if (!(Test-Path -LiteralPath (Get-OwnerPath $id))) {throw 'Нет записи о владельце дисков. Доступно только снятие с регистрации.'}
    $plan = Get-PanelPlan $id $usage
    if ($request.action -eq 'purgePreview') {return $plan}
    if ($request.token -cne $plan.token -or $plan.registered -ne ($request.action -eq 'purge')) {throw 'Состав ВМ изменился. Обнови проверку.'}
    if ($plan.registered) {
        $machine = Get-VM -Id $id
        if ($machine.State -ne 'Off') {throw 'ВМ должна быть выключена.'}
        Remove-VM -VM $machine -Force -Confirm:$false
    }
    try {
        $after = Get-PanelUsage
        if ($id -in $after.machines.Id) {throw 'ВМ всё ещё зарегистрирована.'}
        $check = Get-PanelPlan $id $after
        if (($check.files | ConvertTo-Json -Compress) -cne ($plan.files | ConvertTo-Json -Compress)) {throw 'Изменился список файлов.'}
        foreach ($file in $check.files) {
            Remove-Item -LiteralPath $file.path -ErrorAction Stop
            if (Test-Path -LiteralPath $file.path) {throw "Файл сохранён: $($file.path)"}
        }
        foreach ($meta in @((Get-PanelAccessFile $id),(Get-PanelSshRelayFile $id))) {
            if (Test-Path -LiteralPath $meta) {Remove-Item -LiteralPath $meta}
        }
        Remove-PanelEmptyFolder $plan.folder $after.machines
        Remove-Item -LiteralPath (Get-OwnerPath $id)
        return @{bytes=$plan.bytes; count=$plan.files.Count}
    } catch {throw "ВМ снята с регистрации. Проверь остатки в хранилище. $($_.Exception.Message)"}
}
