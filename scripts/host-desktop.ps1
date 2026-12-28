$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName System.Drawing.Common
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class PanelDesktop {
    [StructLayout(LayoutKind.Sequential)]
    struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint process);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr token, int type, out int value, int size, out int needed);

    static bool Elevated(IntPtr process) {
        if (!OpenProcessToken(process,8,out var token)) return false;
        try { return GetTokenInformation(token,20,out var value,4,out _) && value != 0; }
        finally { CloseHandle(token); }
    }
    public static int[] Cursor() {
        var size = Size();
        if (!GetCursorPos(out var point) || point.X < 0 || point.Y < 0 || point.X >= size[0] || point.Y >= size[1])
            return new [] {65535,65535};
        return new [] {point.X * 65534 / Math.Max(1,size[0]-1),point.Y * 65534 / Math.Max(1,size[1]-1)};
    }
    static void CheckTarget(double x, double y) {
        var size = Size();
        var target = WindowFromPoint(new Point { X=(int)Math.Round(x*(size[0]-1)), Y=(int)Math.Round(y*(size[1]-1)) });
        GetWindowThreadProcessId(target,out var pid);
        var process = OpenProcess(0x1000,false,pid);
        if (process == IntPtr.Zero) return;
        try {
            if (Elevated(process) && !Elevated(GetCurrentProcess()))
                throw new InvalidOperationException("Это окно запущено от имени администратора. Открой его с обычными правами или используй команды HyperPanel.");
        } finally { CloseHandle(process); }
    }
    public static int[] Changed(IntPtr pixels, int stride, int width, int height, byte[] previous, byte[] current) {
        Marshal.Copy(pixels, current, 0, current.Length);
        int left = width, top = height, right = 0, bottom = 0;
        for (int y = 0; y < height; y++) {
            for (int x = 0, i = y * stride; x < width; x++, i += 3) {
                if (previous[i] == current[i] && previous[i+1] == current[i+1] && previous[i+2] == current[i+2]) continue;
                left = Math.Min(left,x); top = Math.Min(top,y);
                right = Math.Max(right,x+1); bottom = y+1;
            }
        }
        if (right == 0) return null;
        left &= ~7; top &= ~7;
        right = Math.Min(width,(right+7)&~7); bottom = Math.Min(height,(bottom+7)&~7);
        return new [] {left,top,right-left,bottom-top};
    }
    [StructLayout(LayoutKind.Sequential)]
    struct MouseInput { public int X, Y; public uint Data, Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)]
    struct KeyInput { public ushort Code, Scan; public uint Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Explicit)]
    struct Fields {
        [FieldOffset(0)] public MouseInput Mouse;
        [FieldOffset(0)] public KeyInput Key;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Input { public uint Type; public Fields Fields; }

    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder text, int bytes, out int needed);
    [DllImport("user32.dll", SetLastError=true)] static extern uint SendInput(uint count, Input[] input, int size);

    public static bool Active() {
        IntPtr desktop = OpenInputDesktop(0, false, 1);
        if (desktop == IntPtr.Zero) return false;
        try {
            var name = new StringBuilder(80);
            return GetUserObjectInformation(desktop, 2, name, 160, out _) &&
                String.Equals(name.ToString(), "Default", StringComparison.OrdinalIgnoreCase);
        } finally { CloseDesktop(desktop); }
    }
    public static int[] Size() {
        SetThreadDpiAwarenessContext(new IntPtr(-4));
        return new [] { GetSystemMetrics(0), GetSystemMetrics(1) };
    }
    static Input KeyEvent(int code, bool up) {
        bool extended = (code >= 33 && code <= 40) || code == 45 || code == 46 || code == 111;
        return new Input { Type = 1, Fields = new Fields {
            Key = new KeyInput { Code = (ushort)code, Flags = (extended ? 1u : 0u) | (up ? 2u : 0u) }
        }};
    }
    static Input MouseEvent(uint flag, int data = 0) {
        return new Input { Fields = new Fields {
            Mouse = new MouseInput { Flags = flag, Data = unchecked((uint)data) }
        }};
    }
    static void Dispatch(Input[] events) {
        if (SendInput((uint)events.Length, events, Marshal.SizeOf<Input>()) != events.Length) {
            int code = Marshal.GetLastWin32Error();
            if (code != 0) throw new Win32Exception(code);
            throw new InvalidOperationException("Windows отклонила удалённый ввод. Проверь, что открыт обычный рабочий стол, а активное окно запущено без повышения прав.");
        }
    }
    public static void Key(int code, int[] modifiers) {
        var events = new Input[2 + 2 * modifiers.Length];
        for (int i = 0; i < modifiers.Length; i++) {
            events[i] = KeyEvent(modifiers[i], false);
            events[events.Length - 1 - i] = KeyEvent(modifiers[i], true);
        }
        events[modifiers.Length] = KeyEvent(code, false);
        events[modifiers.Length + 1] = KeyEvent(code, true);
        try { Dispatch(events); }
        catch {
            var release = new Input[1 + modifiers.Length];
            Array.Copy(events, modifiers.Length + 1, release, 0, release.Length);
            SendInput((uint)release.Length, release, Marshal.SizeOf<Input>());
            throw;
        }
    }
    // The input worker stays alive between requests. A lost session must not leave LMB down.
    static readonly object gate = new object();
    static string heldBy;
    static long expires;
    static readonly System.Threading.Timer watchdog = new System.Threading.Timer(_ => {
        lock (gate) {
            if (heldBy != null && Environment.TickCount64 >= expires) Release();
        }
    }, null, -1, -1);
    static void Release() {
        if (heldBy == null) return;
        if (Active() && SendInput(1, new [] { MouseEvent(4) }, Marshal.SizeOf<Input>()) == 1) {
            heldBy = null;
            watchdog.Change(-1,-1);
        } else watchdog.Change(250,-1);
    }
    static void Renew() {
        expires = Environment.TickCount64 + 2500;
        watchdog.Change(2500,-1);
    }
    public static void Mouse(string kind, double x, double y, int button, int delta, string owner) {
        lock (gate) {
            if (kind == "release") {
                if (owner == heldBy) Release();
                return;
            }
            if (kind == "hold" || kind == "drag" || kind == "up") {
                if (heldBy == null || owner != heldBy) return;
                if (kind == "hold") { Renew(); return; }
                try {
                    CheckTarget(x,y);
                    MoveOrClick("move",x,y,0,0);
                    if (kind == "drag") Renew();
                } catch { Release(); throw; }
                if (kind == "up") Release();
                return;
            }
            if (kind == "down") {
                if (String.IsNullOrEmpty(owner)) throw new InvalidOperationException();
                CheckTarget(x,y);
                Release();
                if (heldBy != null) throw new InvalidOperationException();
                MoveOrClick("move",x,y,0,0);
                heldBy = owner;
                Renew();
                try { Dispatch(new [] { MouseEvent(2) }); }
                catch { Release(); throw; }
                return;
            }
            MoveOrClick(kind,x,y,button,delta);
        }
    }
    static void MoveOrClick(string kind, double x, double y, int button, int delta) {
        if (kind != "move") CheckTarget(x,y);
        var move = MouseEvent(0x8001);
        move.Fields.Mouse.X = (int)Math.Round(x * 65535);
        move.Fields.Mouse.Y = (int)Math.Round(y * 65535);
        if (kind == "click") {
            uint down = button == 1 ? 2u : button == 2 ? 8u : 32u;
            try { Dispatch(new [] { move, MouseEvent(down), MouseEvent(down * 2) }); }
            catch { SendInput(1, new [] { MouseEvent(down * 2) }, Marshal.SizeOf<Input>()); throw; }
        } else if (kind == "scroll") {
            Dispatch(new [] { move, MouseEvent(0x800, delta) });
        } else {
            Dispatch(new [] { move });
        }
    }
}
'@

$jpegCodec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -EQ 'image/jpeg'
$capture = $null
function Export-DesktopFrame($profile, $reset) {
    $width,$height = [PanelDesktop]::Size()
    if ($width -lt 1 -or $height -lt 1) { throw 'Не удалось определить основной экран сервера.' }
    $limit = if ($profile -eq 'economy') { 768 } else { 1280 }
    $scale = [Math]::Min(1.0, [Math]::Min($limit / $width,1080 / $height))
    $scaledWidth = [int]($width * $scale)
    $scaledHeight = [int]($height * $scale)
    $key = "$width/$height/$profile"
    if ($capture.Key -ne $key) {
        if ($capture) { foreach ($resource in $capture.Resources) { $resource.Dispose() } }
        $source = [Drawing.Bitmap]::new($width,$height,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $scaled = [Drawing.Bitmap]::new($scaledWidth,$scaledHeight,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $grab = [Drawing.Graphics]::FromImage($source)
        $draw = [Drawing.Graphics]::FromImage($scaled)
        $draw.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::Bilinear
        $stream = [IO.MemoryStream]::new()
        $options = [Drawing.Imaging.EncoderParameters]::new(1)
        $quality = if ($profile -eq 'economy') { 46L } else { 67L }
        $options.Param[0] = [Drawing.Imaging.EncoderParameter]::new([Drawing.Imaging.Encoder]::Quality,$quality)
        $script:capture = @{ Key=$key; Source=$source; Scaled=$scaled; Grab=$grab; Draw=$draw
            Stream=$stream; Options=$options; Resources=@($draw,$grab,$scaled,$source,$stream,$options)
            Previous=$null; Current=$null }
    }
    $capture.Grab.CopyFromScreen(0,0,0,0,$capture.Source.Size)
    $capture.Draw.DrawImage($capture.Source,0,0,$scaledWidth,$scaledHeight)
    $rect = [Drawing.Rectangle]::new(0,0,$scaledWidth,$scaledHeight)
    $bits = $capture.Scaled.LockBits($rect,[Drawing.Imaging.ImageLockMode]::ReadOnly,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $bytes = $bits.Stride * $scaledHeight
        $full = $reset -or $null -eq $capture.Previous
        if ($null -eq $capture.Previous) {
            $capture.Previous = [byte[]]::new($bytes)
            $capture.Current = [byte[]]::new($bytes)
        }
        $changed = [PanelDesktop]::Changed($bits.Scan0,$bits.Stride,$scaledWidth,$scaledHeight,$capture.Previous,$capture.Current)
        $swap = $capture.Previous
        $capture.Previous = $capture.Current
        $capture.Current = $swap
    } finally { $capture.Scaled.UnlockBits($bits) }
    if (!$full -and $null -eq $changed) { return }
    if (!$full) { $rect = [Drawing.Rectangle]::new($changed[0],$changed[1],$changed[2],$changed[3]) }
    $capture.Stream.SetLength(0)
    $part = if ($full) { $capture.Scaled } else { $capture.Scaled.Clone($rect,[Drawing.Imaging.PixelFormat]::Format24bppRgb) }
    try { $part.Save($capture.Stream,$jpegCodec,$capture.Options) }
    finally { if (!$full) { $part.Dispose() } }
    @{width=$scaledWidth; height=$scaledHeight; x=$rect.X; y=$rect.Y; w=$rect.Width; h=$rect.Height
        image=[Convert]::ToBase64String($capture.Stream.GetBuffer(),0,[int]$capture.Stream.Length)}
}

while ($null -ne ($line = [Console]::ReadLine())) {
    try {
        $message = ConvertFrom-Json -InputObject $line -AsHashtable
        if (-not [PanelDesktop]::Active()) { throw 'Разблокируй текущий сеанс Windows на сервере. Защищённые рабочие столы недоступны.' }
        switch -CaseSensitive ($message.action) {
            active { $response = @{ok=$true} }
            frame { $response = @{ ok = $true; patch = Export-DesktopFrame $message.profile $message.reset; cursor = [PanelDesktop]::Cursor() } }
            input {
                foreach ($event in $message.events) {
                    if ($event.kind -eq 'key') {
                        [PanelDesktop]::Key($event.key, [int[]]@($event.mods | Select-Object -Unique))
                    } else {
                        [PanelDesktop]::Mouse($event.kind, $event.x, $event.y, [int]$event.button, [int]$event.delta, [string]$message.owner)
                    }
                }
                $response = @{ ok = $true }
            }
            default { throw 'Неизвестная команда рабочего стола.' }
        }
    } catch { $response = @{ ok = $false; error = $_.Exception.GetBaseException().Message } }
    [Console]::WriteLine((ConvertTo-Json $response -Compress))
}
