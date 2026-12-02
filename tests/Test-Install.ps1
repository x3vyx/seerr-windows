<#
.SYNOPSIS
  Runs a new installer through everything a PC will do with it, on a throwaway
  CI runner, before the release is published: an update that fails and rolls
  back, an update that works, an uninstall and a fresh install.

  This installs a Windows service, so do not run it on a machine you care about.

.PARAMETER BaselineInstaller
  What is installed before the update: normally the previous release. Without
  it the new installer is updated onto itself.
#>
param(
  [Parameter(Mandatory)] [string]$Installer,
  [Parameter(Mandatory)] [string]$Version,
  [string]$BaselineInstaller = $Installer,
  [string]$BaselineVersion = $Version
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$updater = Join-Path $PSScriptRoot '..\installer\Update-Seerr.ps1'
$appDir = 'C:\Program Files\Seerr'
$dataDir = Join-Path $env:ProgramData 'Seerr'
$serviceParameters = 'HKLM:\SYSTEM\CurrentControlSet\Services\Seerr\Parameters'
$appVersion = $Version -replace '-r\d+$', ''
$baselineAppVersion = $BaselineVersion -replace '-r\d+$', ''

function Assert-True([bool]$Condition, [string]$Message) {
  if (-not $Condition) { throw "FAILED: $Message" }
  Write-Host "ok: $Message"
}

function Invoke-Setup([string]$Path, [string[]]$Arguments) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $process = Start-Process $Path -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $Arguments) -PassThru
  $null = $process.Handle
  Assert-True ($process.WaitForExit(2400000) -and $process.ExitCode -eq 0) `
    "$(Split-Path $Path -Leaf) finished in $([int]$watch.Elapsed.TotalSeconds)s"
}

function Wait-Version([string]$Expected, [int]$Port) {
  $deadline = (Get-Date).AddMinutes(5)
  while ((Get-Date) -lt $deadline) {
    try {
      $status = Invoke-RestMethod "http://127.0.0.1:$Port/api/v1/status" -TimeoutSec 10
      if ($status.version -eq $Expected) { return $status }
    } catch { }
    Start-Sleep -Seconds 2
  }
  throw "Seerr $Expected did not answer on port $Port"
}

function Get-Page([string]$Path, [int]$Port) {
  (Invoke-WebRequest "http://127.0.0.1:$Port$Path" -UseBasicParsing -TimeoutSec 60).StatusCode
}

function Get-ClientId([string]$Folder = $dataDir) {
  (Get-Content (Join-Path $Folder 'settings.json') -Raw | ConvertFrom-Json).clientId
}

function Invoke-Updater([string[]]$Arguments) {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $updater @Arguments | Out-Host
  return $LASTEXITCODE
}

Write-Host "=== Baseline install ($BaselineVersion)"
Invoke-Setup $BaselineInstaller
Wait-Version $baselineAppVersion 5055 | Out-Null
$clientId = Get-ClientId
Assert-True ([bool]$clientId) 'settings.json was created'

Write-Host '=== Failed update must roll back'
# 9.9.9 can never match what the new build reports, so the health check fails
# after a complete install and the rollback runs for real.
$exit = Invoke-Updater @('-InstallerPath', $Installer, '-TargetVersion', '9.9.9',
  '-RollbackInstallerPath', $BaselineInstaller, '-HealthTimeoutSec', '90')
Assert-True ($exit -eq 1) "updater reported a rolled-back update (exit $exit)"
Wait-Version $baselineAppVersion 5055 | Out-Null
Assert-True ((Get-ClientId) -eq $clientId) 'settings survived the rollback'
$state = Get-Content (Join-Path $appDir 'updates\state.json') -Raw | ConvertFrom-Json
Assert-True ($state.failedVersion -eq '9.9.9') 'failed release is remembered'

Write-Host '=== Failed release is skipped on the next run'
$exit = Invoke-Updater @('-InstallerPath', $Installer, '-TargetVersion', '9.9.9',
  '-RollbackInstallerPath', $BaselineInstaller)
Assert-True ($exit -eq 0) 'updater skipped the failed release'

Write-Host '=== Successful update keeps what the user changed on the service'
Set-ItemProperty -Path $serviceParameters -Name AppEnvironmentExtra -Type MultiString `
  -Value 'NODE_ENV=production', "CONFIG_DIRECTORY=$dataDir", 'PORT=5056', 'TZ=America/Sao_Paulo'
Restart-Service Seerr -Force
Wait-Version $baselineAppVersion 5056 | Out-Null

$exit = Invoke-Updater @('-InstallerPath', $Installer, '-TargetVersion', $Version,
  '-RollbackInstallerPath', $BaselineInstaller)
Assert-True ($exit -eq 0) "updater succeeded (exit $exit)"

$status = Wait-Version $appVersion 5056
Assert-True ($status.commitTag -eq "v$appVersion") "commitTag is set ($($status.commitTag))"
Assert-True ((Get-ClientId) -eq $clientId) 'settings survived the update'
$environment = (Get-ItemProperty $serviceParameters).AppEnvironmentExtra
Assert-True ($environment -contains 'TZ=America/Sao_Paulo') 'a variable added by hand survived the update'
$backups = @(Get-ChildItem (Join-Path $dataDir 'backups') -Directory)
Assert-True ($backups.Count -ge 2) "backups were kept ($($backups.Count))"

Write-Host '=== The installed app is complete'
# Each of these loads code nothing else does, so a file the staging step
# missed shows up here instead of on someone's PC.
Assert-True ((Get-Page '/login' 5056) -eq 200) 'web UI renders'
Assert-True ((Get-Page '/api-docs/' 5056) -eq 200) 'API docs render'
Assert-True ((Get-Page '/_next/image?url=%2Fos_logo_filled.png&w=64&q=75' 5056) -eq 200) 'images are resized'
$missing = Select-String -Path (Join-Path $dataDir 'logs\*.log') -Pattern 'Cannot find module|MODULE_NOT_FOUND'
Assert-True (-not $missing) 'no module is missing from the logs'

Write-Host '=== Windows integration'
$service = Get-CimInstance Win32_Service -Filter "Name='Seerr'"
Assert-True ($service.StartName -eq 'NT AUTHORITY\LocalService') "service runs as $($service.StartName)"
Assert-True ($service.StartMode -eq 'Auto') 'service starts with Windows'
$task = Get-ScheduledTask -TaskName 'Seerr Auto Update' -ErrorAction SilentlyContinue
Assert-True ($task.Principal.UserId -eq 'SYSTEM') 'update task runs as SYSTEM'
Assert-True ($task.Actions[0].Arguments -like "*$appDir\Update-Seerr.ps1*") 'update task runs the installed updater'
$uninstall = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{B5F0A1C2-4D9E-4A2A-9A3F-2C4F5E8B7A11}_is1'
Assert-True (Test-Path $uninstall.DisplayIcon) "Installed apps shows the icon ($($uninstall.DisplayIcon))"
Assert-True ($uninstall.DisplayVersion -eq $Version) "Installed apps shows version $($uninstall.DisplayVersion)"
foreach ($legacy in 'node', 'service', 'updater', 'install-service.cmd') {
  Assert-True (-not (Test-Path (Join-Path $appDir $legacy))) "nothing left of the old layout: $legacy"
}
$files = @(Get-ChildItem $appDir -Recurse -File -Force).Count
Assert-True ($files -lt 25000) "install is $files files"

Write-Host '=== Uninstall keeps the data'
$process = Start-Process (Join-Path $appDir 'unins000.exe') -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru
$process.WaitForExit(600000) | Out-Null
$deadline = (Get-Date).AddMinutes(5)
while ((Test-Path $appDir) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
Assert-True (-not (Test-Path $appDir)) 'install folder is gone'
Assert-True (-not (Get-Service Seerr -ErrorAction SilentlyContinue)) 'service is gone'
Assert-True (-not (Get-ScheduledTask -TaskName 'Seerr Auto Update' -ErrorAction SilentlyContinue)) 'update task is gone'
Assert-True (-not (Get-NetFirewallRule -DisplayName 'Seerr' -ErrorAction SilentlyContinue)) 'firewall rule is gone'
Assert-True ((Get-ClientId) -eq $clientId) 'data folder was kept'

Write-Host '=== Fresh install with its own data folder and port, without auto-update'
$custom = 'C:\Seerr Data'
Invoke-Setup $Installer @("/DATADIR=`"$custom`"", '/PORT=5057', '/TASKS=""')
Wait-Version $appVersion 5057 | Out-Null
Assert-True ((Get-Page '/login' 5057) -eq 200) 'web UI renders'
Assert-True ([bool](Get-ClientId $custom)) "settings.json was created in $custom"
Assert-True (-not (Get-ScheduledTask -TaskName 'Seerr Auto Update' -ErrorAction SilentlyContinue)) 'update task was not registered'
$rule = Get-NetFirewallRule -DisplayName 'Seerr' | Get-NetFirewallPortFilter
Assert-True ($rule.LocalPort -eq '5057') "firewall is open on $($rule.LocalPort)"

Write-Host '=== All tests passed'
