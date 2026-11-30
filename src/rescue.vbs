' One-shot PotatoGuard rescue: use when the PC is lagging right now.
' It runs guardian.ps1 -Rescue with no window, so nothing has to be typed.
here = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & here & "\guardian.ps1"" -Rescue", 0, False
