#Requires -Modules Pester
# Tests of conf.d/windows-desktop/desktop.ps1. The registry, the Windows calls
# that show a setting at once, and Explorer's restart are replaced by stubs
# that act on a registry kept in memory, so nothing here needs Windows. The
# wallpaper's files are real, under Pester's TestDrive.

Describe 'desktop.ps1' {
	BeforeAll {
		$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
		. ([IO.Path]::Combine($repo, 'conf.d', 'windows-desktop', 'desktop.ps1'))

		$script:fake = @{}
		$fake = $script:fake
		${function:Get-RegistryValue} = {
			param([string] $Path, [string] $Name)
			$fake.Registry["$Path|$Name"]
		}.GetNewClosure()
		${function:Write-RegistryValue} = {
			param([string] $Path, [string] $Name, [object] $Value, [string] $Type)
			if ($fake.FailWrite) {
				throw 'Requested registry access is not allowed.'
			}
			$fake.Registry["$Path|$Name"] = $Value
			$fake.Types["$Path|$Name"] = $Type
			$fake.Writes.Add("$Path|$Name")
		}.GetNewClosure()
		${function:Send-SettingChange} = {
			param([string] $Area)
			$fake.Calls.Add("setting $Area")
		}.GetNewClosure()
		${function:Invoke-WallpaperChange} = {
			param([string] $Path)
			$fake.Calls.Add("wallpaper $Path")
			$fake.Shows
		}.GetNewClosure()
		${function:Invoke-DesktopColor} = {
			param([int] $Red, [int] $Green, [int] $Blue)
			$fake.Calls.Add("color $Red $Green $Blue")
			$fake.Shows
		}.GetNewClosure()
		${function:Invoke-ExplorerRestart} = {
			$fake.Restarts++
		}.GetNewClosure()

		# Runs the script's main function with the given settings, and returns
		# its exit code and everything it printed.
		function Invoke-Desktop {
			param([hashtable] $With = @{})
			$output = @(Invoke-WindowsDesktop @With -ConfigDir $script:configDir -StateDir $script:stateDir 6>&1)
			[pscustomobject]@{
				Code = @($output | Where-Object { $_ -is [int] })[-1]
				Text = @($output | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n"
			}
		}

		# The copies of the wallpaper in the state folder.
		function Get-WallpaperCopy {
			@(Get-ChildItem -Path $script:stateDir -Filter 'wallpaper-*' -ErrorAction SilentlyContinue)
		}

		# StuckRects3's Settings value, with the taskbar on the given edge.
		function Get-TaskbarBlob {
			param([byte] $Edge)
			$bytes = [byte[]] (1..48)
			$bytes[12] = $Edge
			, $bytes
		}
	}

	BeforeEach {
		$script:fake.Clear()
		$script:fake['Registry'] = @{}
		$script:fake['Types'] = @{}
		$script:fake['Writes'] = New-Object System.Collections.Generic.List[string]
		$script:fake['Calls'] = New-Object System.Collections.Generic.List[string]
		$script:fake['Restarts'] = 0
		$script:fake['FailWrite'] = $false
		$script:fake['Shows'] = $true
		# A build that can put the taskbar on any edge.
		$script:fake.Registry["$WindowsKey|CurrentBuildNumber"] = '26300'
		$script:fake.Registry["$WindowsKey|UBR"] = 9974
		$script:configDir = Join-Path $TestDrive ([guid]::NewGuid().ToString())
		$script:stateDir = Join-Path $TestDrive ([guid]::NewGuid().ToString())
		$machine = [IO.Path]::Combine($script:configDir, 'conf.d', 'machines', 'box')
		New-Item -ItemType Directory -Force -Path $machine | Out-Null
		[IO.File]::WriteAllText((Join-Path $machine 'desktop.png'), 'the first image')
	}

	Context 'the theme' {
		It 'sets dark mode for apps and for Windows, and tells running programs' {
			$script:fake.Registry["$PersonalizeKey|AppsUseLightTheme"] = 1
			$script:fake.Registry["$PersonalizeKey|SystemUsesLightTheme"] = 1

			$result = Invoke-Desktop -With @{ Theme = 'dark' }

			$result.Code | Should -Be 0
			$script:fake.Registry["$PersonalizeKey|AppsUseLightTheme"] | Should -Be 0
			$script:fake.Registry["$PersonalizeKey|SystemUsesLightTheme"] | Should -Be 0
			$script:fake.Calls | Should -Contain 'setting ImmersiveColorSet'
			$script:fake.Restarts | Should -Be 0
		}

		It 'sets light mode on a machine that has never chosen one' {
			$result = Invoke-Desktop -With @{ Theme = 'light' }

			$result.Code | Should -Be 0
			$script:fake.Registry["$PersonalizeKey|AppsUseLightTheme"] | Should -Be 1
			$script:fake.Registry["$PersonalizeKey|SystemUsesLightTheme"] | Should -Be 1
		}

		It 'changes nothing when the theme is already as asked' {
			$script:fake.Registry["$PersonalizeKey|AppsUseLightTheme"] = 0
			$script:fake.Registry["$PersonalizeKey|SystemUsesLightTheme"] = 0

			$result = Invoke-Desktop -With @{ Theme = 'dark' }

			$result.Code | Should -Be 0
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Calls | Should -HaveCount 0
			$result.Text | Should -BeLike '*as configured*'
		}
	}

	Context 'the taskbar' {
		It 'aligns the icons left, and restarts Explorer once' {
			$script:fake.Registry["$AdvancedKey|TaskbarAl"] = 1

			$result = Invoke-Desktop -With @{ TaskbarAlignment = 'left' }

			$result.Code | Should -Be 0
			$script:fake.Registry["$AdvancedKey|TaskbarAl"] | Should -Be 0
			$script:fake.Restarts | Should -Be 1
		}

		It 'moves the taskbar to the <Edge> edge, keeping the rest of its settings' -ForEach @(
			@{ Edge = 'left'; Byte = 0 }
			@{ Edge = 'top'; Byte = 1 }
			@{ Edge = 'right'; Byte = 2 }
			@{ Edge = 'bottom'; Byte = 3 }
		) {
			$before = Get-TaskbarBlob -Edge (($Byte + 1) % 4)
			$script:fake.Registry["$StuckRectsKey|Settings"] = $before

			$result = Invoke-Desktop -With @{ TaskbarPosition = $Edge }

			$result.Code | Should -Be 0
			$after = [byte[]] $script:fake.Registry["$StuckRectsKey|Settings"]
			$after[12] | Should -Be $Byte
			$script:fake.Types["$StuckRectsKey|Settings"] | Should -Be 'Binary'
			$expected = Get-TaskbarBlob -Edge $Byte
			($after -join ',') | Should -Be ($expected -join ',')
			$script:fake.Restarts | Should -Be 1
		}

		It 'restarts Explorer once for a new edge and a new alignment together' {
			$script:fake.Registry["$AdvancedKey|TaskbarAl"] = 1
			$script:fake.Registry["$StuckRectsKey|Settings"] = Get-TaskbarBlob -Edge 3

			(Invoke-Desktop -With @{ TaskbarAlignment = 'left'; TaskbarPosition = 'top' }).Code | Should -Be 0

			$script:fake.Restarts | Should -Be 1
		}

		It 'leaves the taskbar, and Explorer, alone when they are already as asked' {
			$script:fake.Registry["$AdvancedKey|TaskbarAl"] = 1
			$script:fake.Registry["$StuckRectsKey|Settings"] = Get-TaskbarBlob -Edge 3

			$result = Invoke-Desktop -With @{ TaskbarAlignment = 'center'; TaskbarPosition = 'bottom' }

			$result.Code | Should -Be 0
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Restarts | Should -Be 0
		}

		It 'leaves the taskbar''s edge alone, saying why, on build <Build>.<Revision>' -ForEach @(
			@{ Build = '26100'; Revision = 7171 }
			@{ Build = '26300'; Revision = 8492 }
		) {
			$script:fake.Registry["$WindowsKey|CurrentBuildNumber"] = $Build
			$script:fake.Registry["$WindowsKey|UBR"] = $Revision
			$script:fake.Registry["$StuckRectsKey|Settings"] = Get-TaskbarBlob -Edge 3

			$result = Invoke-Desktop -With @{ TaskbarPosition = 'left' }

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike "*Windows $Build.$Revision can't put the taskbar on another edge*"
			@($script:fake.Registry["$StuckRectsKey|Settings"])[12] | Should -Be 3
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Restarts | Should -Be 0
		}

		It 'moves the taskbar on build <Build>.<Revision>' -ForEach @(
			@{ Build = '26300'; Revision = 8493 }
			@{ Build = '26400'; Revision = 1 }
		) {
			$script:fake.Registry["$WindowsKey|CurrentBuildNumber"] = $Build
			$script:fake.Registry["$WindowsKey|UBR"] = $Revision
			$script:fake.Registry["$StuckRectsKey|Settings"] = Get-TaskbarBlob -Edge 3

			(Invoke-Desktop -With @{ TaskbarPosition = 'left' }).Code | Should -Be 0

			@($script:fake.Registry["$StuckRectsKey|Settings"])[12] | Should -Be 0
			$script:fake.Restarts | Should -Be 1
		}

		It 'still aligns the icons on a build that can''t move the taskbar' {
			$script:fake.Registry["$WindowsKey|CurrentBuildNumber"] = '26100'
			$script:fake.Registry["$WindowsKey|UBR"] = 7171
			$script:fake.Registry["$AdvancedKey|TaskbarAl"] = 1
			$script:fake.Registry["$StuckRectsKey|Settings"] = Get-TaskbarBlob -Edge 3

			(Invoke-Desktop -With @{ TaskbarPosition = 'left'; TaskbarAlignment = 'left' }).Code | Should -Be 0

			$script:fake.Registry["$AdvancedKey|TaskbarAl"] | Should -Be 0
			@($script:fake.Registry["$StuckRectsKey|Settings"])[12] | Should -Be 3
			$script:fake.Restarts | Should -Be 1
		}

		It 'warns, and moves nothing, when Explorer has saved no taskbar settings' {
			$result = Invoke-Desktop -With @{ TaskbarPosition = 'top' }

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike '*warning:*'
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Restarts | Should -Be 0
		}
	}

	Context 'the background' {
		It 'sets a solid color, removes the wallpaper, and shows both at once' {
			$script:fake.Registry["$DesktopKey|Wallpaper"] = 'C:\old.jpg'

			$result = Invoke-Desktop -With @{ Background = '#3b3a75' }

			$result.Code | Should -Be 0
			$script:fake.Registry["$ColorsKey|Background"] | Should -Be '59 58 117'
			$script:fake.Types["$ColorsKey|Background"] | Should -Be 'String'
			$script:fake.Registry["$DesktopKey|Wallpaper"] | Should -Be ''
			$script:fake.Registry["$WallpapersKey|BackgroundType"] | Should -Be 1
			$script:fake.Types["$WallpapersKey|BackgroundType"] | Should -Be 'DWord'
			$script:fake.Calls | Should -Contain 'color 59 58 117'
			$script:fake.Calls | Should -Contain 'wallpaper '
		}

		It 'sets a wallpaper from conf.d, copied under a name taken from its contents' {
			$result = Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }

			$result.Code | Should -Be 0
			$copies = Get-WallpaperCopy
			$copies | Should -HaveCount 1
			$copies[0].Name | Should -Match '^wallpaper-[0-9a-f]{12}\.png$'
			[IO.File]::ReadAllText($copies[0].FullName) | Should -Be 'the first image'
			$script:fake.Registry["$DesktopKey|Wallpaper"] | Should -Be $copies[0].FullName
			$script:fake.Registry["$DesktopKey|WallpaperStyle"] | Should -Be '10'
			$script:fake.Registry["$DesktopKey|TileWallpaper"] | Should -Be '0'
			$script:fake.Registry["$WallpapersKey|BackgroundType"] | Should -Be 0
			$script:fake.Calls | Should -Contain "wallpaper $($copies[0].FullName)"
		}

		It 'changes nothing when it runs again with the same image' {
			(Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }).Code | Should -Be 0
			$script:fake.Writes.Clear()
			$script:fake.Calls.Clear()

			$result = Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }

			$result.Code | Should -Be 0
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Calls | Should -HaveCount 0
			$result.Text | Should -BeLike '*as configured*'
		}

		It 'sets the wallpaper again, under a new name, when the image changes' {
			(Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }).Code | Should -Be 0
			$first = (Get-WallpaperCopy)[0].FullName
			[IO.File]::WriteAllText([IO.Path]::Combine($script:configDir, 'conf.d', 'machines', 'box', 'desktop.png'), 'the second image')

			(Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }).Code | Should -Be 0

			$copies = Get-WallpaperCopy
			$copies | Should -HaveCount 1
			$copies[0].FullName | Should -Not -Be $first
			[IO.File]::ReadAllText($copies[0].FullName) | Should -Be 'the second image'
			$script:fake.Registry["$DesktopKey|Wallpaper"] | Should -Be $copies[0].FullName
		}

		It 'replaces a wallpaper with a color, and removes the copied image' {
			(Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }).Code | Should -Be 0

			(Invoke-Desktop -With @{ Background = '#000000' }).Code | Should -Be 0

			Get-WallpaperCopy | Should -HaveCount 0
			$script:fake.Registry["$DesktopKey|Wallpaper"] | Should -Be ''
			$script:fake.Registry["$WallpapersKey|BackgroundType"] | Should -Be 1
		}

		It 'replaces a color with a wallpaper' {
			(Invoke-Desktop -With @{ Background = '#000000' }).Code | Should -Be 0

			(Invoke-Desktop -With @{ Wallpaper = 'machines/box/desktop.png' }).Code | Should -Be 0

			$script:fake.Registry["$WallpapersKey|BackgroundType"] | Should -Be 0
			$script:fake.Registry["$DesktopKey|Wallpaper"] | Should -Be (Get-WallpaperCopy)[0].FullName
		}
	}

	Context 'arguments it refuses' {
		It 'refuses <What> before it changes anything' -ForEach @(
			@{ What = 'a theme that is neither light nor dark'; With = @{ Theme = 'blue' } }
			@{ What = 'a theme in capitals'; With = @{ Theme = 'Dark' } }
			@{ What = 'an edge that is not one'; With = @{ TaskbarPosition = 'middle' } }
			@{ What = 'right-aligned icons'; With = @{ TaskbarAlignment = 'right' } }
			@{ What = 'a color by name'; With = @{ Background = 'red' } }
			@{ What = 'a color with five digits'; With = @{ Background = '#3b3a7' } }
			@{ What = 'a color with a letter past f'; With = @{ Background = '#3b3a7g' } }
			@{ What = 'a wallpaper outside conf.d'; With = @{ Wallpaper = '../desktop.png' } }
			@{ What = 'a wallpaper on another drive'; With = @{ Wallpaper = 'C:\desktop.png' } }
			@{ What = 'a wallpaper that is not an image'; With = @{ Wallpaper = 'machines/box/desktop.gif' } }
			@{ What = 'a wallpaper that does not exist'; With = @{ Wallpaper = 'machines/box/none.png' } }
			@{ What = 'a wallpaper and a color together'; With = @{ Wallpaper = 'machines/box/desktop.png'; Background = '#000000' } }
			@{ What = 'a good setting beside a bad one'; With = @{ Theme = 'dark'; TaskbarPosition = 'middle' } }
		) {
			$result = Invoke-Desktop -With $With

			$result.Code | Should -Be 1
			$result.Text | Should -BeLike '*error:*'
			$script:fake.Writes | Should -HaveCount 0
			$script:fake.Calls | Should -HaveCount 0
			$script:fake.Restarts | Should -Be 0
		}

		It 'refuses a wallpaper given as a full path' {
			$result = Invoke-Desktop -With @{ Wallpaper = [IO.Path]::Combine($script:configDir, 'conf.d', 'machines', 'box', 'desktop.png') }

			$result.Code | Should -Be 1
			$script:fake.Writes | Should -HaveCount 0
		}
	}

	Context 'failures' {
		It 'exits 1, saying why, when a setting can''t be written' {
			$script:fake.FailWrite = $true

			$result = Invoke-Desktop -With @{ Theme = 'dark' }

			$result.Code | Should -Be 1
			$result.Text | Should -BeLike '*couldn''t set the desktop*'
		}

		It 'warns, but succeeds, when Windows doesn''t show a new background at once' {
			$script:fake.Shows = $false

			$result = Invoke-Desktop -With @{ Background = '#000000' }

			$result.Code | Should -Be 0
			$result.Text | Should -BeLike '*warning:*'
			$script:fake.Registry["$ColorsKey|Background"] | Should -Be '0 0 0'
		}
	}
}
