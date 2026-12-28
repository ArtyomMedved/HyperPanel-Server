function Get-PanelIso([object]$name) {
    if ($name -isnot [string] -or $name.Length -gt 200 -or $name -notmatch '^[^/\\:*?"<>|\p{Cc}]+\.iso$') {
        throw 'Выбери ISO из библиотеки.'
    }
    $parent = Get-Item -LiteralPath $env:HYPERPANEL_DATA
    $library = Get-Item -LiteralPath (Join-Path $env:HYPERPANEL_DATA 'ISO')
    if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($env:HYPERPANEL_DATA)).DriveType -ne 'Fixed' -or
        ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        ($library.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Библиотека ISO должна находиться на локальном диске.'
    }
    $image = Get-Item -LiteralPath (Join-Path $library.FullName $name)
    if ($image.PSIsContainer -or ($image.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Образ должен быть обычным файлом ISO.'
    }
    return $image
}

function Get-PanelSecureBoot([object]$mode) {
    switch -CaseSensitive ($mode) {
        { $null -eq $_ -or $_ -eq 'keep' } { return @{} }
        'windows' { return @{ EnableSecureBoot = 'On'; SecureBootTemplate = 'MicrosoftWindows' } }
        'uefi' { return @{ EnableSecureBoot = 'On'; SecureBootTemplate = 'MicrosoftUEFICertificateAuthority' } }
        'off' { return @{ EnableSecureBoot = 'Off' } }
        default { throw 'Неизвестная настройка Secure Boot.' }
    }
}

function Set-PanelBootMedia($machine, $image, [hashtable]$secureBoot) {
    if ($machine.State -ne 'Off') { throw 'Сначала выключи ВМ.' }
    if ($machine.Generation -eq 1 -and $secureBoot.Count) { throw 'Secure Boot доступен для поколения 2.' }
    $dvd = Get-VMDvdDrive -VM $machine | Select-Object -First 1
    if ($dvd) {
        Set-VMDvdDrive -VMDvdDrive $dvd -Path $image.FullName
        $dvd = Get-VMDvdDrive -VM $machine | Select-Object -First 1
    } elseif ($machine.Generation -eq 1) {
        $dvd = Add-VMDvdDrive -VM $machine -ControllerNumber 1 -ControllerLocation 0 -Path $image.FullName -Passthru
    } else {
        $dvd = Add-VMDvdDrive -VM $machine -Path $image.FullName -Passthru
    }
    if ($machine.Generation -eq 2) {
        Set-VMFirmware -VM $machine -FirstBootDevice $dvd @secureBoot
    } else {
        $order = @('CD') + @((Get-VMBios -VM $machine).StartupOrder | Where-Object { $_ -ne 'CD' })
        Set-VMBios -VM $machine -StartupOrder $order
    }
}

function Clear-PanelBootMedia($machine) {
    if ($machine.State -ne 'Off') { throw 'Сначала выключи ВМ.' }
    $dvd = Get-VMDvdDrive -VM $machine | Select-Object -First 1
    if ($dvd) { Set-VMDvdDrive -VMDvdDrive $dvd -Path $null }
    $disk = Get-VMHardDiskDrive -VM $machine | Select-Object -First 1
    if ($disk -and $machine.Generation -eq 2) { Set-VMFirmware -VM $machine -FirstBootDevice $disk }
    if ($disk -and $machine.Generation -eq 1 -and $disk.ControllerType -eq 'IDE') {
        $order = @('IDE') + @((Get-VMBios -VM $machine).StartupOrder | Where-Object { $_ -ne 'IDE' })
        Set-VMBios -VM $machine -StartupOrder $order
    }
}

function Remove-PanelIso($name) {
    $image = Get-PanelIso $name
    foreach ($machine in Get-VM) {
        if (Get-VMDvdDrive -VM $machine | Where-Object Path -EQ $image.FullName) {
            throw "Образ подключён к ВМ «$($machine.Name)». Сначала извлеки ISO."
        }
        foreach ($checkpoint in Get-VMSnapshot -VM $machine) {
            if (Get-VMDvdDrive -VMSnapshot $checkpoint | Where-Object Path -EQ $image.FullName) {
                throw "Образ используется контрольной точкой ВМ «$($machine.Name)»."
            }
        }
    }
    Remove-Item -LiteralPath $image.FullName
}
