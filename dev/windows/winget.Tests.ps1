#Requires -Modules Pester
# Tests of dev/windows/winget.ps1 that need no Windows: winget, Add-AppxPackage
# and Repair-WinGetPackageManager are replaced by stubs that act on a fake
# WinGet kept in memory.

Describe 'winget.ps1' {
	BeforeAll {
		. (Join-Path $PSScriptRoot 'winget.ps1')

		$script:fake = @{}
		$fake = $script:fake
		# WinGet prints its version only while the fake says it works.
		${function:winget} = {
			if ($fake.Works) {
				Write-Output 'v1.29.380'
				Set-Variable -Name LASTEXITCODE -Value 0 -Scope Global
			} else {
				Set-Variable -Name LASTEXITCODE -Value 1 -Scope Global
			}
		}.GetNewClosure()
		${function:Add-AppxPackage} = {
			$fake.Calls.Add('register ' + ($args -join ' '))
			if ($fake.RegisterThrows) {
				throw 'Deployment failed with HRESULT: 0x80073CF3'
			}
			if ($fake.RegisterFixes) {
				$fake.Works = $true
			}
		}.GetNewClosure()
		${function:Repair-WinGetPackageManager} = {
			$fake.Calls.Add('repair ' + ($args -join ' '))
			if ($fake.RepairThrows) {
				throw 'Could not find a release of App Installer'
			}
			if ($fake.RepairFixes) {
				$fake.Works = $true
			}
		}.GetNewClosure()

		# Runs the script's main function, and returns its exit code, everything
		# it printed, and the fixes it tried.
		function Invoke-Initialize {
			$output = @(Initialize-Winget -ModuleDir 'unused' -ModuleVersion '1.29.380' 6>&1)
			[pscustomobject]@{
				Code = @($output | Where-Object { $_ -is [int] })[-1]
				Text = @($output | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n"
				Registered = @($script:fake.Calls | Where-Object { $_ -like 'register *' }).Count
				Repaired = @($script:fake.Calls | Where-Object { $_ -like 'repair *' }).Count
			}
		}

		# mise's package status, as `mise bootstrap packages status --json` prints
		# it, with WinGet's section as given.
		function Get-StatusJson {
			param([string] $Winget)
			'{"dnf": {"available": false, "reason": "dnf not found", "packages": []}, "winget": ' + $Winget + '}'
		}
	}

	BeforeEach {
		$script:fake.Clear()
		$script:fake['Works'] = $false
		$script:fake['RegisterFixes'] = $false
		$script:fake['RegisterThrows'] = $false
		$script:fake['RepairFixes'] = $false
		$script:fake['RepairThrows'] = $false
		$script:fake['Calls'] = New-Object System.Collections.Generic.List[string]
	}

	Context 'making sure WinGet works' {
		It 'neither registers nor repairs WinGet that works, and prints its version' {
			$script:fake.Works = $true

			$result = Invoke-Initialize

			$result.Code | Should -Be 0
			$result.Registered | Should -Be 0
			$result.Repaired | Should -Be 0
			$result.Text | Should -BeLike '*v1.29.380*'
		}

		It 'registers WinGet for the user, and stops there when that fixes it' {
			$script:fake.RegisterFixes = $true

			$result = Invoke-Initialize

			$result.Code | Should -Be 0
			$script:fake.Calls | Should -Contain 'register -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
			$result.Repaired | Should -Be 0
			$result.Text | Should -BeLike '*v1.29.380*'
		}

		It 'repairs WinGet when registering <How>, and exits 0 once the repair fixes it' -ForEach @(
			@{ How = 'throws'; Throws = $true }
			@{ How = "doesn't help"; Throws = $false }
		) {
			$script:fake.RegisterThrows = $Throws
			$script:fake.RepairFixes = $true

			$result = Invoke-Initialize

			$result.Code | Should -Be 0
			$result.Registered | Should -Be 1
			$result.Repaired | Should -Be 1
			$result.Text | Should -BeLike '*v1.29.380*'
		}

		It 'exits non-zero, saying WinGet does not work, when the repair <How>' -ForEach @(
			@{ How = 'throws'; Throws = $true }
			@{ How = "doesn't help"; Throws = $false }
		) {
			$script:fake.RepairThrows = $Throws

			$result = Invoke-Initialize

			$result.Code | Should -Be 1
			$result.Repaired | Should -Be 1
			$result.Text | Should -BeLike '*error: WinGet does not work*'
		}

		It 'exits with the same code when run as a script, as CI runs it' {
			$script:fake.Works = $true
			Set-Variable -Name LASTEXITCODE -Value 1 -Scope Global

			& (Join-Path $PSScriptRoot 'winget.ps1') *>&1 | Out-Null

			$LASTEXITCODE | Should -Be 0
		}
	}

	Context 'the Git check' {
		It 'accepts WinGet available, and Git.Git installed with a version<Among>' -ForEach @(
			@{ Among = ''; Packages = '{"package": "Git.Git", "requested_version": "latest", "desired_state": "present", "state": "installed", "installed_version": "2.56.1"}' }
			@{ Among = ', among other packages'; Packages = '{"package": "Microsoft.WindowsTerminal", "state": "installed", "installed_version": "1.24"}, {"package": "Git.Git", "state": "installed", "installed_version": "2.56.1"}' }
		) {
			Test-WingetGitStatus (Get-StatusJson ('{"available": true, "packages": [' + $Packages + ']}')) | Should -BeTrue
		}

		It 'rejects <What>' -ForEach @(
			@{ What = 'WinGet not available'; Winget = '{"available": false, "reason": "winget not found", "packages": [{"package": "Git.Git", "state": "skipped", "installed_version": ""}]}' }
			@{ What = 'WinGet not available, with Git.Git shown as installed'; Winget = '{"available": false, "reason": "winget not found", "packages": [{"package": "Git.Git", "state": "installed", "installed_version": "2.56.1"}]}' }
			@{ What = 'Git.Git skipped'; Winget = '{"available": true, "packages": [{"package": "Git.Git", "state": "skipped", "installed_version": ""}]}' }
			@{ What = 'Git.Git skipped, even with a version shown'; Winget = '{"available": true, "packages": [{"package": "Git.Git", "state": "skipped", "installed_version": "2.56.1"}]}' }
			@{ What = 'Git.Git missing'; Winget = '{"available": true, "packages": [{"package": "Git.Git", "state": "missing", "installed_version": ""}]}' }
			@{ What = 'Git.Git installed with no version'; Winget = '{"available": true, "packages": [{"package": "Git.Git", "state": "installed", "installed_version": ""}]}' }
			@{ What = 'Git.Git not listed, as when the config does not declare it'; Winget = '{"available": true, "packages": [{"package": "Microsoft.WindowsTerminal", "state": "installed", "installed_version": "1.24"}]}' }
			@{ What = 'no packages at all'; Winget = '{"available": true, "packages": []}' }
		) {
			Test-WingetGitStatus (Get-StatusJson $Winget) | Should -BeFalse
		}

		It 'rejects status with no WinGet section, and output that is not JSON' {
			Test-WingetGitStatus '{"dnf": {"available": true, "packages": []}}' | Should -BeFalse
			Test-WingetGitStatus 'mise ERROR something went wrong' | Should -BeFalse
		}
	}
}
