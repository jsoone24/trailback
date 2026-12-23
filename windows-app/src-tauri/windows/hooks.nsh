; Explorer's folder menu gets "Trailback으로 열기": a library is a folder, so it cannot be a file type.
; Added for the current user when the app is installed, taken out again when it is removed.
; Earlier installers shipped libheif and libde265 in resources\heif; they are gone from the app now (HEVC
; patents), and an update over the old install would leave them behind.
!macro NSIS_HOOK_PREINSTALL
  RMDir /r "$INSTDIR\resources\heif"
  ; Older installers put the licence files in a top-level licenses folder; they now live in resources\licenses.
  ; Left alone, the old files stay after the new uninstaller runs.
  RMDir /r "$INSTDIR\licenses"
!macroend

!macro NSIS_HOOK_POSTINSTALL
  WriteRegStr HKCU "Software\Classes\Directory\shell\Trailback" "" "Trailback으로 열기"
  WriteRegStr HKCU "Software\Classes\Directory\shell\Trailback" "Icon" "$INSTDIR\${MAINBINARYNAME}.exe"
  WriteRegStr HKCU "Software\Classes\Directory\shell\Trailback\command" "" '"$INSTDIR\${MAINBINARYNAME}.exe" "%1"'
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  DeleteRegKey HKCU "Software\Classes\Directory\shell\Trailback"
  ; The core keeps its folder-watch list in %LOCALAPPDATA%\Trailback, outside the identifier folders that
  ; Tauri's "delete app data" box clears. Same box, same rule. Libraries and photo folders are never touched.
  ${If} $DeleteAppDataCheckboxState = 1
  ${AndIf} $UpdateMode <> 1
    RMDir /r "$LOCALAPPDATA\Trailback"
    ; Its caches (road summaries, downloaded maps) are kept there too, under the core's own identifier.
    RMDir /r "$LOCALAPPDATA\com.trailback.app\Caches"
    RMDir "$LOCALAPPDATA\com.trailback.app"
  ${EndIf}
!macroend
