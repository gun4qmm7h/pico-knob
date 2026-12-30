# Sends the Spotify song, time, cover art and volume to the Pico screen.
# Changes Spotify's volume when the Pico asks. screens.ps1 adds the printer, CS2, Discord and Claude screens.
# Run in Windows PowerShell 5.1. -Once prints one reading, saves art-preview.png to %TEMP% and exits.
param([switch]$Once)

Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Text;
public static class Art {
    // The PC plans the drawing, because the wire to the screen is the slow part (about 1.5 ms for each box).
    // 1. Reduce the cover to "colors" colours that suit it.
    public static void Reduce(Bitmap b, int colors) {
        int w = b.Width, h = b.Height;
        var p = new int[w * h][];
        for (int i = 0; i < p.Length; i++) { Color c = b.GetPixel(i % w, i / w); p[i] = new[] { (int)c.R, c.G, c.B }; }
        var centers = new List<double[]> { new double[] { p[0][0], p[0][1], p[0][2] } };
        var near = new double[p.Length];
        for (int i = 0; i < p.Length; i++) near[i] = Distance(p[i], centers[0]);
        while (centers.Count < colors) {  // start from colours far from each other, so rare ones survive
            int far = 0;
            for (int i = 1; i < p.Length; i++) if (near[i] > near[far]) far = i;
            var added = new double[] { p[far][0], p[far][1], p[far][2] };
            centers.Add(added);
            for (int i = 0; i < p.Length; i++) near[i] = Math.Min(near[i], Distance(p[i], added));
        }
        var best = new int[p.Length];
        for (int pass = 0; pass < 8; pass++) {  // k-means
            var sum = new double[colors, 4];
            for (int i = 0; i < p.Length; i++) {
                int k = 0; double d = double.MaxValue;
                for (int j = 0; j < colors; j++) { double e = Distance(p[i], centers[j]); if (e < d) { d = e; k = j; } }
                best[i] = k;
                for (int n = 0; n < 3; n++) sum[k, n] += p[i][n];
                sum[k, 3]++;
            }
            for (int j = 0; j < colors; j++)
                if (sum[j, 3] > 0) centers[j] = new[] { sum[j, 0] / sum[j, 3], sum[j, 1] / sum[j, 3], sum[j, 2] / sum[j, 3] };
        }
        for (int i = 0; i < p.Length; i++) {
            var c = centers[best[i]];
            b.SetPixel(i % w, i / w, Color.FromArgb((int)c[0], (int)c[1], (int)c[2]));
        }
    }
    static double Distance(int[] a, double[] b) {
        double r = a[0] - b[0], g = a[1] - b[1], bl = a[2] - b[2];
        return 2 * r * r + 4 * g * g + 3 * bl * bl;
    }
    // 2. Cover the picture with boxes "x0 y0 x1 y1 colour" (hex), one band at a time from the top.
    // Within a band the commonest colour goes first, and its boxes may also cover pixels that are painted later.
    public static string[] Boxes(Bitmap b, int band, int scale) {
        int w = b.Width, h = b.Height;
        var color = new int[w, h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) { Color c = b.GetPixel(x, y); color[x, y] = ((c.R >> 3) << 11) | ((c.G >> 2) << 5) | (c.B >> 3); }
        var boxes = new List<string>();
        for (int top = 0; top < h; top += band) {
            int bottom = Math.Min(h, top + band) - 1;
            var count = new Dictionary<int, int>();
            for (int y = top; y <= bottom; y++)
                for (int x = 0; x < w; x++) { int n; count.TryGetValue(color[x, y], out n); count[color[x, y]] = n + 1; }
            var order = new List<int>(count.Keys);
            order.Sort((m, n) => count[n] != count[m] ? count[n] - count[m] : m - n);
            var rank = new Dictionary<int, int>();
            for (int i = 0; i < order.Count; i++) rank[order[i]] = i;
            var done = new bool[w, h];
            for (int i = 0; i < order.Count; i++)
                for (int y = top; y <= bottom; y++)
                    for (int x = 0; x < w; x++) {
                        if (done[x, y] || rank[color[x, y]] != i) continue;
                        int x1 = x;
                        while (x1 < w - 1 && rank[color[x1 + 1, y]] >= i) x1++;
                        while (rank[color[x1, y]] != i) x1--;
                        int y1 = y;
                        while (y1 < bottom) {
                            bool fits = true, useful = false;
                            for (int u = x; u <= x1 && fits; u++) {
                                int r = rank[color[u, y1 + 1]];
                                fits = r >= i;
                                useful |= r == i && !done[u, y1 + 1];
                            }
                            if (!fits || !useful) break;
                            y1++;
                        }
                        for (int v = y; v <= y1; v++)
                            for (int u = x; u <= x1; u++)
                                if (rank[color[u, v]] == i) done[u, v] = true;
                        boxes.Add(string.Format("{0:X2}{1:X2}{2:X2}{3:X2}{4:X4}", x * scale, y * scale, x1 * scale + scale - 1, y1 * scale + scale - 1, order[i]));
                    }
        }
        return boxes.ToArray();
    }
    // Background "top<TAB>bottom": 40% to 5% of the cover's strongest colour, at full scale 150.
    public static string Ends(Bitmap b) {
        double r = 0, g = 0, bl = 0, total = 0;
        for (int y = 0; y < b.Height; y++)
            for (int x = 0; x < b.Width; x++) {
                Color c = b.GetPixel(x, y);
                double weight = Math.Max(c.R, Math.Max(c.G, c.B)) - Math.Min(c.R, Math.Min(c.G, c.B)) + 1;
                weight *= weight;  // saturated pixels win over grey ones
                r += c.R * weight; g += c.G * weight; bl += c.B * weight; total += weight;
            }
        r /= total; g /= total; bl /= total;
        double k = 150 / Math.Max(1, Math.Max(r, Math.Max(g, bl)));  // bright enough to see, dark enough for white text
        return Hex((int)(r * k * 0.40), (int)(g * k * 0.40), (int)(bl * k * 0.40), 0xFFFF) + "\t" + Hex((int)(r * k * 0.05), (int)(g * k * 0.05), (int)(bl * k * 0.05), 0xFFFF);
    }
    static string Hex(int r, int g, int b, int mask) { return ((((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)) & mask).ToString("X4"); }
}
'@

# Volume goes through the Spicetify extension pico-volume.js, so Spotify's window never moves.
# The extension connects here. It answers "?" with the volume (0-100). Sending it a number sets the volume.
$none = [Threading.CancellationToken]::None
$incoming = New-Object 'ArraySegment[byte]' -ArgumentList @(, (New-Object byte[] 16))
$listener = $null; $socket = $null; $volume = -1; $asked = [DateTime]::MinValue
function Update-Volume {
    if ($script:accept.IsCompleted) {
        $done = $script:accept
        $script:accept = $listener.GetContextAsync()  # first, so a failed connection fails only once
        $context = $done.Result
        # Only Spotify itself may connect, not a web page.
        if ($context.Request.IsWebSocketRequest -and $context.Request.Headers['Origin'] -eq 'https://xpui.app.spotify.com') {
            $script:socket = $context.AcceptWebSocketAsync([NullString]::Value).Result.WebSocket
            $script:receive = $script:socket.ReceiveAsync($incoming, $none)
            Write-Host "volume extension connected"
        } elseif (-not (Receive-Post $context)) {
            Write-Host "refused a connection from: $($context.Request.Headers['Origin'])"
            $context.Response.StatusCode = 403; $context.Response.Close()
        }
    }
    while ($script:socket -and $script:receive.IsCompleted) {
        if ($script:receive.IsFaulted -or $script:receive.IsCanceled -or $script:receive.Result.MessageType -eq 'Close') {
            $script:socket.Dispose(); $script:socket = $null; $script:volume = -1
        } else {
            $text = [Text.Encoding]::ASCII.GetString($incoming.Array, 0, $script:receive.Result.Count)
            if ($text -match '^\d{1,3}$') { $script:volume = [math]::Min(100, [int]$text) }
            $script:receive = $script:socket.ReceiveAsync($incoming, $none)
        }
    }
    if (([DateTime]::Now - $asked).TotalSeconds -ge 0.5) { $script:asked = [DateTime]::Now; Send-Spotify '?' }
}
function Send-Spotify([string]$text) {
    if (-not $socket) { return }
    $bytes = [Text.Encoding]::ASCII.GetBytes($text)
    try {
        if (-not $socket.SendAsync((New-Object 'ArraySegment[byte]' -ArgumentList @(, $bytes)), 'Text', $true, $none).Wait(2000)) { throw 'Spotify did not take the volume.' }
    } catch {  # Spotify closed or restarted: the extension connects again
        $socket.Dispose(); $script:socket = $null; $script:volume = -1
    }
}

$mgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$propType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$streamType = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
$inputType = [Windows.Storage.Streams.IInputStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
# Called through reflection: PowerShell 5.1 cannot cast the WinRT stream itself.
$asStream = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [type[]]@($inputType))
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Wait-Op($op, $type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); if (-not $t.Wait(5000)) { throw 'Windows media controls did not answer in 5 s.' }; $t.Result }

# The screen font is ASCII only: drop accents and characters with no ASCII letter, such as Japanese,
# then the brackets that are left empty.
function ConvertTo-Ascii([string]$s) {
    $s = $s -replace '[\u2018\u2019]', "'" -replace '[\u201C\u201D]', '"' -replace '[\u2013\u2014]', '-' -replace '\u2026', '...'
    $s = $s.Normalize('FormKD') -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', ''
    ($s -replace '\(\W*\)|\[\W*\]', '' -replace '\s{2,}', ' ').Trim(' -')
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
# The fetch runs in the background, so a slow network never holds up the title or the buttons.
Add-Type -AssemblyName System.Net.Http
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromSeconds(5)
$null = $http.DefaultRequestHeaders.UserAgent.TryParseAdd('pico-knob')
$lyricTask = $null; $lyricUrls = @(); $lyricSince = [DateTime]::Now

function Start-Lyrics([string]$title, [string]$artist, [int]$length) {
    $query = "track_name=$([uri]::EscapeDataString($title))&artist_name=$([uri]::EscapeDataString($artist))"
    $script:lyrics = @(); $script:lyricTask = $null
    $script:lyricUrls = @("https://lrclib.net/api/get?$query&duration=$length", "https://lrclib.net/api/search?$query")
    $script:lyricSince = [DateTime]::Now
}

function Update-Lyrics {
    if ($script:lyricTask) {
        if (-not $script:lyricTask.IsCompleted) { return }
        if ($script:lyricTask.Status -eq 'RanToCompletion') {
            try {
                $found = [Text.Encoding]::UTF8.GetString($script:lyricTask.Result) | ConvertFrom-Json
                $hit = @($found | ForEach-Object { $_ } | Where-Object syncedLyrics)[0]
                if ($hit) { $script:lyrics = @(ConvertFrom-Lrc $hit.syncedLyrics); $script:lyricUrls = @() }
            } catch { }  # no lyrics: the screen line stays empty
        }
        $script:lyricTask = $null
    }
    # Wait a moment first: skipped songs need no lyrics.
    if ($script:lyricUrls.Count -and ([DateTime]::Now - $script:lyricSince).TotalSeconds -ge 0.8) {
        $script:lyricTask = $script:http.GetByteArrayAsync($script:lyricUrls[0])
        $script:lyricUrls = @($script:lyricUrls | Select-Object -Skip 1)
    }
}

$mgr = $null
function Get-SpotifySession {
    if (-not $script:mgr) { $script:mgr = Wait-Op ($mgrType::RequestAsync()) $mgrType }
    $script:mgr.GetSessions() | Where-Object SourceAppUserModelId -like '*Spotify*' | Select-Object -First 1
}

# The knob buttons control Spotify only, even when YouTube or another player is active.
function Invoke-Spotify([string]$command) {
    $s = Get-SpotifySession
    if (-not $s) { return }
    $op = switch ($command) { 'prev' { $s.TrySkipPreviousAsync() } 'play' { $s.TryTogglePlayPauseAsync() } 'next' { $s.TrySkipNextAsync() } }
    $null = Wait-Op $op ([bool])
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$lyricKey = $null; $lyrics = @()

# "S title artist playing position length volume lyric synced" (tab separated, seconds), or "X" when Spotify is closed.
function Get-State {
    $s = Get-SpotifySession
    if (-not $s) { return @{ Line = 'X'; Key = ''; Playing = 0; Lyric = '' } }
    $p = Wait-Op ($s.TryGetMediaPropertiesAsync()) $propType
    $time = $s.GetTimelineProperties()
    $playing = [int]($s.GetPlaybackInfo().PlaybackStatus -eq 'Playing')
    $pos = $time.Position.TotalSeconds
    # Windows updates the position only now and then: add the time since the last update.
    if ($playing) { $pos += ([DateTimeOffset]::Now - $time.LastUpdatedTime).TotalSeconds }
    $length = $time.EndTime.TotalSeconds
    $pos = [math]::Max(0, [math]::Min($pos, $length))
    $title = ConvertTo-Ascii $p.Title
    if (-not $title) { $title = 'Unknown title' }
    $artist = ConvertTo-Ascii $p.Artist
    # The key uses the real names: two different songs can look the same in ASCII.
    $key = "$($p.Title)`t$($p.Artist)"
    if ($key -ne $script:lyricKey) {
        $script:lyricKey = $key
        Start-Lyrics $p.Title $p.Artist ([int]$length)
    }
    Update-Lyrics
    $lyric = Get-LyricLine $script:lyrics $pos
    $synced = [int][bool]($script:lyricTask -or $script:lyricUrls.Count -or ($script:lyrics | Where-Object Text))  # still loading counts
    @{ Line = "S`t$title`t$artist`t$playing`t$([int][math]::Floor($pos))`t$([int]$length)`t$volume`t$lyric`t$synced"; Key = $key; Props = $p
       Playing = $playing; Pos = $pos; Read = [DateTime]::Now; Lyric = $lyric }
}

# The cover as screen lines: "G top bottom hasArt", then "R <boxes>" with 40 boxes in each.
# A blocky 40x40 preview comes first, then the sharp 160x160 boxes paint over it.
# Without art: a flat background and no boxes.
function Get-Art($props, [string]$preview) {
    if (-not ($props -and $props.Thumbnail)) { return @{ Head = "G`t0841`t0841`t0"; Chunks = @() } }
    $stream = Wait-Op ($props.Thumbnail.OpenReadAsync()) $streamType
    $net = $asStream.Invoke($null, @($stream))
    $image = [System.Drawing.Image]::FromStream($net)
    $bmp = New-Object System.Drawing.Bitmap 160, 160
    $canvas = [System.Drawing.Graphics]::FromImage($bmp)
    $canvas.InterpolationMode = 'HighQualityBicubic'
    $canvas.DrawImage($image, 0, 0, 160, 160)
    $canvas.Dispose()
    $small = New-Object System.Drawing.Bitmap 40, 40
    $canvas = [System.Drawing.Graphics]::FromImage($small)
    $canvas.InterpolationMode = 'HighQualityBicubic'
    $canvas.DrawImage($image, 0, 0, 40, 40)
    $canvas.Dispose(); $image.Dispose(); $net.Dispose()
    [Art]::Reduce($small, 32)
    $preview4 = [Art]::Boxes($small, 40, 4)
    $small.Dispose()
    $ends = [Art]::Ends($bmp)
    [Art]::Reduce($bmp, 32)
    if ($preview) { $bmp.Save($preview) }
    $boxes = [string[]]($preview4 + [Art]::Boxes($bmp, 4, 1))
    $bmp.Dispose()
    $chunks = @(for ($i = 0; $i -lt $boxes.Count; $i += 40) { "R`t" + [string]::Join('', $boxes, $i, [math]::Min(40, $boxes.Count - $i)) })
    @{ Head = "G`t$ends`t1"; Chunks = $chunks }
}

function Send-Chunks($port, $chunks) {
    $queue.Clear()
    foreach ($l in $chunks) { $queue.Enqueue($l) }
    foreach ($i in 1..3) { if ($queue.Count) { $port.Write($queue.Dequeue() + "`n") } }
    $script:sent = [DateTime]::Now
}
# Sends the colours and the song line, then three chunks of boxes. Each "next" from the Pico asks for one more.
function Send-Art($port, $art, [string]$line) {
    foreach ($l in $art.Head, $line) { $port.Write($l + "`n") }
    Send-Chunks $port $art.Chunks
    $script:artStart = [DateTime]::Now; $script:artBoxes = [int](($art.Chunks -join '').Length / 12)
}

if ($Once) {
    do { Start-Sleep -Milliseconds 100; $state = Get-State } while ($lyricTask -or $lyricUrls.Count)
    $state.Line -replace '\t[^\t]*$', ''  # not the lyric itself
    "lyric lines: $($lyrics.Count)"
    $art = Get-Art $state.Props "$env:TEMP\art-preview.png"
    "background: $($art.Head)"
    "chunks: $($art.Chunks.Count), boxes: $(($art.Chunks | ForEach-Object { ($_.Length - 2) / 12 } | Measure-Object -Sum).Sum)"
    @($art.Head) + $art.Chunks | Set-Content "$env:TEMP\art-lines.txt"
    return
}

$port = $null
$songTitle = ''
. "$PSScriptRoot\screens.ps1"
$rx = ''
$queue = New-Object System.Collections.Generic.Queue[string]
$next = Get-Date
$restarted = [DateTime]::MinValue
$fastUntil = Get-Date
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add('http://localhost:8766/')
try { $listener.Start() } catch { Write-Warning 'spotify.ps1 is already running.'; exit 1 }
$accept = $listener.GetContextAsync()
while ($true) {
    try {
        if (-not $port) {
            # The device search is slow, so skip it while Windows has no serial port.
            if (-not [System.IO.Ports.SerialPort]::GetPortNames()) { Start-Sleep 1; continue }
            # 239A is the USB ID of CircuitPython.
            $dev = Get-CimInstance Win32_PnPEntity -Filter "PNPDeviceID LIKE '%VID_239A%' AND Name LIKE '%(COM%'" | Select-Object -First 1
            if (-not $dev) { Start-Sleep 5; continue }
            $port = New-Object System.IO.Ports.SerialPort ([regex]::Match($dev.Name, 'COM\d+').Value), 115200
            $port.DtrEnable = $true
            $port.WriteTimeout = 20000  # the Pico reads slowly while it draws
            $port.Open()
            $port.Write("`n")  # end a line that an earlier copy of this script left half-sent
            $sentKey = $null; $sentHead = $null
            $rx = ''
        }
        # The Pico prints "vol <0-100>" for the knob, "next" after a sharp art row, and "hello" when its code starts.
        try { Update-Volume } catch {
            Write-Warning "volume: $($_.Exception.Message)"
            if ($socket) { $socket.Dispose() }; $socket = $null; $volume = -1  # the extension connects again
        }
        $lines = ($rx + $port.ReadExisting()) -split "`n"
        $rx = $lines[-1]
        # code.py restarts itself. If the Pico still stops at its Python prompt, Ctrl-D starts it again.
        if ("$lines" -match '>>>' -and ([DateTime]::Now - $restarted).TotalSeconds -gt 5) {
            Write-Warning 'The Pico program had stopped. Restarting it.'
            $port.Write([string][char]4); $restarted = [DateTime]::Now; $rx = ''
            continue
        }
        $level = -1
        # The last part is not complete yet. It stays in $rx, or a command could run twice.
        foreach ($l in $lines | Select-Object -SkipLast 1) {
            if ($l -match 'hello') { $sentKey = $null; $sentHead = $null }
            if ($l -match '^list\s*$') { $listUntil = [DateTime]::Now.AddSeconds(15); $next = Get-Date }
            if ($l -match '^btn (\S+) ?(.*?)\s*$') { try { Invoke-Button $Matches[1] $Matches[2] } catch { Write-Warning $_.Exception.Message; $mgr = $null }; $next = Get-Date }
            if ($l -match '^cmd (prev|play|next)\s*$') { try { Invoke-Spotify $Matches[1] } catch { Write-Warning $_.Exception.Message; $mgr = $null }; $next = (Get-Date).AddMilliseconds(100); $fastUntil = (Get-Date).AddSeconds(2) }
            if ($l -match '^next\s*$' -and $queue.Count) { $port.Write($queue.Dequeue() + "`n"); $sent = [DateTime]::Now
                if (-not $queue.Count -and $sentView -eq 'SPOTIFY') { "cover: about $artBoxes boxes in $([math]::Round(($sent - $artStart).TotalSeconds, 1)) s" } }
            if ($l -match '^vol (\d+)\s*$') { $level = [int]$Matches[1] }
        }
        if ($level -ge 0) { Send-Spotify $level; if ($socket) { $volume = $level } }
        # A lost "next" must not stop the cover.
        if ($queue.Count -and ([DateTime]::Now - $sent).TotalSeconds -gt 2) {
            $port.Write($queue.Dequeue() + "`n")
            $sent = [DateTime]::Now
        }
        try { Update-Printer } catch { Write-Warning $_.Exception.Message }
        # Send at once when the next lyric line is due.
        if ($state.Playing -and (Get-LyricLine $lyrics ($state.Pos + ((Get-Date) - $state.Read).TotalSeconds)) -ne $state.Lyric) { $next = Get-Date }
        if ((Get-Date) -lt $next) { Start-Sleep -Milliseconds 30; continue }
        try { $state = Get-State } catch {  # not a serial fault: keep the port, ask Windows again
            Write-Warning $_.Exception.Message
            $mgr = $null; $state = $null
        }
        if ($state.Props) { $songTitle = $state.Props.Title } elseif ($state) { $songTitle = '' }
        $viewName = Select-View
        if ($viewName -ne 'SPOTIFY') {
            Send-View $port (Get-View $viewName)
            $sentView = $viewName; $sentKey = $null
            $next = (Get-Date).AddMilliseconds(250)
            continue
        }
        if ($sentView -ne 'SPOTIFY') { $sentView = 'SPOTIFY'; $sentHead = $null; $queue.Clear() }
        if (-not $state) { $next = (Get-Date).AddSeconds(1); continue }
        if ($state.Line -eq 'X') {
            $port.Write("X`n")
            $sentKey = $null; $late = $false; $queue.Clear()
        } elseif ($state.Key -ne $sentKey) {
            $sentKey = $state.Key
            $changed = Get-Date
            $late = $true
            $art = try { Get-Art $state.Props } catch { Get-Art $null }  # a skipped song can lose its cover
            Send-Art $port $art $state.Line
        } elseif ($late -and ((Get-Date) - $changed).TotalSeconds -gt 2) {
            # Spotify can publish the new cover after the new title.
            $late = $false
            $newer = try { Get-Art $state.Props } catch { $art }
            if (($newer.Chunks -join '') -ne ($art.Chunks -join '')) { $art = $newer; Send-Art $port $art $state.Line }
            else { $port.Write($state.Line + "`n") }
        } else {
            $port.Write($state.Line + "`n")
        }
    } catch {
        Write-Warning $_.Exception.Message
        if ($port) { try { $port.Dispose() } catch { }; $port = $null }  # Dispose fails when the Pico is unplugged
    }
    # Poll fast after a button, to catch the new song soon.
    $next = (Get-Date).AddMilliseconds($(if ((Get-Date) -lt $fastUntil) { 100 } else { 500 }))
}
