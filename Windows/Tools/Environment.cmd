@echo off
if not exist "%LOCALAPPDATA%\HarborDAV.Build\sdk\dotnet.exe" exit /b 0
set "DOTNET_ROOT=%LOCALAPPDATA%\HarborDAV.Build\sdk"
set "DOTNET_CLI_HOME=%LOCALAPPDATA%\HarborDAV.Build\cli"
set "NUGET_PACKAGES=%LOCALAPPDATA%\HarborDAV.Build\packages"
set "PATH=%DOTNET_ROOT%;%PATH%"
set "DOTNET_CLI_TELEMETRY_OPTOUT=1"
set "DOTNET_GENERATE_ASPNET_CERTIFICATE=false"
exit /b 0
