#Requires -Version 7.4
<#
Applies a list of players to the running server. Deploy.ps1 does this on every deploy.

  -Path   text file with one "name<TAB>status" per line; status is op, joined or banned.
          Names are not printed, because workflow logs can be public.
#>
param(
  [string]$Path = (Join-Path (Split-Path $PSScriptRoot) 'config' 'players.txt'),
  [string]$Root = 'C:\minecraft-by-vincent',
  [int]$Port = 25575
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$players = Read-PlayerList (Get-Content $Path)
$server = Join-Path $Root 'server'
$password = (Read-ServerProperties (Join-Path $server 'server.properties'))['rcon.password']
$commands = @{ op = 'op'; joined = 'whitelist add'; banned = 'ban' }
if ($players.Count) { Invoke-Rcon @($players.Keys | ForEach-Object { "$($commands[$players[$_]]) $_" }) $password $Port | Out-Null }
$roles = @(Get-RoleCommands $server)
if ($roles) { Invoke-Rcon $roles $password $Port | Out-Null }

# The server looks names up at Mojang and skips those it cannot find
$files = @{ op = 'ops.json'; joined = 'whitelist.json'; banned = 'banned-players.json' }
$missing = 0
foreach ($status in $files.Keys) {
  $known = @(Read-PlayerFile (Join-Path $server $files[$status])).name
  $wanted = @($players.Keys | Where-Object { $players[$_] -eq $status })
  $absent = @($wanted | Where-Object { $_ -notin $known }).Count
  Write-Host "${status}: $($wanted.Count - $absent) of $($wanted.Count) applied"
  $missing += $absent
}
if ($missing) { Write-Warning "$missing names were not accepted; check their spelling" }
