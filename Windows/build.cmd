@echo off
setlocal
pushd "%~dp0"
call Tools\Environment.cmd
if /i "%~1"=="arm64" goto one
if /i "%~1"=="x64" goto one
if not "%~1"=="" exit /b 2
call :pack arm64 || exit /b 1
call :pack x64 || exit /b 1
popd
exit /b 0
:one
call :pack %~1 || exit /b 1
popd
exit /b 0
:pack
set "out=dist\win-%1"
set "zip=dist\HarborDAV-v1.4.4-Windows-11-%1.zip"
dotnet publish HarborDAV.csproj -c Release -r win-%1 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -o "%out%" || exit /b 1
tar.exe -a -cf "%zip%" -C "%out%" HarborDAV.exe README.txt Licenses || exit /b 1
certutil.exe -hashfile "%zip%" SHA256
exit /b %ERRORLEVEL%
