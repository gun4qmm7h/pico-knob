# Sends the Spotify song, time, cover art and volume to the Pico screen.
# Changes Spotify's volume when the Pico asks.
# Run in Windows PowerShell 5.1. -Once prints one reading, saves art-preview.png to %TEMP% and exits.
param([switch]$Once)

Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
[Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ISimpleAudioVolume {
    int SetMasterVolume(float level, ref Guid context);
    int GetMasterVolume(out float level);
}
[Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionControl2 {
    int a(); int b(); int c(); int d(); int e(); int f(); int g(); int h(); int i(); int j(); int k();  // unused vtable slots
    [PreserveSig] int GetProcessId(out uint pid);
}
[Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionEnumerator {
    int GetCount(out int count);
    int GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
}
[Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionManager2 {
    int a(); int b();  // unused vtable slots
    int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
}
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
}
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    int a();
    int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
}
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }
public static class SpotifyVolume {
    // Changes Spotify's slider in the Windows volume mixer by "step" percent.
    // Returns the new percent, or -1 when Spotify has no audio session on the default device.
    public static int Add(int step) {
        IMMDevice device;
        ((IMMDeviceEnumerator)new MMDeviceEnumerator()).GetDefaultAudioEndpoint(0, 1, out device);
        Guid iid = typeof(IAudioSessionManager2).GUID;
        object o;
        device.Activate(ref iid, 23, IntPtr.Zero, out o);
        IAudioSessionEnumerator sessions;
        ((IAudioSessionManager2)o).GetSessionEnumerator(out sessions);
        int count, result = -1;
        sessions.GetCount(out count);
        for (int i = 0; i < count; i++) {
            object session;
            sessions.GetSession(i, out session);
            uint pid;
            ((IAudioSessionControl2)session).GetProcessId(out pid);
            try { if (Process.GetProcessById((int)pid).ProcessName != "Spotify") continue; }
            catch (ArgumentException) { continue; }  // the process ended
            ISimpleAudioVolume volume = (ISimpleAudioVolume)session;
            float level;
            volume.GetMasterVolume(out level);
            if (step != 0) {
                level = Math.Max(0f, Math.Min(1f, level + step / 100f));
                Guid context = Guid.Empty;
                volume.SetMasterVolume(level, ref context);
            }
            result = (int)Math.Round(level * 100);
        }
        return result;
    }
}
'@

$mgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$propType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$streamType = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
$inputType = [Windows.Storage.Streams.IInputStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
# Called through reflection: PowerShell 5.1 cannot cast the WinRT stream itself.
$asStream = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [type[]]@($inputType))
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Wait-Op($op, $type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); $t.Wait(); $t.Result }

# The screen font is ASCII only: drop accents, replace the rest with "?".
function ConvertTo-Ascii([string]$s) {
    $s = $s -replace '[\u2018\u2019]', "'" -replace '[\u201C\u201D]', '"' -replace '[\u2013\u2014]', '-' -replace '\u2026', '...'
    $s.Normalize('FormD') -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', '?'
}

# LRC text "[mm:ss.xx] words" to a list of times and lines.
function ConvertFrom-Lrc([string]$lrc) {
    foreach ($row in $lrc -split "`n") {
        if ($row -match '^\[(\d+):(\d+(?:\.\d+)?)\](.*)$') {
            [pscustomobject]@{ At = 60 * [int]$Matches[1] + [double]::Parse($Matches[2], [cultureinfo]::InvariantCulture); Text = (ConvertTo-Ascii $Matches[3].Trim()) }
        }
    }
}
function Get-LyricLine($lyrics, [double]$pos) {
    $text = ''
    foreach ($l in $lyrics) { if ($l.At -gt $pos) { break }; $text = $l.Text }
    $text
}

# Synced lyrics from lrclib.net. It gets the title, artist and length only.
# shortcut: blocks the loop for up to 10 s on a slow network, move to a job if the knob lags.
function Get-Lyrics([string]$title, [string]$artist, [int]$length) {
    $query = "track_name=$([uri]::EscapeDataString($title))&artist_name=$([uri]::EscapeDataString($artist))"
    foreach ($url in "https://lrclib.net/api/get?$query&duration=$length", "https://lrclib.net/api/search?$query") {
        try {
            $r = Invoke-WebRequest $url -UseBasicParsing -UserAgent 'pico-knob' -TimeoutSec 5
            $found = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
            $hit = @($found | ForEach-Object { $_ } | Where-Object syncedLyrics)[0]
            if ($hit) { return ConvertFrom-Lrc $hit.syncedLyrics }
        } catch { }  # no lyrics: the screen line stays empty
    }
}

$mgr = Wait-Op ($mgrType::RequestAsync()) $mgrType
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$lyricKey = $null; $lyrics = @()

# "S title artist playing position length volume lyric" (tab separated, seconds)
function Get-State {
    $s = $mgr.GetSessions() | Where-Object SourceAppUserModelId -like '*Spotify*' | Select-Object -First 1
    $vol = [SpotifyVolume]::Add(0)
    if (-not $s) { return @{ Line = "S`tSpotify closed`t`t0`t0`t0`t$vol`t"; Key = ''; Playing = 0; Lyric = '' } }
    $p = Wait-Op ($s.TryGetMediaPropertiesAsync()) $propType
    $time = $s.GetTimelineProperties()
    $playing = [int]($s.GetPlaybackInfo().PlaybackStatus -eq 'Playing')
    $pos = $time.Position.TotalSeconds
    # Windows updates the position only now and then: add the time since the last update.
    if ($playing) { $pos += ([DateTimeOffset]::Now - $time.LastUpdatedTime).TotalSeconds }
    $length = $time.EndTime.TotalSeconds
    $pos = [math]::Max(0, [math]::Min($pos, $length))
    $title = ConvertTo-Ascii $p.Title
    $artist = ConvertTo-Ascii $p.Artist
    if ("$title`t$artist" -ne $script:lyricKey) {
        $script:lyricKey = "$title`t$artist"
        $script:lyrics = @(Get-Lyrics $p.Title $p.Artist ([int]$length))
    }
    $lyric = Get-LyricLine $script:lyrics $pos
    @{ Line = "S`t$title`t$artist`t$playing`t$([int][math]::Floor($pos))`t$([int]$length)`t$vol`t$lyric"; Key = "$title`t$artist"; Props = $p
       Playing = $playing; Pos = $pos; Read = [DateTime]::Now; Lyric = $lyric }
}

# "G top bottom" (background colours), then 40 lines "C row <40 RGB565 pixels in hex>".
# Grey when there is no art.
function Get-Art($props, [string]$preview) {
    $bmp = $null
    if ($props -and $props.Thumbnail) {
        $stream = Wait-Op ($props.Thumbnail.OpenReadAsync()) $streamType
        $net = $asStream.Invoke($null, @($stream))
        $image = [System.Drawing.Image]::FromStream($net)
        $bmp = New-Object System.Drawing.Bitmap $image, 40, 40
        $image.Dispose(); $net.Dispose()
        if ($preview) { $bmp.Save($preview) }
    }
    # Average the top and bottom half, darkened so white text stays readable.
    $ends = foreach ($half in 0, 20) {
        $r = $g = $b = 49
        if ($bmp) {
            $r = $g = $b = 0
            foreach ($y in $half..($half + 19)) { foreach ($x in 0..39) { $c = $bmp.GetPixel($x, $y); $r += $c.R; $g += $c.G; $b += $c.B } }
            $r = [int][math]::Floor($r / 800 * 0.55); $g = [int][math]::Floor($g / 800 * 0.55); $b = [int][math]::Floor($b / 800 * 0.55)
        }
        '{0:X4}' -f ((($r -shr 3) -shl 11) -bor (($g -shr 2) -shl 5) -bor ($b -shr 3))
    }
    "G`t$($ends[0])`t$($ends[1])"
    foreach ($y in 0..39) {
        $hex = foreach ($x in 0..39) {
            $v = 0x3186
            if ($bmp) {
                $c = $bmp.GetPixel($x, $y)
                # Keep 4 bits per colour: longer runs of one colour draw faster.
                $v = ((($c.R -shr 3) -shl 11) -bor (($c.G -shr 2) -shl 5) -bor ($c.B -shr 3)) -band 0xF79E
            }
            '{0:X4}' -f $v
        }
        "C`t$y`t$(-join $hex)"
    }
    if ($bmp) { $bmp.Dispose() }
}

if ($Once) {
    $state = Get-State
    $state.Line -replace '\t[^\t]*$', ''  # not the lyric itself
    "lyric lines: $($lyrics.Count)"
    $art = @(Get-Art $state.Props "$env:TEMP\art-preview.png")
    "background: $($art[0])"
    "art rows: $($art.Count - 1), row length: $($art[1].Length)"
    return
}

$port = $null
$rx = ''
$next = Get-Date
while ($true) {
    try {
        if (-not $port) {
            # 239A is the USB ID of CircuitPython.
            $dev = Get-CimInstance Win32_PnPEntity -Filter "PNPDeviceID LIKE '%VID_239A%' AND Name LIKE '%(COM%'" | Select-Object -First 1
            if (-not $dev) { Start-Sleep 3; continue }
            $port = New-Object System.IO.Ports.SerialPort ([regex]::Match($dev.Name, 'COM\d+').Value), 115200
            $port.DtrEnable = $true
            $port.WriteTimeout = 5000
            $port.Open()
            $sentKey = $null
            $rx = ''
        }
        # The Pico prints "vol <steps>" for the knob, and "hello" when its code starts.
        $lines = ($rx + $port.ReadExisting()) -split "`n"
        $rx = $lines[-1]
        $steps = 0
        foreach ($l in $lines) {
            if ($l -match 'hello') { $sentKey = $null }
            if ($l -match '^vol (-?\d+)\s*$') { $steps += [int]$Matches[1] }
        }
        if ($steps) { $null = [SpotifyVolume]::Add(2 * $steps); $next = Get-Date }
        # Send at once when the next lyric line is due.
        if ($state.Playing -and (Get-LyricLine $lyrics ($state.Pos + ((Get-Date) - $state.Read).TotalSeconds)) -ne $state.Lyric) { $next = Get-Date }
        if ((Get-Date) -lt $next) { Start-Sleep -Milliseconds 30; continue }
        $state = Get-State
        $port.Write($state.Line + "`n")
        if ($state.Key -ne $sentKey) {
            $sentKey = $state.Key
            $changed = Get-Date
            $late = $true
            Get-Art $state.Props | ForEach-Object { $port.Write($_ + "`n") }
        } elseif ($late -and ((Get-Date) - $changed).TotalSeconds -gt 2) {
            # Spotify can publish the new cover after the new title.
            $late = $false
            Get-Art $state.Props | ForEach-Object { $port.Write($_ + "`n") }
        }
    } catch {
        Write-Warning $_.Exception.Message
        if ($port) { $port.Dispose(); $port = $null }
    }
    $next = (Get-Date).AddMilliseconds(500)
}
