function Get-PanelCheckpoints($machine) {
    try { Get-VMSnapshot -VM $machine -SnapshotType Standard }
    catch {
        if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw }
    }
}

function Get-PanelDiskSlot($disk) {
    "$($disk.ControllerType):$($disk.ControllerNumber):$($disk.ControllerLocation)"
}

function Get-PanelMemoryMiB {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize -ErrorAction Stop
        if ($os.TotalVisibleMemorySize -gt 0) { return [long][Math]::Floor($os.TotalVisibleMemorySize / 1024) }
    } catch { Write-Verbose $_.Exception.Message }
    return 0
}

function Get-PanelCpuLimit($generation, [int]$processors = [Environment]::ProcessorCount) {
    if ($generation -eq 1) { return [Math]::Min(64, $processors) }
    return [Math]::Min(2048, $processors)
}

function Get-PanelDiskLimitGiB($vhd) {
    # Never infer the volume of an existing disk from the panel data directory.
    try {
        $allocated = 0L
        if ($null -eq $vhd) {
            # Both directories are local, direct children, and must not be mount points.
            Assert-PanelFolder $panelRoot
            Assert-PanelFolder $panelDisks
            $volume = Get-Volume -DriveLetter $panelDisks[0] -ErrorAction Stop
        } else {
            if (!$vhd.Path -or !$vhd.Size -or !$vhd.FileSize) { return 0 }
            $volume = Get-Volume -FilePath $vhd.Path -ErrorAction Stop
            # A dynamic VHDX may occupy much less than its configured capacity.
            $allocated = [Math]::Min([long]$vhd.FileSize, [long]$vhd.Size)
        }
        if ($null -eq $volume.SizeRemaining -or $volume.SizeRemaining -lt 0) { return 0 }
        $limit = [Math]::Floor(($allocated + [decimal]$volume.SizeRemaining) / 1GB)
        return [long][Math]::Min(2048D, $limit)
    } catch {
        Write-Verbose $_.Exception.Message
        return 0
    }
}

function Assert-PanelMemory($startup, $dynamic, $minimum, $maximum, [switch]$Create) {
    $hostMiB = Get-PanelMemoryMiB
    $low = if ($Create) { 512 } else { 128 }
    $high = if ($Create) { 8192 } else { 32768 }
    if ($hostMiB -lt $low) { throw 'Проверь доступную память хоста и обнови страницу.' }
    Assert-SettingInteger $startup $low ([Math]::Min($high, [int]$hostMiB)) 'Память при запуске, МиБ'
    if ($dynamic) {
        Assert-SettingInteger $minimum 32 $startup 'Минимальная память, МиБ'
        Assert-SettingInteger $maximum $startup ([Math]::Min(1048576, [int]$hostMiB)) 'Максимальная память, МиБ'
    }
}

function Assert-PanelDiskSize($sizeGiB, $vhd) {
    $limit = Get-PanelDiskLimitGiB $vhd
    if ($limit -lt 8) { throw 'Проверь свободное место на томе VHDX и обнови страницу.' }
    Assert-SettingInteger $sizeGiB 8 $limit 'Размер диска, ГиБ'
}

function Get-PanelGpu($machine) {
    $hostModels = @(Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name)
    $client = (Get-CimInstance Win32_OperatingSystem).ProductType -eq 1
    try {
        $devices = @(Get-VMHostPartitionableGpu)
        $adapters = @(Get-VMGpuPartitionAdapter -VM $machine)
        $capacity = if ($devices.Count -eq 1) { [decimal]$devices[0].MaxPartitionVRAM } else { 0 }
        return @{
            hostModels = $hostModels
            client = $client
            detected = $devices.Count
            canEdit = ($machine.Generation -eq 2 -and $machine.State -eq 'Off' -and $capacity -gt 0 -and $adapters.Count -le 1)
            canRemove = ($machine.State -eq 'Off' -and $adapters.Count -eq 1)
            adapters = @($adapters | ForEach-Object {
                @{
                    minimum = [string]$_.MinPartitionVRAM
                    optimal = [string]$_.OptimalPartitionVRAM
                    maximum = [string]$_.MaxPartitionVRAM
                    targetPercent = if ($capacity) { [Math]::Round(100 * [decimal]$_.OptimalPartitionVRAM / $capacity, 2) }
                    limitPercent = if ($capacity) { [Math]::Round(100 * [decimal]$_.MaxPartitionVRAM / $capacity, 2) }
                }
            })
        }
    } catch {
        return @{hostModels = $hostModels; client = $client; error = $_.Exception.Message; adapters = @()}
    }
}

function Set-PanelGpuQuota($machine, $settings) {
    if ($machine.Generation -ne 2 -or $machine.State -ne 'Off') {
        throw 'Для настройки GPU-P нужна выключенная ВМ поколения 2.'
    }
    Assert-SettingInteger $settings.targetPercent 1 100 'Целевая квота GPU, %'
    Assert-SettingInteger $settings.limitPercent $settings.targetPercent 100 'Предельная квота GPU, %'
    $gpu = @(Get-VMHostPartitionableGpu)
    if ($gpu.Count -ne 1 -or $gpu[0].MaxPartitionVRAM -le 0) {
        throw 'Настройка доступна, когда Hyper-V сообщает верхнюю границу квоты для одного GPU.'
    }
    $adapters = @(Get-VMGpuPartitionAdapter -VM $machine)
    if ($adapters.Count -gt 1) { throw 'У ВМ больше одного GPU-адаптера.' }
    $capacity = [decimal]$gpu[0].MaxPartitionVRAM
    $quotas = @{
        MinPartitionVRAM = $gpu[0].MinPartitionVRAM
        OptimalPartitionVRAM = [uint64][Math]::Floor($capacity * $settings.targetPercent / 100)
        MaxPartitionVRAM = [uint64][Math]::Floor($capacity * $settings.limitPercent / 100)
    }
    if ($quotas.OptimalPartitionVRAM -lt $quotas.MinPartitionVRAM) { throw 'Целевая квота меньше минимума драйвера.' }
    if ($adapters.Count) {
        Set-VMGpuPartitionAdapter -VMGpuPartitionAdapter $adapters[0] @quotas
    } else {
        Add-VMGpuPartitionAdapter -VM $machine -InstancePath $gpu[0].Name @quotas
    }
}

function Remove-PanelGpu($machine) {
    if ($machine.State -ne 'Off') { throw 'Сначала выключи ВМ.' }
    $adapters = @(Get-VMGpuPartitionAdapter -VM $machine)
    if ($adapters.Count -ne 1) { throw 'Для этой операции нужен один GPU-адаптер ВМ.' }
    Remove-VMGpuPartitionAdapter -VMGpuPartitionAdapter $adapters[0] -Confirm:$false
}

function Get-PanelFreeDisks {
    $busy=@(Get-VM | Get-VMHardDiskDrive | Select-Object -ExpandProperty Path)
    Get-ChildItem -LiteralPath $panelDisks -File -Filter '*.vhdx' | Where-Object {
        $_.FullName -notin $busy -and !($_.Attributes -band 1024) -and $_.Name -notmatch '[\[\]]'
    }
}
function Get-MachineDetails($machine) {
    $cpu = Get-VMProcessor -VM $machine
    $memory = Get-VMMemory -VM $machine
    $firmware = if ($machine.Generation -eq 2) { Get-VMFirmware -VM $machine }
    @{
        machine = Get-MachineSummary $machine
        availableDisks = @(if($machine.State -eq 'Off'){Get-PanelFreeDisks | ForEach-Object Name})
        tpm = if($machine.Generation -eq 2){(Get-VMSecurity -VM $machine).TpmEnabled}
        hostCpu = [Environment]::ProcessorCount
        hostMemoryMiB = Get-PanelMemoryMiB
        diskLimitGiB = Get-PanelDiskLimitGiB
        general = @{
            notes = $machine.Notes
            startAction = $machine.AutomaticStartAction.ToString()
            stopAction = $machine.AutomaticStopAction.ToString()
            startDelay = $machine.AutomaticStartDelay
        }
        cpu = @{ count = $cpu.Count; maximum = $cpu.Maximum }
        memory = @{
            dynamic = [bool]$memory.DynamicMemoryEnabled
            startup = $memory.Startup / 1MB
            minimum = $memory.Minimum / 1MB
            maximum = $memory.Maximum / 1MB
        }
        disks = @(Get-VMHardDiskDrive -VM $machine | ForEach-Object {
            $vhd = if ($_.Path) {
                try { Get-VHD -Path $_.Path } catch { Write-Verbose $_.Exception.Message }
            }
            $canGrow = [bool]($vhd.VhdFormat -eq 'VHDX' -and $vhd.VhdType -ne 'Differencing')
            @{
                file = [IO.Path]::GetFileName($_.Path)
                slot = Get-PanelDiskSlot $_
                capacity = $vhd.Size
                fileSize = $vhd.FileSize
                canGrow = $canGrow
                growLimitGiB = if ($canGrow) { Get-PanelDiskLimitGiB $vhd } else { 0 }
            }
        })
        adapters = @(Get-VMNetworkAdapter -VM $machine | ForEach-Object {
            $vlan = Get-VMNetworkAdapterVlan -VMNetworkAdapter $_
            @{
                id = [string]$_.Id; name = $_.Name; switch = $_.SwitchName; mac = $_.MacAddress; ips = @($_.IPAddresses)
                vlanMode = [string]$vlan.OperationMode; vlanId = $vlan.AccessVlanId
            }
        })
        switches = @(Get-VMSwitch | ForEach-Object { @{ id = $_.Id.ToString(); name = $_.Name } })
        dvds = @(Get-VMDvdDrive -VM $machine | ForEach-Object { [IO.Path]::GetFileName($_.Path) })
        secureBoot = if ($firmware) { $firmware.SecureBoot.ToString() }
        secureBootTemplate = if ($firmware) { $firmware.SecureBootTemplate }
        checkpointType = $machine.CheckpointType.ToString()
        automaticCheckpoints = [bool]$machine.AutomaticCheckpointsEnabled
        checkpoints = @(Get-PanelCheckpoints $machine | ForEach-Object {
            @{ id = $_.Id.ToString(); name = $_.Name; created = $_.CreationTime.ToString('o') }
        })
    }
}

function Assert-SettingInteger($value, [long]$min, [long]$max, [string]$label) {
    if ($value -isnot [long] -or $value -lt $min -or $value -gt $max) {
        throw "$label $min–$max."
    }
}

function Invoke-MachineSettings($machine, $request) {
    $settings = $request.settings
    if ($request.action -cin 'cpu', 'memory', 'restoreCheckpoint', 'addDisk', 'growDisk' -and $machine.State -ne 'Off') {
        throw 'Сначала выключи ВМ.'
    }
    switch -CaseSensitive ($request.action) {
        'gpuQuota' { Set-PanelGpuQuota $machine $settings }
        'gpuRemove' { Remove-PanelGpu $machine }
        'general' {
            if ($settings.name -isnot [string] -or $settings.name -cnotmatch '^[\p{L}\d][\p{L}\d _-]{0,47}$' -or
                $settings.name.EndsWith(' ') -or $settings.notes -isnot [string] -or $settings.notes.Length -gt 300 -or
                $settings.startAction -cnotin 'Nothing','StartIfRunning','Start' -or
                $settings.stopAction -cnotin 'TurnOff','Save','ShutDown') { throw 'Проверь имя и параметры запуска ВМ.' }
            Assert-SettingInteger $settings.startDelay 0 3600 'Задержка автозапуска, с'
            $params = @{
                VM = $machine
                Notes = $settings.notes
                AutomaticStartAction = $settings.startAction
                AutomaticStopAction = $settings.stopAction
                AutomaticStartDelay = $settings.startDelay
            }
            if ($machine.Name -cne $settings.name) {
                if (Get-VM | Where-Object { $_.Id -ne $machine.Id -and $_.Name -eq $settings.name }) {
                    throw 'ВМ с таким именем уже существует.'
                }
                $params.NewVMName = $settings.name
            }
            Set-VM @params
        }
        'firmware' {
            if ($machine.Generation -ne 2 -or $machine.State -ne 'Off') {
                throw 'Настройка Secure Boot доступна на выключенной ВМ второго поколения.'
            }
            $settingsForFirmware = Get-PanelSecureBoot $settings.secureBoot
            if ($settingsForFirmware.Count) { Set-VMFirmware -VM $machine @settingsForFirmware }
        }
        'cpu' {
            Assert-SettingInteger $settings.count 1 (Get-PanelCpuLimit $machine.Generation) 'Число vCPU'
            Assert-SettingInteger $settings.maximum 1 100 'Предел CPU, %'
            Set-VMProcessor -VM $machine -Count $settings.count -Maximum $settings.maximum
        }
        'memory' {
            if ($settings.dynamic -isnot [bool]) { throw 'Выбери режим памяти.' }
            Assert-PanelMemory $settings.startup $settings.dynamic $settings.minimum $settings.maximum
            $params = @{
                VM = $machine
                DynamicMemoryEnabled = $settings.dynamic
                StartupBytes = $settings.startup * 1MB
            }
            if ($settings.dynamic) {
                $params.MinimumBytes = $settings.minimum * 1MB
                $params.MaximumBytes = $settings.maximum * 1MB
            }
            Set-VMMemory @params
        }
        'network' {
            if ($settings.adapterId -isnot [string] -or $settings.switchId -isnot [string]) {
                throw 'Выбери сетевой адаптер и коммутатор.'
            }
            $adapter = Get-VMNetworkAdapter -VM $machine | Where-Object Id -CEQ $settings.adapterId
            if (-not $adapter) { throw 'У этой ВМ нет такого адаптера.' }
            if ($settings.switchId) {
                $network = Get-VMSwitch -Id ([guid]::ParseExact($settings.switchId, 'D'))
                Connect-VMNetworkAdapter -VMNetworkAdapter $adapter -VMSwitch $network
            } else {
                Disconnect-VMNetworkAdapter -VMNetworkAdapter $adapter
            }
        }
        'vlan' {
            if ($settings.adapterId -isnot [string]) { throw 'Выбери сетевой адаптер.' }
            Assert-SettingInteger $settings.id 0 4094 'Идентификатор VLAN'
            $adapter = Get-VMNetworkAdapter -VM $machine | Where-Object Id -CEQ $settings.adapterId
            if (-not $adapter) { throw 'У этой ВМ нет такого адаптера.' }
            $current = Get-VMNetworkAdapterVlan -VMNetworkAdapter $adapter
            if ($current.OperationMode -notin 'Untagged','Access') { throw 'Панель не изменяет уже настроенный режим trunk или private VLAN.' }
            if ($settings.id -eq 0) { Set-VMNetworkAdapterVlan -VMNetworkAdapter $adapter -Untagged }
            else { Set-VMNetworkAdapterVlan -VMNetworkAdapter $adapter -Access -VlanId $settings.id }
        }
        'addDisk' {
            $root = $panelDisks
            if ($root.TrimEnd('\') -ne $panelDisks) {throw 'Проверь каталог VHDX.'}
            Assert-PanelDiskSize $settings.sizeGiB
            $file = 'HyperPanel-' + [guid]::NewGuid().ToString('N') + '.vhdx'
            $path = Join-Path $root $file
            $null = New-VHD -Path $path -Dynamic -SizeBytes ($settings.sizeGiB * 1GB)
            Save-PanelOwner $machine $path
            try { Add-VMHardDiskDrive -VM $machine -Path $path }
            catch { throw "Файл $file создан, но не подключён. $($_.Exception.Message)" }
        }
        'growDisk' {
            if ($settings.slot -isnot [string]) { throw 'Выбери виртуальный диск.' }
            if (Get-VMSnapshot -VM $machine) { throw 'Сначала удали контрольные точки этой ВМ.' }
            $disk = Get-VMHardDiskDrive -VM $machine | Where-Object { (Get-PanelDiskSlot $_) -ceq $settings.slot }
            if (-not $disk -or -not $disk.Path) { throw 'Диск не найден.' }
            $vhd = Get-VHD -Path $disk.Path
            if ($vhd.VhdFormat -ne 'VHDX' -or $vhd.VhdType -eq 'Differencing') {
                throw 'Увеличение доступно для обычного VHDX без разностного диска.'
            }
            Assert-PanelDiskSize $settings.sizeGiB $vhd
            $size = $settings.sizeGiB * 1GB
            if ($size -le $vhd.Size) { throw 'Новый размер должен быть больше текущего.' }
            Resize-VHD -Path $disk.Path -SizeBytes $size
        }
        'checkpointMode' {
            if ($settings.type -cnotin 'Disabled', 'Standard', 'Production', 'ProductionOnly' -or $settings.automatic -isnot [bool]) {
                throw 'Некорректный режим контрольных точек.'
            }
            Set-VM -VM $machine -CheckpointType $settings.type -AutomaticCheckpointsEnabled $settings.automatic
        }
        'checkpoint' {
            if ($settings.name -isnot [string] -or $settings.name -notmatch '^[\p{L}\d][\p{L}\d _.-]{0,59}$' -or
                $settings.name.EndsWith(' ')) { throw 'Имя точки должно содержать от 1 до 60 допустимых символов.' }
            if (Get-PanelCheckpoints $machine | Where-Object Name -EQ $settings.name) {
                throw 'Точка с таким именем уже существует.'
            }
            Checkpoint-VM -VM $machine -SnapshotName $settings.name
            for ($attempt = 0; $attempt -lt 20; $attempt++) {
                if (Get-PanelCheckpoints $machine | Where-Object Name -EQ $settings.name) { return }
                Start-Sleep -Milliseconds 150
            }
            throw 'Hyper-V ещё не показал созданную точку. Обнови список перед повтором.'
        }
        { $_ -cin 'restoreCheckpoint', 'removeCheckpoint' } {
            $id = [guid]::ParseExact($settings.checkpointId, 'D')
            $checkpoint = Get-PanelCheckpoints $machine | Where-Object Id -EQ $id
            if (-not $checkpoint) { throw 'У этой ВМ нет такой контрольной точки.' }
            if ($request.action -eq 'restoreCheckpoint') {
                Restore-VMSnapshot -VMSnapshot $checkpoint -Confirm:$false
            } else {
                Remove-VMSnapshot -VMSnapshot $checkpoint -Confirm:$false
                for ($attempt = 0; $attempt -lt 20; $attempt++) {
                    if (-not (Get-PanelCheckpoints $machine | Where-Object Id -EQ $id)) { return }
                    Start-Sleep -Milliseconds 150
                }
                throw 'Hyper-V ещё обновляет список точек. Обнови список перед повтором.'
            }
        }
    }
}
