function Get-PanelSwitches {
    @(Get-VMSwitch | ForEach-Object {
        @{
            id = $_.Id.ToString()
            name = $_.Name
            type = $_.SwitchType.ToString()
            uplink = $_.NetAdapterInterfaceDescription
            managed = $_.Notes -eq 'HyperPanel'
        }
    })
}

function Get-PanelUplinks {
    @(Get-NetAdapter -Physical | Where-Object {
        $_.Status -eq 'Up' -and $_.HardwareInterface -and $_.InterfaceDescription -notlike '*Loopback*'
    })
}

function Get-PanelNetwork {
    $switches = @(Get-PanelSwitches)
    $adapters = @(Get-VM | Get-VMNetworkAdapter)
    foreach ($network in $switches) {
        $network.connected = @($adapters | Where-Object SwitchName -EQ $network.name).Count
    }
    @{
        switches = $switches
        uplinks = @(Get-PanelUplinks | ForEach-Object {
            @{ id = ([guid]$_.InterfaceGuid).ToString('D'); name = $_.Name; description = $_.InterfaceDescription }
        })
    }
}

function Invoke-PanelSwitch($request) {
    $settings = $request.settings
    if ($request.action -eq 'switchRemove') {
        $switch = Get-VMSwitch -Id ([guid]::ParseExact($settings.id, 'D'))
        if ($switch.Notes -ne 'HyperPanel') { throw 'Удаление доступно только для коммутаторов, созданных панелью.' }
        if (Get-VM | Get-VMNetworkAdapter | Where-Object SwitchName -EQ $switch.Name) {
            throw 'Сначала отключи от коммутатора сетевые адаптеры ВМ.'
        }
        Remove-VMSwitch -VMSwitch $switch -Force -Confirm:$false
        return
    }
    if ($settings.name -isnot [string] -or $settings.name -notmatch '^[\p{L}\d][\p{L}\d _-]{0,47}$' -or
        $settings.name.EndsWith(' ') -or $settings.type -cnotin 'External','Internal','Private') {
        throw 'Проверь имя и тип коммутатора.'
    }
    if (Get-VMSwitch | Where-Object Name -EQ $settings.name) { throw 'Такой коммутатор уже существует.' }
    $parameters = @{ Name = $settings.name; Notes = 'HyperPanel' }
    if ($settings.type -eq 'External') {
        if ($settings.acknowledge -isnot [bool] -or !$settings.acknowledge) { throw 'Подтверди возможный краткий обрыв сети сервера.' }
        $id = [guid]::Empty
        if ($settings.uplink -isnot [string] -or -not (
            [guid]::TryParseExact($settings.uplink,'D',[ref]$id) -or
            [guid]::TryParseExact($settings.uplink,'B',[ref]$id)
        )) { throw 'Выбери физический адаптер из списка.' }
        $uplink = Get-PanelUplinks | Where-Object { ([guid]$_.InterfaceGuid) -eq $id }
        if (-not $uplink) { throw 'Физический адаптер недоступен.' }
        if (Get-VMSwitch -SwitchType External | Where-Object NetAdapterInterfaceDescription -EQ $uplink.InterfaceDescription) {
            throw 'На этом физическом адаптере уже есть внешний коммутатор.'
        }
        $parameters.NetAdapterName = $uplink.Name
        $parameters.AllowManagementOS = $true
    } else {
        $parameters.SwitchType = $settings.type
    }
    $switch = New-VMSwitch @parameters
    @{ id = $switch.Id.ToString(); name = $switch.Name; type = $switch.SwitchType.ToString() }
}
