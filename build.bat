@echo off
rem Build TabPen.exe dari source (butuh Go terinstall: https://go.dev/dl)
setlocal
cd /d %~dp0
set GOOS=windows
set GOARCH=amd64
go build -trimpath -ldflags="-s -w" -o TabPen.exe .
if errorlevel 1 (
  echo Build GAGAL. Pastikan Go sudah terinstall dan ada di PATH.
  pause
  exit /b 1
)
echo Build beres: TabPen.exe
pause
