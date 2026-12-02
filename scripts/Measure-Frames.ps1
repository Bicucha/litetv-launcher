# Снимает кадры, которые действительно показал SurfaceFlinger. Flutter рисует в
# собственной поверхности, поэтому dumpsys gfxinfo не видит его кадры, а --latency
# возвращает времена показа из буфера слоя.
#
# Ограничения: буфер хранит около 127 последних кадров, метки в CLOCK_MONOTONIC,
# поэтому FirstFrameUs считается от последнего показа до нажатия, а не от самого
# нажатия. Абсолютную задержку пульта по-прежнему даёт Measure-LiteTV.ps1.
#
# Пример: .\Measure-Frames.ps1 -Serial <TV_IP>:5555 -Runs 3 -Presses 4

param(
    [Parameter(Mandatory = $true)][string]$Serial,
    [ValidateRange(1, 10)][int]$Runs = 3,
    [ValidateRange(1, 10)][int]$Presses = 4,
    [string]$Layer = '',
    [string]$OutputDirectory = (Join-Path $PWD 'litetv-frames'),
    [string]$Adb = (Join-Path $env:LOCALAPPDATA 'Android/Sdk/platform-tools/adb.exe')
)

$ErrorActionPreference = 'Stop'
if ($Serial -notmatch '^[A-Za-z0-9.:\[\]_-]+$') { throw 'Invalid ADB device serial' }
$package = 'com.litetv.launcher'

function Device {
    $output = & $Adb -s $Serial @args
    if ($LASTEXITCODE -ne 0) { throw "ADB command failed: $($args[0])" }
    $output
}

function Get-LatencyLines([string]$name) {
    $quoted = if ($name -match '\s') { "'$name'" } else { $name }
    @(Device shell dumpsys SurfaceFlinger --latency $quoted)
}

function Get-Presents($lines) {
    $period = [long]0
    $times = [Collections.Generic.List[long]]::new()
    foreach ($line in $lines) {
        if ($line -match '^\s*(\d{1,12})\s*$') { $period = [long]$Matches[1]; continue }
        if ($line -match '^\s*(\d{1,19})\s+(\d{1,19})\s+(\d{1,19})\s*$') {
            $present = [long]$Matches[2]
            # Ноль и максимальное значение int64 означают отсутствие показа.
            if ($present -gt 0 -and $present -lt 9223372036854775807) { $times.Add($present) }
        }
    }
    [pscustomobject]@{ PeriodNs = $period; Presents = $times }
}

function Select-Layer($list) {
    foreach ($candidate in @($list | Where-Object { $_ -match 'com\.litetv\.launcher' })) {
        if ($candidate -notmatch 'SurfaceView|BLAST') { continue }
        if ((Get-Presents (Get-LatencyLines $candidate)).Presents.Count) { return $candidate }
    }
    return @($list | Where-Object { $_ -match 'com\.litetv\.launcher' }) | Select-Object -First 1
}

if ((Device get-state) -ne 'device') { throw 'ADB device is unavailable' }
if (-not (Device shell pm path $package)) { throw 'LiteTV is not installed' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$layerList = @(Device shell dumpsys SurfaceFlinger --list)
$layerList | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory 'surfaces.txt')

$rows = [Collections.Generic.List[object]]::new()
foreach ($run in 1..$Runs) {
    Device shell input keyevent KEYCODE_HOME | Out-Null
    Start-Sleep -Milliseconds 700
    Device shell am start -S -W -a android.intent.action.MAIN -c android.intent.category.HOME -n "$package/.MainActivity" | Out-Null
    Start-Sleep -Seconds 3

    if (-not $Layer) {
        $Layer = Select-Layer $layerList
        if (-not $Layer) { throw 'LiteTV surface not found. Передайте -Layer имя слоя из surfaces.txt' }
        Write-Output "Layer: $Layer"
        $Layer | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory 'layer.txt')
    }

    $raw = Get-LatencyLines $Layer
    $raw | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory ("run-{0:00}-baseline.txt" -f $run))
    $baselineStats = Get-Presents $raw
    if (-not $baselineStats.Presents.Count) { throw "Слой не вернул кадров. Проверьте -Layer по surfaces.txt" }
    $baseline = ($baselineStats.Presents | Measure-Object -Maximum).Maximum

    for ($press = 1; $press -le $Presses; $press++) {
        $key = if ($press % 2 -eq 1) { 22 } else { 21 }
        Device shell input keyevent $key | Out-Null
        Start-Sleep -Milliseconds 450
        $raw = Get-LatencyLines $Layer
        $raw | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory ("run-{0:00}-press-{1:00}.txt" -f $run, $press))
        $stats = Get-Presents $raw
        $fresh = @($stats.Presents | Where-Object { $_ -gt $baseline } | Sort-Object)
        $gapUs = 0
        for ($index = 1; $index -lt $fresh.Count; $index++) {
            $delta = [math]::Round(($fresh[$index] - $fresh[$index - 1]) / 1000)
            if ($delta -gt $gapUs) { $gapUs = $delta }
        }
        $rows.Add([pscustomobject]@{
            Run = $run
            Press = $press
            Key = $key
            NewFrames = $fresh.Count
            FirstFrameUs = if ($fresh.Count) { [math]::Round(($fresh[0] - $baseline) / 1000) } else { '' }
            LastFrameUs = if ($fresh.Count) { [math]::Round(($fresh[$fresh.Count - 1] - $baseline) / 1000) } else { '' }
            MaxGapUs = $gapUs
            RefreshUs = [math]::Round($stats.PeriodNs / 1000)
        })
        if ($fresh.Count) { $baseline = $fresh[$fresh.Count - 1] }
    }
}

$rows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $OutputDirectory 'frames-surface.csv')
$rows | Format-Table Run, Press, Key, NewFrames, FirstFrameUs, MaxGapUs, RefreshUs -AutoSize
