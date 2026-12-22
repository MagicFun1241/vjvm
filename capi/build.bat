@echo off
rem Build the vjvm C-ABI shared library consumed by go/vjvm (and any other
rem ctypes/cgo embedder). Run from the repository root or via capi\build.bat.
cd /d "%~dp0.."
if not exist bin mkdir bin
v -enable-globals -gc none -shared -prod -o bin\vjvm_capi.dll capi\capi.v
if errorlevel 1 exit /b 1
echo built bin\vjvm_capi.dll
