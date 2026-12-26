# Saves a DWG as DXF with the AutoCAD of this computer, in the background. Called by underlay.rb.
# In: ASB_CONSOLE (accoreconsole.exe), ASB_DWG, ASB_WORK (an empty folder), ASB_SECONDS. Out: ASB_WORK\sheet.dxf.
# Only a copy is opened: the drawing itself may be open in AutoCAD, and a script beside it must not run.
$ErrorActionPreference = 'Stop'
try {
  $work = $env:ASB_WORK.Replace('/', '\')
  Copy-Item -LiteralPath $env:ASB_DWG.Replace('/', '\') -Destination "$work\sheet.dwg"
  # The folder is asked for in AutoCAD itself, so its name never goes through the script file.
  $lisp = '(command "_.SAVEAS" "_DXF" "_V" "_2018" "16" (strcat (getvar "DWGPREFIX") "made.dxf"))'
  [IO.File]::WriteAllText("$work\sheet.scr", "FILEDIA`r`n0`r`n$lisp`r`n", [Text.Encoding]::ASCII)
  $run = Start-Process -FilePath $env:ASB_CONSOLE.Replace('/', '\') -ArgumentList "/i `"$work\sheet.dwg`" /s `"$work\sheet.scr`"" -WindowStyle Hidden -PassThru
  if (-not $run.WaitForExit([int]$env:ASB_SECONDS * 1000)) { $run.Kill(); $run.WaitForExit() }
  elseif ((Get-Content -LiteralPath "$work\made.dxf" -Tail 1) -eq 'EOF') { Move-Item -LiteralPath "$work\made.dxf" -Destination "$work\sheet.dxf" }
} catch { [IO.File]::WriteAllText("$env:ASB_WORK\why.txt", $_.Exception.Message) }
