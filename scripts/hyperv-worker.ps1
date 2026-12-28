param(
    [Parameter(Mandatory)][ValidatePattern('^hyperpanel-[0-9a-f]{32}$')][string]$PipeName,
    [Parameter(Mandatory)][int]$ParentId,
    [ValidatePattern('^hyperpanel-[0-9a-f]{32}$')][string]$FramePipe,
    [switch]$FrameOnly
)
$ErrorActionPreference = 'Stop'
trap {
    $_ | Out-String | Set-Content -LiteralPath (Join-Path $env:TEMP "$PipeName.error.txt")
    exit 1
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal=[Security.Principal.WindowsPrincipal]::new($identity)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -and !$principal.IsInRole([Security.Principal.SecurityIdentifier]::new('S-1-5-32-578'))) {
    throw 'Hyper-V worker requires an elevated token.'
}

Import-Module Hyper-V
$panelRoot=$env:HYPERPANEL_DATA
if (!$panelRoot -or $panelRoot -notmatch '^[A-Z]:\\HyperPanelData$') {throw 'Invalid data root'}
$panelVMs=Join-Path $panelRoot 'VMs'
$panelDisks=Join-Path $panelRoot 'Disks'
. (Join-Path $PSScriptRoot 'vm-archives.ps1')
. (Join-Path $PSScriptRoot 'console.ps1')
. (Join-Path $PSScriptRoot 'vm-settings.ps1')
. (Join-Path $PSScriptRoot 'vm-media.ps1')
. (Join-Path $PSScriptRoot 'vm-network.ps1')
. (Join-Path $PSScriptRoot 'vm-access.ps1')
. (Join-Path $PSScriptRoot 'vm-cloudinit.ps1')
. (Join-Path $PSScriptRoot 'vm-cleanup.ps1')
if ($FramePipe -and -not $FrameOnly) {
    $arguments = '-NoProfile -NonInteractive -File "{0}" -PipeName {1} -ParentId {2} -FrameOnly' -f $PSCommandPath, $FramePipe, $PID
    Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList $arguments -WindowStyle Hidden
}
$security = [IO.Pipes.PipeSecurity]::new()
$security.SetAccessRuleProtection($true, $false)
$networkSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-2')
$security.AddAccessRule([IO.Pipes.PipeAccessRule]::new($networkSid, 'FullControl', 'Deny'))
$security.AddAccessRule([IO.Pipes.PipeAccessRule]::new($identity.User, 'FullControl', 'Allow'))

function Get-MachineSummary($machine) {
    [ordered]@{
        Id = $machine.Id.ToString()
        Name = $machine.Name
        State = $machine.State.ToString()
        Status = $machine.Status
        Busy = ($machine.PrimaryOperationalStatus -eq 'InService')
        CPUUsage = $machine.CPUUsage
        MemoryAssigned = $machine.MemoryAssigned
        ProcessorCount = $machine.ProcessorCount
        Generation = $machine.Generation
    }
}

function Stop-PanelGuest($machine) {
    if ($machine.State -eq 'Off') { return }
    if ($machine.State -ne 'Running') { throw 'Штатное завершение доступно для работающей ВМ.' }
    if ($machine.PrimaryOperationalStatus -eq 'InService') {
        throw 'Hyper‑V уже выполняет операцию с этой ВМ. Повторное завершение сейчас недоступно.'
    }

    $id = $machine.Id.ToString('D')
    $component = Get-CimInstance -Namespace root/virtualization/v2 -ClassName Msvm_ShutdownComponent -Filter "SystemName='$id'"
    if (-not $component) {
        throw 'Служба завершения работы гостевой ОС недоступна. Выключи ВМ из её консоли.'
    }
    $result = Invoke-CimMethod -InputObject $component -MethodName InitiateShutdown -Arguments @{
        Force = $false
        Reason = 'HyperPanel: graceful guest shutdown'
    }
    if ($result.ReturnValue -ne 0) {
        throw "Гостевая ОС не приняла запрос на штатное завершение (Hyper-V: $($result.ReturnValue)). Выключи ВМ из её консоли."
    }
}

function Invoke-MachineRequest($request) {
    if ($FrameOnly) {
        if ($request.action -cnotin 'frame', 'streamFrame') { throw 'Процесс кадров принимает только запросы изображения.' }
        return Invoke-ConsoleRequest $request
    }
    switch -CaseSensitive ($request.action) {
        { $_ -cin 'archives','archive' } { return Invoke-PanelArchive $request }
        { $_ -cin 'restartHost','shutdownHost' } {
            if(!$env:HYPERPANEL_MACHINE -or $env:COMPUTERNAME -ne $env:HYPERPANEL_MACHINE){throw 'Неизвестный хост.'}
            if($transfer -and !$transfer.Finished.WaitOne(0)){throw 'Копирование ещё идёт.'}
            if(Get-VM | Where-Object State -NotIn 'Off','Saved'){throw 'Сначала выключи работающие ВМ.'}
            $flag=if($request.action -eq 'restartHost'){'/r'}else{'/s'}
            & "$env:SystemRoot\System32\shutdown.exe" $flag /t 0
            if($LASTEXITCODE){throw 'Windows отклонила команду.'}
        }
        { $_ -cin 'purgePreview','purge','leftovers','cleanup' } { return Invoke-PanelCleanup $request }
        'attachDisk' {
            $machine=Get-VM -Id ([guid]$request.id)
            if($machine.State -ne 'Off'){throw 'Выключи ВМ.'}
            $file=Get-PanelFreeDisks | Where-Object Name -EQ $request.settings.file
            if(!$file){throw 'Диск недоступен.'}
            $vhd=Get-VHD -Path $file.FullName
            if($vhd.Attached -or $vhd.VhdType -eq 'Differencing' -or (Get-VM | Get-VMSnapshot | Get-VMHardDiskDrive | Where-Object Path -EQ $file.FullName)){throw 'Диск недоступен.'}
            Add-VMHardDiskDrive -VM $machine -Path $file.FullName
        }
        'enableTpm' {
            $machine=Get-VM -Id ([guid]$request.id)
            if($machine.Generation -ne 2 -or $machine.State -ne 'Off'){throw 'Нужна выключенная ВМ поколения 2.'}
            $kp=Get-VMKeyProtector -VM $machine
            if($kp.PSObject.Properties['RawData']){$kp=$kp.RawData}
            if(!$kp -or ($kp -is [byte[]] -and $kp.Length -eq 4) -or !($kp | Where-Object {$_ -ne 0})){Set-VMKeyProtector -VM $machine -NewLocalKeyProtector -Confirm:$false}
            Enable-VMTPM -VM $machine -Confirm:$false
        }
        'isoRemove' { Remove-PanelIso $request.settings.name }
        'switches' { return Get-PanelNetwork }
        'connections' { return Get-PanelConnectionOverview }
        { $_ -cin 'switchCreate', 'switchRemove' } { return Invoke-PanelSwitch $request }
        { $_ -cin 'frame', 'streamFrame', 'consoleInput' } { return Invoke-ConsoleRequest $request }
        'details' {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            return Get-MachineDetails $machine
        }
        'gpu' {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            return Get-PanelGpu $machine
        }
        { $_ -cin 'connection', 'sshRelay', 'guestSetup', 'cloudInit' } {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            if ($request.action -eq 'connection') { return Get-PanelGuestAccess $machine }
            if ($request.action -eq 'sshRelay') { Set-PanelSshRelay $machine $request.settings; return }
            if ($request.action -eq 'cloudInit') { New-PanelGuestSeed $machine $request.settings; return }
            Invoke-PanelGuestSetup $machine $request.settings
        }
        { $_ -cin 'general', 'firmware', 'cpu', 'memory', 'network', 'vlan', 'gpuQuota', 'gpuRemove', 'addDisk', 'growDisk', 'checkpointMode', 'checkpoint', 'restoreCheckpoint', 'removeCheckpoint' } {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            Invoke-MachineSettings $machine $request
        }
        'list' {
            return @{
                machines = @(Get-VM | ForEach-Object { Get-MachineSummary $_ })
                switches = @(Get-PanelSwitches)
                hostCpu = [Environment]::ProcessorCount
            }
        }
        'create' {
            if ($request.name -isnot [string] -or $request.name -cnotmatch '^[\p{L}\d][\p{L}\d _-]{0,47}$' -or
                $request.name.EndsWith(' ') -or $request.memoryMiB -isnot [long] -or
                $request.memoryMiB -lt 512 -or $request.memoryMiB -gt 8192) {
                throw 'Допустимы 1–48 букв, цифр, пробелов, дефисов и подчёркиваний, а также 512–8192 МиБ памяти.'
            }
            if (Get-VM | Where-Object Name -EQ $request.name) { throw 'ВМ с таким именем уже существует.' }
            $generation = $request.generation ?? 2L
            if ($generation -isnot [long] -or $generation -notin 1,2 -or
                ($null -ne $request.dynamicMemory -and $request.dynamicMemory -isnot [bool])) {
                throw 'Некорректные параметры поколения или памяти.'
            }
            if ($null -ne $request.guestAccess -and $request.guestAccess -isnot [bool]) {
                throw 'Некорректный флажок гостевого доступа.'
            }
            if ($null -ne $request.cpuCount) {
                Assert-SettingInteger $request.cpuCount 1 ([Environment]::ProcessorCount) 'Число vCPU'
                Assert-SettingInteger $request.cpuLimit 1 100 'Лимит CPU, %'
            }
            if ($request.checkpointType -and $request.checkpointType -cnotin 'Disabled','Standard','Production','ProductionOnly') {
                throw 'Некорректный тип контрольных точек.'
            }
            if ($request.dynamicMemory -and $null -ne $request.memoryMin) {
                Assert-SettingInteger $request.memoryMin 32 $request.memoryMiB 'Минимальная память, МиБ'
                Assert-SettingInteger $request.memoryMax $request.memoryMiB 1048576 'Максимальная память, МиБ'
            }
            if ($request.gpuQuota) {
                if ($generation -ne 2) { throw 'GPU-P требует ВМ второго поколения.' }
                Assert-SettingInteger $request.gpuQuota.targetPercent 1 100 'Целевая квота GPU, %'
                Assert-SettingInteger $request.gpuQuota.limitPercent $request.gpuQuota.targetPercent 100 'Предельная квота GPU, %'
                $gpuCandidates = @(Get-VMHostPartitionableGpu)
                if ($gpuCandidates.Count -ne 1 -or $gpuCandidates[0].MaxPartitionVRAM -le 0) {
                    throw 'Для GPU-P требуется один доступный GPU с известным пределом квоты.'
                }
            }
            $image = if ($request.iso) { Get-PanelIso $request.iso }
            $firmware = Get-PanelSecureBoot $request.secureBoot
            if ($generation -eq 1 -and $firmware.Count) { throw 'Secure Boot доступен для поколения 2.' }
            $hostConfig = @{VirtualMachinePath=$panelVMs; VirtualHardDiskPath=$panelDisks}
            Assert-PanelLocation $hostConfig $request.name
            $parameters = @{
                Name = $request.name
                Generation = $generation
                MemoryStartupBytes = $request.memoryMiB * 1MB
                Path = $hostConfig.VirtualMachinePath
            }
            if ($null -eq $request.diskGiB) {
                $parameters.NoVHD = $true
            } else {
                if ($request.diskGiB -isnot [long] -or $request.diskGiB -lt 8 -or $request.diskGiB -gt 2048) {
                    throw 'Размер диска должен быть от 8 до 2048 ГиБ.'
                }
                $diskName = 'HyperPanel-' + [guid]::NewGuid().ToString('N') + '.vhdx'
                $parameters.NewVHDPath = Join-Path $hostConfig.VirtualHardDiskPath $diskName
                $parameters.NewVHDSizeBytes = $request.diskGiB * 1GB
            }
            if ($request.switchId) {
                $switchId = [guid]::ParseExact($request.switchId, 'D')
                $virtualSwitch = Get-VMSwitch -Id $switchId
                $parameters.SwitchName = $virtualSwitch.Name
            }
            $machine = New-VM @parameters
            try {
                Save-PanelOwner $machine $parameters.NewVHDPath -New
                if ($null -ne $request.dynamicMemory) {
                    $memory = @{ VM = $machine; DynamicMemoryEnabled = $request.dynamicMemory }
                    if ($request.dynamicMemory -and $null -ne $request.memoryMin) {
                        $memory.MinimumBytes = $request.memoryMin * 1MB
                        $memory.MaximumBytes = $request.memoryMax * 1MB
                    }
                    Set-VMMemory @memory
                }
                if ($null -ne $request.cpuCount) { Set-VMProcessor -VM $machine -Count $request.cpuCount -Maximum $request.cpuLimit }
                if ($request.checkpointType) { Set-VM -VM $machine -CheckpointType $request.checkpointType }
                if ($image) { Set-PanelBootMedia $machine $image $firmware }
                elseif ($firmware.Count) { Set-VMFirmware -VM $machine @firmware }
                if ($request.gpuQuota) { Set-PanelGpuQuota $machine $request.gpuQuota }
                if ($request.guestAccess) { Enable-PanelAccess $machine }
            } catch {
                throw "ВМ «$($machine.Name)» создана, но часть настроек требует проверки. $($_.Exception.Message)"
            }
            return Get-MachineSummary $machine
        }
        'mountIso' {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            Set-PanelBootMedia $machine (Get-PanelIso $request.iso) (Get-PanelSecureBoot $request.secureBoot)
        }
        'ejectIso' {
            $machine = Get-VM -Id ([guid]::ParseExact($request.id, 'D'))
            Clear-PanelBootMedia $machine
        }
        { $_ -cin 'start', 'shutdown', 'poweroff', 'remove', 'pause', 'resume' } {
            $id = [guid]::ParseExact($request.id, 'D')
            $machine = Get-VM -Id $id
            switch ($request.action) {
                'start' { Start-VM -VM $machine }
                'shutdown' { Stop-PanelGuest $machine }
                'poweroff' {
                    if ($machine.State -ne 'Off') {
                        try { Stop-VM -VM $machine -TurnOff -Force -Confirm:$false }
                        catch {
                            $current = Get-VM -Id $machine.Id
                            if ($current.State -eq 'Off') { return }
                            if ($current.PrimaryOperationalStatus -eq 'InService') {
                                throw 'Hyper‑V заблокировал отключение питания: с ВМ уже выполняется другая операция.'
                            }
                            throw
                        }
                    }
                }
                'pause' { Suspend-VM -VM $machine }
                'resume' { Resume-VM -VM $machine }
                'remove' {
                    if ($machine.State -ne 'Off') { throw 'Выключи ВМ перед удалением.' }
                    Remove-VM -VM $machine -Force -Confirm:$false
                    $accessFile = Get-PanelAccessFile $id
                    if (Test-Path -LiteralPath $accessFile) { Remove-Item -LiteralPath $accessFile }
                    $relayFile = Get-PanelSshRelayFile $id
                    if (Test-Path -LiteralPath $relayFile) { Remove-Item -LiteralPath $relayFile }
                }
            }
        }
        default { throw 'Неизвестная операция.' }
    }
}

$parentProcess = [Diagnostics.Process]::GetProcessById($ParentId)
$utf8 = [Text.UTF8Encoding]::new($false, $true)
while (-not $parentProcess.HasExited) {
    $pipe = [IO.Pipes.NamedPipeServerStreamAcl]::Create(
        $PipeName, 'InOut', 1, 'Byte', 'Asynchronous', 4096, 4096, $security
    )
    try {
        $connection = $pipe.WaitForConnectionAsync()
        while (-not $connection.Wait(1000)) {
            if ($parentProcess.HasExited) { return }
        }
        try {
            $pipe.WriteByte(82)
            $reader = [IO.StreamReader]::new($pipe, $utf8, $false, 1024, $true)
            try {
                # Read a bounded request and yield the pipe if a client disconnects or stalls.
                $requestText = [Text.StringBuilder]::new()
                $character = [char[]]::new(1)
                $deadline = [Diagnostics.Stopwatch]::StartNew()
                while ($requestText.Length -lt 1024) {
                    $read = $reader.ReadAsync($character, 0, 1)
                    if (-not $read.Wait([Math]::Max(1, 2000 - [int]$deadline.ElapsedMilliseconds)) -or $read.Result -eq 0) {
                        throw 'Запрос не получен.'
                    }
                    if ($character[0] -eq [char]10) { break }
                    [void]$requestText.Append($character[0])
                }
                $inputObject = ConvertFrom-Json -InputObject $requestText.ToString() -AsHashtable
                $result = @(Invoke-MachineRequest $inputObject)
                $response = @{ok = $true; data = $result}
            } catch {
                $response = @{ok = $false; error = $_.Exception.Message}
            }
            $bytes = $utf8.GetBytes((ConvertTo-Json -Depth 7 -Compress -InputObject $response) + [char]10)
            $write = $pipe.WriteAsync($bytes, 0, $bytes.Length)
            if ($write.Wait(2000)) { $write.GetAwaiter().GetResult() }
        } catch {
            Write-Verbose $_.Exception.Message
        }
    } finally {
        # An abandoned asynchronous read must never carry over to the next client.
        $pipe.Dispose()
    }
}


