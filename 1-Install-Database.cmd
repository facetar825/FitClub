@echo off
cd /d "%~dp0"
start "Microsoft Visual C++" /wait "%~dp0Installers\VC_redist.x64.exe" /install /norestart
set "vcResult=%errorlevel%"
if "%vcResult%"=="0" goto install_database
if "%vcResult%"=="3010" goto install_database
if "%vcResult%"=="1638" goto install_database
echo Visual C++ setup did not finish. Code: %vcResult%
pause
exit /b 1
:install_database
start "SQL Server 2025 LocalDB" /wait msiexec.exe /i "%~dp0Installers\SqlLocalDB.msi" /L*v "%TEMP%\FitClub-LocalDB-install.log"
