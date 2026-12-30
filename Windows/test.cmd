@echo off
setlocal
pushd "%~dp0"
call Tools\Environment.cmd
set "arch=arm64"
if /i "%PROCESSOR_ARCHITECTURE%"=="AMD64" set "arch=x64"
if /i "%~1"=="x64" set "arch=x64"
if /i "%~1"=="arm64" set "arch=arm64"
set "out=bin\checks\%arch%"
dotnet build HarborDAV.csproj -r win-%arch% -c Release --self-contained true -p:CheckBuild=true -o "%out%\app" || exit /b 1
"%out%\app\HarborDAV.exe" || exit /b 1
"%out%\app\HarborDAV.exe" layout dist\preview || exit /b 1
dotnet build Tests\WebCheck\WebCheck.csproj -r win-%arch% -c Release --self-contained true -o "%out%\web" || exit /b 1
"%out%\app\HarborDAV.exe" web "%out%\web\WebCheck.exe" dist\preview || exit /b 1
popd
exit /b 0
