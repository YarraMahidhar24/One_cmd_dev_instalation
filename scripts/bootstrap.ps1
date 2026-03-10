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

. (Join-Path $PSScriptRoot 'installer.ps1')

Invoke-DevBootstrap `
  -Modules $Modules `
  -All:$All `
  -Yes:$Yes `
  -DryRun:$DryRun `
  -LogPath $LogPath `
  -ContinueOnError:$ContinueOnError

