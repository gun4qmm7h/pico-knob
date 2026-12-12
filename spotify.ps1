# Sends the current Spotify song to the Pico screen. Run in Windows PowerShell 5.1. -Once prints one line and exits.
param([switch]$Once)

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$mgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$propType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Wait-Op($op, $type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); $t.Wait(); $t.Result }

# The screen font is ASCII only: drop accents, replace the rest with "?".
function ConvertTo-Ascii([string]$s) {
    $s.Normalize('FormD') -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', '?'
}

$mgr = Wait-Op ($mgrType::RequestAsync()) $mgrType
function Get-SongLine {
    $s = $mgr.GetSessions() | Where-Object SourceAppUserModelId -like '*Spotify*' | Select-Object -First 1
    if (-not $s) { return "Spotify closed`t" }
    $p = Wait-Op ($s.TryGetMediaPropertiesAsync()) $propType
    "$(ConvertTo-Ascii $p.Title)`t$(ConvertTo-Ascii $p.Artist)"
}

if ($Once) { Get-SongLine; return }

$port = $null
while ($true) {
    try {
        if (-not $port) {
            $dev = Get-CimInstance Win32_PnPEntity -Filter "PNPDeviceID LIKE '%VID_2E8A%' AND Name LIKE '%(COM%'" | Select-Object -First 1
            if (-not $dev) { Start-Sleep 3; continue }
            $port = New-Object System.IO.Ports.SerialPort ([regex]::Match($dev.Name, 'COM\d+').Value), 115200
            $port.DtrEnable = $true
            $port.WriteTimeout = 1000
            $port.Open()
        }
        $port.Write((Get-SongLine) + "`n")
        $port.DiscardInBuffer()
    } catch {
        Write-Warning $_.Exception.Message
        if ($port) { $port.Dispose(); $port = $null }
    }
    Start-Sleep 1
}
