#requires -Version 5
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

try {
  $payload = Read-Lifecycle
  $name = Get-LifecycleResourceId -Payload $payload
  if (-not $name) {
    throw 'No resource id in lifecycle payload.'
  }
  Resolve-Docker
  $paused = ''
  if ($script:DockerViaWsl) {
    $paused = (& wsl.exe -d $script:WslDistro -- docker inspect -f '{{.State.Paused}}' $name | Out-String).Trim()
  }
  else {
    $paused = (& docker inspect -f '{{.State.Paused}}' $name | Out-String).Trim()
  }
  if ($LASTEXITCODE -ne 0) {
    throw "Container $name is not available to suspend."
  }
  if ($paused -ne 'true') {
    Invoke-Docker pause $name | Out-Null
    if ($script:DockerExit -ne 0) {
      throw "docker pause failed for $name."
    }
  }
}
catch {
  Write-ErrLine $_.Exception.Message
  exit 1
}
