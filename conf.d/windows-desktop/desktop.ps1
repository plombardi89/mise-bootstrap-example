#Requires -Version 5.1
<#
.SYNOPSIS
Sets this Windows machine's theme, taskbar and desktop background.

.DESCRIPTION
A hook in mise.windows.toml, beside this script, runs it with the settings a
machine's own feature asks for in [vars] (the README's "Set a machine's
desktop"), and passes only the ones the machine sets:

  -Theme             light or dark, for apps and for Windows itself
  -TaskbarPosition   the screen edge the taskbar is on: bottom, top, left or
                     right
  -TaskbarAlignment  where the taskbar's icons and Start button sit: center
                     or left
  -Wallpaper         an image under conf.d/, such as
                     machines/<machine>/desktop.jpg: .jpg, .jpeg, .png
                     or .bmp
  -Background        a solid color, #RRGGBB, instead of an image

A setting it isn't given is left as it is. It checks every argument before
it changes anything, then writes only the values that differ, so running it
again changes nothing. A new theme or background shows at once. A taskbar
change restarts Explorer, which also closes File Explorer's windows.

The taskbar's position is byte 12 of the Settings value under StuckRects3,
which Explorer keeps up to date itself (0 left, 1 top, 2 right, 3 bottom).
Microsoft doesn't document it; Windows 11 honours it again from build
26300.8493, which brought back the setting. On an older build, Explorer puts
the byte back, so the script leaves the taskbar's edge alone there, and says
why, rather than write it and restart Explorer on every bootstrap. Explorer
saves the value when it exits, so the script stops Explorer rather than
asking it to close.

The wallpaper is copied to %LOCALAPPDATA%\mise-config\desktop under a name
taken from its contents, so a changed image gets a new path, and is set
again even though its file in the repo kept its name.

It exits 0 when every setting is as asked, and 1 when an argument is wrong
or a setting couldn't be written. Dot-sourced, it only defines its
functions, which the Pester tests replace. It runs in Windows PowerShell 5.1,
so it keeps to 5.1's syntax and to ASCII (AGENTS.md rule 10).
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'It runs in a console, through mise, and its messages are for the person watching.')]
param(
	[string] $ConfigDir = '',
	[string] $Theme = '',
	[string] $TaskbarPosition = '',
	[string] $TaskbarAlignment = '',
	[string] $Wallpaper = '',
	[string] $Background = ''
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$PersonalizeKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$AdvancedKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$StuckRectsKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3'
$DesktopKey = 'HKCU:\Control Panel\Desktop'
$ColorsKey = 'HKCU:\Control Panel\Colors'
$WallpapersKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers'
$WindowsKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

$PositionByte = @{ left = 0; top = 1; right = 2; bottom = 3 }
$WallpaperExtensions = @('.jpg', '.jpeg', '.png', '.bmp')

# Returns a registry value, or $null when it or its key doesn't exist.
function Get-RegistryValue {
	param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Name)
	$item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
	if ($null -eq $item) {
		return $null
	}
	$item.$Name
}

# Writes a registry value, creating its key when it doesn't exist.
function Write-RegistryValue {
	param(
		[Parameter(Mandatory)] [string] $Path,
		[Parameter(Mandatory)] [string] $Name,
		[Parameter(Mandatory)] [AllowEmptyString()] [object] $Value,
		[Parameter(Mandatory)] [ValidateSet('DWord', 'String', 'Binary')] [string] $Type
	)
	if (-not (Test-Path -Path $Path)) {
		New-Item -Path $Path -Force | Out-Null
	}
	New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

# Loads the Windows calls that apply a setting at once.
function Initialize-NativeMethod {
	if ('MiseConfig.DesktopNative' -as [type]) {
		return
	}
	Add-Type -Namespace MiseConfig -Name DesktopNative -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool SystemParametersInfo(uint action, uint param, string value, uint winIni);
[DllImport("user32.dll", SetLastError = true)]
public static extern bool SetSysColors(int count, int[] elements, int[] colors);
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr window, uint message, UIntPtr wParam, string lParam, uint flags, uint timeout, out UIntPtr result);
'@
}

# Tells running programs that a setting changed, as Settings does: the theme
# is "ImmersiveColorSet".
function Send-SettingChange {
	param([Parameter(Mandatory)] [string] $Area)
	Initialize-NativeMethod
	$result = [UIntPtr]::Zero
	# HWND_BROADCAST, WM_SETTINGCHANGE, SMTO_ABORTIFHUNG, at most 5 seconds.
	[MiseConfig.DesktopNative]::SendMessageTimeout([IntPtr] 0xffff, 0x001A, [UIntPtr]::Zero, $Area, 0x0002, 5000, [ref] $result) | Out-Null
}

# Shows the given wallpaper at once, or none for an empty path, and saves it,
# as Settings does. Returns whether Windows accepted it.
function Invoke-WallpaperChange {
	param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Path)
	Initialize-NativeMethod
	# SPI_SETDESKWALLPAPER, with SPIF_UPDATEINIFILE and SPIF_SENDCHANGE.
	[MiseConfig.DesktopNative]::SystemParametersInfo(0x0014, 0, $Path, 0x03)
}

# Shows the desktop's solid color at once. Returns whether Windows accepted it.
function Invoke-DesktopColor {
	param([Parameter(Mandatory)] [int] $Red, [Parameter(Mandatory)] [int] $Green, [Parameter(Mandatory)] [int] $Blue)
	Initialize-NativeMethod
	# COLOR_DESKTOP, as 0x00BBGGRR.
	[MiseConfig.DesktopNative]::SetSysColors(1, @(1), @($Red + ($Green * 256) + ($Blue * 65536)))
}

# Stops Explorer, which Windows then starts again, reading the taskbar's
# settings afresh. Stopping it, rather than asking it to close, keeps it from
# saving its own taskbar settings over the new ones.
function Invoke-ExplorerRestart {
	$shell = @(Get-Process -Name explorer -ErrorAction SilentlyContinue)
	if ($shell.Count -eq 0) {
		Write-Host 'Explorer isn''t running, so the taskbar changes when it next starts.'
		return
	}
	$shell | Stop-Process -Force
	for ($i = 0; $i -lt 20; $i++) {
		Start-Sleep -Milliseconds 250
		if (Get-Process -Name explorer -ErrorAction SilentlyContinue) {
			return
		}
	}
	# Windows starts the shell again by itself, unless that's turned off.
	Start-Process -FilePath 'explorer.exe'
}

# Returns the reasons the arguments can't be used, or none.
function Test-DesktopArgument {
	param([string] $ConfigDir, [string] $Theme, [string] $TaskbarPosition, [string] $TaskbarAlignment, [string] $Wallpaper, [string] $Background)
	$problems = New-Object System.Collections.Generic.List[string]
	if ($Theme -and $Theme -cnotin @('light', 'dark')) {
		$problems.Add("desktop_theme is '$Theme': use light or dark.")
	}
	if ($TaskbarPosition -and $TaskbarPosition -cnotin @('bottom', 'top', 'left', 'right')) {
		$problems.Add("desktop_taskbar_position is '$TaskbarPosition': use bottom, top, left or right.")
	}
	if ($TaskbarAlignment -and $TaskbarAlignment -cnotin @('center', 'left')) {
		$problems.Add("desktop_taskbar_alignment is '$TaskbarAlignment': use center or left.")
	}
	if ($Background -and $Background -notmatch '^#[0-9A-Fa-f]{6}$') {
		$problems.Add("desktop_background is '$Background': use a color like #3b3a75.")
	}
	if ($Wallpaper -and $Background) {
		$problems.Add('desktop_wallpaper and desktop_background are both set: a machine has an image or a solid color, not both.')
	}
	if ($Wallpaper) {
		$segments = @($Wallpaper -split '[\\/]')
		if ([IO.Path]::IsPathRooted($Wallpaper) -or $Wallpaper -match '^[A-Za-z]:' -or $segments -contains '..') {
			$problems.Add("desktop_wallpaper is '$Wallpaper': give a path under conf.d/, such as machines/<machine>/desktop.jpg.")
		} elseif ($WallpaperExtensions -notcontains [IO.Path]::GetExtension($Wallpaper).ToLowerInvariant()) {
			$problems.Add("desktop_wallpaper is '$Wallpaper': use a .jpg, .jpeg, .png or .bmp image.")
		} elseif (-not (Test-Path -LiteralPath (Join-Path (Join-Path $ConfigDir 'conf.d') $Wallpaper) -PathType Leaf)) {
			$problems.Add("desktop_wallpaper is '$Wallpaper', but conf.d/$Wallpaper doesn't exist.")
		}
	}
	$problems
}

# Sets what the arguments ask for, and returns the exit code, 0 or 1.
function Invoke-WindowsDesktop {
	param(
		[string] $Theme,
		[string] $TaskbarPosition,
		[string] $TaskbarAlignment,
		[string] $Wallpaper,
		[string] $Background,
		[Parameter(Mandatory)] [string] $ConfigDir,
		[Parameter(Mandatory)] [string] $StateDir
	)
	$problems = @(Test-DesktopArgument -ConfigDir $ConfigDir -Theme $Theme -TaskbarPosition $TaskbarPosition `
			-TaskbarAlignment $TaskbarAlignment -Wallpaper $Wallpaper -Background $Background)
	if ($problems.Count -gt 0) {
		foreach ($problem in $problems) {
			Write-Host "error: $problem"
		}
		return 1
	}

	$changed = $false
	$restart = $false
	try {
		if ($Theme) {
			$light = [int] ($Theme -eq 'light')
			$themeChanged = $false
			foreach ($name in 'AppsUseLightTheme', 'SystemUsesLightTheme') {
				if ((Get-RegistryValue -Path $PersonalizeKey -Name $name) -ne $light) {
					Write-RegistryValue -Path $PersonalizeKey -Name $name -Value $light -Type DWord
					$themeChanged = $true
				}
			}
			if ($themeChanged) {
				Send-SettingChange -Area 'ImmersiveColorSet'
				Write-Host "Theme: $Theme."
				$changed = $true
			}
		}

		if ($TaskbarAlignment) {
			$alignment = [int] ($TaskbarAlignment -eq 'center')
			if ((Get-RegistryValue -Path $AdvancedKey -Name 'TaskbarAl') -ne $alignment) {
				Write-RegistryValue -Path $AdvancedKey -Name 'TaskbarAl' -Value $alignment -Type DWord
				Write-Host "Taskbar icons: $TaskbarAlignment."
				$changed = $true
				$restart = $true
			}
		}

		if ($TaskbarPosition) {
			# The build, and its update number, which Settings shows as 26300.8493.
			$build = [int] (Get-RegistryValue -Path $WindowsKey -Name 'CurrentBuildNumber')
			$revision = [int] (Get-RegistryValue -Path $WindowsKey -Name 'UBR')
			$settings = Get-RegistryValue -Path $StuckRectsKey -Name 'Settings'
			if ($build -lt 26300 -or ($build -eq 26300 -and $revision -lt 8493)) {
				Write-Host "note: Windows $build.$revision can't put the taskbar on another edge, which needs build 26300.8493 or newer, so it stays where it is."
			} elseif ($null -eq $settings -or @($settings).Count -lt 13) {
				Write-Host 'warning: Explorer hasn''t saved its taskbar settings yet, so the taskbar can''t be moved. Sign in once, then run `mise bootstrap` again.'
			} else {
				$bytes = [byte[]] @($settings)
				if ($bytes[12] -ne $PositionByte[$TaskbarPosition]) {
					$bytes[12] = [byte] $PositionByte[$TaskbarPosition]
					Write-RegistryValue -Path $StuckRectsKey -Name 'Settings' -Value $bytes -Type Binary
					Write-Host "Taskbar: on the $TaskbarPosition edge."
					$changed = $true
					$restart = $true
				}
			}
		}

		if ($Background) {
			$red = [Convert]::ToInt32($Background.Substring(1, 2), 16)
			$green = [Convert]::ToInt32($Background.Substring(3, 2), 16)
			$blue = [Convert]::ToInt32($Background.Substring(5, 2), 16)
			$rgb = "$red $green $blue"
			if ((Get-RegistryValue -Path $ColorsKey -Name 'Background') -ne $rgb -or
				(Get-RegistryValue -Path $DesktopKey -Name 'Wallpaper') -ne '' -or
				(Get-RegistryValue -Path $WallpapersKey -Name 'BackgroundType') -ne 1) {
				Write-RegistryValue -Path $ColorsKey -Name 'Background' -Value $rgb -Type String
				Write-RegistryValue -Path $DesktopKey -Name 'Wallpaper' -Value '' -Type String
				Write-RegistryValue -Path $WallpapersKey -Name 'BackgroundType' -Value 1 -Type DWord
				$shown = (Invoke-DesktopColor -Red $red -Green $green -Blue $blue) -and (Invoke-WallpaperChange -Path '')
				if (-not $shown) {
					Write-Host 'warning: Windows didn''t show the new background now; it shows at the next sign-in.'
				}
				Remove-Item -Path (Join-Path $StateDir 'wallpaper-*') -Force -ErrorAction SilentlyContinue
				Write-Host "Desktop background: $Background."
				$changed = $true
			}
		}

		if ($Wallpaper) {
			$source = Join-Path (Join-Path $ConfigDir 'conf.d') $Wallpaper
			# .NET's SHA-256 rather than Get-FileHash: Windows PowerShell started
			# from PowerShell 7, as mise may start it, takes 7's module path, and
			# then can't load the module Get-FileHash comes from.
			$sha256 = [Security.Cryptography.SHA256]::Create()
			try {
				$digest = $sha256.ComputeHash([IO.File]::ReadAllBytes($source))
			} finally {
				$sha256.Dispose()
			}
			$hash = -join @($digest[0..5] | ForEach-Object { $_.ToString('x2') })
			$target = Join-Path $StateDir ("wallpaper-$hash" + [IO.Path]::GetExtension($source).ToLowerInvariant())
			if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or
				(Get-RegistryValue -Path $DesktopKey -Name 'Wallpaper') -ne $target -or
				(Get-RegistryValue -Path $DesktopKey -Name 'WallpaperStyle') -ne '10' -or
				(Get-RegistryValue -Path $DesktopKey -Name 'TileWallpaper') -ne '0' -or
				(Get-RegistryValue -Path $WallpapersKey -Name 'BackgroundType') -ne 0) {
				New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
				Get-ChildItem -Path $StateDir -Filter 'wallpaper-*' | Where-Object { $_.FullName -ne $target } | Remove-Item -Force
				Copy-Item -LiteralPath $source -Destination $target -Force
				# Fill: the image covers the screen, keeping its proportions.
				Write-RegistryValue -Path $DesktopKey -Name 'WallpaperStyle' -Value '10' -Type String
				Write-RegistryValue -Path $DesktopKey -Name 'TileWallpaper' -Value '0' -Type String
				Write-RegistryValue -Path $DesktopKey -Name 'Wallpaper' -Value $target -Type String
				Write-RegistryValue -Path $WallpapersKey -Name 'BackgroundType' -Value 0 -Type DWord
				if (-not (Invoke-WallpaperChange -Path $target)) {
					Write-Host 'warning: Windows didn''t show the new wallpaper now; it shows at the next sign-in.'
				}
				Write-Host "Wallpaper: $Wallpaper."
				$changed = $true
			}
		}

		if ($restart) {
			Invoke-ExplorerRestart
		}
	} catch {
		Write-Host "error: couldn't set the desktop: $($_.Exception.Message)"
		return 1
	}
	if (-not $changed) {
		Write-Host 'The desktop is as configured.'
	}
	0
}

# Run as the hook, rather than dot-sourced by the tests.
if ($MyInvocation.InvocationName -ne '.') {
	$stateDir = Join-Path (Join-Path $env:LOCALAPPDATA 'mise-config') 'desktop'
	exit (Invoke-WindowsDesktop -Theme $Theme -TaskbarPosition $TaskbarPosition -TaskbarAlignment $TaskbarAlignment `
			-Wallpaper $Wallpaper -Background $Background -ConfigDir $ConfigDir -StateDir $stateDir)
}
