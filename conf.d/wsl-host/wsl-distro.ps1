#Requires -Version 5.1
<#
.SYNOPSIS
Creates a WSL distro and gives it its first mise bootstrap, or updates one it
set up before.

.DESCRIPTION
The wsl-distro mise task (mise.windows.toml, beside this script) runs it, and
passes its arguments in the usage_* environment variables: usage_name,
usage_image, usage_user, usage_machine, usage_config_url and usage_default.

Each run works out the distro's state from the system itself:

  not registered          create it, then set it up
  set up already          update it: run mise bootstrap in it again, as the
                            user, with the machine set
  registered, but created set up what an earlier run didn't finish
    by an earlier run
  registered by something leave it alone
    else

It exits 0 when the distro is set up and up to date, or left alone, and 1
when anything failed; the next run carries on from where this one stopped.
It checks its arguments before it changes anything.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'It runs in a console, through mise, and its messages are for the person watching.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MiseBin', Justification = 'Get-MachineSet reads it; the rule only looks at the script body.')]
param(
	# The mise running the task: mise doesn't put itself on a task's PATH.
	[string] $MiseBin = 'mise'
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$ReadyMarker = '/var/lib/mise-config/ready'
$CreatedMarker = '/var/lib/mise-config/created'
$LxssKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'

# Runs wsl.exe with each argument passed separately, never inside a command
# string. With -Stream it also prints the output as it arrives. Returns the
# exit code and every line.
function Invoke-Wsl {
	param(
		[Parameter(Mandatory)] [string[]] $Arguments,
		[switch] $Stream
	)
	$previous = $ErrorActionPreference
	# wsl.exe writes progress to stderr, which isn't an error here.
	$ErrorActionPreference = 'Continue'
	$env:WSL_UTF8 = '1'
	try {
		$lines = New-Object System.Collections.Generic.List[string]
		& wsl.exe @Arguments 2>&1 | ForEach-Object {
			$line = "$_"
			$lines.Add($line)
			if ($Stream) {
				Write-Host $line
			}
		}
		[pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $lines.ToArray() }
	} finally {
		$ErrorActionPreference = $previous
	}
}

# Runs a native command and returns its exit code and output, without its
# stderr. A missing command has exit code -1: PowerShell would otherwise
# leave $LASTEXITCODE from an earlier command.
function Invoke-Native {
	param(
		[Parameter(Mandatory)] [string] $FilePath,
		[string[]] $Arguments = @()
	)
	if (-not (Get-Command $FilePath -ErrorAction SilentlyContinue)) {
		return [pscustomobject]@{ ExitCode = -1; Output = @() }
	}
	$previous = $ErrorActionPreference
	$ErrorActionPreference = 'Continue'
	try {
		$output = @(& $FilePath @Arguments 2>$null | ForEach-Object { "$_" })
		[pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
	} finally {
		$ErrorActionPreference = $previous
	}
}

# Reports whether WSL itself is installed. Without it, wsl.exe is only
# Windows' stub, which can't report a version. `wsl --status` isn't used,
# because it can fail while no distro is registered yet.
function Test-WslInstalled {
	if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
		return $false
	}
	(Invoke-Wsl -Arguments @('--version')).ExitCode -eq 0
}

# Returns the registered distros, as a table of name to registry key name,
# which is the distro's GUID. The registry is read rather than wsl.exe's
# listing, which is meant for people.
function Get-RegisteredDistro {
	$distros = @{}
	if (Test-Path $LxssKey) {
		foreach ($item in Get-ChildItem $LxssKey) {
			$name = $item.GetValue('DistributionName')
			if ($name) {
				$distros[$name] = $item.PSChildName
			}
		}
	}
	$distros
}

# Returns the GUID of WSL's default distro, or $null.
function Get-DefaultDistroId {
	if (-not (Test-Path $LxssKey)) {
		return $null
	}
	$properties = Get-ItemProperty $LxssKey
	if ($properties.PSObject.Properties['DefaultDistribution']) {
		return $properties.DefaultDistribution
	}
	$null
}

# Returns the environments of a machine set in miserc.toml, or $null when
# there's no such set. PowerShell has no TOML parser, so mise reads it.
function Get-MachineSet {
	param(
		[Parameter(Mandatory)] [string] $Miserc,
		[Parameter(Mandatory)] [string] $Machine
	)
	$result = Invoke-Native -FilePath $MiseBin -Arguments @('config', 'get', '-f', $Miserc, "env_sets.$Machine")
	if ($result.ExitCode -ne 0) {
		return $null
	}
	# mise prints the set as a TOML array: ["wsl-guest", "test-machine"]
	, @([regex]::Matches(($result.Output -join ' '), '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
}

# Returns the host's own config checkout, with ?ref=<its branch>, for the
# distro to adopt, or $null when it isn't a checkout on a branch. The distro
# reaches it through /mnt, so it needs no sign-in to the repo, and the host
# updates its checkout before its distros, so each distro gets the host's
# commit.
function Get-HostConfigUrl {
	param([Parameter(Mandatory)] [string] $ConfigDir)
	$branch = Invoke-Native -FilePath 'git' -Arguments @('-C', $ConfigDir, 'branch', '--show-current')
	if ($branch.ExitCode -ne 0 -or $branch.Output.Count -eq 0 -or -not $branch.Output[0]) {
		return $null
	}
	"${ConfigDir}?ref=$($branch.Output[0])"
}

# Returns a reason the arguments can't be used, or $null.
function Test-DistroArgument {
	param([string] $Name, [string] $Image, [string] $User, [string] $Machine, [string] $ConfigDir)
	if (-not $Name -or -not $Image -or -not $User -or -not $Machine) {
		return 'wsl-distro needs a distro name, --image, --user and --machine.'
	}
	if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$' -or $Name.Contains('..')) {
		return "'$Name' can't be a distro name: use letters, digits, '.', '_' and '-', starting with a letter or digit."
	}
	if ($Image -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
		return "'$Image' isn't an image name like Ubuntu-26.04 or FedoraLinux-45."
	}
	if ($User -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$') {
		return "'$User' isn't a Linux user name: use lowercase letters, digits, '_' and '-', starting with a letter or '_'."
	}
	if ($User -ceq 'root') {
		return "The distro's user can't be root."
	}
	if ($Machine -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
		return "'$Machine' isn't a machine set name."
	}
	$set = Get-MachineSet -Miserc ([IO.Path]::Combine($ConfigDir, 'miserc.toml')) -Machine $Machine
	if ($null -eq $set) {
		return "'$Machine' isn't a machine set in miserc.toml."
	}
	if (@($set | Where-Object { $_ -like 'wsl-host*' }).Count -gt 0) {
		return "'$Machine' is a Windows host's set; a distro needs a Linux machine's set."
	}
	$null
}

# Converts a Windows path to the distro's view of it, such as /mnt/c/....
function ConvertTo-DistroPath {
	param([Parameter(Mandatory)] [string] $Name, [Parameter(Mandatory)] [string] $Path)
	$result = Invoke-Wsl -Arguments @('-d', $Name, '-u', 'root', '--exec', 'wslpath', '-a', $Path)
	if ($result.ExitCode -ne 0 -or $result.Output.Count -eq 0) {
		throw "Couldn't find $Path from inside $Name."
	}
	$result.Output[0]
}

# Reports whether a path exists inside the distro. Throws when the check
# itself can't run, such as when WSL can't start the distro, so that a
# failure isn't taken for a missing file. `test -e` exits 1, silently, only
# when the path is missing.
function Test-DistroPath {
	param([Parameter(Mandatory)] [string] $Name, [Parameter(Mandatory)] [string] $Path)
	$result = Invoke-Wsl -Arguments @('-d', $Name, '-u', 'root', '--exec', 'test', '-e', $Path)
	if ($result.ExitCode -eq 0) {
		return $true
	}
	if ($result.ExitCode -eq 1 -and @($result.Output | Where-Object { "$_".Trim() }).Count -eq 0) {
		return $false
	}
	throw "couldn't check for $Path in $Name (exit code $($result.ExitCode)): $(@($result.Output) -join ' ')"
}

# Runs guest-user.sh in the distro as the user: mise bootstrap with the
# machine set, from the config repo. Returns its exit code, and throws when
# the distro can't reach the script or a local config folder.
function Invoke-UserStep {
	param(
		[Parameter(Mandatory)] [string] $Name,
		[Parameter(Mandatory)] [string] $User,
		[Parameter(Mandatory)] [string] $Machine,
		[Parameter(Mandatory)] [string] $ConfigUrl,
		[Parameter(Mandatory)] [string] $ScriptDir
	)
	# A local config folder, such as a CI checkout, is a Windows path; the
	# distro reaches it through /mnt.
	if ($ConfigUrl -match '^(?<path>[A-Za-z]:[\\/][^?]*)(?<ref>\?.*)?$') {
		$ConfigUrl = (ConvertTo-DistroPath -Name $Name -Path $Matches['path']) + $Matches['ref']
	}
	$userScript = ConvertTo-DistroPath -Name $Name -Path ([IO.Path]::Combine($ScriptDir, 'guest-user.sh'))
	# guest-user.sh moves to the user's home itself: `--cd ~` would reach
	# wsl.exe as the Windows home folder from PowerShell 7.
	(Invoke-Wsl -Arguments @('-d', $Name, '-u', $User, '--exec', 'sh', $userScript, $Machine, $ConfigUrl) -Stream).ExitCode
}

# Creates the distro if it doesn't exist, and sets it up, or updates it if
# it's set up already. Returns the exit code, 0 or 1.
function Invoke-WslDistro {
	param(
		[string] $Name,
		[string] $Image,
		[string] $User,
		[string] $Machine,
		[string] $ConfigUrl,
		[switch] $Default,
		[Parameter(Mandatory)] [string] $ConfigDir,
		[Parameter(Mandatory)] [string] $ScriptDir,
		[Parameter(Mandatory)] [string] $StateDir
	)

	$problem = Test-DistroArgument -Name $Name -Image $Image -User $User -Machine $Machine -ConfigDir $ConfigDir
	if ($problem) {
		Write-Host "error: $problem"
		return 1
	}
	if (-not $ConfigUrl) {
		$ConfigUrl = Get-HostConfigUrl -ConfigDir $ConfigDir
		if (-not $ConfigUrl) {
			Write-Host "error: this host's config ($ConfigDir) isn't a Git checkout on a branch, for $Name to adopt; pass --config-url."
			return 1
		}
	}
	if (-not (Test-WslInstalled)) {
		Write-Host 'error: WSL isn''t working yet. If WinGet has just installed it, reboot, then run `mise bootstrap` again.'
		Write-Host 'If WSL is still missing after that, install it with `wsl --install --no-distribution`, reboot, and run `mise bootstrap` again.'
		return 1
	}

	$intent = Join-Path $StateDir "$Name.intent"
	$distros = Get-RegisteredDistro
	if (-not $distros.ContainsKey($Name)) {
		# The intent file says this task started the distro, so a run that
		# stops before the distro's own marker is written can still finish it.
		New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
		Set-Content -Path $intent -Value "$Image created by wsl-distro at $((Get-Date).ToUniversalTime().ToString('o'))"
		Write-Host "Creating $Name from $Image."
		$install = Invoke-Wsl -Arguments @('--install', $Image, '--name', $Name, '--no-launch') -Stream
		if ($install.ExitCode -ne 0) {
			Write-Host "error: wsl --install $Image --name $Name failed (exit code $($install.ExitCode))."
			Write-Host 'If WinGet has just installed WSL, reboot, then run `mise bootstrap` again.'
			return 1
		}
	} else {
		# A distro this task started has a marker inside, or an intent file
		# here if it stopped before writing one.
		try {
			$isReady = Test-DistroPath -Name $Name -Path $ReadyMarker
			$isOurs = $isReady -or (Test-Path $intent) -or (Test-DistroPath -Name $Name -Path $CreatedMarker)
		} catch {
			Write-Host "error: $($_.Exception.Message)"
			return 1
		}
		if ($isReady) {
			# The host's bootstrap updates the distros it set up, so one
			# `mise bootstrap --self-update --update` on the host covers them.
			Write-Host "Updating $Name, as $User, with $Machine."
			try {
				$code = Invoke-UserStep -Name $Name -User $User -Machine $Machine -ConfigUrl $ConfigUrl -ScriptDir $ScriptDir
			} catch {
				Write-Host "error: $($_.Exception.Message)"
				return 1
			}
			if ($code -ne 0) {
				Write-Host "error: updating $Name failed (exit code $code). Fix what it reports, then run ``mise bootstrap`` again."
				return 1
			}
			return (Invoke-DefaultStep -Name $Name -Default:$Default)
		}
		if (-not $isOurs) {
			Write-Host "$Name already exists, and wsl-distro didn't create it, so it's left alone. Maintain it from inside with ``mise bootstrap``."
			return 0
		}
		Write-Host "Finishing $Name, which an earlier run didn't finish setting up."
	}

	$ok = $false
	try {
		$rootScript = ConvertTo-DistroPath -Name $Name -Path ([IO.Path]::Combine($ScriptDir, 'guest-root.sh'))
		$root = Invoke-Wsl -Arguments @('-d', $Name, '-u', 'root', '--exec', 'sh', $rootScript, $User) -Stream
		if ($root.ExitCode -ne 0) {
			throw "Setting up $User in $Name failed (exit code $($root.ExitCode))."
		}
		Remove-Item -Path $intent -Force -ErrorAction SilentlyContinue

		# systemd and the default user take effect when the distro restarts.
		$terminate = Invoke-Wsl -Arguments @('--terminate', $Name)
		if ($terminate.ExitCode -ne 0) {
			throw "wsl --terminate $Name failed (exit code $($terminate.ExitCode))."
		}

		Write-Host "Running $Name's first mise bootstrap, as $User, with $Machine."
		$code = Invoke-UserStep -Name $Name -User $User -Machine $Machine -ConfigUrl $ConfigUrl -ScriptDir $ScriptDir
		if ($code -ne 0) {
			throw "$Name's first mise bootstrap failed (exit code $code)."
		}
		$ready = Invoke-Wsl -Arguments @('-d', $Name, '-u', 'root', '--exec', 'touch', $ReadyMarker)
		if ($ready.ExitCode -ne 0) {
			throw "couldn't mark $Name as set up."
		}
		$ok = $true
	} catch {
		Write-Host "error: $($_.Exception.Message)"
	}

	if (-not $ok) {
		Write-Host "error: $Name isn't set up yet. Run ``mise bootstrap`` again to finish it."
		return 1
	}
	Write-Host "$Name is set up."
	Invoke-DefaultStep -Name $Name -Default:$Default
}

# With -Default, makes the distro WSL's default unless it already is.
# Returns the exit code.
function Invoke-DefaultStep {
	param([Parameter(Mandatory)] [string] $Name, [switch] $Default)
	if (-not $Default) {
		return 0
	}
	$id = (Get-RegisteredDistro)[$Name]
	if ($id -and $id -eq (Get-DefaultDistroId)) {
		return 0
	}
	$result = Invoke-Wsl -Arguments @('--set-default', $Name)
	if ($result.ExitCode -ne 0) {
		Write-Host "error: wsl --set-default $Name failed (exit code $($result.ExitCode))."
		return 1
	}
	0
}

# Run as the task, rather than dot-sourced by the tests.
if ($MyInvocation.InvocationName -ne '.') {
	# WinGet may have installed Git earlier in this same bootstrap, after mise
	# started, so this process's PATH may not list it yet.
	$env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
	# wsl.exe, with WSL_UTF8 set, and the distro's programs write UTF-8.
	try {
		[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
	} catch {
		Write-Verbose "Couldn't set the console's encoding: $($_.Exception.Message)"
	}
	$configDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
	$stateDir = Join-Path (Join-Path $env:LOCALAPPDATA 'mise-config') 'wsl'
	$code = Invoke-WslDistro -Name $env:usage_name -Image $env:usage_image -User $env:usage_user -Machine $env:usage_machine `
		-ConfigUrl $env:usage_config_url -Default:($env:usage_default -eq 'true') `
		-ConfigDir $configDir -ScriptDir $PSScriptRoot -StateDir $stateDir
	exit $code
}
