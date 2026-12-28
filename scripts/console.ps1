$consoleNamespace = 'root/virtualization/v2'
Add-Type -AssemblyName System.Drawing.Common
$consoleTarget = $null
$consoleService = $null
$jpegCodec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -EQ 'image/jpeg'

function Invoke-ConsoleMethod($target, [string]$method, [hashtable]$arguments) {
    $result = Invoke-CimMethod -InputObject $target -MethodName $method -Arguments $arguments
    if ($result.ReturnValue -ne 0) { throw "$method (Hyper-V: $($result.ReturnValue))" }
    return $result
}

function Get-ConsoleVideoHead($machine) {
    $heads = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_VideoHead -Filter "SystemName='$($machine.Name)'"
    $head = $heads | Where-Object { $_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0 } | Select-Object -First 1
    if (-not $head) { throw 'Экран ВМ пока недоступен.' }
    return $head
}

function Convert-ConsoleFrame([byte[]]$pixels, [int]$width, [int]$height, [bool]$jpeg, [IO.Stream]$outputStream = $null) {
    # Hyper-V returns top-down little-endian RGB565. The BMP masks preserve the green channel.
    $pixelBytes = $width * $height * 2
    $offset = 0
    # This provider version prefixes the RGB565 data with a length and format flags.
    if ($pixels.Length -eq ($pixelBytes + 4) -and $pixels[3] -eq 4) {
        $offset = 4
    } elseif ($pixels.Length -ne $pixelBytes) {
        throw 'Hyper-V вернул кадр неожиданного размера.'
    }
    $stream = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($stream)
    $encoded = [IO.MemoryStream]::new()
    try {
        $writer.Write([uint16]0x4D42)
        $writer.Write([uint32](66 + $pixelBytes))
        $writer.Write([uint32]0)
        $writer.Write([uint32]66)
        $writer.Write([uint32]40)
        $writer.Write($width)
        $writer.Write(-$height)
        $writer.Write([uint16]1)
        $writer.Write([uint16]16)
        $writer.Write([uint32]3)
        $writer.Write([uint32]$pixelBytes)
        foreach ($value in 0, 0, 0, 0, 0xF800, 0x07E0, 0x001F) { $writer.Write([uint32]$value) }
        $writer.Write($pixels, $offset, $pixelBytes)
        $writer.Flush()
        $stream.Position = 0
        if ($outputStream) {
            $stream.CopyTo($outputStream)
            return
        }
        $bitmap = [Drawing.Bitmap]::new($stream)
        try {
            if ($jpeg) {
                $options = [Drawing.Imaging.EncoderParameters]::new(1)
                try {
                    $options.Param[0] = [Drawing.Imaging.EncoderParameter]::new([Drawing.Imaging.Encoder]::Quality, [long]78)
                    $bitmap.Save($encoded, $jpegCodec, $options)
                } finally { $options.Dispose() }
            } else {
                $bitmap.Save($encoded, [Drawing.Imaging.ImageFormat]::Png)
            }
        }
        finally { $bitmap.Dispose() }
        return [Convert]::ToBase64String($encoded.ToArray())
    } finally {
        $encoded.Dispose()
        $writer.Dispose()
        $stream.Dispose()
    }
}

function Invoke-ConsoleRequest($request) {
    $id = [guid]::ParseExact($request.id, 'D').ToString()
    if ($script:consoleTarget.Id -ne $id -or $script:consoleTarget.Expires -lt [DateTime]::UtcNow) {
        $machine = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_ComputerSystem -Filter "Name='$id'"
        if (-not $machine -or $machine.EnabledState -ne 2) { throw 'Консоль доступна для запущенной ВМ.' }
        $script:consoleTarget = @{ Id = $id; Machine = $machine; Expires = [DateTime]::UtcNow.AddSeconds(1) }
    }
    $machine = $consoleTarget.Machine
    if ($request.action -cin 'frame', 'streamFrame') {
        if (-not $consoleTarget.Head) { $consoleTarget.Head = Get-ConsoleVideoHead $machine }
        $head = $consoleTarget.Head
        $jpeg = $request.action -eq 'streamFrame'
        $maxWidth = if ($jpeg -and $request.profile -eq 'economy') { 512 } else { 960 }
        if($request.output -is [IO.Stream]){$maxWidth=if($request.profile -eq 'low'){800}else{1280}}
        $scale = [Math]::Min(1.0, [Math]::Min($maxWidth / $head.CurrentHorizontalResolution, 720.0 / $head.CurrentVerticalResolution))
        $width = [Math]::Max(2, 2 * [Math]::Floor($head.CurrentHorizontalResolution * $scale / 2))
        $height = [Math]::Max(2, [Math]::Floor($head.CurrentVerticalResolution * $scale))
        if($request.output -is [IO.Stream]){$height=$height - ($height % 2)}
        if (-not $consoleService) {
            $script:consoleService = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_VirtualSystemManagementService
        }
        try {
            $frame = Invoke-ConsoleMethod $consoleService 'GetVirtualSystemThumbnailImage' @{
                TargetSystem = $machine; WidthPixels = [uint16]$width; HeightPixels = [uint16]$height
            }
        } catch {
            $script:consoleService = $null
            $script:consoleTarget = $null
            throw
        }
        if($request.output -is [IO.Stream]){
            Convert-ConsoleFrame $frame.ImageData $width $height $false $request.output
            return
        }
        return @{image = Convert-ConsoleFrame $frame.ImageData $width $height $jpeg}
    }

    $events = if ($request.events) { $request.events } else { $request.event }
    if (@($events).Count -gt 8) { throw 'Пакет ввода превышает 8 событий.' }
    foreach ($event in $events) {
        switch -CaseSensitive ($event.kind) {
            'key' {
                if ($event.key -isnot [long] -or $event.key -lt 8 -or $event.key -gt 254 -or
                    ($null -ne $event.mods -and @($event.mods).Count -gt 3)) { throw 'Некорректная клавиша.' }
                $modifiers = @($event.mods | Where-Object { $null -ne $_ } | Select-Object -Unique)
                foreach ($key in $modifiers) {
                    if ($key -isnot [long] -or $key -notin 16, 17, 18) { throw 'Некорректный модификатор.' }
                }
                if (-not $consoleTarget.Keyboard) {
                    $consoleTarget.Keyboard = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_Keyboard -Filter "SystemName='$id'"
                }
                $keyboard = $consoleTarget.Keyboard
                if (-not $keyboard) { throw 'Клавиатура ВМ недоступна.' }
                $held = [Collections.Generic.List[uint32]]::new()
                try {
                    foreach ($key in $modifiers) {
                        $null = Invoke-ConsoleMethod $keyboard 'PressKey' @{ KeyCode = [uint32]$key }
                        $held.Add([uint32]$key)
                    }
                    $null = Invoke-ConsoleMethod $keyboard 'TypeKey' @{ KeyCode = [uint32]$event.key }
                } finally {
                    for ($i = $held.Count - 1; $i -ge 0; $i--) {
                        try { $null = Invoke-ConsoleMethod $keyboard 'ReleaseKey' @{ KeyCode = $held[$i] } }
                        catch { Write-Verbose $_.Exception.Message }
                    }
                }
            }
            'cad' {
                if (-not $consoleTarget.Keyboard) {
                    $consoleTarget.Keyboard = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_Keyboard -Filter "SystemName='$id'"
                }
                $keyboard = $consoleTarget.Keyboard
                $null = Invoke-ConsoleMethod $keyboard 'TypeCtrlAltDel' @{}
            }
            { $_ -cin 'move', 'click', 'scroll' } {
                foreach ($axis in $event.x, $event.y) {
                    if (($axis -isnot [long] -and $axis -isnot [double]) -or $axis -lt 0 -or $axis -gt 1) {
                        throw 'Некорректные координаты мыши.'
                    }
                }
                if ($event.kind -eq 'click' -and ($event.button -isnot [long] -or $event.button -notin 1, 2, 3)) {
                    throw 'Некорректная кнопка мыши.'
                }
                if ($event.kind -eq 'scroll' -and ($event.delta -isnot [long] -or $event.delta -notin -120, 120)) {
                    throw 'Некорректная прокрутка.'
                }
                if (-not $consoleTarget.Head) { $consoleTarget.Head = Get-ConsoleVideoHead $machine }
                if (-not $consoleTarget.Mouse) {
                    $consoleTarget.Mouse = Get-CimInstance -Namespace $consoleNamespace -ClassName Msvm_SyntheticMouse -Filter "SystemName='$id'"
                }
                $head = $consoleTarget.Head
                $mouse = $consoleTarget.Mouse
                if (-not $mouse) { throw 'Мышь ВМ недоступна.' }
                $null = Invoke-ConsoleMethod $mouse 'SetAbsolutePosition' @{
                    HorizontalPosition = [int]($event.x * ($head.CurrentHorizontalResolution - 1))
                    VerticalPosition = [int]($event.y * ($head.CurrentVerticalResolution - 1))
                }
                if ($event.kind -eq 'click') {
                    $null = Invoke-ConsoleMethod $mouse 'ClickButton' @{ButtonIndex = [uint32]$event.button}
                }
                if ($event.kind -eq 'scroll') {
                    $null = Invoke-ConsoleMethod $mouse 'SetScrollPosition' @{ScrollPositionDelta = [int]$event.delta}
                }
            }
            default { throw 'Неизвестное событие консоли.' }
        }
    }
}
