@echo off
rem ==========================================================================
rem  AgriPulse - START HERE
rem
rem  Double-click this file. In about two minutes it:
rem    1. finds SQL Server (offers to install SQL Server Express if missing)
rem    2. finds SSMS (offers to install it if missing)
rem    3. copies the data files to C:\AgriPulse\data
rem    4. builds and loads the warehouse: ref, Bronze, Silver, Gold
rem    5. runs the 20 data-quality checks
rem    6. checks Python (optional, for the notebooks)
rem    7. with Python: validates the metrics and writes the model predictions
rem    8. opens SSMS with the scripts, the three reports and the project folder
rem
rem  Options (add them after the file name in a terminal):
rem    START_HERE.bat -Server .\SQLEXPRESS     use this SQL Server
rem    START_HERE.bat -Yes                     answer yes to every question
rem    START_HERE.bat -NoInstall -NoOpen       install nothing, open nothing
rem
rem  Details: setup\START_HERE.ps1     Everything printed: setup_log.txt
rem ==========================================================================
title AgriPulse - setup and presentation
where powershell >nul 2>nul
if errorlevel 1 (
    echo Windows PowerShell was not found on this PC. It is part of Windows 10 and 11.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\START_HERE.ps1" %*
set "RESULT=%ERRORLEVEL%"
if not "%RESULT%"=="0" (
    echo.
    echo Setup stopped. Read the messages above, or open setup_log.txt.
    pause
)
exit /b %RESULT%
