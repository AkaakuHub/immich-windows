#requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$services=@{}
$requests=[Collections.Generic.List[string]]::new()

function New-ServiceFixture([string]$Name,[string]$Status,[string[]]$Transitions) {
    $states=[Collections.Generic.Queue[string]]::new()
    foreach ($state in $Transitions) { $states.Enqueue($state) }
    $service=[pscustomobject]@{Name=$Name;Status=$Status;CanStop=$true;Transitions=$states}
    $service | Add-Member ScriptMethod Refresh {
        if ($this.Status -eq 'StopPending' -and $this.Transitions.Count) { $this.Status=$this.Transitions.Dequeue() }
    }
    $service
}

function Get-Service {
    [CmdletBinding()]param([string]$Name)
    $services[$Name]
}

function Stop-Service {
    param($InputObject,[switch]$NoWait)
    if (-not $NoWait -or $InputObject.Status -ne 'Running') { throw 'Unexpected SCM stop request.' }
    $requests.Add($InputObject.Name)
    $InputObject.Status='StopPending'
    if ($InputObject.Name -eq 'ImmichValkey') { throw 'SCM rejected a second stop request while entering StopPending.' }
}

$base=Join-Path ([IO.Path]::GetTempPath()) ('immich-service-shutdown-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $base | Out-Null
try {
    $envFile=Join-Path $base 'immich.env'
    Set-Content -LiteralPath $envFile -Value @('IMMICH_WINDOWS_INSTALL_SCOPE=AllUsers','IMMICH_WINDOWS_REDIS_MODE=BundledValkey')
    $services.ImmichServer=New-ServiceFixture 'ImmichServer' 'StopPending' @('StopPending','Stopped')
    $services.ImmichMachineLearning=New-ServiceFixture 'ImmichMachineLearning' 'Running' @('StopPending','Running','Stopped')
    $services.ImmichValkey=New-ServiceFixture 'ImmichValkey' 'Running' @('StopPending','Stopped')
    & (Join-Path $PSScriptRoot '../runtime/launchers/Stop-Immich.ps1') -EnvFile $envFile -InstallRoot $base -DataRoot $base
    if ($LASTEXITCODE -ne 0 -or @($services.Values | Where-Object Status -ne 'Stopped').Count) { throw 'Shutdown returned without stopping all services.' }
    if (($requests -join ',') -ne 'ImmichMachineLearning,ImmichMachineLearning,ImmichValkey') {
        throw 'Shutdown duplicated a pending request, skipped the ML retry, or changed the service order.'
    }
    Write-Host 'PASS service shutdown: pending stop, interrupted stop, and concurrent stop'
} finally { Remove-Item -LiteralPath $base -Recurse -Force }
