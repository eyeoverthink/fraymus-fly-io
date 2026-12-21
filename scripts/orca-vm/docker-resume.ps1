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
    throw "Container $name is not available to resume."
  }
  if ($paused -eq 'true') {
    Invoke-Docker unpause $name | Out-Null
    if ($script:DockerExit -ne 0) {
      throw "docker unpause failed for $name."
    }
  }

  $state = Get-State
  $keys = Ensure-KeyPair
  $port = Get-PublishedSshPort -Name $name
  $sshHost = Resolve-SshEndpoint -Name $name -Port $port
  $hostKey = Get-ContainerHostKey -Name $name
  Update-KnownHost -HostName $sshHost -Port $port -KeyLine $hostKey | Out-Null
  $json = New-RecipeResult -Name $name -SshHost $sshHost -Port $port -IdentityFile $keys.Private -ProjectRoot ([string]$state.projectRoot) -Username ([string]$state.username) -HostKey $hostKey
  Write-RecipeResult -Json $json
}
catch {
  Write-ErrLine $_.Exception.Message
  exit 1
}
