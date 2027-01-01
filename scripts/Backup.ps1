#Requires -Version 7.4
<#
Snapshots the server folder into the restic repository RESTIC_ROOT\minecraft.
The server keeps running and players can stay: world changes are only held in memory meanwhile.

  -Nightly  run at most once a night, when nobody is online (see Get-BackupDecision), and prune old snapshots
#>
param(
  [string]$Root = 'C:\minecraft-by-vincent',
  [string]$Tag = 'manual',
  [switch]$Nightly
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

if (-not $env:RESTIC_ROOT -or -not $env:RESTIC_PASSWORD) { throw 'RESTIC_ROOT and RESTIC_PASSWORD must be set' }
$server = Join-Path $Root 'server'
$lastBackupPath = Join-Path $Root 'last-nightly-backup'
if (-not (Test-Path $server)) { Write-Host 'The server is not deployed yet'; return }

$maintenance = Enter-Maintenance ($Nightly ? [TimeSpan]::Zero : [TimeSpan]::FromMinutes(30))
if (-not $maintenance) {
  if ($Nightly) { Write-Host 'A deploy or backup is running; the next check tries again'; return }
  throw 'Another deploy or backup is still running after 30 minutes'
}
try {
  $service = Get-Service minecraft -ErrorAction SilentlyContinue
  $running = $service -and $service.Status -eq 'Running'
  $password = (Read-ServerProperties (Join-Path $server 'server.properties'))['rcon.password']

  if ($Nightly) {
    $players = 0
    if ($running) {
      try {
        # save-on repairs the state a backup leaves behind if it is killed halfway
        $players = Get-PlayerCount (Invoke-Rcon 'save-on', 'list' $password)[1]
      } catch {
        Write-Warning "The server does not answer: $($_.Exception.Message)"
        $players = $null
      }
    }
    $last = (Test-Path $lastBackupPath) ? (Get-Content $lastBackupPath -Raw).Trim() : ''
    $decision = Get-BackupDecision ([datetime]::UtcNow) $last $players
    Write-Host "Players online: $($players ?? 'unknown'); decision: $($decision.Action)"
    if ($decision.Action -ne 'Backup') { return }
    $Tag = 'nightly'
  }

  $env:RESTIC_REPOSITORY = Join-Path $env:RESTIC_ROOT 'minecraft'
  if (-not (Test-Path (Join-Path $env:RESTIC_REPOSITORY 'config'))) { Invoke-Native { restic init } }
  try {
    if ($running) { Invoke-Rcon 'save-off', 'save-all flush' $password | Out-Null }
    # The VSS snapshot also gives a consistent copy of mod databases that are open
    Invoke-Native {
      restic backup $server --use-fs-snapshot --tag $Tag `
        --exclude "$server\logs" --exclude "$server\mods\*.jar" --exclude "$server\libraries" `
        --exclude "$server\versions" --exclude "$server\.fabric" --exclude "$server\bluemap\web\maps"
    }
  } finally {
    if ($running) { Invoke-Rcon 'save-on' $password | Out-Null }
  }
  if ($Nightly) {
    Set-Content $lastBackupPath $decision.Date
    Invoke-Native { restic forget --keep-within 1d --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --keep-yearly 100 --group-by host,paths --prune }
  }
} finally {
  $maintenance.ReleaseMutex()
  $maintenance.Dispose()
}
