; 易格音乐 (E-Cells Music) 轻量级 Windows 安装包脚本 (NSIS LZMA)
; 用法: makensis /DVERSION=2.3.0 /DARCH=x64 /DEXE_PATH=..\dist\ecells-music-v2.3.0-windows-x64.exe setup.nsi

!ifndef VERSION
  !define VERSION "2.3.0"
!endif
!ifndef ARCH
  !define ARCH "x64"
!endif
!ifndef EXE_PATH
  !define EXE_PATH "..\dist\ecells-music-v${VERSION}-windows-${ARCH}.exe"
!endif

Name "易格音乐 v${VERSION} (${ARCH})"
OutFile "..\dist\ecells-music-v${VERSION}-windows-${ARCH}-setup.exe"
InstallDir "$LOCALAPPDATA\ECellsMusic"
RequestExecutionLevel user
SetCompressor /SOLID lzma
Unicode true

Page directory
Page instfiles
UninstPage confirm
UninstPage instfiles

Section "Main"
  SetOutPath "$INSTDIR"
  File "/oname=ECellsMusic.exe" "${EXE_PATH}"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateDirectory "$SMPROGRAMS\易格音乐"
  CreateShortCut "$SMPROGRAMS\易格音乐\易格音乐.lnk" "$INSTDIR\ECellsMusic.exe"
  CreateShortCut "$SMPROGRAMS\易格音乐\卸载易格音乐.lnk" "$INSTDIR\Uninstall.exe"
  CreateShortCut "$DESKTOP\易格音乐.lnk" "$INSTDIR\ECellsMusic.exe"
SectionEnd

Section "Uninstall"
  Delete "$DESKTOP\易格音乐.lnk"
  Delete "$SMPROGRAMS\易格音乐\易格音乐.lnk"
  Delete "$SMPROGRAMS\易格音乐\卸载易格音乐.lnk"
  RMDir "$SMPROGRAMS\易格音乐"
  Delete "$INSTDIR\ECellsMusic.exe"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
