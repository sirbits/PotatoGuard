& 'dist\PotatoGuard-Setup.exe' /S
Get-Content "$env:TEMP\install.log" | Write-Host