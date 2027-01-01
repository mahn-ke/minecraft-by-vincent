$ErrorActionPreference = 'Stop'

function Read-ServerProperties([string]$Path) {
  $properties = [ordered]@{}
  if (Test-Path $Path) {
    foreach ($line in Get-Content $Path) {
      if ($line -match '^\s*([^#=\s][^=]*?)\s*=(.*)$') { $properties[$Matches[1]] = $Matches[2] }
    }
  }
  $properties
}

function Read-Exactly([IO.Stream]$Stream, [int]$Count) {
  $buffer = [byte[]]::new($Count)
  $Stream.ReadExactly($buffer, 0, $Count)
  , $buffer
}

function Send-RconPacket([IO.Stream]$Stream, [int]$Id, [int]$Type, [string]$Body) {
  $payload = [Text.Encoding]::UTF8.GetBytes($Body)
  $packet = [BitConverter]::GetBytes([int]($payload.Length + 10)) + [BitConverter]::GetBytes($Id) +
    [BitConverter]::GetBytes($Type) + $payload + [byte[]](0, 0)
  $Stream.Write([byte[]]$packet, 0, $packet.Length)
  $length = [BitConverter]::ToInt32((Read-Exactly $Stream 4), 0)
  if ($length -lt 10 -or $length -gt 8192) { throw "Unexpected RCON packet length $length" }
  $reply = Read-Exactly $Stream $length
  [pscustomobject]@{
    Id   = [BitConverter]::ToInt32($reply, 0)
    Body = [Text.Encoding]::UTF8.GetString($reply, 8, $length - 10)
  }
}

# Runs commands over RCON on this machine and returns their replies.
function Invoke-Rcon([string[]]$Command, [string]$Password, [int]$Port = 25575) {
  $client = [Net.Sockets.TcpClient]::new()
  try {
    if (-not $client.ConnectAsync('127.0.0.1', $Port).Wait(3000)) { throw 'RCON connection timed out' }
    $client.ReceiveTimeout = 60000
    $stream = $client.GetStream()
    if ((Send-RconPacket $stream 1 3 $Password).Id -ne 1) { throw 'RCON rejected the password' }
    foreach ($entry in $Command) { (Send-RconPacket $stream 2 2 $entry).Body }
  } finally {
    $client.Dispose()
  }
}

function Invoke-Native([scriptblock]$Block) {
  & $Block
  if ($LASTEXITCODE -ne 0) { throw "Command failed with exit code ${LASTEXITCODE}: $Block" }
}

# Number of players in the reply to "list", or $null if the reply is not understood.
function Get-PlayerCount([string]$ListReply) {
  if ($ListReply -match 'There are (\d+) of') { [int]$Matches[1] } else { $null }
}

# Decides what a scheduled check does: Backup, Wait (players online), Done (already ran tonight) or Closed (daytime).
# The night runs from 01:00 to 07:00 in Berlin; from 05:00 on, players no longer delay the backup.
function Get-BackupDecision([datetime]$UtcNow, [string]$LastBackupDate, $Players) {
  $berlin = [TimeZoneInfo]::ConvertTimeFromUtc($UtcNow, [TimeZoneInfo]::FindSystemTimeZoneById('Europe/Berlin'))
  $date = $berlin.ToString('yyyy-MM-dd')
  $action = if ($berlin.Hour -lt 1 -or $berlin.Hour -ge 7) { 'Closed' }
  elseif ($LastBackupDate -eq $date) { 'Done' }
  elseif ($Players -eq 0 -or $berlin.Hour -ge 5) { 'Backup' }
  else { 'Wait' }
  [pscustomobject]@{ Action = $action; Date = $date }
}

# Warns players before a restart and waits. Admins who are online get a private message with the command that
# skips the wait. Returns how it ended: Empty (nobody online), Skipped or Elapsed.
function Wait-RestartCountdown([string]$Password, [string[]]$Admin, [int]$Port = 25575, [int]$Seconds = 60) {
  $reply = Invoke-Rcon 'list' $Password $Port
  if ((Get-PlayerCount $reply) -eq 0) { return 'Empty' }
  Invoke-Rcon 'scoreboard objectives add restart dummy', 'scoreboard players set #now restart 0' $Password $Port | Out-Null

  $online = ($reply -replace '^[^:]*:', '') -split ',' | ForEach-Object Trim
  $skip = '/function players:restart_now'
  $message = ConvertTo-Json -Compress -Depth 5 @{
    text        = "Only admins see this: to restart right away, click here or run $skip"
    color       = 'gold'
    click_event = @{ action = 'run_command'; command = $skip }
  }
  $whispers = @($Admin | Where-Object { $_ -in $online } | ForEach-Object { "tellraw $_ $message" })

  $timer = [Diagnostics.Stopwatch]::StartNew()
  foreach ($mark in @($Seconds) + @(15, 5, 4, 3, 2, 1 | Where-Object { $_ -lt $Seconds }) + 0) {
    while ($timer.Elapsed.TotalSeconds -lt $Seconds - $mark) {
      if ((Invoke-Rcon 'scoreboard players get #now restart' $Password $Port) -match 'has 1 ') {
        Invoke-Rcon 'say An admin skipped the countdown. Server restarts now' $Password $Port | Out-Null
        return 'Skipped'
      }
      $left = $Seconds - $mark - $timer.Elapsed.TotalSeconds
      if ($left -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Min(500, $left * 1000)) }
    }
    if ($mark) {
      Invoke-Rcon "say Server restarts for an update in $mark second$($mark -eq 1 ? '' : 's')" $Password $Port | Out-Null
      if ($mark -eq $Seconds -and $whispers) { Invoke-Rcon $whispers $Password $Port | Out-Null }
    }
  }
  'Elapsed'
}

# Keeps deploys and backups apart. Nested use in one process is fine.
function Enter-Maintenance([timespan]$Wait) {
  $mutex = [Threading.Mutex]::new($false, 'Global\minecraft-maintenance')
  try { $entered = $mutex.WaitOne($Wait) } catch [Threading.AbandonedMutexException] { $entered = $true }
  if ($entered) { $mutex } else { $mutex.Dispose() }
}

# Reads "name<TAB>status" lines. Errors give line numbers only, because names must not reach public logs.
function Read-PlayerList([string[]]$Line) {
  $players = [ordered]@{}
  for ($i = 0; $i -lt $Line.Count; $i++) {
    if ($Line[$i] -match '^\s*(#|$)') { continue }
    if ($Line[$i] -notmatch '^\s*([A-Za-z0-9_]{3,16})\s+(op|joined|banned)\s*$') { throw "Line $($i + 1) is not a name followed by op, joined or banned" }
    $name, $status = $Matches[1], $Matches[2].ToLowerInvariant()
    if ($players.Contains($name) -and $players[$name] -ne $status) { throw "Line $($i + 1) contradicts an earlier line" }
    $players[$name] = $status
  }
  $players
}

function Read-PlayerFile([string]$Path) {
  if (Test-Path $Path) { Get-Content $Path -Raw | ConvertFrom-Json }
}

# Commands that give everyone in the server's own lists their LuckPerms group and survival mode.
function Get-RoleCommands([string]$Server) {
  foreach ($role in @('ops.json', 'admin'), @('whitelist.json', 'member')) {
    foreach ($player in Read-PlayerFile (Join-Path $Server $role[0])) {
      "lp user $($player.uuid) parent add $($role[1])"
      "scoreboard players set $($player.name) approved 1"
    }
  }
}

Export-ModuleMember -Function Wait-RestartCountdown, Read-PlayerList, Read-PlayerFile, Get-RoleCommands, Read-ServerProperties, Invoke-Rcon, Invoke-Native, Get-PlayerCount, Get-BackupDecision, Enter-Maintenance
