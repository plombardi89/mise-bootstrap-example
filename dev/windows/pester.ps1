<#
.SYNOPSIS
Runs the Pester tests in Windows PowerShell 5.1.

.DESCRIPTION
  powershell -File dev/windows/pester.ps1

The wsl-distro task runs in Windows PowerShell 5.1 on Windows 11, so CI runs
its tests there as well as in PowerShell 7, where the lint task runs them.
Windows PowerShell has no Save-PSResource, so PowerShell 7 (pwsh) downloads
Pester into dev/.cache/psmodules first, as the lint task does. Exits 1 if a
test fails.
#>
$ErrorActionPreference = 'Stop'
$root = (& git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$version = (Import-PowerShellDataFile (Join-Path $root 'dev\psmodules.psd1')).Pester
$cache = Join-Path $root 'dev\.cache\psmodules'
$module = Join-Path $cache "Pester\$version\Pester.psd1"
if (-not (Test-Path $module)) {
	New-Item -ItemType Directory -Force -Path $cache | Out-Null
	& pwsh -NoProfile -Command "Save-PSResource -Name Pester -Version '$version' -Path '$cache' -Repository PSGallery -TrustRepository -SkipDependencyCheck"
	if ($LASTEXITCODE -ne 0) {
		throw "Couldn't download Pester $version"
	}
}
Import-Module $module -Force
Write-Output "PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), Pester $version"

$config = New-PesterConfiguration
$config.Run.Path = @(& git -C $root ls-files '*.Tests.ps1' | ForEach-Object { Join-Path $root $_ })
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $config
