function Get-PanelAccessFile([guid]$id) {
    Join-Path (Join-Path $env:LOCALAPPDATA 'HyperPanel\guest-access') ($id.ToString('D') + '.json')
}

function Enable-PanelAccess($machine) {
    $file = Get-PanelAccessFile $machine.Id
    New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
    Set-Content -LiteralPath $file -Value '{"enabled":true}' -Encoding utf8
}

function Get-PanelSshRelayFile([guid]$id) {
    Join-Path (Join-Path $env:LOCALAPPDATA 'HyperPanel\guest-access') ($id.ToString('D') + '.ssh')
}

function Set-PanelSshRelay($machine, $settings) {
    if ($settings.enabled -isnot [bool]) { throw 'Выбери, разрешён ли туннель SSH.' }
    $file = Get-PanelSshRelayFile $machine.Id
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force
    Set-Content -LiteralPath $file -Value $settings.enabled.ToString() -Encoding utf8
}

function Get-PanelGuestAccess($machine) {
    $enabled = Test-Path -LiteralPath (Get-PanelAccessFile $machine.Id) -PathType Leaf
    $relayFile = Get-PanelSshRelayFile $machine.Id
    $sshRelay = if (Test-Path -LiteralPath $relayFile -PathType Leaf) {
        (Get-Content -LiteralPath $relayFile -Raw).Trim() -ceq 'True'
    } else { $enabled }
    $addresses = if ($machine.State -eq 'Running') {
        $local = @(Get-NetIPAddress -AddressFamily IPv4 | Select-Object -ExpandProperty IPAddress)
        $neighbors = @(Get-NetNeighbor -AddressFamily IPv4 |
            Where-Object State -In 'Reachable','Stale','Permanent','Delay','Probe')
        Get-VMNetworkAdapter -VM $machine | Where-Object SwitchName | ForEach-Object {
            $adapter = $_
            $learned = @($neighbors | Where-Object {
                ($_.LinkLayerAddress -replace '[-:]') -eq $adapter.MacAddress
            })
            foreach ($address in @($adapter.IPAddresses) + @($learned.IPAddress) | Select-Object -Unique) {
                if ($address -notmatch '^(?:10\.|172\.(?:1[6-9]|2\d|3[01])\.|192\.168\.)' -or $address -in $local) { continue }
                $parsed = $null
                if (-not [Net.IPAddress]::TryParse($address, [ref]$parsed) -or $parsed.AddressFamily -ne 'InterNetwork') { continue }
                $route = Find-NetRoute -RemoteIPAddress $address -ErrorAction SilentlyContinue |
                    Where-Object { $_.CimClass.CimClassName -eq 'MSFT_NetRoute' -and $_.NextHop -eq '0.0.0.0' }
                if ($route) {
                    $verified = @($learned | Where-Object { $_.IPAddress -eq $address -and $_.InterfaceIndex -in @($route.InterfaceIndex) }).Count -gt 0
                    @{ address = $parsed.ToString(); switch = $adapter.SwitchName; verified = $verified }
                }
            }
        }
    }
    @{
        enabled = $enabled
        sshRelayAllowed = $sshRelay
        state = $machine.State.ToString()
        canSeed = ($enabled -and $machine.State -eq 'Off' -and $machine.Generation -eq 2)
        seeded = if ($enabled) { Test-Path -LiteralPath (Get-PanelSeedPath $machine.Id) -PathType Leaf } else { $false }
        addresses = @($addresses | Where-Object { $_ } | Sort-Object { -not $_.verified } |
            Group-Object { $_.address } | ForEach-Object { $_.Group[0] } | Select-Object -First 4)
    }
}

function Get-PanelConnectionOverview {
    foreach ($machine in Get-VM) {
        $details = Get-PanelGuestAccess $machine
        $details.id = $machine.Id.ToString()
        $details.name = $machine.Name
        $details
    }
}

function Invoke-PanelGuestSetup($machine, $settings) {
    if (-not (Test-Path -LiteralPath (Get-PanelAccessFile $machine.Id) -PathType Leaf)) {
        throw 'Настройка удалённого доступа не была разрешена в мастере этой ВМ.'
    }
    if ($machine.State -ne 'Running') { throw 'Запусти установленную гостевую ОС.' }
    if ($settings.service -cnotin 'rdp','ssh' -or $settings.username -isnot [string] -or
        $settings.password -isnot [string] -or $settings.username.Length -notin 1..100 -or
        $settings.password.Length -notin 1..100) {
        throw 'Укажи существующую учётную запись администратора гостевой Windows.'
    }
    $secure = ConvertTo-SecureString -String $settings.password -AsPlainText -Force
    $credential = [pscredential]::new($settings.username, $secure)
    try {
        $job = Invoke-Command -VMId $machine.Id -Credential $credential -ArgumentList $settings.service -AsJob -ScriptBlock {
            param($service)
            $ErrorActionPreference = 'Stop'
            if ($service -eq 'rdp') {
                $edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
                if ($edition -like 'Core*' -or $edition -like 'Cloud*') { throw 'Эта редакция Windows не поддерживает входящий RDP.' }
                $term = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
                $listener = Join-Path $term 'WinStations\RDP-Tcp'
                $port = (Get-ItemProperty $listener).PortNumber
                if ($port -ne 3389) { throw 'В гостевой ОС настроен нестандартный порт RDP.' }
                $null = Set-ItemProperty $listener -Name UserAuthentication -Value 1
                $null = Set-ItemProperty $term -Name fDenyTSConnections -Value 0
                $rule = 'HyperPanel-Guest-RDP'
                $remoteService = 'TermService'
            } else {
                if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
                    throw 'Установи компонент OpenSSH Server в гостевой Windows, затем повтори настройку.'
                }
                $port = 22
                $rule = 'HyperPanel-Guest-SSH'
                $remoteService = 'sshd'
            }
            Set-Service -Name $remoteService -StartupType Automatic
            Start-Service -Name $remoteService
            if (-not (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue)) {
                $ruleParams = @{
                    Name = $rule; DisplayName = $rule; Direction = 'Inbound'; Action = 'Allow'
                    Protocol = 'TCP'; LocalPort = $port; RemoteAddress = 'LocalSubnet'; Service = $remoteService
                }
                $null = New-NetFirewallRule @ruleParams
            }
        }
        try {
            if (-not (Wait-Job -Job $job -Timeout 22)) { throw 'PowerShell Direct не ответил. Проверь гостевую Windows и учётную запись.' }
            $null = Receive-Job -Job $job -ErrorAction Stop
            if ($job.State -ne 'Completed') { throw 'PowerShell Direct не завершил настройку.' }
        } finally { Remove-Job -Job $job -Force }
    } finally { $secure.Dispose() }
}
