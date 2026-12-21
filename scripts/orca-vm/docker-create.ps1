#requires -Version 5
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$created = $false
$name = $null
try {
  Resolve-Docker
  $state = Get-State
  $image = [string]$state.snapshotId
  if (-not $image) {
    throw 'snapshotId is empty. Run scripts/orca-vm/docker-base-snapshot.cmd first.'
  }
  if (-not (Test-ImagePresent -Image $image)) {
    throw "Docker image $image is missing. Run scripts/orca-vm/docker-base-snapshot.cmd first."
  }

  $keys = Ensure-KeyPair
  $name = Get-ContainerName -RecipeId $env:ORCA_RECIPE_ID -InstanceId $env:ORCA_VM_INSTANCE_ID
  $projectRoot = [string]$state.projectRoot
  $username = [string]$state.username
  $repoUrl = if ($env:ORCA_REPO_URL) { $env:ORCA_REPO_URL } else { [string]$state.repoUrl }
  $repoRef = if ($env:ORCA_REPO_REF) { $env:ORCA_REPO_REF } elseif ($env:ORCA_REPO_BRANCH) { $env:ORCA_REPO_BRANCH } else { [string]$state.repoRef }

  Invoke-Docker inspect $name --format '{{.State.Status}}' | Out-Null
  if ($script:DockerExit -ne 0) {
    $publish = if ($script:DockerViaWsl) { '0.0.0.0::22' } else { '127.0.0.1::22' }
    $pubText = ([System.IO.File]::ReadAllText($keys.Public)).Trim() + "`n"
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($pubText))
    Invoke-Docker run -d --name $name -p $publish -e "ORCA_SSH_PUBLIC_KEY_B64=$b64" $image
    if ($script:DockerExit -ne 0) {
      throw "docker run failed for $name."
    }
    $created = $true
  }

  $port = Wait-ContainerSsh -Name $name
  $sshHost = Resolve-SshEndpoint -Name $name -Port $port
  $hostKey = Get-ContainerHostKey -Name $name
  Update-KnownHost -HostName $sshHost -Port $port -KeyLine $hostKey | Out-Null
  Sync-ContainerRepo -Name $name -RepoUrl $repoUrl -RepoRef $repoRef -ProjectRoot $projectRoot

  $json = New-RecipeResult -Name $name -SshHost $sshHost -Port $port -IdentityFile $keys.Private -ProjectRoot $projectRoot -Username $username -HostKey $hostKey
  Write-RecipeResult -Json $json
}
catch {
  if ($created -and $name) {
    Invoke-Docker rm -f $name *> $null
  }
  Write-ErrLine $_.Exception.Message
  exit 1
}
