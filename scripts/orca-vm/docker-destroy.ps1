#requires -Version 5
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

try {
  $payload = Read-Lifecycle
  $name = Get-LifecycleResourceId -Payload $payload
  if (-not $name) {
    throw 'No resource id in lifecycle payload, and no instance id to rebuild the container name.'
  }
  Resolve-Docker
  Invoke-Docker rm -f $name | Out-Null
  if ($script:DockerExit -ne 0) {
    throw "docker rm failed for $name."
  }
  if ($payload -and $payload.recipeResult -and $payload.recipeResult.userData) {
    $data = $payload.recipeResult.userData
    if ($data.sshHost -and $data.sshPort) {
      Remove-KnownHost -HostName ([string]$data.sshHost) -Port ([int]$data.sshPort)
    }
  }
}
catch {
  Write-ErrLine $_.Exception.Message
  exit 1
}
