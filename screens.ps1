# The other screens of the Pico: printer, CS2, Discord, Claude, alerts and the screen list.
# spotify.ps1 loads this file. A view is @{ Name; Bg; Buttons; Blocks }: the Pico draws what it gets.
$printerUrl = 'http://printer.local'
if (Test-Path "$PSScriptRoot\local.ps1") { . "$PSScriptRoot\local.ps1" }  # your own address, not in Git
$printer = $null; $cs = $null; $csAt = [DateTime]::MinValue; $discord = $null; $callLog = @()
$claude = [ordered]@{}  # session id -> @{ Name; State; At }
$choice = 'AUTO'; $listUntil = [DateTime]::MinValue; $listAt = [DateTime]::MinValue; $confirm = $false;
$alerts = New-Object System.Collections.Generic.Queue[hashtable]; $alert = $null; $alertUntil = [DateTime]::MinValue
$printTask = $null; $stopTask = $null; $printAt = [DateTime]::MinValue
$sentHead = $null; $sentBlocks = @{}; $sentView = 'SPOTIFY'

function C([string]$rgb) { $v = [Convert]::ToInt32($rgb, 16); ((($v -shr 8) -band 0xF800) -bor (($v -shr 5) -band 0x7E0) -bor (($v -shr 3) -band 0x1F)).ToString('X4') }
$white = C 'F5F5F5'; $gray = C '9A9A9A'; $line = C '2A2A2A'; $green = C '1DB954'; $red = C 'E0524D'; $amber = C 'E8A33D'; $blue = C '6F8CF0'; $dark = C '0A0A0A'; $violet = C 'A77BF3'
# One color for each app: the list, and the strip at the top of its screen.
$appColor = [ordered]@{ AUTO = $white; SPOTIFY = $green; PRINTER = $amber; CS2 = $blue; DISCORD = $violet; CLAUDE = (C 'D97757') }
$fonts = @{ 8 = 1; 10 = 2; 12 = 3; 14 = 4; 16 = 5; 32 = 9 }
# Text at x, y. $width is the character width: it picks the font. $max cuts long text.
function T([int]$x, [int]$y, [string]$s, [int]$width, [string]$color, [int]$max = 40) {
    if ($s -match '[^\x20-\x7E]') { $s = ConvertTo-Ascii $s }
    if ($s.Length -gt $max) { $s = $s.Substring(0, $max - 2) + '..' }
    "t,$x,$y,$($fonts[$width]),$color,$s"
}
function Box([int]$x0, [int]$y0, [int]$x1, [int]$y1, [string]$color) { "r,$x0,$y0,$x1,$y1,$color" }
function Block([string]$name, [string]$box, [string[]]$items) { "D`t$name`t$box`t" + ($items -join "`t") }
function Row([string[]]$labels) {
    $w = [int][math]::Floor((448 - 8 * ($labels.Count - 1)) / $labels.Count)
    for ($i = 0; $i -lt $labels.Count; $i++) { "$(16 + $i * ($w + 8)),200,$w,56,0,$($labels[$i])" }
}
function Format-Left([double]$s) { $m = [int][math]::Round($s / 60); if ($m -ge 60) { "$([math]::Floor($m / 60))h $($m % 60)m" } else { "${m}m" } }
function Add-Alert([string]$title, [string]$detail, [string]$color) { if ($alerts.Count -lt 5) { $alerts.Enqueue(@{ Title = $title; Detail = $detail; Color = $color }) } }

function Update-Printer {
    if ($stopTask -and $stopTask.IsCompleted) {
        # The printer answers only after the last command, so success means that it stopped.
        if ($stopTask.Status -eq 'RanToCompletion' -and $stopTask.Result.IsSuccessStatusCode) { Add-Alert 'PRINT STOPPED' 'The motors are unlocked' $amber }
        else { Add-Alert 'STOP NOT CONFIRMED' 'Check the printer now' $red }
        $script:stopTask = $null
    }
    if ($printTask -and $printTask.IsCompleted) {
        if ($printTask.Status -eq 'RanToCompletion') {
            try {
                $s = ([Text.Encoding]::UTF8.GetString($printTask.Result) | ConvertFrom-Json).result.status
                $was = if ($printer) { $printer.State }
                $done = [double]$s.display_status.progress; $spent = [double]$s.print_stats.print_duration
                $script:printer = @{
                    State = $s.print_stats.state; File = $s.print_stats.filename -replace '^.*/|\.gcode$', ''; Percent = [int][math]::Floor(100 * $done)
                    Left = $(if ($done -gt 0.03) { $spent / $done - $spent } else { -1 })
                    Nozzle = "$([int]$s.extruder.temperature)/$([int]$s.extruder.target)"; Bed = "$([int]$s.heater_bed.temperature)/$([int]$s.heater_bed.target)" }
                if ($was -in 'printing', 'paused') {
                    if ($printer.State -eq 'complete') { Add-Alert 'PRINT FINISHED' $printer.File $green }
                    if ($printer.State -eq 'error') { Add-Alert 'PRINT FAILED' $printer.File $red }
                }
                if ($was -eq 'printing' -and $printer.State -eq 'paused') { Add-Alert 'PRINT PAUSED' $printer.File $amber }
            } catch { $script:printer = $null }
        } else { $script:printer = $null }  # printer off
        $script:printTask = $null
    }
    if (-not $printTask -and ([DateTime]::Now - $printAt).TotalSeconds -ge 2) {
        $script:printAt = [DateTime]::Now
        $script:printTask = $http.GetByteArrayAsync("${printerUrl}:7125/printer/objects/query?print_stats&display_status&extruder&heater_bed")
    }
}
# Cancel without a park move, then unlock the motors. Moves that the printer already planned still finish.
function Stop-Print {
    $json = New-Object System.Net.Http.StringContent '{"script":"CANCEL_PRINT\nM84"}', ([Text.Encoding]::UTF8), 'application/json'
    $script:stopTask = $http.PostAsync("${printerUrl}:7125/printer/gcode/script", $json)
    $script:printAt = [DateTime]::MinValue
}
function Send-Printer([string]$command) {  # pause or resume
    $null = $http.PostAsync("${printerUrl}:7125/printer/print/$command", (New-Object System.Net.Http.StringContent ''))
    $script:printAt = [DateTime]::MinValue
}

# CS2 and the Claude hooks send JSON here. A browser always sends an Origin, so web pages are refused.
function Receive-Post($context) {
    $request = $context.Request; $path = $request.Url.AbsolutePath
    if ($request.HttpMethod -ne 'POST' -or $request.Headers['Origin'] -or $path -notin '/cs2', '/claude', '/discord') { return $false }
    $reader = New-Object System.IO.StreamReader $request.InputStream, ([Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd(); $reader.Dispose()
    $context.Response.StatusCode = 200; $context.Response.Close()
    try { $data = $body | ConvertFrom-Json } catch { return $true }
    switch ($path) { '/cs2' { Update-Cs $data } '/claude' { Update-Claude $data } '/discord' { Update-Discord $data } }
    $true
}
# CS2 sends "planted" without a time, so the count starts at that message.
# Measured 2026-12-30: ten bombs exploded 38.6 to 40.9 s after it, mostly a delay in CS2. 38 also covers the time to draw.
# No count when this script did not see the plant itself.
$bombAt = $null; $bombLag = 0; $fuse = 38
function Update-Cs($data) {
    # bomb.log shows how exact the count is.
    if ($bombAt -and $data.round.bomb -eq 'exploded') {
        Add-Content "$PSScriptRoot\bomb.log" ('{0:yyyy-MM-dd HH:mm:ss} exploded {1:0.0} s after the plant message, which was {2:0.0} s old' -f [DateTime]::Now, ([DateTime]::Now - $bombAt).TotalSeconds, $bombLag)
    }
    if ($data.round.bomb -ne 'planted') { $script:bombAt = $null }
    elseif ($cs.round -and $cs.round.bomb -ne 'planted' -and ([DateTime]::Now - $csAt).TotalSeconds -lt 15) { $script:bombAt = [DateTime]::Now; $script:bombLag = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000 - $data.provider.timestamp }
    $script:cs = $data; $script:csAt = [DateTime]::Now
}
function Update-Claude($e) {
    $id = "$($e.session_id)"; if (-not $id) { return }
    $old = $claude[$id]
    $name = if ($old) { $old.Name } else { Split-Path "$($e.cwd)" -Leaf }
    if ($e.hook_event_name -eq 'UserPromptSubmit' -and $e.prompt -and $e.prompt -notmatch '^\s*<') { $name = ($e.prompt.Trim() -split "`n")[0] }
    $state = switch ($e.hook_event_name) { 'UserPromptSubmit' { 'WORKING' } 'Stop' { 'DONE' } 'PreToolUse' { 'WAITING' } 'PostToolUse' { 'WORKING' } 'Notification' { 'WAITING' } 'SessionEnd' { '' } }
    if ($e.notification_type -eq 'idle_prompt') { return }  # Claude is done already
    if ($null -eq $state) { return }
    $claude.Remove($id)
    if (-not $state) { return }
    $claude[$id] = @{ Name = $name; State = $state; At = [DateTime]::Now }  # the newest is last
    while ($claude.Count -gt 6) { $claude.RemoveAt(0) }
    if ((Get-Front) -ne 'claude' -and (-not $old -or $old.State -ne $state)) {
        if ($state -eq 'WAITING') { Add-Alert 'CLAUDE WAITS' $name $appColor.CLAUDE }
        if ($state -eq 'DONE') { Add-Alert 'CLAUDE IS DONE' $name $appColor.CLAUDE }
    }
}

# The Vencord plugin (vencord-plugin folder) sends the call: { id, channel, viewers, people: [{ id, name, speaking, serverMute, serverDeaf, selfMute, selfDeaf, live, camera }] }.
# viewers: the names of who watches your screen, or null when you do not share.
function Update-Discord($call) {
    $old = $script:discord
    if ($old -and $old.Channel -and $old.Id -eq $call.id) {  # no news about the people who were there first
        foreach ($p in $call.people) { if ($p.id -notin $old.People.id) { Add-CallNews $p.name 'joined'; Add-Alert 'JOINED YOUR CALL' $p.name $appColor.DISCORD } }
        foreach ($p in $old.People) { if ($p.id -notin $call.people.id) { Add-CallNews $p.name 'left' } }
    } else { $script:callLog = @() }
    $script:discord = @{ Id = $call.id; Channel = "$($call.channel)"; People = @($call.people); Viewers = $call.viewers; At = [DateTime]::Now }
}
function Add-CallNews([string]$name, [string]$what) { $script:callLog = @(@("$((Get-Date).ToString('h:mm tt'))  $name $what") + $callLog | Select-Object -First 2) }
# The plugin repeats itself every 15 s, so an old message means that Discord closed.
function Test-Call { $discord -and $discord.Channel -and ([DateTime]::Now - $discord.At).TotalSeconds -lt 90 }
function Get-People { if (Test-Call) { $discord.People } }

Add-Type -Namespace Pico -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);'
function Get-Front {
    $id = 0; $null = [Pico.Win]::GetWindowThreadProcessId([Pico.Win]::GetForegroundWindow(), [ref]$id)
    try { [Diagnostics.Process]::GetProcessById($id).ProcessName } catch { '' }
}

# One person row, $wide px: a green bar and "TALKING" for who talks, then the marks of Discord.
# Red is what the server did, white is what the person did. Deafened people are muted too.
function Person($p, [int]$x, [int]$y, [int]$wide) {
    $marks = @(
        if ($p.speaking) { 'talk' } else {
            if ($p.serverMute) { "mute,$red" } elseif ($p.selfMute -or $p.selfDeaf) { "mute,$white" }
            if ($p.serverDeaf) { "deaf,$red" } elseif ($p.selfDeaf) { "deaf,$white" }
        }
        if ($p.camera) { "cam,$white" }
        if ($p.live) { 'live' })
    $size = 0; foreach ($m in $marks) { $size += $(switch ($m) { 'talk' { 64 } 'live' { 46 } default { 30 } }) }
    $max = [math]::Min(11, [int][math]::Floor(($wide - 22 - $size) / 12))  # a long name gives way to the marks
    if ($p.speaking) { Box $x $y ($x + 5) ($y + 23) $green }
    T ($x + 14) $y $p.name 12 $(if ($p.speaking) { $white } else { $gray }) $max
    $at = $x + 22 + 12 * [math]::Min($max, (ConvertTo-Ascii $p.name).Length)
    foreach ($m in $marks) {
        switch ($m) {
            'talk' { T $at ($y + 4) 'TALKING' 8 $green; $at += 64 }
            'live' { Box $at ($y + 2) ($at + 39) ($y + 21) $red; T ($at + 4) ($y + 4) 'LIVE' 8 $white; $at += 46 }
            default { "i,$at,$y,$m,"; $at += 30 }
        }
    }
}
# Who watches your screen share: "WATCHING YOU: Sam, Kay". Empty when you do not share.
function Get-Watchers {
    if (-not (Test-Call) -or $null -eq $discord.Viewers) { return '' }
    if ($discord.Viewers.Count) { "$($discord.Viewers.Count) WATCHING: $($discord.Viewers -join ', ')" } else { 'NOBODY WATCHES YOUR SCREEN' }
}
# Two lines of at most $n characters, split at a space when possible.
function Split-Two([string]$s, [int]$n) {
    if ($s.Length -le $n) { return $s, '' }
    $cut = $s.LastIndexOf(' ', $n); if ($cut -le 0) { $cut = $n }
    $s.Substring(0, $cut), $s.Substring($cut).Trim()
}
# The song beside the CS2 score: title, artist, progress and lyric. The fields are those of the "S" line.
function Get-Music {
    $f = "$($state.Line)" -split "`t"
    if ($f[0] -ne 'S') { return Block 'title' '266,14,479,65' @(T 280 14 'No music' 12 $gray) }
    $a, $b = Split-Two $f[1] 16
    $width = if ([int]$f[5] -gt 0) { [int][math]::Min(184, 184 * [int]$f[4] / [int]$f[5]) } else { 0 }
    $time = { param($t) '{0}:{1:00}' -f [math]::Floor($t / 60), ($t % 60) }
    $end = & $time ([int]$f[5])
    $bar = @(Box 280 98 463 103 $line); if ($width) { $bar += Box 280 98 (279 + $width) 103 $(if ($f[3] -eq '1') { $green } else { $gray }) }
    $l1, $l2 = Split-Two $f[7] 19
    Block 'title' '266,14,479,65' @((T 280 14 $a 12 $white 16), (T 280 40 $b 12 $white 16))
    Block 'artist' '266,68,479,89' @(T 280 68 $f[2] 10 $gray 19)
    Block 'bar' '280,98,463,103' $bar
    Block 'time' '280,107,463,122' @((T 280 107 (& $time ([int]$f[4])) 8 $gray), (T (464 - 8 * $end.Length) 107 $end 8 $gray))
    Block 'lyric' '266,126,479,169' @((T 280 126 $l1 10 $green 19), (T 280 148 $l2 10 $green 19))
}
function Get-PrintText { if ($printer -and $printer.State -in 'printing', 'paused') { "PRINT $($printer.Percent)%  $(if ($printer.Left -ge 0) { Format-Left $printer.Left })" } else { '' } }

function Get-View([string]$name) {
    $bg = C '0C0E12'
    $strip = Block 'strip' '0,0,479,5' @(Box 0 0 479 5 $appColor[$name])
    switch ($name) {
        'PRINTER' {
            $p = $printer
            if (-not $p) { return @{ Name = $name; Bg = $bg; Buttons = @(); Blocks = @($strip, (Block 'off' '16,100,463,140' @(T 16 100 'The printer does not answer' 14 $white))) } }
            $active = $p.State -in 'printing', 'paused'
            $left = if ($active -and $p.Left -ge 0) { "$(Format-Left $p.Left) left" } elseif ($active) { 'Starting' } else { '' }
            $end = if ($p.State -eq 'printing' -and $p.Left -ge 0) { "DONE AT $((Get-Date).AddSeconds($p.Left).ToString('h:mm tt'))" } else { $p.State.ToUpper() }
            $bar = 16 + [int](4.47 * $p.Percent)
            return @{ Name = $name; Bg = $bg
                # The small home button is first, so a stray press opens the list and never touches the print.
                Buttons = @('16,200,56,56,0,HOME'; if ($active) { "80,200,188,56,0,$(if ($p.State -eq 'paused') { 'RESUME' } else { 'PAUSE' })"; '276,200,188,56,0,STOP' })
                Blocks = @($strip
                    (Block 'file' '16,16,463,43' @(T 16 16 $p.File 14 $gray 32))
                    (Block 'pct' '16,54,175,117' @(T 16 54 "$($p.Percent)%" 32 $white))
                    (Block 'left' '192,54,463,117' @((T 192 54 $left 16 $green 17), (T 192 94 $end 12 $gray 22)))
                    (Block 'bar' '16,130,463,141' @((Box 16 130 463 141 $line), (Box 16 130 $bar 141 $green)))
                    (Block 'temp' '16,156,463,179' @(T 16 156 "NOZZLE $($p.Nozzle)   BED $($p.Bed)" 12 $gray 37))) }
        }
        'CONFIRM' {
            return @{ Name = $name; Bg = (C '3A1210'); Buttons = @(Row @('KEEP PRINTING', 'STOP NOW'))
                Blocks = @((Block 'ask' '16,40,463,170' @((T 16 40 'Stop the print now?' 16 $white), (T 16 88 "$($printer.File)" 12 $gray 36), (T 16 124 'Motors unlock. You cannot resume.' 12 $white)))) }
        }
        'CS2' {
            $blocks = @($strip)
            $m = $cs.map; $live = $m -and ([DateTime]::Now - $csAt).TotalSeconds -lt 30
            if ($live) {
                $s = $cs.player.match_stats; $st = $cs.player.state
                $me = $cs.player.steamid -eq $cs.provider.steamid  # after your death, CS2 sends the player you watch
                if ($me -and $cs.player.team) { $script:csTeam = $cs.player.team }
                if ($me -and $s) { $script:csMine = @{ S = $s; St = $st } }
                $first, $second = if ($csTeam -eq 'CT') { $m.team_ct, $m.team_t } else { $m.team_t, $m.team_ct }
                $c1, $c2 = if ($csTeam -eq 'CT') { $blue, $amber } else { $amber, $blue }
                $x = 16 + 32 * "$($first.score)".Length
                $blocks += Block 'map' '16,14,255,33' @(T 16 14 "$($m.name -replace '^\w+?_', '')  ROUND $([int]$m.round + 1)".ToUpper() 10 $gray 24)
                $blocks += Block 'score' '16,38,183,101' @((T 16 38 "$($first.score)" 32 $c1), (T $x 38 '-' 32 $gray), (T ($x + 32) 38 "$($second.score)" 32 $c2))
                # A losing enemy team is often low on money.
                $lost = [int]$second.consecutive_round_losses
                $blocks += Block 'streak' '184,46,247,93' $(if ($lost -ge 2) { @((T 184 46 'ENEMY' 8 $gray), (T 184 62 "LOST $lost" 8 $white), (T 184 78 'IN A ROW' 8 $gray)) } else { @() })
                if ($csMine) {
                    $k = $csMine.S
                    $blocks += Block 'kda' '16,108,255,131' @(T 16 108 "K $($k.kills)  D $($k.deaths)  A $($k.assists)" 12 $white 20)
                    $blocks += Block 'money' '16,138,255,161' @((T 16 138 "`$$($csMine.St.money)" 12 $green), (T 120 140 ('K/D {0:0.00}' -f ($k.kills / [math]::Max(1, $k.deaths))) 10 $gray))
                }
                $bomb = switch ($cs.round.bomb) { 'planted' { 'BOMB PLANTED'; $amber } 'defused' { 'BOMB DEFUSED'; $blue } 'exploded' { 'BOMB EXPLODED'; $red } }
                $items = @()
                if ($bomb) {
                    $end = 247
                    if ($cs.round.bomb -eq 'planted' -and $bombAt) {
                        # A defuse takes 10 s, or 5 s with a kit.
                        $left = [math]::Max(0, $fuse - ([DateTime]::Now - $bombAt).TotalSeconds)
                        $can = if ($left -gt 10) { 'DEFUSE OK'; $green } elseif ($left -gt 5) { 'KIT ONLY'; $amber } else { 'TOO LATE'; $red }
                        $sec = [math]::Ceiling($left)  # whole seconds: one redraw each second, or the bar flickers
                        $bomb = "BOMB ${sec}s $($can[0])", $can[1]
                        $end = 16 + [int](231 * $sec / $fuse)
                    }
                    # The bar runs out under the text: dark letters on the bar, white letters beside it.
                    $on = [math]::Min($bomb[0].Length, [math]::Max(0, [int][math]::Floor(($end - 23) / 12)))
                    $items = @(Box 16 168 247 191 $line)
                    if ($end -gt 16) { $items += Box 16 168 $end 191 $bomb[1] }
                    if ($on) { $items += T 24 168 $bomb[0].Substring(0, $on) 12 $dark }
                    if ($on -lt $bomb[0].Length) { $items += T (24 + 12 * $on) 168 $bomb[0].Substring($on) 12 $white }
                }
                $blocks += Block 'bomb' '16,168,247,191' $items
            } else { $blocks += Block 'map' '16,14,255,191' @(T 16 80 'Not in a match' 12 $gray) }
            $blocks += Block 'line' '256,14,257,191' @(Box 256 14 257 191 $line)
            $print = T 280 172 (Get-PrintText) 8 $gray 24
            if (Test-Call) {
                # Who talks comes first: only four rows fit.
                $people = @(Get-People | Sort-Object { -not $_.Speaking } | Select-Object -First 4)
                $rows = @(for ($i = 0; $i -lt $people.Count; $i++) { Person $people[$i] 266 (14 + 29 * $i) 214 })
                $blocks += Block 'people' '266,14,479,125' $rows
                $blocks += Block 'watch' '266,127,479,142' @(T 280 127 (Get-Watchers) 8 $red 24)
                $blocks += Block 'song' '266,144,479,191' @((T 280 144 $songTitle 10 $gray 19), $print)
            } else {
                # No call: the music gets the space.
                $blocks += Get-Music
                $blocks += Block 'print' '266,172,479,191' @($print)
            }
            return @{ Name = $name; Bg = $bg; Buttons = @(Row @('PLAY', 'NEXT', 'VOL')); Blocks = $blocks }
        }
        'DISCORD' {
            $people = @(Get-People); $rows = @()
            $title = if (Test-Call) { $discord.Channel } else { 'You are not in a call' }
            for ($i = 0; $i -lt [math]::Min(10, $people.Count); $i++) { $rows += Person $people[$i] (16 + 232 * ($i % 2)) (64 + 30 * [math]::Floor($i / 2)) 232 }
            $count = if ($people) { "$($people.Count) IN CALL" } else { '' }
            $log = @(for ($i = 0; $i -lt $callLog.Count; $i++) { T 16 (222 + 22 * $i) $callLog[$i] 10 $gray 44 })
            return @{ Name = $name; Bg = $bg; Buttons = @(); Blocks = @($strip
                (Block 'title' '16,16,479,43' @((T 16 16 $title 14 $white 25), (T 380 22 $count 8 $gray)))
                (Block 'watch' '16,45,479,60' @(T 16 45 (Get-Watchers) 8 $red 57))
                (Block 'people' '16,64,479,211' $rows)
                (Block 'log' '16,222,479,265' $log)) }
        }
        'CLAUDE' {
            $all = @($claude.Values | Sort-Object { $_.State -ne 'WAITING' }, { -$_.At.Ticks } | Select-Object -First 5)
            $rows = @(); $colors = @{ WAITING = $amber; WORKING = $blue; DONE = $green }
            for ($i = 0; $i -lt $all.Count; $i++) { $rows += T 16 (18 + 34 * $i) $all[$i].State 12 $colors[$all[$i].State]; $rows += T 112 (20 + 34 * $i) $all[$i].Name 10 $white 35 }
            if (-not $rows) { $rows = @(T 16 18 'No Claude tasks yet' 14 $gray) }
            return @{ Name = $name; Bg = $bg; Buttons = @(Row @('OPEN CLAUDE')); Blocks = @($strip, (Block 'tasks' '16,14,479,191' $rows)) }
        }
        'ALERT' {
            return @{ Name = $name; Bg = $alert.Color; Buttons = @()
                Blocks = @((Block 'alert' '0,0,479,271' @((Box 24 24 455 247 $dark), (T 48 80 $alert.Title 16 $alert.Color), (T 48 136 $alert.Detail 12 $white 32)))) }
        }
        'LIST' {
            $i = 0
            $buttons = foreach ($app in $appColor.Keys) { "$(16 + 228 * ($i % 2)),$(16 + 82 * [math]::Floor($i / 2)),220,74,$($appColor[$app]),$app"; $i++ }
            return @{ Name = $name; Bg = $bg; Buttons = @($buttons); Blocks = @() }
        }
    }
}

# Which screen shows now. AUTO: CS2 in front, a print, a Discord call, playing music, then Claude in front.
$playedAt = [DateTime]::MinValue
function Select-View {
    $now = [DateTime]::Now
    if ($now -lt $listUntil) { return 'LIST' }
    if ($confirm) { return 'CONFIRM' }
    if ($now -ge $alertUntil) { $script:alert = $null; if ($alerts.Count) { $script:alert = $alerts.Dequeue(); $script:alertUntil = $now.AddSeconds(5) } }
    if ($alert) { return 'ALERT' }
    if ($choice -ne 'AUTO') { return $choice }
    $front = Get-Front
    if ($front -eq 'cs2') { return 'CS2' }
    if ($printer -and $printer.State -in 'printing', 'paused') { return 'PRINTER' }
    if (Test-Call) { return 'DISCORD' }
    # A pause keeps the Spotify screen for 30 s, so Play is still under the knob.
    if ($state.Playing) { $script:playedAt = $now }
    if (($now - $playedAt).TotalSeconds -lt 30) { return 'SPOTIFY' }
    if ($front -eq 'claude') { return 'CLAUDE' }
    'SPOTIFY'
}
function Send-View($port, $view) {
    $head = "V`t$($view.Name)`t$($view.Bg)" + (-join ($view.Buttons | ForEach-Object { "`t$_" }))
    # Other blocks than before: start with a clear screen, or an old block stays.
    $layout = $head + "`n" + (($view.Blocks | ForEach-Object { ($_ -split "`t", 3)[1] }) -join ',')
    if ($layout -ne $sentHead) { $script:sentHead = $layout; $script:sentBlocks = @{}; $queue.Clear(); $port.Write("$head`n") }
    foreach ($b in $view.Blocks) {
        $key = ($b -split "`t", 3)[1]
        if ($sentBlocks[$key] -ne $b) { $sentBlocks[$key] = $b; $port.Write("$b`n") }
    }
    if ($view.Buttons -match ',VOL$') { $port.Write("N`t$volume`t$([int][bool]$state.Playing)`n") }
}

function Invoke-Button([string]$view, [string]$label) {
    if ($view -eq 'LIST') {
        # A slow double press on HOME: its second press must not pick the first item.
        if (([DateTime]::Now - $listAt).TotalSeconds -lt 1) { return }
        $script:listUntil = [DateTime]::MinValue; if ($appColor.Contains($label)) { $script:choice = $label }; return
    }
    if ($view -eq 'ALERT') { $script:alertUntil = [DateTime]::MinValue; return }
    if ($view -eq 'CONFIRM') { $script:confirm = $false; if ($label -eq 'STOP NOW') { Stop-Print }; return }
    switch ($label) {
        'HOME' { $script:listAt = [DateTime]::Now; $script:listUntil = $listAt.AddSeconds(15) }
        'PLAY' { Invoke-Spotify 'play' }
        'NEXT' { Invoke-Spotify 'next' }
        'PAUSE' { Send-Printer 'pause' }
        'RESUME' { Send-Printer 'resume' }
        'STOP' { $script:confirm = $true }
        'OPEN CLAUDE' { Start-Process 'shell:AppsFolder\Claude_pzs8sxrjxfjjc!Claude' }
    }
}
