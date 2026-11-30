' Runs the PotatoGuard watchdog with no window. It runs watchdog.ps1 beside this file.
here = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & here & "\watchdog.ps1""", 0, False
