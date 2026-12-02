param(
    [Parameter(Mandatory = $true)][string]$Serial,
    [ValidateRange(1, 15)][int]$Runs = 5,
    [ValidateRange(0, 12)][int]$WarmPresses = 6,
    [string]$OutputDirectory = (Join-Path $PWD 'litetv-diagnostics'),
    [string]$Adb = (Join-Path $env:LOCALAPPDATA 'Android/Sdk/platform-tools/adb.exe'),
    [switch]$PlaybackOnly,
    [switch]$Legacy,
    [switch]$Plain,
    [switch]$SkipInitialInventory
)

$ErrorActionPreference = 'Stop'
if ($Serial -notmatch '^[A-Za-z0-9.:\[\]_-]+$') { throw 'Invalid ADB device serial' }
if ($Legacy -and $SkipInitialInventory) { throw 'Inventory experiment needs v0.9.5 instrumentation' }
if ($Plain -and $SkipInitialInventory) { throw 'Inventory experiment needs litetvMeasure' }
$package = 'com.litetv.launcher'

function Device {
    $output = & $Adb -s $Serial @args
    if ($LASTEXITCODE -ne 0) { throw "ADB command failed: $($args[0])" }
    $output
}

function Save-LiteTVLogs {
    Device logcat -d -t 1800 -v time -s 'LiteTVStartup:I' 'LiteTVPerf:I' 'LiteTVIptv:I' 'LiteTVAmbient:I' '*:S'
}

function Get-Value($lines, [string]$pattern) {
    [regex]::Match(($lines -join ' '), $pattern).Groups[1].Value
}

function Get-RunLog([string]$appPid) {
    Device logcat -d --pid=$appPid -v brief -s 'LiteTVPerf:I' 'LiteTVStartup:I' '*:S'
}

function Wait-RunLog([string]$appPid, [string]$pattern, [int]$timeoutMs) {
    $wait = [Diagnostics.Stopwatch]::StartNew()
    do {
        $lines = @(Get-RunLog $appPid)
        if (($lines -join ' ') -match $pattern) { return $lines }
        Start-Sleep -Milliseconds 120
    } while ($wait.ElapsedMilliseconds -lt $timeoutMs)
    $lines
}

if ((Device get-state) -ne 'device') { throw 'ADB device is unavailable' }
if (-not (Device shell pm path $package)) { throw 'LiteTV is not installed' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null

if ($PlaybackOnly) {
    Save-LiteTVLogs | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory 'playback.log')
    return
}

Device shell getprop ro.build.version.sdk | Set-Content (Join-Path $OutputDirectory 'android-api.txt')
Device shell getprop ro.product.cpu.abilist | Set-Content (Join-Path $OutputDirectory 'abi.txt')
Device shell dumpsys package $package | Select-String 'versionName=|versionCode=' |
    Set-Content (Join-Path $OutputDirectory 'version.txt')
Device shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME |
    Set-Content (Join-Path $OutputDirectory 'home-handler.txt')

$instrumented = -not $Legacy -and -not $Plain
$mode = if ($Legacy) { 'Legacy' } elseif ($Plain) { 'Plain' } elseif ($SkipInitialInventory) { 'SkipInitialInventory' } else { 'Standard' }
$readyPattern = if ($instrumented) { 'phase=ui_ready' } else { 'cached home ready' }
$navigation = [Collections.Generic.List[object]]::new()
$frames = [Collections.Generic.List[object]]::new()
$results = foreach ($round in 1..$Runs) {
    Device shell input keyevent KEYCODE_HOME | Out-Null
    Start-Sleep -Milliseconds 700
    $startArgs = @('shell','am','start','-S','-W','-a','android.intent.action.MAIN',
        '-c','android.intent.category.HOME','-n',"$package/.MainActivity")
    if ($instrumented) { $startArgs += @('--ez','litetvMeasure','true') }
    if ($SkipInitialInventory) { $startArgs += @('--ez','litetvSkipInventory','true') }
    $cold = Device @startArgs
    $appPid = ((Device shell pidof -s $package) -join '').Trim()
    if ($appPid -notmatch '^\d+$') { throw "LiteTV process unavailable after run $round" }
    $log = @(Wait-RunLog $appPid $readyPattern 15000)
    $readyValue = if ($instrumented) { 'phase=ui_ready ms=(\d+)' } else { 'cached home ready ms=(\d+)' }
    $readyMs = Get-Value $log $readyValue
    if (!$readyMs) { Write-Warning "Run $round has no ready marker" }

    $samples = if ($instrumented) { 1 + $WarmPresses } else { 1 }
    for ($inputIndex = 1; $inputIndex -le $samples; $inputIndex++) {
        if (!$readyMs) { break }
        if ($inputIndex -eq 2) { Start-Sleep -Seconds 4 }
        $key = if ($inputIndex % 2 -eq 1) { 22 } else { 21 }
        Device shell input keyevent $key | Out-Null
        $marker = if ($Legacy) { 'keyToFrameMs=' } elseif ($instrumented) { "navigation id=$inputIndex key=$key " } else { $null }
        if ($null -eq $marker) {
            # Обычный запуск не пишет метки пульта: измеряется только холодный путь.
            Start-Sleep -Milliseconds 600
            continue
        }
        $log = @(Wait-RunLog $appPid $marker 3000)
        if ($instrumented) {
            $line = @($log | Where-Object { $_ -match $marker }) | Select-Object -Last 1
            $navigation.Add([pscustomobject]@{
                Run = $round
                Sample = $inputIndex
                Stage = if ($inputIndex -eq 1) { 'First' } else { 'Warm' }
                Key = $key
                Matched = [bool]$line
                DartKeyToFocusUs = Get-Value $line 'dartKeyToFocusUs=(\d+)'
                DartPostFrameUs = Get-Value $line 'callbackUs=(\d+)'
                AndroidDispatchToAckUs = Get-Value $line 'dispatchToAckUs=(\d+)'
            })
        }
        if (($log -join ' ') -notmatch $marker) { Write-Warning "Run $round input $inputIndex has no matching focus acknowledgement" }
    }

    Start-Sleep -Milliseconds 1200
    $log = @(Get-RunLog $appPid)
    foreach ($line in $log) {
        if ($line -match 'frame buildUs=(\d+) rasterUs=(\d+) totalUs=(\d+)') {
            $frames.Add([pscustomobject]@{ Run = $round; BuildUs = $Matches[1]; RasterUs = $Matches[2]; TotalUs = $Matches[3] })
        }
    }
    $raw = Join-Path $OutputDirectory ("run-{0:00}" -f $round)
    $cold | Set-Content -Encoding UTF8 "$raw-android-start.txt"
    $log | Set-Content -Encoding UTF8 "$raw-phases.log"
    $mem = Device shell dumpsys meminfo -d $package
    $mem | Set-Content -Encoding UTF8 "$raw-memory.txt"
    Device shell head -n 1 /proc/loadavg | Set-Content -Encoding UTF8 "$raw-loadavg.txt"
    [pscustomobject]@{
        Run = $round
        Mode = $mode
        AndroidColdMs = Get-Value $cold 'TotalTime:\s*(\d+)'
        AndroidWaitTimeMs = Get-Value $cold 'WaitTime:\s*(\d+)'
        AndroidThisTimeMs = Get-Value $cold 'ThisTime:\s*(\d+)'
        ProcessToActivityMs = Get-Value $log 'phase=activity_create ms=(\d+)'
        ActivityOnCreateMs = Get-Value $log 'phase=activity_on_create_return ms=(\d+)'
        EngineConfiguredMs = Get-Value $log 'phase=flutter_engine_configured ms=(\d+)'
        FlutterDisplayedCallbackMs = Get-Value $log 'phase=flutter_ui_displayed_callback ms=(\d+)'
        DartBindingMs = Get-Value $log 'phase=dart_binding ms=(\d+)'
        SharedPreferencesMs = Get-Value $log 'phase=shared_preferences ms=(\d+)'
        DartAppCacheMs = Get-Value $log 'phase=dart_app_cache ms=(\d+)'
        CachedUiMs = $readyMs
        FirstFocusAvailableMs = Get-Value $log 'phase=first_focus_available ms=(\d+)'
        LegacyFirstFocusFrameMs = Get-Value $log 'first focus frame ms=(\d+)'
        LegacyDpadToCallbackMs = Get-Value $log 'keyToFrameMs=(\d+)'
        PssKiB = Get-Value $mem 'TOTAL PSS:\s*(\d+)'
        RssKiB = Get-Value $mem 'TOTAL RSS:\s*(\d+)'
        SwapPssKiB = Get-Value $mem 'TOTAL SWAP PSS:\s*(\d+)'
    }
}
$results | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $OutputDirectory 'startup.csv')
if ($navigation.Count) {
    $navigation | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $OutputDirectory 'navigation.csv')
}
if ($frames.Count) {
    $frames | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $OutputDirectory 'frames.csv')
}
Device shell top -b -n 1 -p ((Device shell pidof -s $package) -join '').Trim() |
    Set-Content -Encoding UTF8 (Join-Path $OutputDirectory 'top.txt')
Save-LiteTVLogs | Set-Content -Encoding UTF8 (Join-Path $OutputDirectory 'litetv.log')
Device shell input keyevent KEYCODE_HOME | Out-Null
$results | Select-Object Run,Mode,AndroidColdMs,CachedUiMs,FirstFocusAvailableMs,PssKiB,SwapPssKiB | Format-Table
