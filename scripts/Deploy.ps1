#Requires -Version 7.4
<#
Brings the server on this machine to the state described in server.json, server.lock.json and config/.
Running it again without changes does nothing.

  -DryRun             download, verify and render only; works on any OS and never touches the service
  -ImportPlayersFrom  folder of an older server whose allowlist, ops and bans are copied once.
                      Existing files are never overwritten and their contents are never printed.
#>
param(
  [string]$Root = 'C:\minecraft-by-vincent',
  [string]$ImportPlayersFrom,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$serviceName = 'minecraft'
$account = "NT SERVICE\$serviceName"
$repo = Split-Path $PSScriptRoot
$manifest = Get-Content (Join-Path $repo 'server.json') -Raw | ConvertFrom-Json
$lock = Get-Content (Join-Path $repo 'server.lock.json') -Raw | ConvertFrom-Json

$cache = Join-Path $Root 'cache'
$server = Join-Path $Root 'server'
$serviceDir = Join-Path $Root 'service'
$logs = Join-Path $Root 'logs'
$javaHome = Join-Path $Root 'java' $manifest.java
$propertiesPath = Join-Path $server 'server.properties'
$fingerprintPath = Join-Path $Root 'deployed.sha256'

if (-not $manifest.eula) { throw 'Read https://aka.ms/MinecraftEULA and set "eula": true in server.json to accept it' }
# heap is -Xmx; initialHeap is -Xms and defaults to the same value
$initialHeap = $manifest.initialHeap ?? $manifest.heap
foreach ($size in $manifest.heap, $initialHeap) { if ($size -cnotmatch '^[1-9]\d*[GM]$') { throw 'heap and initialHeap must look like 4G or 4096M' } }
$heapGB = ($manifest.heap -replace 'G$', 'GB' -replace 'M$', 'MB') / 1GB
# Letters and digits only, so the value needs no escaping in server.properties
if ($env:RCON_PASSWORD -cnotmatch '^[A-Za-z0-9]{16,64}$') { throw 'RCON_PASSWORD must be 16 to 64 letters and digits' }

# --- Download and verify everything before touching the running server
function Get-Locked($Item) {
  $path = Join-Path $cache $Item.filename
  if ((Test-Path $path) -and (Get-FileHash $path -Algorithm $Item.algorithm).Hash -eq $Item.hash) { return $path }
  Write-Host "Downloading $($Item.filename)"
  Invoke-WebRequest $Item.url -OutFile "$path.part" -MaximumRetryCount 3 -RetryIntervalSec 5
  if ((Get-FileHash "$path.part" -Algorithm $Item.algorithm).Hash -ne $Item.hash) {
    Remove-Item "$path.part"
    throw "Checksum mismatch for $($Item.filename)"
  }
  Move-Item "$path.part" $path -Force
  $path
}
New-Item -ItemType Directory $cache, $server, $serviceDir, $logs -Force | Out-Null
$javaZip = Get-Locked $lock.java
$serverJar = Get-Locked $lock.server
$winsw = Get-Locked $lock.winsw
$mods = @($lock.mods | ForEach-Object { Get-Locked $_ })

# --- Render configuration
$properties = Read-ServerProperties $propertiesPath
$passwordChanged = $properties['rcon.password'] -cne $env:RCON_PASSWORD
$oldPassword = $properties['rcon.password']
$desired = Read-ServerProperties (Join-Path $repo 'config' 'server.properties')
foreach ($key in $desired.Keys) { $properties[$key] = $desired[$key] }
$properties['rcon.password'] = $env:RCON_PASSWORD
$propertiesText = ($properties.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`n"

# Without a token Simple Discord Link turns itself off
if (-not $env:DISCORD_BOT_TOKEN) { Write-Host 'Discord chat is off: DISCORD_BOT_TOKEN is not set' }
elseif ($env:DISCORD_BOT_TOKEN -notmatch '^[\w.-]+$') { throw 'DISCORD_BOT_TOKEN contains characters no Discord token has' }
$discordText = Get-Content (Join-Path $repo 'config' 'simple-discord-link.toml') -Raw
$discordChannels = [regex]::Matches($discordText, 'ChannelID = "(\d{5,})"') | ForEach-Object { $_.Groups[1].Value }
$discordText = $discordText.Replace('botToken = ""', "botToken = `"$env:DISCORD_BOT_TOKEN`"")

$javaExe = Join-Path $javaHome 'bin' 'java.exe'
$arguments = @("-Xms$initialHeap", "-Xmx$($manifest.heap)") + $manifest.jvmFlags + @('-jar', 'fabric-server.jar', 'nogui')
$escape = { param($text) [Security.SecurityElement]::Escape($text) }
Read-PlayerList (Get-Content (Join-Path $repo 'config' 'players.txt')) | Out-Null
$serviceXml = @"
<service>
  <id>$serviceName</id>
  <name>Minecraft</name>
  <description>Managed by mahn-ke/minecraft-by-vincent; manual changes are overwritten</description>
  <executable>$(& $escape $javaExe)</executable>
  <arguments>$(& $escape ($arguments -join ' '))</arguments>
  <workingdirectory>$(& $escape $server)</workingdirectory>
  <logpath>$(& $escape $logs)</logpath>
  <log mode="roll-by-size"><sizeThreshold>10240</sizeThreshold><keepFiles>5</keepFiles></log>
  <startmode>Automatic</startmode>
  <delayedAutoStart>true</delayedAutoStart>
  <stoptimeout>120 sec</stoptimeout>
  <onfailure action="restart" delay="30 sec"/>
  <onfailure action="restart" delay="120 sec"/>
  <onfailure action="none"/>
</service>
"@
[xml]$serviceXml | Out-Null

$inputs = 'server.json', 'server.lock.json', 'config/server.properties', 'config/server-icon.png', 'config/simple-discord-link.toml', 'config/journeymap-server.json', 'config/players.txt', 'scripts/Deploy.ps1' |
  ForEach-Object { (Get-FileHash (Join-Path $repo $_) -Algorithm SHA256).Hash }
$datapacks = Join-Path $repo 'config' 'datapacks'
$inputs += Get-ChildItem $datapacks -File -Recurse | Sort-Object FullName | ForEach-Object { (Get-FileHash $_ -Algorithm SHA256).Hash }
# The mod encrypts the token in its own file, so a new token is noticed by its hash
$tokenBytes = [Text.Encoding]::UTF8.GetBytes("$env:DISCORD_BOT_TOKEN")
$fingerprint = ($inputs + "discord=$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($tokenBytes)))") -join "`n"

if ($DryRun) {
  Write-Host "Verified $($mods.Count) mods, Java, Fabric and WinSW; configuration renders. Nothing was deployed."
  return
}

# --- Decide whether there is anything to do
if (-not $IsWindows) { throw 'Deploying needs Windows; use -DryRun elsewhere' }
if ($env:DISCORD_BOT_TOKEN) {
  foreach ($channel in $discordChannels) {
    try {
      $response = Invoke-WebRequest "https://discord.com/api/v10/channels/$channel" -Headers @{ Authorization = "Bot $env:DISCORD_BOT_TOKEN" } -UserAgent 'DiscordBot (https://discord.com, 1.0)' -SkipHttpErrorCheck -TimeoutSec 30
      $problem = switch ([int]$response.StatusCode) {
        200 { '' }
        401 {
          if ($env:DISCORD_BOT_TOKEN -match '^[\w-]+\.[\w-]+\.[\w-]+$') { 'Discord rejects DISCORD_BOT_TOKEN: it was mistyped or has been reset since' }
          else { 'DISCORD_BOT_TOKEN is not a bot token, which has three parts separated by dots' }
        }
        403 { "the bot may not see channel $channel" }
        404 { "channel $channel does not exist" }
        default { "Discord answered $_ for channel $channel" }
      }
    } catch { $problem = "Discord is not reachable: $($_.Exception.Message)" }
    if ($problem) { Write-Host "::warning::Discord chat will not work: $problem" } else { Write-Host "The Discord bot can see channel $channel" }
  }
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this elevated' }

$maintenance = Enter-Maintenance ([TimeSpan]::FromMinutes(30))
if (-not $maintenance) { throw 'A backup is still running after 30 minutes' }
try {
  $service = Get-Service $serviceName -ErrorAction SilentlyContinue
  $running = $service -and $service.Status -eq 'Running'
  $deployed = (Test-Path $fingerprintPath) ? (Get-Content $fingerprintPath -Raw).Trim() : ''
  if ($running -and -not $passwordChanged -and -not $ImportPlayersFrom -and $deployed -eq $fingerprint) {
    Write-Host 'Already up to date'
    return
  }

  if (-not $running) {
    $freeGB = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
    # Java needs memory beyond its heap, and the host must keep some for itself
    $neededGB = $heapGB + 2.5
    if ($freeGB -lt $neededGB) { Write-Warning ('Only {0:n1} GB RAM free, about {1:n1} GB needed. Deploying anyway; expect paging.' -f $freeGB, $neededGB) }
    if (Get-NetTCPConnection -State Listen -LocalPort 25565, 25575 -ErrorAction SilentlyContinue) { throw 'Port 25565 or 25575 is already in use' }
  }

  # --- Back up, then stop
  if (Test-Path (Join-Path $server $properties['level-name'])) {
    & (Join-Path $PSScriptRoot 'Backup.ps1') -Root $Root -Tag 'pre-deploy'
  }
  if ($running) {
    try {
      $countdown = Wait-RestartCountdown $oldPassword @(Read-PlayerFile (Join-Path $server 'ops.json')).name
      Write-Host "Restart countdown: $countdown"
      Invoke-Rcon 'save-all flush' $oldPassword | Out-Null
    } catch { Write-Warning "Could not warn players: $($_.Exception.Message)" }
  }
  if ($service) {
    Stop-Service $serviceName
    (Get-Service $serviceName).WaitForStatus('Stopped', [TimeSpan]::FromMinutes(3))
  }

  # From here until the end the deployment is incomplete, so a failed run is never taken for up to date
  Remove-Item $fingerprintPath -ErrorAction SilentlyContinue

  # --- Install files
  if (-not (Test-Path $javaExe)) {
    $unpacked = Join-Path $Root 'java' 'unpack'
    Remove-Item $unpacked -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive $javaZip $unpacked
    Move-Item (Get-ChildItem $unpacked -Directory | Select-Object -First 1).FullName $javaHome
    Remove-Item $unpacked -Recurse -Force
  }
  Copy-Item $serverJar (Join-Path $server 'fabric-server.jar') -Force
  $modsDir = Join-Path $server 'mods'
  New-Item -ItemType Directory $modsDir -Force | Out-Null
  # Only jars are managed; mods may keep data in this folder
  Get-ChildItem $modsDir -File -Filter *.jar | Remove-Item -Force
  Copy-Item -LiteralPath $mods $modsDir
  Set-Content (Join-Path $server 'eula.txt') 'eula=true'
  Copy-Item (Join-Path $repo 'config' 'server-icon.png') $server -Force
  # Without this file JourneyMap makes an account unknown to us one of its admins
  New-Item -ItemType Directory (Join-Path $server 'config') -Force | Out-Null
  Copy-Item (Join-Path $repo 'config' 'journeymap-server.json') (Join-Path $server 'config') -Force
  $worldDatapacks = Join-Path $server $properties['level-name'] 'datapacks'
  New-Item -ItemType Directory $worldDatapacks -Force | Out-Null
  Copy-Item (Join-Path $datapacks '*') $worldDatapacks -Recurse -Force

  if ($ImportPlayersFrom) {
    foreach ($name in 'whitelist.json', 'ops.json', 'banned-players.json', 'banned-ips.json') {
      $source = Join-Path $ImportPlayersFrom $name
      $target = Join-Path $server $name
      if (-not (Test-Path $source)) { Write-Host "$name not found in the old server"; continue }
      # A new server writes these files as empty lists
      if ((Test-Path $target) -and (Get-Content $target -Raw).Trim() -notmatch '^\[\s*\]$') { Write-Host "$name already has entries; kept"; continue }
      Copy-Item $source $target -Force
      Write-Host "$name imported"
    }
  }

  Copy-Item $winsw (Join-Path $serviceDir "$serviceName.exe") -Force
  Set-Content (Join-Path $serviceDir "$serviceName.xml") $serviceXml
  if (-not $service) {
    Invoke-Native { & (Join-Path $serviceDir "$serviceName.exe") install }
  }
  # A virtual account: no password, no rights beyond the ones granted here
  Invoke-Native { sc.exe config $serviceName obj= $account | Out-Null }

  # --- Permissions: the server folder holds the RCON password, so ordinary users cannot read it
  Invoke-Native { icacls $Root /grant "${account}:(OI)(CI)RX" /Q | Out-Null }
  Invoke-Native { icacls $logs /grant "${account}:(OI)(CI)M" /Q | Out-Null }
  Invoke-Native { icacls $server /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' "${account}:(OI)(CI)M" /Q | Out-Null }
  Set-Content $propertiesPath $propertiesText
  $discordDir = Join-Path $server 'config' 'simple-discord-link'
  New-Item -ItemType Directory $discordDir -Force | Out-Null
  Set-Content (Join-Path $discordDir 'simple-discord-link.toml') $discordText

  # --- Firewall: RCON and BlueMap are for this machine only. Block rules win over older allow rules.
  $rules = @(
    @{ Name = 'minecraft-java'; Action = 'Allow'; Protocol = 'TCP'; LocalPort = 25565 }
    @{ Name = 'minecraft-bedrock'; Action = 'Allow'; Protocol = 'UDP'; LocalPort = 19132 }
    # Bedrock clients first find the server over TCP (Geyser's built-in signaling), then play over UDP
    @{ Name = 'minecraft-bedrock-signaling'; Action = 'Allow'; Protocol = 'TCP'; LocalPort = 19132 }
    @{ Name = 'minecraft-rcon-block'; Action = 'Block'; Protocol = 'TCP'; LocalPort = 25575 }
    @{ Name = 'minecraft-bluemap-block'; Action = 'Block'; Protocol = 'TCP'; LocalPort = 8100 }
  )
  foreach ($rule in $rules) {
    if (-not (Get-NetFirewallRule -Name $rule.Name -ErrorAction SilentlyContinue)) {
      New-NetFirewallRule @rule -DisplayName $rule.Name -Direction Inbound | Out-Null
    }
  }

  # --- Start and wait until the server answers
  Start-Service $serviceName
  $deadline = (Get-Date).AddMinutes(8)
  while ($true) {
    Start-Sleep 5
    try { Invoke-Rcon 'list' $env:RCON_PASSWORD | Out-Null; break } catch {
      # Logs contain player names, so they are not copied into the workflow output
      if ((Get-Service $serviceName).Status -eq 'Stopped') { throw "The server stopped during startup; see $server\logs\latest.log" }
      if ((Get-Date) -gt $deadline) { throw "The server did not answer within 8 minutes; see $server\logs\latest.log" }
    }
  }
  if ($manifest.commandsAfterStart) { Invoke-Rcon $manifest.commandsAfterStart $env:RCON_PASSWORD | Out-Null }
  & (Join-Path $PSScriptRoot 'Set-Players.ps1') -Root $Root
  Set-Content $fingerprintPath $fingerprint
  Write-Host "Minecraft $($manifest.minecraft) is running with $($mods.Count) mods"
} finally {
  $maintenance.ReleaseMutex()
  $maintenance.Dispose()
}
