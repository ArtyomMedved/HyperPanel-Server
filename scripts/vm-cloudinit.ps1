function Get-PanelSeedPath([guid]$id) {
    Join-Path (Join-Path $env:HYPERPANEL_DATA 'GuestSeed') ($id.ToString('D') + '.iso')
}

function New-PanelGuestSeed($machine, $settings) {
    if (-not (Test-Path -LiteralPath (Get-PanelAccessFile $machine.Id) -PathType Leaf)) {
        throw 'Автоматическая настройка не была разрешена для этой ВМ.'
    }
    if ($machine.State -ne 'Off' -or $machine.Generation -ne 2) {
        throw 'Подключить cloud-init можно к выключенной ВМ второго поколения.'
    }
    if ($settings.username -isnot [string] -or $settings.username -cnotmatch '^[a-z_][a-z0-9_-]{0,30}$' -or
        $settings.username -in 'root','nobody' -or $settings.key -isnot [string] -or
        $settings.key -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/]{68}$') {
        throw 'Укажи новое имя пользователя Linux и открытый ключ SSH Ed25519 без комментария.'
    }
    $keyData = [Convert]::FromBase64String($settings.key.Substring(12))
    if ([Convert]::ToHexString([byte[]]$keyData[0..18]) -ne '0000000B7373682D6564323535313900000020') {
        throw 'Формат открытого ключа Ed25519 не распознан.'
    }

    $path = Get-PanelSeedPath $machine.Id
    $root = Split-Path -Parent $path
    $parent = Get-Item -LiteralPath (Split-Path -Parent $root)
    if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Папка HyperPanel перенаправлена.' }
    $null = New-Item -ItemType Directory -Path $root -Force
    if ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Папка cloud-init перенаправлена.'
    }
    if (Test-Path -LiteralPath $path) { throw 'Для этой ВМ уже создан накопитель cloud-init.' }

    if (-not ('HyperPanel.CloudInitIso' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices.ComTypes;
namespace HyperPanel {
    public static class CloudInitIso {
        public static void Save(object value, string path, int size) {
            IStream stream = (IStream)value;
            var bytes = new byte[size];
            var count = System.Runtime.InteropServices.Marshal.AllocHGlobal(sizeof(int));
            try {
                stream.Read(bytes, size, count);
                if (System.Runtime.InteropServices.Marshal.ReadInt32(count) != size)
                    throw new IOException("Incomplete cloud-init ISO");
                using (var file = new FileStream(path, FileMode.CreateNew)) {
                    file.Write(bytes, 0, size);
                }
            } finally {
                System.Runtime.InteropServices.Marshal.FreeHGlobal(count);
            }
        }
    }
}
'@
    }
    $stage = Join-Path $env:TEMP ('hyperpanel-seed-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $stage
    $userData = Join-Path $stage 'user-data'
    $metaData = Join-Path $stage 'meta-data'
    $prepared = $false
    try {
        @"
#cloud-config
users:
  - default
  - name: $($settings.username)
    lock_passwd: true
    shell: /bin/bash
    ssh_authorized_keys:
      - $($settings.key)
disable_root: true
ssh_pwauth: false
packages:
  - openssh-server
"@ | Set-Content -LiteralPath $userData -Encoding utf8
        "instance-id: hyperpanel-$($machine.Id)" | Set-Content -LiteralPath $metaData -Encoding utf8
        $image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
        $image.FileSystemsToCreate = 3
        $image.VolumeName = 'CIDATA'
        $null = $image.Root.AddTree($stage, $false)
        $result = $image.CreateResultImage()
        [HyperPanel.CloudInitIso]::Save($result.ImageStream, $path, ($result.BlockSize * $result.TotalBlocks))
        $prepared = $true
        $null = Add-VMDvdDrive -VM $machine -Path $path
    } catch {
        if ($prepared -and -not (Get-VMDvdDrive -VM $machine | Where-Object Path -EQ $path)) {
            Remove-Item -LiteralPath $path
        }
        throw
    } finally {
        foreach ($file in $userData,$metaData) {
            if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
        }
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage }
    }
}
