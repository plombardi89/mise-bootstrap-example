<#
.SYNOPSIS
Tests the config on a Windows host with WSL.

.DESCRIPTION
  dev/windows/run.ps1 <image>

<image> is Ubuntu-26.04, the image the wsl-host feature's distro comes
from. The script sets this machine up as a Windows host from a clone of the
last commit, with only the commands a new machine runs, then checks, in
order:

  1. the host, its desktop settings and its distros after the first
     bootstrap;
  2. a second bootstrap, which updates the distro it set up and leaves the
     other alone;
  3. bootstraps that don't select a Windows host set;
  4. one update of the host to a new commit, which updates its distro and
     its desktop settings too.

It changes the machine it runs on: it installs mise, adopts ~/.config/mise,
writes ~/.wslconfig and registers WSL distros. Run it only on a throwaway
machine, such as a CI runner. It exits 1 if any check failed.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'A test harness that reports to the console.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingInvokeExpression', '', Justification = 'It runs mise''s installer the way a new machine does.')]
param(
	[Parameter(Mandatory)]
	[ValidateSet('Ubuntu-26.04')]
	[string] $Image
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSVersion.Major -ge 7) {
	$PSStyle.OutputRendering = 'PlainText'
}
$env:WSL_UTF8 = '1'
try {
	[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
} catch {
	Write-Verbose "Couldn't set the console's encoding: $($_.Exception.Message)"
}

$img = @{ 'Ubuntu-26.04' = 'ubuntu' }[$Image]
# Test-WingetGitStatus, for the WinGet check.
. (Join-Path $PSScriptRoot 'winget.ps1')
$root = (& git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$work = Join-Path $HOME 'mise-config-test'
$origin = Join-Path $work 'origin'
$mise = Join-Path $HOME '.local\bin\mise.exe'
$config = Join-Path $HOME '.config\mise'
$lxss = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
$terminal = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json'
# Where desktop.ps1 keeps the desktop settings, and its copy of the wallpaper.
$personalizeKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$advancedKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$stuckRectsKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3'
$desktopKey = 'HKCU:\Control Panel\Desktop'
$colorsKey = 'HKCU:\Control Panel\Colors'
$wallpapersKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers'
$desktopDir = Join-Path (Join-Path $env:LOCALAPPDATA 'mise-config') 'desktop'
$script:failed = 0

function Write-Step {
	param([string] $Title)
	Write-Host ''
	Write-Host "== $Title"
}

# Records a check's result. The check is a script block that returns true
# when it holds; one that throws counts as failed.
function Assert-That {
	param([string] $What, [scriptblock] $Check)
	$ok = $false
	try {
		$ok = [bool] (& $Check)
	} catch {
		Write-Host "  $($_.Exception.Message)"
	}
	if ($ok) {
		Write-Host "ok: $What"
	} else {
		Write-Host "FAILED: $What"
		$script:failed++
	}
}

# Removes what mise adds to a task's lines: colors, a [task] prefix, and a
# carriage return.
function ConvertTo-PlainLine {
	param([string] $Line)
	(($Line -replace '\x1b\[[0-9;?]*[A-Za-z]', '') -replace '^\[[^\]]+\] ', '').TrimEnd()
}

# Runs a native command, and returns its exit code and output lines, stderr
# included. Unless -Quiet, it also prints the output as it arrives.
function Invoke-Native {
	param(
		[Parameter(Mandatory)] [string] $FilePath,
		[string[]] $Arguments = @(),
		[switch] $Quiet
	)
	if (-not $Quiet) {
		Write-Host "> $FilePath $($Arguments -join ' ')"
	}
	$previous = $ErrorActionPreference
	$ErrorActionPreference = 'Continue'
	try {
		$lines = New-Object System.Collections.Generic.List[string]
		& $FilePath @Arguments 2>&1 | ForEach-Object {
			$line = "$_"
			if (-not $Quiet) {
				Write-Host $line
			}
			$lines.Add((ConvertTo-PlainLine $line))
		}
		[pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $lines.ToArray() }
	} finally {
		$ErrorActionPreference = $previous
	}
}

# Runs a bash command line inside a distro, from the user's home folder, as
# tester unless -User says otherwise, without printing it.
function Invoke-Guest {
	param(
		[Parameter(Mandatory)] [string] $Distro,
		[Parameter(Mandatory)] [string] $Script,
		[string] $User = 'tester'
	)
	Invoke-Native -Quiet -FilePath 'wsl.exe' -Arguments (Get-GuestArgument -Distro $Distro -User $User -Script $Script)
}

# The wsl.exe arguments that run a bash command line in a distro, from the
# user's home folder. `--cd ~` would reach wsl.exe as the Windows home folder,
# because PowerShell 7 expands a bare ~ it passes to a program. There, mise
# would read the host's own ~/.config/mise as a project config.
function Get-GuestArgument {
	param([string] $Distro, [string] $User, [string] $Script)
	@('-d', $Distro, '-u', $User, '--exec', 'bash', '-c', "cd && $Script")
}

# The last line a command printed, trimmed, or '' if it printed nothing.
function Get-LastLine {
	param($Result)
	$lines = @($Result.Output | Where-Object { $_.Trim() })
	if ($lines.Count -eq 0) {
		return ''
	}
	$lines[-1].Trim()
}

function Get-DistroId {
	param([string] $Name)
	foreach ($item in @(Get-ChildItem $lxss -ErrorAction SilentlyContinue)) {
		if ($item.GetValue('DistributionName') -eq $Name) {
			return $item.PSChildName
		}
	}
	$null
}

function Get-DefaultDistroId {
	$properties = Get-ItemProperty $lxss -ErrorAction SilentlyContinue
	if ($properties -and $properties.PSObject.Properties['DefaultDistribution']) {
		return $properties.DefaultDistribution
	}
	$null
}

# Reads INI lines into a table of section to a table of key to value.
function Read-Ini {
	param([string[]] $Lines)
	$ini = @{ '' = @{} }
	$section = ''
	foreach ($raw in $Lines) {
		$line = $raw.Trim()
		if (-not $line -or $line.StartsWith('#') -or $line.StartsWith(';')) {
			continue
		}
		if ($line -match '^\[(.+)\]$') {
			$section = $Matches[1]
			if (-not $ini.ContainsKey($section)) {
				$ini[$section] = @{}
			}
		} elseif ($line -match '^([^=:]+?)\s*[=:]\s*(.*)$') {
			$ini[$section][$Matches[1]] = $Matches[2]
		}
	}
	$ini
}

# Reports whether ~/.wslconfig has every [wsl2] key of the given file, with
# the same value.
function Test-WslConfig {
	param([string] $Source)
	$want = (Read-Ini (Get-Content $Source))['wsl2']
	$have = (Read-Ini (Get-Content (Join-Path $HOME '.wslconfig')))
	if (-not $want -or -not $have.ContainsKey('wsl2')) {
		return $false
	}
	foreach ($key in $want.Keys) {
		if ($have['wsl2'][$key] -ne $want[$key]) {
			Write-Host "  [wsl2] $key is '$($have['wsl2'][$key])', not '$($want[$key])'"
			return $false
		}
	}
	$true
}

# Returns a registry value, or $null when it isn't set.
function Get-RegistryValue {
	param([string] $Path, [string] $Name)
	$item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
	if ($null -eq $item) {
		return $null
	}
	$item.$Name
}

# The version a lock records for ripgrep.
function Get-LockedRipgrep {
	param([string] $Path)
	$found = $false
	foreach ($line in Get-Content $Path) {
		if ($line -eq '[[tools.ripgrep]]') {
			$found = $true
		} elseif ($found -and $line -match '^version = "(.*)"') {
			return $Matches[1]
		}
	}
	throw "$Path records no ripgrep version"
}

# The version a TOML file asks for ripgrep at.
function Get-RipgrepPin {
	param([string] $Path)
	$match = Select-String -Path $Path -Pattern '^ripgrep = "(.*)"' | Select-Object -First 1
	if (-not $match) {
		throw "$Path pins no ripgrep version"
	}
	$match.Matches[0].Groups[1].Value
}

# Checks a distro the task set up with a machine set: its default user,
# systemd, the markers and sudo rule, the adopted config and its tools, Git's
# credential helper, /etc/wsl.conf, and the image's own first-run command.
function Test-Distro {
	param([string] $Distro, [string] $Machine)
	Assert-That "$Distro's default user is tester" {
		(Get-LastLine (Invoke-Native -Quiet -FilePath 'wsl.exe' -Arguments @('-d', $Distro, '--', 'whoami'))) -eq 'tester'
	}
	Assert-That "tester has UID 1000 in $Distro" {
		(Get-LastLine (Invoke-Native -Quiet -FilePath 'wsl.exe' -Arguments @('-d', $Distro, '--', 'id', '-u'))) -eq '1000'
	}
	Assert-That "systemd is running in $Distro" {
		$state = Get-LastLine (Invoke-Guest -Distro $Distro -Script 'systemctl is-system-running --wait')
		Write-Host "  systemctl is-system-running: $state"
		$state -in @('running', 'degraded')
	}
	Assert-That "tester has passwordless sudo in $Distro" {
		(Invoke-Guest -Distro $Distro -Script 'sudo -n true').ExitCode -eq 0
	}
	Assert-That "$Distro has the ready marker" {
		(Invoke-Guest -Distro $Distro -User root -Script 'test -e /var/lib/mise-config/ready').ExitCode -eq 0
	}
	Assert-That "mise bootstrap status --missing exits 0 in $Distro" {
		$status = Invoke-Guest -Distro $Distro -Script 'PATH=$HOME/.local/bin:$PATH mise bootstrap status --missing'
		if ($status.ExitCode -ne 0) {
			$status.Output | ForEach-Object { Write-Host "  $_" }
		}
		$status.ExitCode -eq 0
	}
	Assert-That "$Distro saved the environment $Machine" {
		$saved = (Invoke-Guest -Distro $Distro -Script 'cat ~/.config/mise/miserc.local.toml').Output -join "`n"
		$saved.Contains("env = [`"$Machine`"]")
	}
	$hostHead = (& git -C $config rev-parse HEAD).Trim()
	Assert-That "$Distro's config is at the host's commit $hostHead" {
		(Get-LastLine (Invoke-Guest -Distro $Distro -Script 'git -C ~/.config/mise rev-parse HEAD')) -eq $hostHead
	}
	$pin = Get-LockedRipgrep (Join-Path $config 'mise.test-machine.lock')
	Assert-That "a login zsh in $Distro runs ripgrep $pin" {
		$version = Get-LastLine (Invoke-Guest -Distro $Distro -Script 'zsh -lic ''rg --version'' 2>/dev/null | head -n 1')
		Write-Host "  $version"
		$version.StartsWith("ripgrep $pin ")
	}
	Assert-That "Git in $Distro uses Git for Windows' Credential Manager" {
		$helper = Get-LastLine (Invoke-Guest -Distro $Distro -Script 'git config --global credential.helper')
		Write-Host "  $helper"
		$helper -like '/mnt/c/Program\ Files/Git/*/git-credential-manager.exe'
	}
	Assert-That "$Distro's /etc/wsl.conf turns systemd on and makes tester the default user" {
		(Invoke-Guest -Distro $Distro -Script 'grep -qx systemd=true /etc/wsl.conf && grep -qx default=tester /etc/wsl.conf').ExitCode -eq 0
	}
	$distribution = Invoke-Guest -Distro $Distro -User root -Script 'cat /etc/wsl-distribution.conf 2>/dev/null'
	$oobe = (Read-Ini $distribution.Output)['oobe']
	if ($oobe -and $oobe['command']) {
		$command = $oobe['command']
		Assert-That "the image's first-run command ($command) exits 0 with no input in $Distro" {
			$run = Invoke-Guest -Distro $Distro -User root -Script "$command </dev/null"
			if ($run.ExitCode -ne 0) {
				$run.Output | ForEach-Object { Write-Host "  $_" }
			}
			$run.ExitCode -eq 0
		}
	} else {
		Write-Host "ok: $Distro's image names no first-run command"
	}
}

# Runs `mise bootstrap` on the host with the given arguments.
function Invoke-HostBootstrap {
	param([string[]] $Arguments)
	Invoke-Native -FilePath $mise -Arguments $Arguments
}

Write-Step "Cloning the last commit as <origin>"
if (Test-Path $work) {
	Remove-Item -Recurse -Force $work
}
New-Item -ItemType Directory -Path $work | Out-Null
& git clone --quiet --no-hardlinks $root $origin
if ($LASTEXITCODE -ne 0) {
	throw "Couldn't clone $root as $origin"
}
# CI checks out a detached commit, and --adopt needs a branch.
& git -C $origin switch --quiet -c test
if ($LASTEXITCODE -ne 0) {
	throw "Couldn't make the branch test in $origin"
}
# mise reads a project config from the folder it runs in and its parents;
# the home folder has none.
Set-Location $HOME
& wsl.exe --version

Write-Step 'Installing mise'
Invoke-RestMethod https://mise.run/powershell | Invoke-Expression
& $mise --version
if ($LASTEXITCODE -ne 0) {
	throw "mise didn't install"
}

Write-Step "Registering test-existing from $Image, which the task didn't create"
$existing = Invoke-Native -FilePath 'wsl.exe' -Arguments @('--install', $Image, '--name', 'test-existing', '--no-launch')
if ($existing.ExitCode -ne 0) {
	throw "wsl --install $Image --name test-existing failed"
}

Write-Step "Writing Terminal's settings.json, with a comment and another key"
New-Item -ItemType Directory -Force -Path (Split-Path $terminal) | Out-Null
[IO.File]::WriteAllText($terminal, "// Written before the bootstrap.`n{`n    `"copyOnSelect`": true,`n    `"defaultProfile`": `"{00000000-0000-0000-0000-000000000000}`"`n}`n")

Write-Step 'The first bootstrap'
$first = Invoke-HostBootstrap @('-E', "test-windows-$img", 'bootstrap', '--adopt', $origin, '--save-env', '--yes')

Write-Step 'Checking the host and test-distro'
Assert-That 'the first bootstrap exits 0' { $first.ExitCode -eq 0 }
$testId = Get-DistroId 'test-distro'
Assert-That 'test-distro is registered' { $null -ne $testId }
Assert-That "test-distro is WSL's default distro" { $testId -and $testId -eq (Get-DefaultDistroId) }
Test-Distro -Distro 'test-distro' -Machine 'test-wsl-guest'
Assert-That "~/.wslconfig has test.wslconfig's [wsl2] keys" { Test-WslConfig (Join-Path $config 'conf.d\test\test.wslconfig') }
Assert-That 'the task left test-existing alone' {
	@($first.Output | Where-Object { $_ -like "test-existing already exists, and wsl-distro didn't create it*" }).Count -eq 1
}
Assert-That 'test-existing has no user tester' {
	(Invoke-Native -Quiet -FilePath 'wsl.exe' -Arguments @('-d', 'test-existing', '-u', 'root', '--exec', 'id', 'tester')).ExitCode -ne 0
}
$settings = Get-Content -Raw $terminal
Assert-That "Terminal's default profile is test-distro" { $settings -match '"defaultProfile"\s*:\s*"test-distro"' }
Assert-That "Terminal's settings.json kept its other key" {
	# Not the comment: Windows Terminal, which Windows Server 2025 includes,
	# rewrites the file as plain JSON when it saves its settings.
	$kept = $settings -match '"copyOnSelect"\s*:\s*true'
	if (-not $kept) {
		Write-Host '  settings.json is now:'
		$settings -split "`n" | ForEach-Object { Write-Host "    $($_.TrimEnd())" }
	}
	$kept
}
# Only standard output, which is the JSON; warnings go to standard error.
$ErrorActionPreference = 'Continue'
$packages = @(& $mise bootstrap packages status --json 2>$null) -join "`n"
$ErrorActionPreference = 'Stop'
Assert-That 'mise checked Git.Git with a working WinGet' {
	$ok = Test-WingetGitStatus $packages
	if (-not $ok) {
		Write-Host "  mise bootstrap packages status --json printed: $packages"
	}
	$ok
}
Assert-That "the first bootstrap didn't skip WinGet's packages" {
	@($first.Output | Where-Object { $_ -match 'winget: .*skipped' }).Count -eq 0
}
Assert-That 'the theme is dark, for apps and for Windows' {
	(Get-RegistryValue $personalizeKey 'AppsUseLightTheme') -eq 0 -and (Get-RegistryValue $personalizeKey 'SystemUsesLightTheme') -eq 0
}
Assert-That "the taskbar's icons are aligned left" { (Get-RegistryValue $advancedKey 'TaskbarAl') -eq 0 }
# Windows puts the taskbar on another edge from build 26300.8493 on. On an
# older one, such as Windows Server 2025, the bootstrap leaves it, and says so.
$windowsKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$build = [int] (Get-RegistryValue $windowsKey 'CurrentBuildNumber')
$revision = [int] (Get-RegistryValue $windowsKey 'UBR')
if ($build -gt 26300 -or ($build -eq 26300 -and $revision -ge 8493)) {
	Assert-That 'the taskbar is on the top edge' { @(Get-RegistryValue $stuckRectsKey 'Settings')[12] -eq 1 }
} else {
	Assert-That "the first bootstrap says Windows $build.$revision can't move the taskbar" {
		@($first.Output | Where-Object { $_ -like "*Windows $build.$revision can't put the taskbar on another edge*" }).Count -eq 1
	}
}
Assert-That 'the wallpaper is a copy of conf.d/test/desktop.png' {
	$wallpaper = Get-RegistryValue $desktopKey 'Wallpaper'
	$wallpaper -like (Join-Path $desktopDir 'wallpaper-*.png') -and (Test-Path -LiteralPath $wallpaper) -and
	(Get-FileHash -LiteralPath $wallpaper).Hash -eq (Get-FileHash -LiteralPath (Join-Path $config 'conf.d\test\desktop.png')).Hash -and
	(Get-RegistryValue $wallpapersKey 'BackgroundType') -eq 0
}

Write-Step 'A second bootstrap'
$second = Invoke-HostBootstrap @('bootstrap', '--yes')
Assert-That 'the second bootstrap exits 0' { $second.ExitCode -eq 0 }
Assert-That 'it updates test-distro' { @($second.Output | Where-Object { $_ -like 'Updating test-distro,*' }).Count -eq 1 }
Assert-That 'it leaves test-existing alone again' {
	@($second.Output | Where-Object { $_ -like "test-existing already exists, and wsl-distro didn't create it*" }).Count -eq 1
}
Assert-That 'mise bootstrap status --missing still exits 0 in test-distro' {
	(Invoke-Guest -Distro 'test-distro' -Script 'PATH=$HOME/.local/bin:$PATH mise bootstrap status --missing').ExitCode -eq 0
}
Assert-That 'it finds the desktop as configured' {
	@($second.Output | Where-Object { $_ -like '*The desktop is as configured.*' }).Count -eq 1
}

Write-Step "Bootstraps that don't select a Windows host set"
$savedEnv = Join-Path $HOME '.config\mise\miserc.local.toml'
foreach ($selection in @('no-such-set', 'test-linux')) {
	$stopped = Invoke-HostBootstrap @('-E', $selection, 'bootstrap', '--yes')
	Assert-That "mise -E $selection bootstrap --yes exits non-zero" { $stopped.ExitCode -ne 0 }
	Assert-That "it says no Windows host set is selected" {
		@($stopped.Output | Where-Object { $_ -like "*this bootstrap doesn't select one of this config's Windows host machine sets.*" }).Count -eq 1
	}
}
Assert-That "the host still saves test-windows-$img" {
	(Get-Content -Raw $savedEnv) -match ('env = \["test-windows-' + $img + '"\]')
}

Write-Step 'Committing change B to <origin>'
$wslconfig = Join-Path $origin 'conf.d\test\test.wslconfig'
$text = [IO.File]::ReadAllText($wslconfig)
$changed = $text -replace '(?m)^memory=.*$', 'memory=6GB'
if ($changed -eq $text) {
	throw "B must change a value in $wslconfig, which has no memory= line, or already has memory=6GB"
}
[IO.File]::WriteAllText($wslconfig, $changed)
$testConfig = Join-Path $origin 'conf.d\test\mise.test-machine.toml'
$old = Get-LockedRipgrep (Join-Path $origin 'mise.test-machine.lock')
$new = Get-RipgrepPin (Join-Path $origin 'dev\fixtures\update.toml')
if ($new -eq $old) {
	throw "dev/fixtures/update.toml must give ripgrep a version other than the one mise.test-machine.lock records ($old)"
}
# B asks for the version itself: mise won't lock an older release in place of
# a newer one with stronger provenance under the same request.
[IO.File]::WriteAllText($testConfig, ([IO.File]::ReadAllText($testConfig) -replace '(?m)^ripgrep = .*$', "ripgrep = `"$new`""))
[IO.File]::WriteAllText((Join-Path $origin 'conf.d\test\marker.txt'), "Changed by commit B.`n")
$hostConfig = Join-Path $origin "conf.d\test\mise.wsl-host-test-$img.toml"
$text = [IO.File]::ReadAllText($hostConfig)
$changed = $text -replace '(?m)^desktop_theme = "dark"$', 'desktop_theme = "light"' -replace '(?m)^desktop_wallpaper = .*$', 'desktop_background = "#3b3a75"'
if ($changed -notmatch '(?m)^desktop_theme = "light"$' -or $changed -notmatch '(?m)^desktop_background = ') {
	throw "B must turn the theme in $hostConfig light and swap its wallpaper for a color, but it has no desktop_theme = `"dark`" or desktop_wallpaper line"
}
[IO.File]::WriteAllText($hostConfig, $changed)
# The lock commands' isolation, as in the lock task.
$lockDir = New-Item -ItemType Directory -Path (Join-Path $work 'lock')
$saved = @{ MISE_CONFIG_DIR = $env:MISE_CONFIG_DIR; MISE_AUTO_ENV = $env:MISE_AUTO_ENV; MISE_CEILING_PATHS = $env:MISE_CEILING_PATHS; MISE_ENV = $env:MISE_ENV }
Push-Location $lockDir
try {
	$env:MISE_CONFIG_DIR = $origin
	$env:MISE_AUTO_ENV = 'false'
	$env:MISE_CEILING_PATHS = $lockDir.FullName
	Remove-Item Env:MISE_ENV -ErrorAction SilentlyContinue
	$lock = Invoke-Native -FilePath $mise -Arguments @('-E', 'linux,test-wsl-guest', 'lock', '--global', '--platform', 'linux-x64,linux-arm64')
} finally {
	Pop-Location
	foreach ($name in $saved.Keys) {
		if ($null -eq $saved[$name]) {
			Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
		} else {
			Set-Item -Path "Env:$name" -Value $saved[$name]
		}
	}
}
if ($lock.ExitCode -ne 0) {
	throw "Couldn't regenerate the test-wsl-guest locks for B"
}
& git -C $origin add -A
& git -C $origin -c user.name=test -c user.email=test@example.invalid commit --quiet -m 'B: update ripgrep, .wslconfig, the marker and the desktop'
if ($LASTEXITCODE -ne 0) {
	throw "Couldn't commit B to $origin"
}
$b = (& git -C $origin rev-parse HEAD).Trim()

Write-Step 'Updating the host, and with it test-distro, to B'
$update = Invoke-HostBootstrap @('bootstrap', '--self-update', '--update', '--yes')
Assert-That 'the host update exits 0' { $update.ExitCode -eq 0 }
Assert-That "the host's config is at B" { (& git -C $config rev-parse HEAD).Trim() -eq $b }
Assert-That "~/.wslconfig has B's [wsl2] keys" { Test-WslConfig $wslconfig }
Assert-That "the theme is B's, light" {
	(Get-RegistryValue $personalizeKey 'AppsUseLightTheme') -eq 1 -and (Get-RegistryValue $personalizeKey 'SystemUsesLightTheme') -eq 1
}
Assert-That "the desktop is B's solid color, #3b3a75" {
	(Get-RegistryValue $colorsKey 'Background') -eq '59 58 117' -and (Get-RegistryValue $desktopKey 'Wallpaper') -eq '' -and
	(Get-RegistryValue $wallpapersKey 'BackgroundType') -eq 1
}
Assert-That 'the copy of the old wallpaper is gone' {
	@(Get-ChildItem -Path $desktopDir -Filter 'wallpaper-*' -ErrorAction SilentlyContinue).Count -eq 0
}

Assert-That "test-distro's config is at B" { (Get-LastLine (Invoke-Guest -Distro 'test-distro' -Script 'git -C ~/.config/mise rev-parse HEAD')) -eq $b }
Assert-That "a login zsh in test-distro runs B's ripgrep $new" {
	(Get-LastLine (Invoke-Guest -Distro 'test-distro' -Script 'zsh -lic ''rg --version'' 2>/dev/null | head -n 1')).StartsWith("ripgrep $new ")
}
Assert-That "test-distro's marker has B's content" {
	(Get-LastLine (Invoke-Guest -Distro 'test-distro' -Script 'cat ~/.config/test-machine/marker.txt')) -eq 'Changed by commit B.'
}
Assert-That 'mise bootstrap status --missing exits 0 in test-distro' {
	(Invoke-Guest -Distro 'test-distro' -Script 'PATH=$HOME/.local/bin:$PATH mise bootstrap status --missing').ExitCode -eq 0
}

Write-Host ''
if ($script:failed -gt 0) {
	Write-Host "$($script:failed) checks failed."
	exit 1
}
Write-Host "Passed: Windows with $Image"
