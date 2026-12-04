#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$EnvFile = 'C:\ProgramData\Immich\immich.env',
    [string]$DataRoot = 'C:\ProgramData\Immich',
    [string]$InstallRoot = 'C:\Program Files\Immich'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Load-ImmichEnv.ps1') -EnvFile $EnvFile
$redisMode = $env:IMMICH_WINDOWS_REDIS_MODE

$shouldStopValkey = $redisMode -eq 'BundledValkey'
if ($env:IMMICH_WINDOWS_INSTALL_SCOPE -eq 'CurrentUser') {
    $processNames = @('ImmichServer','ImmichMachineLearning')
    if ($shouldStopValkey) {
        $processNames += 'ImmichValkey'
    }
    foreach ($name in $processNames) {
        $process = Get-ImmichUserProcess -InstallRoot $InstallRoot -DataRoot $DataRoot -Name $name
        if ($name -eq 'ImmichValkey') {
            if ($process) {
                $valkeyCli = Join-Path $InstallRoot 'current\dependencies\valkey\valkey-cli.exe'
                Invoke-ImmichValkey -Executable $valkeyCli -Hostname $env:REDIS_HOSTNAME -Port $env:REDIS_PORT -Password $env:REDIS_PASSWORD -Username $env:REDIS_USERNAME -Command @('shutdown','save') | Out-Null
                if (-not $process.WaitForExit(30000)) { throw 'Valkey did not finish its graceful save and shutdown.' }
            }
        }
        $pidFile = Join-Path $DataRoot "services\$name.pid"
        if (-not (Test-Path -LiteralPath $pidFile)) { continue }
        if ($process -and -not $process.HasExited) {
            & taskkill.exe /PID $process.Id /T /F | Out-Host
            if ($LASTEXITCODE -ne 0 -and -not $process.HasExited) { throw "Could not stop process tree $name." }
            if (-not $process.WaitForExit(30000)) { throw "Process $name did not stop." }
        }
        Remove-Item -LiteralPath $pidFile -Force
    }
} elseif ($env:IMMICH_WINDOWS_INSTALL_SCOPE -eq 'AllUsers') {
    $names=@('ImmichServer','ImmichMachineLearning')
    if ($shouldStopValkey) { $names += 'ImmichValkey' }
    foreach ($name in $names) {
        $service=Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $service) { continue }
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $attempts=0
        $lastRequest=[TimeSpan]::Zero
        while ($true) {
            $service.Refresh()
            if ($service.Status -eq 'Stopped') { break }
            if ($timer.Elapsed.TotalSeconds -ge 90) {
                throw "Service '$name' did not stop within 90 seconds (state: $($service.Status))."
            }
            if ($service.Status -in @('Running','Paused') -and $service.CanStop -and
                ($attempts -eq 0 -or ($attempts -eq 1 -and ($timer.Elapsed - $lastRequest).TotalSeconds -ge 2))) {
                $attempts++
                $lastRequest=$timer.Elapsed
                try { Stop-Service -InputObject $service -NoWait }
                catch {
                    $service.Refresh()
                    if ($service.Status -notin @('Stopped','StopPending')) { throw }
                }
            }
            Start-Sleep -Milliseconds 250
        }
    }
} else {
    throw "Unsupported IMMICH_WINDOWS_INSTALL_SCOPE: $($env:IMMICH_WINDOWS_INSTALL_SCOPE)"
}

# Native process races that are verified as already exited are successful stops.
exit 0
