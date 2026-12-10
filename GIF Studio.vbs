Option Explicit
' GIF Studio silent launcher - starts the app without a console window.
Dim sh, fso, base, cmd
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
base = fso.GetParentFolderName(WScript.ScriptFullName)

cmd = "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & base & "\GIFStudio.ps1"""

If WScript.Arguments.Count > 0 Then
  cmd = cmd & " -Open """ & WScript.Arguments(0) & """"
End If

sh.Run cmd, 0, False
