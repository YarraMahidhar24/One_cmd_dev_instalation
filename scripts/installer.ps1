[CmdletBinding()]
param(
  [Parameter(Mandatory = $false)]
  [string[]]$Modules,

  [Parameter(Mandatory = $false)]
  [switch]$All,

  [Parameter(Mandatory = $false)]
  [switch]$Yes,

  [Parameter(Mandatory = $false)]
  [switch]$DryRun,

  [Parameter(Mandatory = $false)]
  [string]$LogPath,

  [Parameter(Mandatory = $false)]
  [switch]$ContinueOnError
)

Set-StrictMode -Version Latest

function New-LogContext {
  param(
    [Parameter(Mandatory = $false)]
    [string]$LogPath
  )

  if ([string]::IsNullOrWhiteSpace($LogPath)) {
    $root = Join-Path $env:TEMP 'dev-bootstrap'
    if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $LogPath = Join-Path $root "bootstrap-$timestamp.log"
  } else {
    $parent = Split-Path -Parent $LogPath
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path $parent)) {
      New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
  }

  return @{
    LogPath = $LogPath
  }
}

function Write-Log {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $true)]
    [ValidateSet('INFO', 'WARN', 'ERROR', 'DEBUG')]
    [string]$Level,

    [Parameter(Mandatory = $true)]
    [string]$Message
  )

  $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
  Write-Host $line
  Add-Content -Path $Context.LogPath -Value $line
}

function Test-IsAdmin {
  try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch {
    return $false
  }
}

function Invoke-External {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FilePath,

    [Parameter(Mandatory = $false)]
    [string[]]$Arguments = @(),

    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$IgnoreExitCode
  )

  $argumentString = ($Arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
  Write-Log -Context $Context -Level DEBUG -Message ("RUN: {0} {1}" -f $FilePath, $argumentString)

  $output = & $FilePath @Arguments 2>&1
  $exitCode = $LASTEXITCODE

  if ($output) {
    foreach ($line in ($output | Out-String).TrimEnd("`r", "`n").Split("`n")) {
      if (-not [string]::IsNullOrWhiteSpace($line)) {
        Write-Log -Context $Context -Level DEBUG -Message $line.TrimEnd("`r")
      }
    }
  }

  if (-not $IgnoreExitCode -and $exitCode -ne 0) {
    throw ("Command failed with exit code {0}: {1} {2}" -f $exitCode, $FilePath, $argumentString)
  }

  return @{
    ExitCode = $exitCode
    Output   = $output
  }
}

function Test-CommandAvailable {
  param([Parameter(Mandatory = $true)][string]$Name)
  return $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Ensure-Chocolatey {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
  )

  if (Test-CommandAvailable -Name 'choco') {
    Write-Log -Context $Context -Level INFO -Message 'Chocolatey already installed.'
    return
  }

  Write-Log -Context $Context -Level WARN -Message 'Chocolatey not found. Installing Chocolatey...'

  if ($DryRun) {
    Write-Log -Context $Context -Level INFO -Message 'DryRun: would install Chocolatey.'
    return
  }

  try {
    Set-ExecutionPolicy Bypass -Scope Process -Force | Out-Null
    [System.Net.ServicePointManager]::SecurityProtocol = `
      [System.Net.ServicePointManager]::SecurityProtocol -bor 3072 -bor 12288

    $installScript = (Invoke-WebRequest -UseBasicParsing -Uri 'https://community.chocolatey.org/install.ps1').Content
    Invoke-Expression $installScript
  } catch {
    throw "Chocolatey install failed: $($_.Exception.Message)"
  }

  if (-not (Test-CommandAvailable -Name 'choco')) {
    throw 'Chocolatey install completed but `choco` is still not available in PATH. Restart your PowerShell session and retry.'
  }

  Write-Log -Context $Context -Level INFO -Message 'Chocolatey installation completed.'
}

function Test-ChocoPackageInstalled {
  param(
    [Parameter(Mandatory = $true)][string]$PackageName,
    [Parameter(Mandatory = $true)][hashtable]$Context
  )

  if (-not (Test-CommandAvailable -Name 'choco')) { return $false }

  $candidates = @(
    @('list', '--installed', '--exact', $PackageName, '--limit-output'),
    @('list', '--installed', '--exact', $PackageName),
    @('list', '-lo', '--exact', $PackageName, '--limit-output'),
    @('list', '--local-only', '--exact', $PackageName, '--limit-output')
  )

  foreach ($args in $candidates) {
    $result = Invoke-External -FilePath 'choco' -Arguments $args -Context $Context -IgnoreExitCode
    if ($result.ExitCode -ne 0) { continue }

    $out = ($result.Output | Out-String).Trim()
    if ([string]::IsNullOrWhiteSpace($out)) { return $false }

    if ($args -contains '--limit-output') {
      return $out -match ("^{0}\|" -f [regex]::Escape($PackageName))
    }

    return $out -match ("^{0}\s" -f [regex]::Escape($PackageName))
  }

  return $false
}

function Install-ChocoPackages {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,

    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [switch]$ContinueOnError
  )

  foreach ($pkg in ($Packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
    try {
      if (Test-ChocoPackageInstalled -PackageName $pkg -Context $Context) {
        Write-Log -Context $Context -Level INFO -Message "Chocolatey package already installed: $pkg"
        continue
      }

      Write-Log -Context $Context -Level INFO -Message "Installing Chocolatey package: $pkg"
      if ($DryRun) {
        Write-Log -Context $Context -Level INFO -Message "DryRun: choco install -y $pkg"
        continue
      }

      Invoke-External -FilePath 'choco' -Arguments @('install', $pkg, '-y', '--no-progress') -Context $Context | Out-Null
      Write-Log -Context $Context -Level INFO -Message "Installed: $pkg"
    } catch {
      Write-Log -Context $Context -Level ERROR -Message "Failed to install Chocolatey package '$pkg': $($_.Exception.Message)"
      if (-not $ContinueOnError) { throw }
    }
  }
}

function Ensure-Npm {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable]$Context
  )

  if (-not (Test-CommandAvailable -Name 'npm')) {
    throw 'npm is not available. Install Node.js (LTS) via the Languages module first.'
  }
}

function Test-NpmGlobalPackageInstalled {
  param(
    [Parameter(Mandatory = $true)][string]$PackageName,
    [Parameter(Mandatory = $true)][hashtable]$Context
  )

  Ensure-Npm -Context $Context
  $result = Invoke-External -FilePath 'npm' -Arguments @('list', '-g', '--depth', '0', $PackageName) -Context $Context -IgnoreExitCode
  return $result.ExitCode -eq 0
}

function Install-NpmGlobalPackages {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,

    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [switch]$ContinueOnError
  )

  if ($Packages.Count -eq 0) { return }

  if ($DryRun) {
    foreach ($pkg in ($Packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
      Write-Log -Context $Context -Level INFO -Message "DryRun: npm install -g $pkg"
    }
    return
  }

  try {
    Ensure-Npm -Context $Context
  } catch {
    Write-Log -Context $Context -Level ERROR -Message $($_.Exception.Message)
    if (-not $ContinueOnError) { throw }
    return
  }

  foreach ($pkg in ($Packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
    try {
      if (Test-NpmGlobalPackageInstalled -PackageName $pkg -Context $Context) {
        Write-Log -Context $Context -Level INFO -Message "npm global package already installed: $pkg"
        continue
      }

      Write-Log -Context $Context -Level INFO -Message "Installing npm global package: $pkg"

      Invoke-External -FilePath 'npm' -Arguments @('install', '-g', $pkg) -Context $Context | Out-Null
      Write-Log -Context $Context -Level INFO -Message "Installed: $pkg"
    } catch {
      Write-Log -Context $Context -Level ERROR -Message "Failed to install npm package '$pkg': $($_.Exception.Message)"
      if (-not $ContinueOnError) { throw }
    }
  }
}

function Ensure-Pip {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable]$Context
  )

  if (Test-CommandAvailable -Name 'python') {
    try {
      Invoke-External -FilePath 'python' -Arguments @('-m', 'pip', '--version') -Context $Context | Out-Null
      return
    } catch {
      throw 'Python is available but pip is not working. Reinstall Python or repair pip.'
    }
  }

  throw 'python is not available. Install Python via the Languages module first.'
}

function Test-PipPackageInstalled {
  param(
    [Parameter(Mandatory = $true)][string]$PackageName,
    [Parameter(Mandatory = $true)][hashtable]$Context
  )

  Ensure-Pip -Context $Context
  $result = Invoke-External -FilePath 'python' -Arguments @('-m', 'pip', 'show', $PackageName) -Context $Context -IgnoreExitCode
  return $result.ExitCode -eq 0
}

function Install-PipPackages {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,

    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [switch]$ContinueOnError
  )

  if ($Packages.Count -eq 0) { return }

  if ($DryRun) {
    foreach ($pkg in ($Packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
      Write-Log -Context $Context -Level INFO -Message "DryRun: python -m pip install --upgrade $pkg"
    }
    return
  }

  try {
    Ensure-Pip -Context $Context
  } catch {
    Write-Log -Context $Context -Level ERROR -Message $($_.Exception.Message)
    if (-not $ContinueOnError) { throw }
    return
  }

  foreach ($pkg in ($Packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
    try {
      $checkName = $pkg
      if ($checkName -match '^[^\\[]+') { $checkName = ($Matches[0]) }

      if (Test-PipPackageInstalled -PackageName $checkName -Context $Context) {
        Write-Log -Context $Context -Level INFO -Message "pip package already installed: $pkg"
        continue
      }

      Write-Log -Context $Context -Level INFO -Message "Installing pip package: $pkg"

      Invoke-External -FilePath 'python' -Arguments @('-m', 'pip', 'install', '--upgrade', $pkg) -Context $Context | Out-Null
      Write-Log -Context $Context -Level INFO -Message "Installed: $pkg"
    } catch {
      Write-Log -Context $Context -Level ERROR -Message "Failed to install pip package '$pkg': $($_.Exception.Message)"
      if (-not $ContinueOnError) { throw }
    }
  }
}

function Read-ModuleConfig {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath
  )

  if (-not (Test-Path $ConfigPath)) {
    throw "Config file not found: $ConfigPath"
  }

  $raw = Get-Content -Path $ConfigPath -Raw
  return $raw | ConvertFrom-Json
}

function Install-ModuleFromConfig {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

    [Parameter(Mandatory = $true)]
    [hashtable]$Context,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [switch]$ContinueOnError
  )

  $cfg = Read-ModuleConfig -ConfigPath $ConfigPath

  $moduleName = if ($cfg.name) { [string]$cfg.name } else { Split-Path -LeafBase $ConfigPath }
  Write-Log -Context $Context -Level INFO -Message "=== Module: $moduleName ==="
  if ($cfg.description) { Write-Log -Context $Context -Level INFO -Message ("Description: {0}" -f [string]$cfg.description) }

  $chocoPackages = @()
  if ($cfg.packages) { $chocoPackages = @($cfg.packages | ForEach-Object { [string]$_ }) }

  $npmPackages = @()
  if ($cfg.npmPackages) { $npmPackages = @($cfg.npmPackages | ForEach-Object { [string]$_ }) }

  $pipPackages = @()
  if ($cfg.pipPackages) { $pipPackages = @($cfg.pipPackages | ForEach-Object { [string]$_ }) }

  if ($chocoPackages.Count -gt 0) {
    Ensure-Chocolatey -Context $Context -DryRun:$DryRun
    Install-ChocoPackages -Packages $chocoPackages -Context $Context -DryRun:$DryRun -ContinueOnError:$ContinueOnError
  }

  if ($npmPackages.Count -gt 0) {
    Install-NpmGlobalPackages -Packages $npmPackages -Context $Context -DryRun:$DryRun -ContinueOnError:$ContinueOnError
  }

  if ($pipPackages.Count -gt 0) {
    Install-PipPackages -Packages $pipPackages -Context $Context -DryRun:$DryRun -ContinueOnError:$ContinueOnError
  }

  Write-Log -Context $Context -Level INFO -Message "=== Completed module: $moduleName ==="
}

function Get-AvailableModules {
  $scriptsRoot = $PSScriptRoot
  return @(
    @{
      Key    = 'core'
      Name   = 'Core Development Tools'
      Config = (Join-Path $scriptsRoot '..\configs\core.json')
    },
    @{
      Key    = 'languages'
      Name   = 'Programming Languages + Backend Frameworks'
      Config = (Join-Path $scriptsRoot '..\configs\languages.json')
    },
    @{
      Key    = 'frontend'
      Name   = 'Frontend Development'
      Config = (Join-Path $scriptsRoot '..\configs\frontend.json')
    },
    @{
      Key    = 'databases'
      Name   = 'Databases'
      Config = (Join-Path $scriptsRoot '..\configs\databases.json')
    },
    @{
      Key    = 'devops'
      Name   = 'DevOps Tools'
      Config = (Join-Path $scriptsRoot '..\configs\devops.json')
    },
    @{
      Key    = 'cloud'
      Name   = 'Cloud CLIs'
      Config = (Join-Path $scriptsRoot '..\configs\cloud.json')
    },
    @{
      Key    = 'ai'
      Name   = 'AI / ML'
      Config = (Join-Path $scriptsRoot '..\configs\ai.json')
    }
  )
}

function Resolve-ModuleSelection {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable[]]$AvailableModules,

    [Parameter(Mandatory = $false)]
    [string[]]$Keys,

    [Parameter(Mandatory = $false)]
    [switch]$All
  )

  if ($All) { return @($AvailableModules) }
  if (-not $Keys -or $Keys.Count -eq 0) { return @() }

  $wanted = @()
  foreach ($key in $Keys) {
    $normalized = ''
    if ($null -ne $key) { $normalized = [string]$key }
    $normalized = $normalized.Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($normalized)) { continue }
    $match = $AvailableModules | Where-Object { $_.Key -eq $normalized }
    if (-not $match) {
      throw "Unknown module key: '$key'. Valid keys: $((($AvailableModules | ForEach-Object { $_.Key }) -join ', '))"
    }
    $wanted += $match
  }

  return @($wanted | Select-Object -Unique)
}

function Show-Menu {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable[]]$AvailableModules
  )

  $selected = New-Object 'System.Collections.Generic.HashSet[string]'

  while ($true) {
    Write-Host ''
    Write-Host 'dev-bootstrap module selection'
    Write-Host '--------------------------------'
    for ($i = 0; $i -lt $AvailableModules.Count; $i++) {
      $m = $AvailableModules[$i]
      $isSelected = $selected.Contains($m.Key)
      $mark = if ($isSelected) { '[x]' } else { '[ ]' }
      Write-Host ("{0,2}. {1} {2} ({3})" -f ($i + 1), $mark, $m.Name, $m.Key)
    }
    Write-Host ''
    Write-Host 'Enter numbers to toggle (e.g. 1,3,5). Commands: A=all, N=none, I=install, Q=quit'

    $rawInput = Read-Host 'Selection'
    if ($null -eq $rawInput) { return @() }
    $input = $rawInput.Trim()
    if ([string]::IsNullOrWhiteSpace($input)) { continue }

    switch -Regex ($input.ToUpperInvariant()) {
      '^Q$' { return @() }
      '^A$' {
        $selected.Clear()
        foreach ($m in $AvailableModules) { [void]$selected.Add($m.Key) }
      }
      '^N$' { $selected.Clear() }
      '^I$' {
        if ($selected.Count -eq 0) {
          Write-Host 'Nothing selected.'
          continue
        }
        $keys = @($selected)
        return Resolve-ModuleSelection -AvailableModules $AvailableModules -Keys $keys
      }
      default {
        $parts = $input.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
        foreach ($p in $parts) {
          if ($p -notmatch '^\d+$') {
            Write-Host "Invalid input: '$p'"
            continue
          }
          $idx = [int]$p - 1
          if ($idx -lt 0 -or $idx -ge $AvailableModules.Count) {
            Write-Host "Out of range: '$p'"
            continue
          }
          $key = $AvailableModules[$idx].Key
          if ($selected.Contains($key)) { [void]$selected.Remove($key) } else { [void]$selected.Add($key) }
        }
      }
    }
  }
}

function Show-InstallPlan {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable[]]$SelectedModules
  )

  Write-Host ''
  Write-Host 'Install plan'
  Write-Host '-----------'

  foreach ($m in $SelectedModules) {
    $cfg = Read-ModuleConfig -ConfigPath $m.Config
    $moduleName = if ($cfg.name) { [string]$cfg.name } else { [string]$m.Key }
    Write-Host ''
    Write-Host ("[{0}] {1}" -f $m.Key, $moduleName)

    $chocoPackages = @()
    if ($cfg.packages) { $chocoPackages = @($cfg.packages | ForEach-Object { [string]$_ }) }

    $npmPackages = @()
    if ($cfg.npmPackages) { $npmPackages = @($cfg.npmPackages | ForEach-Object { [string]$_ }) }

    $pipPackages = @()
    if ($cfg.pipPackages) { $pipPackages = @($cfg.pipPackages | ForEach-Object { [string]$_ }) }

    if ($chocoPackages.Count -gt 0) { Write-Host ("  choco: {0}" -f ($chocoPackages -join ', ')) }
    if ($npmPackages.Count -gt 0) { Write-Host ("  npm  : {0}" -f ($npmPackages -join ', ')) }
    if ($pipPackages.Count -gt 0) { Write-Host ("  pip  : {0}" -f ($pipPackages -join ', ')) }
    if ($chocoPackages.Count -eq 0 -and $npmPackages.Count -eq 0 -and $pipPackages.Count -eq 0) { Write-Host '  (no packages defined)' }
  }

  Write-Host ''
}

function Invoke-DevBootstrap {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $false)]
    [string[]]$Modules,

    [Parameter(Mandatory = $false)]
    [switch]$All,

    [Parameter(Mandatory = $false)]
    [switch]$Yes,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [string]$LogPath,

    [Parameter(Mandatory = $false)]
    [switch]$ContinueOnError
  )

  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  $ctx = New-LogContext -LogPath $LogPath
  Write-Log -Context $ctx -Level INFO -Message "Log: $($ctx.LogPath)"

  if (-not (Test-IsAdmin)) {
    Write-Log -Context $ctx -Level WARN -Message 'Not running as Administrator. Some installs may fail. Consider re-running PowerShell as Admin.'
  }

  $availableModules = @(Get-AvailableModules)
  $selectedModules = @()

  if ($All -or ($Modules -and $Modules.Count -gt 0)) {
    $selectedModules = Resolve-ModuleSelection -AvailableModules $availableModules -Keys $Modules -All:$All
  } else {
    $selectedModules = Show-Menu -AvailableModules $availableModules
    if ($selectedModules.Count -eq 0) {
      Write-Log -Context $ctx -Level INFO -Message 'No modules selected. Exiting.'
      return
    }
  }

  Write-Log -Context $ctx -Level INFO -Message ("Selected modules: {0}" -f (($selectedModules | ForEach-Object { $_.Key }) -join ', '))
  Show-InstallPlan -SelectedModules $selectedModules

  if (-not $Yes) {
    $rawConfirm = Read-Host 'Proceed with installation? (Y/N)'
    if ($null -eq $rawConfirm) {
      Write-Log -Context $ctx -Level INFO -Message 'Cancelled (no input).'
      return
    }
    $confirm = $rawConfirm.Trim().ToUpperInvariant()
    if ($confirm -ne 'Y') {
      Write-Log -Context $ctx -Level INFO -Message 'Cancelled by user.'
      return
    }
  }

  foreach ($m in $selectedModules) {
    Install-ModuleFromConfig -ConfigPath $m.Config -Context $ctx -DryRun:$DryRun -ContinueOnError:$ContinueOnError
  }

  Write-Log -Context $ctx -Level INFO -Message 'All selected modules completed.'
}

$isDotSourced = $MyInvocation.InvocationName -eq '.'
if (-not $isDotSourced) {
  try {
    Invoke-DevBootstrap `
      -Modules $Modules `
      -All:$All `
      -Yes:$Yes `
      -DryRun:$DryRun `
      -LogPath $LogPath `
      -ContinueOnError:$ContinueOnError
  } catch {
    $ctx = New-LogContext -LogPath $LogPath
    Write-Log -Context $ctx -Level ERROR -Message $($_.Exception.Message)
    Write-Log -Context $ctx -Level ERROR -Message "Log saved to: $($ctx.LogPath)"
    exit 1
  }
}
