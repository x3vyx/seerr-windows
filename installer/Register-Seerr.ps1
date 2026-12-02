<#
.SYNOPSIS
  Registers Seerr with Windows: the service, the firewall rule and the update
  task. Run elevated by Setup after it has copied the files.

.DESCRIPTION
  The service is always removed and created again, so it ends up the same no
  matter what an older version left behind. Environment variables someone added
  to it by hand are carried over.

  Exit codes: 0 Seerr answers, 3 registered but not answering yet, 1 failed.

  Must stay compatible with Windows PowerShell 5.1 and stay pure ASCII (5.1
  reads BOM-less files as ANSI).

.PARAMETER Remove
  Undo everything instead. Used by the uninstaller. The data folder is kept.
#>
[CmdletBinding()]
param(
  [string]$DataDir,
  [int]$Port = 5055,
  [switch]$AutoUpdate,
  [switch]$Remove,
  [int]$StartTimeoutSec = 120
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ServiceName = 'Seerr'
$TaskName = 'Seerr Auto Update'
$Nssm = Join-Path $PSScriptRoot 'nssm.exe'
$Parameters = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName\Parameters"
$LocalService = '*S-1-5-19'

# Native tools write to stderr freely, which 5.1 turns into a terminating error
# under 'Stop' as soon as the stream is redirected.
function Invoke-Tool([string]$File, [string[]]$Arguments, [switch]$IgnoreExitCode) {
  $ErrorActionPreference = 'Continue'
  $output = (& $File @Arguments 2>&1 | Out-String) -replace "`0", ''   # nssm prints UTF-16
  if ($LASTEXITCODE -ne 0 -and -not $IgnoreExitCode) {
    throw "$(Split-Path $File -Leaf) $($Arguments -join ' ') failed with exit ${LASTEXITCODE}: $($output.Trim())"
  }
}

function Remove-SeerrService {
  if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) { return }
  Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
  Invoke-Tool $Nssm @('remove', $ServiceName, 'confirm')
}

function Remove-FirewallRule {
  Invoke-Tool 'netsh.exe' @('advfirewall', 'firewall', 'delete', 'rule', "name=$ServiceName") -IgnoreExitCode
}

function Remove-UpdateTask {
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
}

if ($Remove) {
  Remove-SeerrService
  Remove-FirewallRule
  Remove-UpdateTask
  exit 0
}

if (-not $DataDir) { throw '-DataDir is required.' }

$environment = [ordered]@{}
foreach ($entry in @((Get-ItemProperty -Path $Parameters -ErrorAction SilentlyContinue).AppEnvironmentExtra)) {
  if ($entry -match '^([^=]+)=(.*)$') { $environment[$Matches[1]] = $Matches[2] }
}
$environment['NODE_ENV'] = 'production'
$environment['CONFIG_DIRECTORY'] = $DataDir
$environment['PORT'] = "$Port"

Remove-SeerrService

# --- folders ----------------------------------------------------------------

# Links the build could not put in the installer. See build\stage.mjs.
$app = Join-Path $PSScriptRoot 'app'
foreach ($line in Get-Content (Join-Path $app 'junctions.txt')) {
  $link, $target = $line.Split('|')
  $link = Join-Path $app $link
  if (Test-Path $link) { continue }
  New-Item -ItemType Directory -Path (Split-Path $link) -Force | Out-Null
  New-Item -ItemType Junction -Path $link -Target (Join-Path $app $target) | Out-Null
}

$logs = Join-Path $DataDir 'logs'
foreach ($folder in $DataDir, (Join-Path $DataDir 'db'), $logs) {
  if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
}

# Seerr is reachable from the network, so it does not run as SYSTEM. Local
# Service can write to the data folder and to the image cache Next.js keeps
# inside the app folder, and to nothing else.
$imageCache = Join-Path $app '.next\cache'
if (-not (Test-Path $imageCache)) { New-Item -ItemType Directory -Path $imageCache -Force | Out-Null }
foreach ($folder in $DataDir, $imageCache) {
  Invoke-Tool 'icacls.exe' @($folder, '/grant', "${LocalService}:(OI)(CI)M", '/Q')
}

# --- service ----------------------------------------------------------------

Invoke-Tool $Nssm @('install', $ServiceName, (Join-Path $PSScriptRoot 'node.exe'), 'dist\index.js')
$settings = [ordered]@{
  AppDirectory    = $app
  DisplayName     = 'Seerr'
  Description     = 'Seerr media request manager'
  Start           = 'SERVICE_AUTO_START'
  ObjectName      = 'NT AUTHORITY\LocalService'
  AppNoConsole    = '1'
  AppStdout       = Join-Path $logs 'service-stdout.log'
  AppStderr       = Join-Path $logs 'service-stderr.log'
  AppRotateFiles  = '1'
  AppRotateOnline = '1'
  AppRotateBytes  = '10485760'
  AppRestartDelay = '5000'
}
foreach ($setting in $settings.GetEnumerator()) {
  Invoke-Tool $Nssm @('set', $ServiceName, $setting.Key, $setting.Value)
}
# Written directly: values with spaces or quotes do not survive nssm's command line.
Set-ItemProperty -Path $Parameters -Name AppEnvironmentExtra -Type MultiString `
  -Value @($environment.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })

# --- firewall ---------------------------------------------------------------

Remove-FirewallRule
Invoke-Tool 'netsh.exe' @('advfirewall', 'firewall', 'add', 'rule', "name=$ServiceName",
  'dir=in', 'action=allow', 'protocol=TCP', "localport=$Port")

# --- update task ------------------------------------------------------------

if ($AutoUpdate) {
  $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $script = Join-Path $PSScriptRoot 'Update-Seerr.ps1'
  $action = New-ScheduledTaskAction -Execute $powershell `
    -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
  $trigger = New-ScheduledTaskTrigger -Daily -At '04:00'
  # StartWhenAvailable catches up after a night with the PC off. The time limit
  # must stay above an update plus a rollback, because a task killed halfway
  # would leave Seerr stopped.
  $taskSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  # Replacing the definition does not stop a running instance, so this is safe
  # from inside an update the task itself started.
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $taskSettings -Principal $principal -Force `
    -Description 'Installs new Seerr releases, with backup and automatic rollback.' | Out-Null
} else {
  Remove-UpdateTask
}

# --- start ------------------------------------------------------------------

Start-Service -Name $ServiceName
$deadline = (Get-Date).AddSeconds($StartTimeoutSec)
while ((Get-Date) -lt $deadline) {
  try {
    $null = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/api/v1/status" -UseBasicParsing -TimeoutSec 5
    exit 0
  } catch {
    Start-Sleep -Seconds 1
  }
}
exit 3
