# The other screens of the Pico: printer, CS2, Discord, Claude, alerts and the screen list.
# spotify.ps1 loads this file. A view is @{ Name; Bg; Buttons; Blocks }: the Pico draws what it gets.
$printerUrl = 'http://printer.local'
if (Test-Path "$PSScriptRoot\local.ps1") { . "$PSScriptRoot\local.ps1" }  # your own address, not in Git
$printer = $null; $cs = $null; $csAt = [DateTime]::MinValue; $discord = $null; $callLog = @()
$claude = [ordered]@{}  # session id -> @{ Name; State; At }
$choice = 'AUTO'; $listUntil = [DateTime]::MinValue; $confirm = $false;
$alerts = New-Object System.Collections.Generic.Queue[hashtable]; $alert = $null; $alertUntil = [DateTime]::MinValue
$printTask = $null; $printAt = [DateTime]::MinValue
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
function Send-Printer([string]$command) {  # pause, resume or cancel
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
    switch ($path) { '/cs2' { $script:cs = $data; $script:csAt = [DateTime]::Now } '/claude' { Update-Claude $data } '/discord' { Update-Discord $data } }
    $true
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

# The Vencord plugin (vencord-plugin folder) sends the call: { channel, people: [{ id, name, me, speaking, serverMute, serverDeaf, selfMute, selfDeaf }] }.
function Update-Discord($call) {
    $old = $script:discord
    if ($old -and $old.Channel -and $old.Id -eq $call.id) {  # no news about the people who were there first
        foreach ($p in $call.people) { if ($p.id -notin $old.People.id) { Add-CallNews $p.name 'joined'; Add-Alert 'JOINED YOUR CALL' $p.name $appColor.DISCORD } }
        foreach ($p in $old.People) { if ($p.id -notin $call.people.id) { Add-CallNews $p.name 'left' } }
    } else { $script:callLog = @() }
    $script:discord = @{ Id = $call.id; Channel = "$($call.channel)"; People = @($call.people); At = [DateTime]::Now }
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

# The person rows: a colored bar and "TALKING" for who talks.
function Person($p, [int]$x, [int]$y, [int]$max) {
    if ($p.Speaking) { Box $x $y ($x + 5) ($y + 23) $green }
    T ($x + 14) $y $p.Name 12 $(if ($p.Speaking) { $white } else { $gray }) $max
    $at = $x + 14 + 12 * [math]::Min($max, (ConvertTo-Ascii $p.Name).Length) + 8
    # The colors of Discord: red for what the server did, white for what the person did.
    $label, $color = if ($p.speaking) { 'TALKING', $green } elseif ($p.serverDeaf) { 'SRV DEAF', $red } elseif ($p.serverMute) { 'SRV MUTE', $red } elseif ($p.selfDeaf) { 'DEAFENED', $white } elseif ($p.selfMute) { 'MUTED', $white } elseif ($p.me) { 'MIC ON', $gray }
    if ($label) { T $at ($y + 4) $label 8 $color }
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
                Buttons = @(if ($active) { Row @($(if ($p.State -eq 'paused') { 'RESUME' } else { 'PAUSE' }), 'CANCEL') })
                Blocks = @($strip
                    (Block 'file' '16,16,463,43' @(T 16 16 $p.File 14 $gray 32))
                    (Block 'pct' '16,54,175,117' @(T 16 54 "$($p.Percent)%" 32 $white))
                    (Block 'left' '192,54,463,117' @((T 192 54 $left 16 $green 17), (T 192 94 $end 12 $gray 22)))
                    (Block 'bar' '16,130,463,141' @((Box 16 130 463 141 $line), (Box 16 130 $bar 141 $green)))
                    (Block 'temp' '16,156,463,179' @(T 16 156 "NOZZLE $($p.Nozzle)   BED $($p.Bed)" 12 $gray 37))) }
        }
        'CONFIRM' {
            return @{ Name = $name; Bg = (C '3A1210'); Buttons = @(Row @('KEEP', 'CANCEL PRINT'))
                Blocks = @((Block 'ask' '16,60,463,140' @((T 16 60 'Cancel this print?' 16 $white), (T 16 104 "$($printer.File)" 12 $gray 36)))) }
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
                $blocks += Block 'score' '16,38,255,101' @((T 16 38 "$($first.score)" 32 $c1), (T $x 38 '-' 32 $gray), (T ($x + 32) 38 "$($second.score)" 32 $c2))
                if ($csMine) {
                    $k = $csMine.S
                    $blocks += Block 'kda' '16,108,255,131' @(T 16 108 "K $($k.kills)  D $($k.deaths)  A $($k.assists)" 12 $white 20)
                    $blocks += Block 'money' '16,138,255,161' @((T 16 138 "`$$($csMine.St.money)" 12 $green), (T 100 142 "MVP $($k.mvps)  THIS ROUND $($csMine.St.round_kills)" 8 $gray 19))
                }
                $bomb = switch ($cs.round.bomb) { 'planted' { 'BOMB PLANTED'; $red } 'defused' { 'BOMB DEFUSED'; $blue } 'exploded' { 'BOMB EXPLODED'; $red } }
                $blocks += Block 'bomb' '16,168,247,191' $(if ($bomb) { @((Box 16 168 247 191 $bomb[1]), (T 24 168 $bomb[0] 12 $dark)) } else { @() })
            } else { $blocks += Block 'map' '16,14,255,191' @(T 16 80 'Not in a match' 12 $gray) }
            # Who talks comes first: only four rows fit.
            $people = @(Get-People | Sort-Object { -not $_.Speaking } | Select-Object -First 4)
            $rows = @(Box 256 14 257 191 $line)
            if ($people) { for ($i = 0; $i -lt $people.Count; $i++) { $rows += Person $people[$i] 266 (14 + 30 * $i) 10 } } else { $rows += T 280 14 'No call' 12 $gray }
            $blocks += Block 'people' '256,14,479,137' $rows
            $blocks += Block 'song' '266,144,479,191' @((T 280 144 $songTitle 10 $gray 19), (T 280 172 (Get-PrintText) 8 $gray 24))
            return @{ Name = $name; Bg = $bg; Buttons = @(Row @('PLAY', 'NEXT', 'VOL')); Blocks = $blocks }
        }
        'DISCORD' {
            $people = @(Get-People); $rows = @()
            $title = if (Test-Call) { $discord.Channel } else { 'You are not in a call' }
            for ($i = 0; $i -lt [math]::Min(10, $people.Count); $i++) { $rows += Person $people[$i] (16 + 232 * ($i % 2)) (60 + 30 * [math]::Floor($i / 2)) 11 }
            $count = if ($people) { "$($people.Count) IN CALL" } else { '' }
            $log = @(for ($i = 0; $i -lt $callLog.Count; $i++) { T 16 (222 + 22 * $i) $callLog[$i] 10 $gray 44 })
            return @{ Name = $name; Bg = $bg; Buttons = @(); Blocks = @($strip
                (Block 'title' '16,16,479,43' @((T 16 16 $title 14 $white 25), (T 380 22 $count 8 $gray)))
                (Block 'people' '16,60,479,209' $rows)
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

# Which screen shows now. AUTO: a print, CS2 in front, a Discord call, playing music, then Claude in front.
$playedAt = [DateTime]::MinValue
function Select-View {
    $now = [DateTime]::Now
    if ($now -lt $listUntil) { return 'LIST' }
    if ($confirm) { return 'CONFIRM' }
    if ($now -ge $alertUntil) { $script:alert = $null; if ($alerts.Count) { $script:alert = $alerts.Dequeue(); $script:alertUntil = $now.AddSeconds(5) } }
    if ($alert) { return 'ALERT' }
    if ($choice -ne 'AUTO') { return $choice }
    if ($printer -and $printer.State -in 'printing', 'paused') { return 'PRINTER' }
    $front = Get-Front
    if ($front -eq 'cs2') { return 'CS2' }
    if (Test-Call) { return 'DISCORD' }
    # A pause keeps the Spotify screen for 30 s, so Play is still under the knob.
    if ($state.Playing) { $script:playedAt = $now }
    if (($now - $playedAt).TotalSeconds -lt 30) { return 'SPOTIFY' }
    if ($front -eq 'claude') { return 'CLAUDE' }
    'SPOTIFY'
}
function Send-View($port, $view) {
    $head = "V`t$($view.Name)`t$($view.Bg)" + (-join ($view.Buttons | ForEach-Object { "`t$_" }))
    if ($head -ne $sentHead) { $script:sentHead = $head; $script:sentBlocks = @{}; $queue.Clear(); $port.Write("$head`n") }
    foreach ($b in $view.Blocks) {
        $key = ($b -split "`t", 3)[1]
        if ($sentBlocks[$key] -ne $b) { $sentBlocks[$key] = $b; $port.Write("$b`n") }
    }
    if ($view.Buttons -match ',VOL$') { $port.Write("N`t$volume`t$([int][bool]$state.Playing)`n") }
}

function Invoke-Button([string]$view, [string]$label) {
    if ($view -eq 'LIST') { $script:listUntil = [DateTime]::MinValue; if ($appColor.Contains($label)) { $script:choice = $label }; return }
    if ($view -eq 'ALERT') { $script:alertUntil = [DateTime]::MinValue; return }
    if ($view -eq 'CONFIRM') { $script:confirm = $false; if ($label -eq 'CANCEL PRINT') { Send-Printer 'cancel' }; return }
    switch ($label) {
        'PLAY' { Invoke-Spotify 'play' }
        'NEXT' { Invoke-Spotify 'next' }
        'PAUSE' { Send-Printer 'pause' }
        'RESUME' { Send-Printer 'resume' }
        'CANCEL' { $script:confirm = $true }
        'OPEN CLAUDE' { Start-Process 'shell:AppsFolder\Claude_pzs8sxrjxfjjc!Claude' }
    }
}
