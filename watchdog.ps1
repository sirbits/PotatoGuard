# PotatoGuard watchdog (FR-14).
# Runs every 10 minutes from the scheduled task "PC Guardian Watchdog".
# Reads the guardian's heartbeat; if it is more than 3 minutes old the guardian
# is hung or dead, so it is restarted. At most one restart every 10 minutes.
$ErrorActionPreference = 'SilentlyContinue'
$dir   = Join-Path $env:ProgramData 'PCGuardian'
$hb    = Join-Path $dir 'heartbeat.txt'
$log   = Join-Path $dir 'watchdog.log'
$stamp = Join-Path $dir 'watchdog-restart.txt'
$stale = 180

function Write-Log($text) {
    Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $text)
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 100KB) {
        Set-Content -Path $log -Value (Get-Content $log -Tail 200)
    }
}

# Healthy? A fresh heartbeat means the guardian is alive and scheduling on time.
$fresh = $false
$lastText = 'none'
if (Test-Path $hb) {
    $lastText = (Get-Content $hb -Raw).Trim()
    $t = [datetime]::MinValue
    if ([datetime]::TryParse($lastText, [ref]$t)) {
        if (((Get-Date) - $t).TotalSeconds -lt $stale) { $fresh = $true }
    }
}
if ($fresh) { exit }

# Do not fight with an uninstall: no task means nothing to restart.
$task = Get-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue
if (-not $task) { exit }

# One attempt per 10 minutes, so a broken install cannot spin.
if (Test-Path $stamp) {
    if (((Get-Date) - (Get-Item $stamp).LastWriteTime).TotalMinutes -lt 10) { exit }
}
Set-Content -Path $stamp -Value (Get-Date).ToString('o')

Write-Log "guardian heartbeat stale (last: $lastText): restarting it"
Stop-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Start-ScheduledTask -TaskName 'PC Guardian'
