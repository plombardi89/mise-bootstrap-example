#Requires -Modules Pester
# Tests of conf.d/wsl-host/wsl-distro.ps1, run the way the wsl-distro task
# runs it: its arguments arrive in usage_* environment variables, it finds the
# config folder from its own location, and its state lives under
# %LOCALAPPDATA%. wsl.exe, mise and the registry are replaced by stand-ins kept
# in memory, so nothing here needs Windows.

Describe 'the wsl-distro task script' {
	BeforeAll {
		$script:fake = @{}
		$script:repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
		$script:ready = '/var/lib/mise-config/ready'
		$script:created = '/var/lib/mise-config/created'

		# Where a Windows path ends up inside the stand-in distro.
		function ConvertTo-FakeGuestPath {
			param([string] $Path)
			'/mnt/win' + (($Path -replace '^[A-Za-z]:', '') -replace '\\', '/')
		}

		# Copies the script and the repo's miserc.toml into a config folder laid
		# out like ~/.config/mise, so the script finds the machine sets next to it.
		function Initialize-ConfigFolder {
			param([string] $Folder)
			$scriptDir = Join-Path (Join-Path $Folder 'conf.d') 'wsl-host'
			New-Item -ItemType Directory -Force -Path $scriptDir | Out-Null
			Copy-Item (Join-Path (Join-Path (Join-Path $script:repo 'conf.d') 'wsl-host') 'wsl-distro.ps1') $scriptDir
			Copy-Item (Join-Path $script:repo 'miserc.toml') $Folder
			$script:scriptDir = $scriptDir
			$script:task = Join-Path $scriptDir 'wsl-distro.ps1'
		}

		# Stands in for wsl.exe, with distros kept in $fake, which BeforeEach
		# resets in place. A guest command runs as
		# `wsl -d <name> -u <user> --exec <command> <arguments>`. The stand-ins
		# are closures, which can't call this file's helpers, so they hold their
		# own copies of the few paths they need.
		$fake = $script:fake
		${function:wsl.exe} = {
			$call = @($args)
			$fake.Calls.Add($call)
			$code = 0
			switch ($call[0]) {
				'--version' { $code = $fake.VersionCode }
				'--install' {
					if ($fake.Fail['install']) {
						$code = 1
					} else {
						$fake.Distros[$call[[array]::IndexOf($call, '--name') + 1]] = [guid]::NewGuid().ToString()
					}
				}
				'--terminate' { $code = [int] $fake.Fail['terminate'] }
				'--set-default' { $fake.Default = $fake.Distros[$call[1]] }
				'-d' {
					$name = $call[1]
					$at = [array]::IndexOf($call, '--exec')
					$command = @($call[($at + 1)..($call.Count - 1)])
					switch ($command[0]) {
						'wslpath' { Write-Output ('/mnt/win' + (($command[-1] -replace '^[A-Za-z]:', '') -replace '\\', '/')) }
						'test' {
							if ($fake.Fail['probe']) {
								# WSL couldn't start the distro to run the check.
								Write-Output 'Failed to attach disk to WSL2 virtual machine.'
								$code = -1
							} elseif (-not $fake.Files.ContainsKey("${name}:$($command[-1])")) {
								$code = 1
							}
						}
						'touch' { $fake.Files["${name}:$($command[-1])"] = $true }
						'sh' {
							if ($command[1] -like '*guest-root.sh') {
								# Writes its marker, then creates the user once.
								$fake.Files["${name}:/var/lib/mise-config/created"] = $true
								$fake.Users["${name}:$($command[2])"] = $true
								$code = [int] $fake.Fail['root']
							} elseif ($command[1] -like '*guest-user.sh') {
								$code = [int] $fake.Fail['user']
							}
						}
					}
				}
			}
			Set-Variable -Name LASTEXITCODE -Value $code -Scope Global
		}.GetNewClosure()

		# The registry's Lxss key lists the registered distros and WSL's
		# default. These stand-ins answer for it, and pass every other path to
		# the real cmdlet.
		${function:Test-Path} = {
			if ("$($args[0])" -like 'HKCU:*') {
				return $true
			}
			Microsoft.PowerShell.Management\Test-Path @args
		}.GetNewClosure()
		${function:Get-ChildItem} = {
			if ("$($args[0])" -notlike 'HKCU:*') {
				return Microsoft.PowerShell.Management\Get-ChildItem @args
			}
			foreach ($entry in $fake.Distros.GetEnumerator()) {
				$name = $entry.Key
				$item = [pscustomobject]@{ PSChildName = $entry.Value }
				$item | Add-Member -MemberType ScriptMethod -Name GetValue -Value {
					param($valueName)
					if ($valueName -eq 'DistributionName') {
						$name
					}
				}.GetNewClosure()
				$item
			}
		}.GetNewClosure()
		${function:Get-ItemProperty} = {
			if ("$($args[0])" -notlike 'HKCU:*') {
				return Microsoft.PowerShell.Management\Get-ItemProperty @args
			}
			[pscustomobject]@{ DefaultDistribution = $fake.Default }
		}.GetNewClosure()

		# Stands in for mise: `mise config get -f <file> env_sets.<set>` prints
		# the set from the file, as a TOML array, or fails when there is no such
		# set.
		${function:mise} = {
			$call = @($args)
			$code = 1
			if ($call.Count -ge 5 -and $call[0] -eq 'config' -and $call[1] -eq 'get' -and $call[2] -eq '-f') {
				$set = $call[4] -replace '^env_sets\.', ''
				foreach ($line in Get-Content -Path $call[3]) {
					if ($line -match ('^' + [regex]::Escape($set) + '\s*=\s*(\[.*\])\s*$')) {
						Write-Output $Matches[1]
						$code = 0
					}
				}
			}
			Set-Variable -Name LASTEXITCODE -Value $code -Scope Global
		}.GetNewClosure()

		# Runs the script as the task does, with the given arguments in place
		# of the defaults, and returns its exit code and everything it printed.
		function Invoke-Task {
			param([hashtable] $With = @{})
			$values = @{
				name = 'test-distro'
				image = 'Ubuntu-26.04'
				user = 'tester'
				machine = 'test-wsl-guest'
				config_url = 'https://example.invalid/mise-config.git?ref=main'
				default = ''
			}
			foreach ($key in $With.Keys) {
				$values[$key] = $With[$key]
			}
			foreach ($key in $values.Keys) {
				if ($values[$key]) {
					Set-Item -Path "Env:usage_$key" -Value $values[$key]
				} else {
					Remove-Item -Path "Env:usage_$key" -ErrorAction SilentlyContinue
				}
			}
			$output = @(& $script:task -MiseBin 'mise' 6>&1)
			[pscustomobject]@{
				Code = $LASTEXITCODE
				Text = (@($output | ForEach-Object { "$_" })) -join "`n"
			}
		}

		# The wsl.exe calls that ran a command inside a distro.
		function Get-GuestCall {
			param([string] $Command)
			@($script:fake.Calls | Where-Object {
					$at = [array]::IndexOf($_, '--exec')
					$at -ge 0 -and $_[$at + 1] -eq $Command
				})
		}

		# The call that ran a guest script, by the script's name.
		function Get-ScriptCall {
			param([string] $Script)
			@(Get-GuestCall 'sh' | Where-Object { $_[[array]::IndexOf($_, '--exec') + 2] -like "*$Script" })
		}

		function Get-InstallCall {
			@($script:fake.Calls | Where-Object { $_[0] -eq '--install' })
		}

		# The calls that create a distro or run anything in one.
		function Get-ChangingCall {
			@($script:fake.Calls | Where-Object { $_[0] -in @('--install', '--terminate', '-d') })
		}

		function Test-GuestFile {
			param([string] $Path, [string] $Name = 'test-distro')
			$script:fake.Files.ContainsKey("${Name}:$Path")
		}

		function Register-FakeDistro {
			param([string] $Name = 'test-distro')
			$script:fake.Distros[$Name] = [guid]::NewGuid().ToString()
		}
	}

	BeforeEach {
		# Reset in place: the stand-ins hold this same table.
		$script:fake.Clear()
		$script:fake['VersionCode'] = 0
		$script:fake['Distros'] = @{}
		$script:fake['Default'] = $null
		$script:fake['Files'] = @{}
		$script:fake['Users'] = @{}
		$script:fake['Fail'] = @{}
		$script:fake['Calls'] = New-Object System.Collections.Generic.List[object]
		$script:savedLocalAppData = $env:LOCALAPPDATA
		$script:savedPath = $env:Path
		$env:LOCALAPPDATA = Join-Path $TestDrive ([guid]::NewGuid().ToString())
		$script:stateDir = Join-Path (Join-Path $env:LOCALAPPDATA 'mise-config') 'wsl'
		Initialize-ConfigFolder (Join-Path $TestDrive ([guid]::NewGuid().ToString()))
	}

	AfterEach {
		foreach ($key in 'name', 'image', 'user', 'machine', 'config_url', 'default') {
			Remove-Item -Path "Env:usage_$key" -ErrorAction SilentlyContinue
		}
		$env:LOCALAPPDATA = $script:savedLocalAppData
		$env:Path = $script:savedPath
	}

	Context 'a new distro' {
		It 'creates it from the image, sets it up as the user with the machine set, and marks it ready' {
			$result = Invoke-Task

			$result.Code | Should -Be 0
			(@(Get-InstallCall)[0] -join ' ') | Should -Be '--install Ubuntu-26.04 --name test-distro --no-launch'
			$rootCall = @(Get-ScriptCall 'guest-root.sh')
			$rootCall | Should -HaveCount 1
			$rootCall[0][3] | Should -Be 'root'
			$rootCall[0][-1] | Should -Be 'tester'
			$userCall = @(Get-ScriptCall 'guest-user.sh')
			$userCall | Should -HaveCount 1
			$userCall[0][3] | Should -Be 'tester'
			$userCall[0][-2] | Should -Be 'test-wsl-guest'
			$userCall[0][-1] | Should -Be 'https://example.invalid/mise-config.git?ref=main'
			Test-GuestFile $script:ready | Should -BeTrue
			Test-Path (Join-Path $script:stateDir 'test-distro.intent') | Should -BeFalse
			$script:fake.Default | Should -BeNullOrEmpty
		}

		It 'makes it the default with --default' {
			(Invoke-Task -With @{ default = 'true' }).Code | Should -Be 0

			$script:fake.Default | Should -Be $script:fake.Distros['test-distro']
		}

		It 'passes no bare ~, which PowerShell 7 turns into the Windows home folder' {
			(Invoke-Task).Code | Should -Be 0

			@($script:fake.Calls | Where-Object { $_ -contains '~' }) | Should -HaveCount 0
		}
	}

	Context 'WSL missing' {
		It 'stops with how to install WSL, and changes nothing' {
			$script:fake.VersionCode = 1

			$result = Invoke-Task

			$result.Code | Should -Not -Be 0
			$result.Text | Should -BeLike '*reboot*mise bootstrap*wsl --install --no-distribution*'
			Get-ChangingCall | Should -HaveCount 0
			Test-Path $script:stateDir | Should -BeFalse
		}
	}

	Context 'bad arguments' {
		It 'rejects <What> before any intent file, wsl --install or guest step' -ForEach @(
			@{ What = 'a missing name'; With = @{ name = '' } }
			@{ What = 'a missing --image'; With = @{ image = '' } }
			@{ What = 'a missing --user'; With = @{ user = '' } }
			@{ What = 'a missing --machine'; With = @{ machine = '' } }
			@{ What = 'the user root'; With = @{ user = 'root' } }
			@{ What = 'an uppercase user name'; With = @{ user = 'Tester' } }
			@{ What = 'a user name with a space'; With = @{ user = 'test er' } }
			@{ What = 'a user name that starts with a digit'; With = @{ user = '1tester' } }
			@{ What = 'a user name of 33 characters'; With = @{ user = ('a' * 33) } }
			@{ What = 'a distro name with ..'; With = @{ name = 'ws..test' } }
			@{ What = 'a distro name with \'; With = @{ name = 'ws\test' } }
			@{ What = 'a distro name with /'; With = @{ name = 'ws/test' } }
			@{ What = 'a distro name with a space'; With = @{ name = 'ws test' } }
			@{ What = 'a distro name that starts with -'; With = @{ name = '-ws' } }
			@{ What = 'a distro name of 65 characters'; With = @{ name = ('a' * 65) } }
			@{ What = 'an image name with a space'; With = @{ image = 'Fedora Linux' } }
			@{ What = 'an image name that starts with -'; With = @{ image = '-Ubuntu-26.04' } }
			@{ What = 'a machine name with ..'; With = @{ machine = '../test' } }
			@{ What = 'a machine name with a space'; With = @{ machine = 'test wsl' } }
			@{ What = 'a misspelled machine set'; With = @{ machine = 'test-wsl-guets' } }
			@{ What = "a Windows host's set"; With = @{ machine = 'test-windows-ubuntu' } }
			@{ What = 'the Windows host role set'; With = @{ machine = 'windows-dev' } }
			@{ What = "a Windows host machine's set"; With = @{ machine = 'example-workstation' } }
		) {
			$result = Invoke-Task -With $With

			$result.Code | Should -Not -Be 0
			$result.Text | Should -BeLike '*error:*'
			Get-ChangingCall | Should -HaveCount 0
			Test-Path $script:stateDir | Should -BeFalse
		}

		It 'sets the distro up when a run rejected for a misspelled set is repeated with the right one' {
			(Invoke-Task -With @{ machine = 'test-wsl-guets' }).Code | Should -Not -Be 0

			(Invoke-Task).Code | Should -Be 0
			Test-GuestFile $script:ready | Should -BeTrue
		}

		It 'accepts <What>' -ForEach @(
			@{ What = 'a distro name of 64 characters'; With = @{ name = ('a' * 64) } }
			@{ What = 'a distro name with dots, underscores and dashes'; With = @{ name = 'Ws.test_1-a' } }
			@{ What = 'a user name of 32 characters'; With = @{ user = ('a' * 32) } }
			@{ What = 'a user name that starts with an underscore'; With = @{ user = '_tester-1' } }
			@{ What = "the WSL distros' role set"; With = @{ machine = 'wsl-dev' } }
			@{ What = "a Linux machine's set"; With = @{ machine = 'example-laptop' } }
		) {
			$name = 'test-distro'
			if ($With.ContainsKey('name')) {
				$name = $With['name']
			}

			(Invoke-Task -With $With).Code | Should -Be 0
			Test-GuestFile $script:ready -Name $name | Should -BeTrue
		}
	}

	Context 'paths' {
		It 'passes each script of a config folder with spaces to the guest as one argument' {
			Initialize-ConfigFolder (Join-Path $TestDrive 'Jane Doe\.config\mise')
			$rootScript = Join-Path $script:scriptDir 'guest-root.sh'
			$userScript = Join-Path $script:scriptDir 'guest-user.sh'

			(Invoke-Task).Code | Should -Be 0

			@(Get-GuestCall 'wslpath' | Where-Object { $_ -contains $rootScript }) | Should -HaveCount 1
			@(Get-GuestCall 'wslpath' | Where-Object { $_ -contains $userScript }) | Should -HaveCount 1
			$scripts = @(Get-GuestCall 'sh' | ForEach-Object { $_[[array]::IndexOf($_, '--exec') + 2] })
			$scripts | Should -Contain (ConvertTo-FakeGuestPath $rootScript)
			$scripts | Should -Contain (ConvertTo-FakeGuestPath $userScript)
		}

		It 'reaches a local config folder through /mnt, keeping its branch' {
			(Invoke-Task -With @{ config_url = 'D:\a\mise-config\origin?ref=test' }).Code | Should -Be 0

			@(Get-ScriptCall 'guest-user.sh')[0][-1] | Should -Be '/mnt/win/a/mise-config/origin?ref=test'
		}

		It 'adopts the host''s own checkout, on its branch, without --config-url' {
			$configDir = Split-Path -Parent (Split-Path -Parent $script:scriptDir)
			& git -C $configDir init --quiet --initial-branch=main
			$expected = $configDir
			if ($configDir -match '^[A-Za-z]:[\\/]') {
				$expected = ConvertTo-FakeGuestPath $configDir
			}

			(Invoke-Task -With @{ config_url = '' }).Code | Should -Be 0

			@(Get-ScriptCall 'guest-user.sh')[0][-1] | Should -Be "${expected}?ref=main"
		}

		It 'refuses, before it changes anything, a host config that isn''t a checkout, without --config-url' {
			$result = Invoke-Task -With @{ config_url = '' }

			$result.Code | Should -Not -Be 0
			$result.Text | Should -BeLike "*isn't a Git checkout on a branch*"
			Get-ChangingCall | Should -HaveCount 0
			Test-Path $script:stateDir | Should -BeFalse
		}
	}

	Context 'a distro that already exists' {
		It 'finishes a creation that an earlier run started, from its intent file' {
			Register-FakeDistro
			New-Item -ItemType Directory -Force -Path $script:stateDir | Out-Null
			Set-Content -Path (Join-Path $script:stateDir 'test-distro.intent') -Value 'started by an earlier run'

			$result = Invoke-Task

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike '*Finishing test-distro*'
			Get-InstallCall | Should -HaveCount 0
			Get-GuestCall 'sh' | Should -HaveCount 2
			Test-GuestFile $script:ready | Should -BeTrue
		}

		It 'finishes a creation that an earlier run started, from the created marker' {
			Register-FakeDistro
			$script:fake.Files["test-distro:$script:created"] = $true

			(Invoke-Task).Code | Should -Be 0
			Get-InstallCall | Should -HaveCount 0
			Get-GuestCall 'sh' | Should -HaveCount 2
			Test-GuestFile $script:ready | Should -BeTrue
		}

		It 'updates a distro that is already set up, with the machine set, as the user' {
			Register-FakeDistro
			$script:fake.Files["test-distro:$script:ready"] = $true

			$result = Invoke-Task -With @{ machine = 'wsl-dev'; default = 'true' }

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike '*Updating test-distro*'
			Get-InstallCall | Should -HaveCount 0
			Get-ScriptCall 'guest-root.sh' | Should -HaveCount 0
			$userCall = @(Get-ScriptCall 'guest-user.sh')
			$userCall | Should -HaveCount 1
			$userCall[0][3] | Should -Be 'tester'
			$userCall[0][-2] | Should -Be 'wsl-dev'
			$script:fake.Default | Should -Be $script:fake.Distros['test-distro']
		}

		It 'fails, and keeps the distro marked set up, when its update fails' {
			Register-FakeDistro
			$script:fake.Files["test-distro:$script:ready"] = $true
			$script:fake.Fail['user'] = 1

			$result = Invoke-Task

			$result.Code | Should -Not -Be 0
			$result.Text | Should -BeLike '*error: updating test-distro failed*'
			Test-GuestFile $script:ready | Should -BeTrue
		}

		It 'leaves alone a distro it did not create' {
			Register-FakeDistro

			$result = Invoke-Task

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike '*test-distro already exists*left alone*'
			Get-GuestCall 'sh' | Should -HaveCount 0
		}

		It "reports an error, rather than leaving it alone, when WSL can't check its markers" {
			Register-FakeDistro
			$script:fake.Fail['probe'] = 1

			$result = Invoke-Task

			$result.Code | Should -Not -Be 0
			$result.Text | Should -BeLike '*error:*test-distro*Failed to attach disk*'
			$result.Text | Should -Not -BeLike '*left alone*'
			Get-GuestCall 'sh' | Should -HaveCount 0
		}
	}

	Context 'failures' {
		It 'writes no ready marker, and says to run mise bootstrap again, when the <Step> step fails' -ForEach @(
			@{ Step = 'root'; Key = 'root' }
			@{ Step = 'wsl --terminate'; Key = 'terminate' }
			@{ Step = 'user'; Key = 'user' }
		) {
			$script:fake.Fail[$Key] = 1

			$result = Invoke-Task

			$result.Code | Should -Not -Be 0
			Test-GuestFile $script:ready | Should -BeFalse
			$result.Text | Should -BeLike '*test-distro isn''t set up yet. Run ?mise bootstrap? again*'
		}

		It 'finishes the distro on the next run, without creating it again' {
			$script:fake.Fail['user'] = 1
			(Invoke-Task).Code | Should -Not -Be 0
			$script:fake.Fail.Remove('user')

			$result = Invoke-Task

			$result.Code | Should -Be 0
			Test-GuestFile $script:ready | Should -BeTrue
			Get-InstallCall | Should -HaveCount 1
		}
	}
}
