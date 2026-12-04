@{
	Severity = @('Error', 'Warning')
	Rules = @{
		# The WSL scripts run under Windows PowerShell 5.1, which every
		# Windows 11 machine has, as well as PowerShell 7.
		PSUseCompatibleSyntax = @{
			Enable = $true
			TargetVersions = @('5.1', '7.4')
		}
	}
}
