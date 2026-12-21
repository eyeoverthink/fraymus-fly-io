# Shared helpers for the local Docker recipe. Progress goes to stderr.
# The success stream stays empty so create/resume can print one JSON object.

# Continue: docker and wsl write diagnostics to stderr, and Stop would abort before the exit code is checked.
$ErrorActionPreference = 'Continue'

function Write-ErrLine {
  param([string]$Message)
  [Console]::Error.WriteLine($Message)
}

function Get-RecipeRoot {
  return (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

function Get-StatePath {
  return Join-Path $PSScriptRoot 'docker-state.json'
}

function Get-State {
  $path = Get-StatePath
  if (-not (Test-Path $path)) {
    throw "Missing state file: $path"
  }
  return Get-Content -Raw -Path $path | ConvertFrom-Json
}

function Update-State {
  param([hashtable]$Values)
  $path = Get-StatePath
  $current = @{}
  if (Test-Path $path) {
    $parsed = Get-Content -Raw -Path $path | ConvertFrom-Json
    foreach ($prop in $parsed.PSObject.Properties) {
      $current[$prop.Name] = $prop.Value
    }
  }
  foreach ($key in $Values.Keys) {
    $current[$key] = $Values[$key]
  }
  $json = $current | ConvertTo-Json -Depth 6
  [System.IO.File]::WriteAllText($path, $json.Trim() + "`n")
}

function Resolve-Docker {
  if ($script:DockerResolved) {
    return
  }
  $docker = Get-Command docker -ErrorAction SilentlyContinue
  if ($docker) {
    & docker info --format '{{.ServerVersion}}' *> $null
    if ($LASTEXITCODE -eq 0) {
      $script:DockerViaWsl = $false
      $script:WslDistro = ''
      $script:DockerResolved = $true
      return
    }
  }

  $running = @()
  foreach ($line in @(wsl.exe -l -v)) {
    $clean = (($line -replace "`0", '')).Trim()
    if ($clean -match '^\*?\s*(\S+)\s+Running\b') {
      $running += $Matches[1]
    }
  }
  foreach ($name in $running) {
    if ($name -match 'docker-desktop') {
      continue
    }
    & wsl.exe -d $name -- docker info --format '{{.ServerVersion}}' *> $null
    if ($LASTEXITCODE -eq 0) {
      $script:DockerViaWsl = $true
      $script:WslDistro = $name
      $script:DockerResolved = $true
      Write-ErrLine "Using Docker in WSL distro $name."
      return
    }
  }
  throw 'Docker is not running. Start Docker Desktop, or a WSL distro whose dockerd is already up.'
}

function Invoke-Docker {
  # No param() block: -e, -f, and -d must reach docker, not PowerShell common parameters.
  Resolve-Docker
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    if ($script:DockerViaWsl) {
      $output = & wsl.exe -d $script:WslDistro -- docker @args 2>&1
    }
    else {
      $output = & docker @args 2>&1
    }
    $script:DockerExit = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $previous
  }
  foreach ($line in @($output)) {
    $text = if ($line -is [System.Management.Automation.ErrorRecord]) { $line.ToString() } else { "$line" }
    if ($text -and $text -ne 'System.Management.Automation.RemoteException') {
      Write-ErrLine $text
    }
  }
}

function Invoke-DockerText {
  Resolve-Docker
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    if ($script:DockerViaWsl) {
      $output = & wsl.exe -d $script:WslDistro -- docker @args 2>&1
    }
    else {
      $output = & docker @args 2>&1
    }
    $script:DockerExit = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $previous
  }
  return (($output | Out-String).Trim())
}

function Convert-ToDockerPath {
  param([string]$Path)
  Resolve-Docker
  $full = (Resolve-Path $Path).Path
  if (-not $script:DockerViaWsl) {
    return $full
  }
  # wsl.exe treats backslashes as escapes, so map the drive letter here.
  if ($full -notmatch '^([A-Za-z]):\\(.*)$') {
    throw "Could not convert path for WSL Docker: $full"
  }
  $drive = $Matches[1].ToLowerInvariant()
  $rest = ($Matches[2] -replace '\\', '/')
  return "/mnt/$drive/$rest"
}

function Get-WslAddress {
  Resolve-Docker
  if (-not $script:DockerViaWsl) {
    return '127.0.0.1'
  }
  $raw = & wsl.exe -d $script:WslDistro -- hostname -I
  $ip = (($raw | Out-String).Trim() -split '\s+')[0]
  if (-not $ip) {
    throw 'Could not read the WSL address for the Docker host.'
  }
  return $ip
}

function Test-TcpPort {
  param([string]$HostName, [int]$Port)
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $wait = $client.BeginConnect($HostName, $Port, $null, $null)
    $ok = $wait.AsyncWaitHandle.WaitOne(2000, $false)
    if (-not $ok) {
      return $false
    }
    $client.EndConnect($wait)
    return $true
  }
  catch {
    return $false
  }
  finally {
    $client.Close()
  }
}

function Get-ContainerName {
  param([string]$RecipeId, [string]$InstanceId)
  $recipe = if ($RecipeId) { $RecipeId } else { 'local-docker' }
  $instance = if ($InstanceId) { $InstanceId } else { 'manual' }
  $raw = "orca-$recipe-$instance".ToLowerInvariant()
  $clean = [regex]::Replace($raw, '[^a-z0-9._-]', '-')
  $clean = $clean.Trim('-.')
  if ($clean.Length -gt 63) {
    $clean = $clean.Substring(0, 63).Trim('-.')
  }
  if ($clean -notmatch '^[a-z0-9]') {
    $clean = "c$clean"
  }
  return $clean
}

function Ensure-KeyPair {
  $dir = Join-Path $PSScriptRoot 'keys'
  if (-not (Test-Path $dir)) {
    New-Item -ItemType Directory -Path $dir | Out-Null
  }
  $private = Join-Path $dir 'id_ed25519'
  $public = Join-Path $dir 'id_ed25519.pub'
  if ((Test-Path $private) -and (Test-Path $public)) {
    return @{ Private = (Resolve-Path $private).Path; Public = (Resolve-Path $public).Path }
  }
  $sshKeygen = Get-Command ssh-keygen -ErrorAction SilentlyContinue
  if (-not $sshKeygen) {
    throw 'ssh-keygen is not on PATH. Install OpenSSH Client and retry.'
  }
  # Windows OpenSSH drops an empty -N from PowerShell and then rejects the command.
  & cmd.exe /c "ssh-keygen -q -t ed25519 -N `"`" -f `"$private`" -C fraymus-fly-io-orca >nul 2>&1"
  if ($LASTEXITCODE -ne 0) {
    throw 'ssh-keygen failed while creating the recipe key.'
  }
  return @{ Private = (Resolve-Path $private).Path; Public = (Resolve-Path $public).Path }
}

function Read-Lifecycle {
  $raw = [Console]::In.ReadToEnd()
  if (-not $raw -or -not $raw.Trim()) {
    return $null
  }
  return $raw | ConvertFrom-Json
}

function Get-LifecycleResourceId {
  param($Payload)
  if ($Payload -and $Payload.recipeResult -and $Payload.recipeResult.userData -and $Payload.recipeResult.userData.resourceId) {
    return [string]$Payload.recipeResult.userData.resourceId
  }
  if ($Payload -and $Payload.instanceId) {
    $recipeId = if ($Payload.recipeId) { [string]$Payload.recipeId } else { $env:ORCA_RECIPE_ID }
    return Get-ContainerName -RecipeId $recipeId -InstanceId ([string]$Payload.instanceId)
  }
  return $null
}

function Test-ImagePresent {
  param([string]$Image)
  Invoke-Docker image inspect $Image --format '{{.Id}}' | Out-Null
  return ($script:DockerExit -eq 0)
}

function Get-PublishedSshPort {
  param([string]$Name)
  $text = Invoke-DockerText port $Name '22/tcp'
  if ($script:DockerExit -ne 0) {
    throw "Container $Name has no published SSH port."
  }
  $line = ($text -split '\r?\n')[0]
  if ($line -notmatch ':(\d+)\s*$') {
    throw "Could not parse published SSH port from: $line"
  }
  return [int]$Matches[1]
}

function Get-ContainerHostKey {
  param([string]$Name)
  # sshd's entrypoint generates host keys after the container id is printed.
  for ($i = 0; $i -lt 20; $i++) {
    $text = Invoke-DockerText exec $Name cat /etc/ssh/ssh_host_ed25519_key.pub
    if ($script:DockerExit -eq 0 -and $text -match '^ssh-ed25519 ') {
      return ($text -split '\r?\n')[0].Trim()
    }
    Start-Sleep -Seconds 1
  }
  throw "Could not read the container host key for $Name."
}

function Update-KnownHost {
  param([string]$HostName, [int]$Port, [string]$KeyLine)
  $sshDir = Join-Path $env:USERPROFILE '.ssh'
  if (-not (Test-Path $sshDir)) {
    New-Item -ItemType Directory -Path $sshDir | Out-Null
  }
  $known = Join-Path $sshDir 'known_hosts'
  if (-not (Test-Path $known)) {
    New-Item -ItemType File -Path $known | Out-Null
  }
  $endpoint = "[${HostName}]:$Port"
  $sshKeygen = Get-Command ssh-keygen -ErrorAction SilentlyContinue
  if ($sshKeygen) {
    & ssh-keygen -R $endpoint -f $known *> $null
  }
  $parts = $KeyLine.Trim() -split '\s+'
  if ($parts.Count -lt 2) {
    throw 'Container host key was not an OpenSSH public key line.'
  }
  $entry = "$endpoint $($parts[0]) $($parts[1])"
  Add-Content -Path $known -Value $entry -Encoding ascii
  return $entry
}

function Remove-KnownHost {
  param([string]$HostName, [int]$Port)
  $known = Join-Path $env:USERPROFILE '.ssh\known_hosts'
  if (-not (Test-Path $known)) {
    return
  }
  $endpoint = "[${HostName}]:$Port"
  $sshKeygen = Get-Command ssh-keygen -ErrorAction SilentlyContinue
  if ($sshKeygen) {
    & ssh-keygen -R $endpoint -f $known *> $null
  }
}

function Wait-ContainerSsh {
  param([string]$Name)
  for ($i = 0; $i -lt 30; $i++) {
    Resolve-Docker
    if ($script:DockerViaWsl) {
      & wsl.exe -d $script:WslDistro -- docker exec $Name true *> $null
    }
    else {
      & docker exec $Name true *> $null
    }
    if ($LASTEXITCODE -eq 0) {
      $port = Get-PublishedSshPort -Name $Name
      return $port
    }
    Start-Sleep -Seconds 1
  }
  throw "Container $Name did not start sshd."
}

function Get-GitHubToken {
  if ($env:GH_TOKEN -and $env:GH_TOKEN.Trim()) {
    return $env:GH_TOKEN.Trim()
  }
  if ($env:GITHUB_TOKEN -and $env:GITHUB_TOKEN.Trim()) {
    return $env:GITHUB_TOKEN.Trim()
  }
  $token = & gh auth token
  if ($LASTEXITCODE -ne 0 -or -not $token) {
    throw 'No GitHub token. Set GH_TOKEN, or log in with gh auth login.'
  }
  return (($token | Out-String).Trim())
}

function Sync-ContainerRepo {
  param([string]$Name, [string]$RepoUrl, [string]$RepoRef, [string]$ProjectRoot)
  $token = Get-GitHubToken
  $scriptPath = Convert-ToDockerPath (Join-Path $PSScriptRoot 'sync-repo.sh')
  Invoke-Docker cp $scriptPath "${Name}:/tmp/sync-repo.sh"
  if ($script:DockerExit -ne 0) {
    throw 'Could not copy sync-repo.sh into the container.'
  }
  $envFile = "REPO_URL=$RepoUrl`nREPO_REF=$RepoRef`nPROJECT_ROOT=$ProjectRoot`nGH_TOKEN_FILE=/tmp/gh-token`n"
  # Write UTF-8 files and docker cp them. A PowerShell pipe would send UTF-16 to wsl.exe.
  $keyDir = Join-Path $PSScriptRoot 'keys'
  if (-not (Test-Path $keyDir)) {
    New-Item -ItemType Directory -Path $keyDir | Out-Null
  }
  $utf8 = New-Object System.Text.UTF8Encoding $false
  $envLocal = Join-Path $keyDir 'sync-env'
  $tokenLocal = Join-Path $keyDir 'gh-token'
  try {
    [System.IO.File]::WriteAllText($envLocal, $envFile, $utf8)
    [System.IO.File]::WriteAllText($tokenLocal, $token, $utf8)
    Invoke-Docker cp (Convert-ToDockerPath $envLocal) "${Name}:/tmp/sync-env"
    if ($script:DockerExit -ne 0) { throw 'Could not copy repo sync settings into the container.' }
    Invoke-Docker cp (Convert-ToDockerPath $tokenLocal) "${Name}:/tmp/gh-token"
    if ($script:DockerExit -ne 0) { throw 'Could not pass the GitHub token into the container.' }
    Invoke-Docker exec -u root $Name chown dev:dev /tmp/sync-env /tmp/gh-token
    Invoke-Docker exec -u root $Name chmod 600 /tmp/sync-env /tmp/gh-token
  }
  finally {
    Remove-Item -Force -ErrorAction SilentlyContinue $envLocal, $tokenLocal
  }
  $syncOut = Invoke-DockerText exec -u dev -e HOME=/home/dev $Name bash /tmp/sync-repo.sh
  if ($script:DockerExit -ne 0) {
    Write-ErrLine $syncOut
    throw 'Cloning the repository inside the container failed.'
  }
  if ($syncOut) {
    Write-ErrLine $syncOut
  }
}

function New-RecipeResult {
  param(
    [string]$Name,
    [string]$SshHost,
    [int]$Port,
    [string]$IdentityFile,
    [string]$ProjectRoot,
    [string]$Username,
    [string]$HostKey
  )
  $result = [ordered]@{
    schemaVersion = 1
    connection    = [ordered]@{
      type        = 'ssh'
      projectRoot = $ProjectRoot
      target      = [ordered]@{
        label          = $Name
        host           = $SshHost
        port           = $Port
        username       = $Username
        identityFile   = $IdentityFile
        identitiesOnly = $true
      }
    }
    userData      = [ordered]@{
      provider   = 'docker'
      resourceId = $Name
      sshHost    = $SshHost
      sshPort    = $Port
      hostKey    = $HostKey
    }
  }
  return ($result | ConvertTo-Json -Compress -Depth 8)
}

function Write-RecipeResult {
  param([string]$Json)
  [Console]::Out.WriteLine($Json)
}

function Resolve-SshEndpoint {
  param([string]$Name, [int]$Port)
  $localOk = Test-TcpPort -HostName '127.0.0.1' -Port $Port
  if ($localOk) {
    return '127.0.0.1'
  }
  $wsl = Get-WslAddress
  if (Test-TcpPort -HostName $wsl -Port $Port) {
    return $wsl
  }
  throw "SSH port $Port is not reachable on 127.0.0.1 or $wsl."
}
