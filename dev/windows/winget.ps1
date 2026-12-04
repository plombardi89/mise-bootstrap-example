<#
.SYNOPSIS
Makes sure WinGet works for the current user, before the Windows tests.

.DESCRIPTION
  dev/windows/winget.ps1

Windows Server 2025 ships WinGet, but it has to be registered for each user.
Without a working WinGet, mise skips the winget: packages, and the tests would
pass without testing them. In order, the script:

  1. stops there if `winget --version` works;
  2. registers WinGet for the user, carrying on if that fails;
  3. if WinGet still doesn't work, repairs it with Repair-WinGetPackageManager,
     from the Microsoft.WinGet.Client module at the version in
     dev/psmodules.psd1;
  4. prints WinGet's version and exits 0, or exits 1 if WinGet still doesn't
     work.

It doesn't accept WinGet's source agreements, so it can't hide a prompt that a
configured machine would hit. Dot-sourced, it only defines its functions:
dev/windows/run.ps1 uses Test-WingetGitStatus, and the Pester tests replace
WinGet and both fixes with stubs.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'It runs in a CI log, and its messages are for the person reading it.')]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# Returns what `winget --version` prints, or $null when WinGet doesn't work.
function Get-WingetVersion {
	if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
		return $null
	}
	$previous = $ErrorActionPreference
	$ErrorActionPreference = 'Continue'
	try {
		$output = @(& winget --version 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
		if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) {
			return $null
		}
		$output[-1]
	} finally {
		$ErrorActionPreference = $previous
	}
}

# Registers WinGet for the current user, as Microsoft's WinGet documentation
# describes for a user who has never signed in to the desktop.
function Register-Winget {
	Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
}

# Repairs WinGet with Microsoft's module, saving the module into ModuleDir first
# when it isn't loaded.
function Repair-Winget {
	param(
		[Parameter(Mandatory)] [string] $ModuleDir,
		[Parameter(Mandatory)] [string] $ModuleVersion
	)
	if (-not (Get-Command Repair-WinGetPackageManager -ErrorAction SilentlyContinue)) {
		$module = [IO.Path]::Combine($ModuleDir, 'Microsoft.WinGet.Client', $ModuleVersion, 'Microsoft.WinGet.Client.psd1')
		if (-not (Test-Path $module)) {
			New-Item -ItemType Directory -Force -Path $ModuleDir | Out-Null
			Save-PSResource -Name Microsoft.WinGet.Client -Version $ModuleVersion -Path $ModuleDir -Repository PSGallery -TrustRepository
		}
		Import-Module $module -Force
	}
	Repair-WinGetPackageManager -Force -Latest
}

# Makes sure WinGet works, and returns the exit code: 0 when it does, 1 when
# nothing made it work.
function Initialize-Winget {
	param(
		[Parameter(Mandatory)] [string] $ModuleDir,
		[Parameter(Mandatory)] [string] $ModuleVersion
	)
	$version = Get-WingetVersion
	if (-not $version) {
		Write-Host 'WinGet does not work for this user yet, so registering it.'
		try {
			Register-Winget
		} catch {
			Write-Host "Registering WinGet failed: $($_.Exception.Message)"
		}
		$version = Get-WingetVersion
	}
	if (-not $version) {
		Write-Host 'WinGet still does not work, so repairing it with Repair-WinGetPackageManager.'
		try {
			Repair-Winget -ModuleDir $ModuleDir -ModuleVersion $ModuleVersion
		} catch {
			Write-Host "Repairing WinGet failed: $($_.Exception.Message)"
		}
		$version = Get-WingetVersion
	}
	if (-not $version) {
		Write-Host 'error: WinGet does not work, so mise would skip the winget: packages.'
		return 1
	}
	Write-Host "WinGet $version"
	0
}

# Reports whether the JSON from `mise bootstrap packages status --json` shows
# WinGet as available, and Git.Git as installed with a version. mise gets both
# from WinGet itself, so Git being installed some other way doesn't count.
function Test-WingetGitStatus {
	param([string] $Json)
	try {
		$status = $Json | ConvertFrom-Json
	} catch {
		return $false
	}
	if ($null -eq $status -or -not $status.PSObject.Properties['winget']) {
		return $false
	}
	$winget = $status.winget
	if (-not $winget.PSObject.Properties['available'] -or $winget.available -ne $true -or -not $winget.PSObject.Properties['packages']) {
		return $false
	}
	foreach ($package in @($winget.packages)) {
		if ($package.PSObject.Properties['package'] -and $package.package -eq 'Git.Git') {
			return ($package.PSObject.Properties['state'] -and $package.state -eq 'installed' -and
				$package.PSObject.Properties['installed_version'] -and [bool] "$($package.installed_version)")
		}
	}
	$false
}

# Run as a script, rather than dot-sourced.
if ($MyInvocation.InvocationName -ne '.') {
	$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
	$version = (Import-PowerShellDataFile ([IO.Path]::Combine($root, 'dev', 'psmodules.psd1')))['Microsoft.WinGet.Client']
	exit (Initialize-Winget -ModuleDir ([IO.Path]::Combine($root, 'dev', '.cache', 'psmodules')) -ModuleVersion $version)
}
