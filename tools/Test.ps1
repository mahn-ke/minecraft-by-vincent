# Checks that need no Windows: scripts parse, downloads match the lock, configuration renders, RCON works.
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
foreach ($file in Get-ChildItem (Join-Path $repo 'scripts'), $PSScriptRoot -File -Include *.ps1, *.psm1 -Recurse) {
  $errors = $null
  [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors) | Out-Null
  if ($errors) { throw "$($file.Name): $($errors[0].Message)" }
}

# RCON against a stand-in server that records what it receives
Import-Module (Join-Path $repo 'scripts' 'Common.psm1') -Force
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$listener.Start()
$job = Start-ThreadJob -ArgumentList $listener {
  param($listener)
  $client = $listener.AcceptTcpClient(); $stream = $client.GetStream()
  foreach ($n in 1..3) {
    $head = [byte[]]::new(4); $stream.ReadExactly($head, 0, 4)
    $body = [byte[]]::new([BitConverter]::ToInt32($head, 0)); $stream.ReadExactly($body, 0, $body.Length)
    [Text.Encoding]::UTF8.GetString($body, 8, $body.Length - 10)
    $stream.Write($head, 0, 4); $stream.Write($body, 0, $body.Length)
  }
  $client.Dispose()
}
$replies = Invoke-Rcon 'save-off', 'save-all flush' 'example' $listener.LocalEndpoint.Port
$received = $job | Receive-Job -Wait -AutoRemoveJob
$listener.Stop()
if (($received -join '|') -ne 'example|save-off|save-all flush' -or ($replies -join '|') -ne 'save-off|save-all flush') { throw 'RCON round trip failed' }

# Nightly backup schedule, in winter (UTC+1) and summer (UTC+2)
$cases = @(
  @('2027-01-10T23:45', '', 0, 'Closed'), @('2027-01-11T00:00', '', 0, 'Backup'), @('2027-01-11T00:00', '', 2, 'Wait'),
  @('2027-01-11T03:45', '', $null, 'Wait'), @('2027-01-11T04:00', '', 2, 'Backup'), @('2027-01-11T04:00', '2027-01-11', 0, 'Done'),
  @('2027-01-11T00:15', '2027-01-10', 0, 'Backup'), @('2027-07-10T22:45', '', 0, 'Closed'), @('2027-07-10T23:00', '', 0, 'Backup'),
  @('2027-07-11T03:00', '', 1, 'Backup'), @('2027-07-11T05:00', '', 0, 'Closed')
)
foreach ($case in $cases) {
  $utc = [datetime]::SpecifyKind([datetime]::Parse($case[0], [cultureinfo]::InvariantCulture), 'Utc')
  $action = (Get-BackupDecision $utc $case[1] $case[2]).Action
  if ($action -ne $case[3]) { throw "Backup decision for $($case -join ', ') was $action" }
}
if ((Get-PlayerCount 'There are 0 of a max of 10 players online: ') -ne 0 -or (Get-PlayerCount 'There are 12 of a max of 20 players online: a') -ne 12 -or $null -ne (Get-PlayerCount 'other')) { throw 'Player count is misread' }

# Player lists and the roles derived from them
$players = Read-PlayerList "Example_One`top", "Example_Two`tjoined", "Example_Two`tjoined", '', "Example_Three`tbanned"
if (($players.Values -join ',') -ne 'op,joined,banned') { throw 'Player list is misread' }
foreach ($bad in @('Example_One;stop	op'), @('Example_One	admin'), @('Example_One	op', 'Example_One	banned')) {
  $failed = $false
  try { Read-PlayerList $bad | Out-Null } catch { $failed = $true; if ("$_" -match 'Example') { throw 'A player name is in an error message' } }
  if (-not $failed) { throw 'A bad player list was accepted' }
}

# The dry run uses a copy with the EULA gate open, because it never starts the server
$work = Join-Path ([IO.Path]::GetTempPath()) "minecraft-test-$PID"
try {
  New-Item -ItemType Directory $work | Out-Null
  Copy-Item (Join-Path $repo 'server.json'), (Join-Path $repo 'server.lock.json'), (Join-Path $repo 'config'), (Join-Path $repo 'scripts') $work -Recurse
  $manifestPath = Join-Path $work 'server.json'
  (Get-Content $manifestPath -Raw) -replace '"eula": false', '"eula": true' | Set-Content $manifestPath
  $env:RCON_PASSWORD = 'exampleExample123'
  foreach ($value in '', 'example') {
    $env:DISCORD_BOT_TOKEN = $env:DISCORD_CHANNEL_ID = $value
    & (Join-Path $work 'scripts' 'Deploy.ps1') -Root (Join-Path $work 'root') -DryRun
  }
} finally {
  Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'All checks passed'
