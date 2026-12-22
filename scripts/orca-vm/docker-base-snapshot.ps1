#requires -Version 5
# Builds the local base image. This uses disk on this computer. It does not create a cloud machine.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

try {
  Resolve-Docker
  $state = Get-State
  $tag = [string]$state.snapshotId
  if (-not $tag) {
    throw 'snapshotId is empty in docker-state.json.'
  }
  $context = Convert-ToDockerPath $PSScriptRoot
  $dockerfile = Convert-ToDockerPath (Join-Path $PSScriptRoot 'Dockerfile')
  Write-ErrLine "Building $tag"
  Invoke-Docker build --tag $tag --file $dockerfile $context | Out-Null
  if ($script:DockerExit -ne 0) {
    throw "docker build failed for $tag."
  }

  Resolve-Docker
  if ($script:DockerViaWsl) {
    $entry = (& wsl.exe -d $script:WslDistro -- docker image inspect $tag --format '{{json .Config.Entrypoint}}' | Out-String).Trim()
  }
  else {
    $entry = (& docker image inspect $tag --format '{{json .Config.Entrypoint}}' | Out-String).Trim()
  }
  if ($entry -notmatch 'orca-docker-ssh-entrypoint') {
    throw "Image entrypoint is $entry. Expected orca-docker-ssh-entrypoint."
  }

  $keys = Ensure-KeyPair
  $pubText = ([System.IO.File]::ReadAllText($keys.Public)).Trim() + "`n"
  $b64 = [Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($pubText))
  $left = 'orca-base-hostkey-a'
  $right = 'orca-base-hostkey-b'
  Invoke-Docker rm -f $left $right | Out-Null
  foreach ($probe in @($left, $right)) {
    Invoke-Docker run -d --name $probe -p '127.0.0.1::22' -e "ORCA_SSH_PUBLIC_KEY_B64=$b64" $tag
    if ($script:DockerExit -ne 0) {
      throw "Could not start host-key probe $probe."
    }
  }
  $keyA = Get-ContainerHostKey -Name $left
  $keyB = Get-ContainerHostKey -Name $right
  Invoke-Docker rm -f $left $right *> $null
  if (-not $keyA -or -not $keyB -or $keyA -eq $keyB) {
    throw 'The base image reused one SSH host key. Each container must generate its own.'
  }
  Write-ErrLine 'Base image is ready. Host keys differ across containers.'
  $stateJson = Get-Content -Raw -Path (Get-StatePath)
  [Console]::Out.WriteLine($stateJson.Trim())
}
catch {
  Invoke-Docker rm -f 'orca-base-hostkey-a' 'orca-base-hostkey-b' *> $null
  Write-ErrLine $_.Exception.Message
  exit 1
}
