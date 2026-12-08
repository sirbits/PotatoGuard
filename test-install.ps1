& 'dist\PotatoGuard-Setup.exe' /S > $env:TEMP\install.log 2>&1
Write-Host "Exit code: $LASTEXITCODE"
Write-Host "Log exists: $(Test-Path $env:TEMP\install.log)"
Write-Host "Log content:"
Get-Content $env:TEMP\install.log | Out-String | Write-Host