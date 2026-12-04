# The PowerShell modules the lint task and the Windows CI jobs use, at exact
# versions, from the PowerShell Gallery.
@{
	PSScriptAnalyzer = '1.25.0'
	Pester = '6.2.0'
	# For Repair-WinGetPackageManager, when WinGet doesn't work on a runner.
	'Microsoft.WinGet.Client' = '1.29.380'
}
