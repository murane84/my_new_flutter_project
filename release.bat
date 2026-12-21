@echo off
REM ---------------------------------------------------------------------------
REM release.bat - one command for a new Aluta release:
REM   1. raises the version in pubspec.yaml (patch by default)
REM   2. builds Android (arm64 + universal APK) and Windows (zipped)
REM   3. puts the files in dist\ with clear names
REM   4. commits the version and runs deploy_web.bat (web + server)
REM   5. waits for the new server, then publishes the files to
REM      aluta.ozilane.com/admin/release (if the key is set)
REM
REM Usage:   release.bat            1.0.2+3 -> 1.0.3+4
REM          release.bat minor      1.0.2+3 -> 1.1.0+4
REM          release.bat major      1.0.2+3 -> 2.0.0+4
REM          release.bat build      1.0.2+3 -> 1.0.2+4
REM          release.bat publish    no build: publish what's in dist\ now
REM                                 (e.g. after a failed upload; it goes on
REM                                 from where it stopped). To EVERYONE:
REM          release.bat beta publish    ...or to the beta circle only
REM          release.bat required   (with any of the above, e.g.
REM                                 "release.bat minor required") makes it a
REM                                 REQUIRED update: older builds are blocked
REM                                 until they install it. Asks to confirm.
REM                                 Only for a real breaking change.
REM
REM          release.bat beta       (with any of the above, e.g.
REM                                 "release.bat beta" or "release.bat beta
REM                                 minor") builds and publishes to the BETA
REM                                 CIRCLE only (set in the admin panel). The
REM                                 server deploys; the web stays as it is.
REM          release.bat promote    the beta circle has lived with it: the
REM                                 beta build becomes everyone's, and the web
REM                                 is deployed (built from THIS folder - so
REM                                 promote before starting new changes).
REM
REM What's new: write it in RELEASE_NOTES.txt (one change per line) first.
REM A named release (optional): RELEASE_NAME.txt (one line, e.g. "Our song")
REM and RELEASE_STORY.txt (two or three sentences) - shown once in the app
REM after updating, and on the download page.
REM
REM Auto-publish: set your publish key ONCE on this PC (it stays private):
REM          setx ALUTA_RELEASE_KEY "your-UPLOAD_KEY-value"
REM   then open a NEW cmd window. Without it, the uploader page opens instead.
REM ---------------------------------------------------------------------------
setlocal
cd /d %~dp0
set URL=https://aluta.ozilane.com
set DEFINE=--dart-define=PROD_URL=%URL%

del /f /q ".git\HEAD.lock" ".git\index.lock" ".git\refs\heads\main.lock" 2>nul

set CH=public
set AGAIN=release.bat publish
set A1=%1
set A2=%2
set A3=%3
if /i "%A1%"=="promote" goto :promote
if /i "%A1%"=="beta" (set CH=beta& set A1=%A2%& set A2=%A3%)
if "%CH%"=="beta" set AGAIN=release.bat beta publish
set KIND=%A1%
set REQ=
if /i "%A1%"=="required" (set REQ=1& set KIND=%A2%)
if /i "%A2%"=="required" set REQ=1
if "%CH%"=="beta" echo ==== BETA: this build goes to the beta circle only ====
if /i "%KIND%"=="publish" goto :publish_only

copy /y pubspec.yaml pubspec.yaml.bak >nul
for /f "delims=" %%v in ('node tools\bump_version.js %KIND%') do set VER=%%v
if "%VER%"=="" goto :err
call :split_version
echo.
echo ==== Aluta %NAME% (build %BUILD%) ====

call flutter pub get || goto :err
echo == Android: arm64 APK ==
call flutter build apk --release --split-per-abi --no-pub %DEFINE% || goto :err
echo == Android: universal APK ==
REM Phones only (32-bit and 64-bit ARM): x86_64 is for emulators and a few
REM Chromebooks, and doubled the size past the server's 200 MB limit.
call flutter build apk --release --no-pub --target-platform android-arm,android-arm64 %DEFINE% || goto :err
echo == Windows ==
REM A running Aluta locks Aluta.exe (LNK1104 "cannot open file") - close it.
REM Politely first: closed by force in the middle of saving, its settings
REM file was left cut short and Ozily never got past its splash.
taskkill /IM Aluta.exe >nul 2>&1
ping -n 5 127.0.0.1 >nul
taskkill /IM Aluta.exe /F >nul 2>&1
call flutter build windows --release --no-pub %DEFINE% || goto :err

if not exist dist mkdir dist
del /f /q dist\* 2>nul
copy /y build\app\outputs\flutter-apk\app-arm64-v8a-release.apk dist\aluta-%NAME%-arm64.apk >nul || goto :err
copy /y build\app\outputs\flutter-apk\app-release.apk dist\aluta-%NAME%-universal.apk >nul || goto :err
REM Zip with Windows' own zipper: tar's "./" entries made Explorer show the
REM zip as EMPTY (and an odd archive looks more suspicious to scanners).
powershell -NoProfile -Command "Compress-Archive -Path 'build\windows\x64\runner\Release\*' -DestinationPath 'dist\aluta-%NAME%-windows.zip' -Force" || goto :err
del /f /q pubspec.yaml.bak 2>nul
echo == Files in dist\ ==
dir /b dist

if not exist RELEASE_NOTES.txt echo Improvements and fixes> RELEASE_NOTES.txt

echo == committing the version ==
git add pubspec.yaml RELEASE_NOTES.txt
git commit -q -m "Release %NAME% (build %BUILD%)"

REM Publish to the server that's live NOW, then deploy. (Deploying first
REM raced Railway's switch-over: the old server still answered, took the
REM upload, and was stopped mid-way - phones kept seeing the old build.)
set DEPLOY=1
goto :publish_all

:publish_only
for /f "delims=" %%v in ('node tools\bump_version.js show') do set VER=%%v
call :split_version
if not exist dist\aluta-%NAME%-arm64.apk (
  echo dist\ has no build of %NAME% - run release.bat to build it.
  exit /b 1
)
echo ==== publishing Aluta %NAME% (build %BUILD%) from dist\ ====
if "%CH%"=="beta" goto :publish_all
echo.
echo   This goes to EVERYONE. For the beta circle only, stop here and run:
echo       release.bat beta publish
set OKALL=
set /p OKALL=Type YES to publish to everyone: 
if /i not "%OKALL%"=="YES" (echo Nothing was published. & exit /b 0)

:publish_all
set TODO=deploy_web.bat  - the web and the server
if "%CH%"=="beta" set TODO=git push origin HEAD:main  - the version number
set MINB=
if not "%REQ%"=="1" goto :req_done
echo.
echo  ************************************************************
echo   REQUIRED UPDATE: every Aluta older than build %BUILD% will be
echo   blocked until it installs %NAME%. Use only for a real breaking
echo   change (e.g. an incompatible server change).
echo  ************************************************************
set /p OKREQ=Type YES to make it required (anything else = normal update): 
if /i "%OKREQ%"=="YES" (set MINB=%BUILD%) else (set REQ=& echo Publishing as a normal update.)
REM (Run again after a failed upload: still required.)
if "%REQ%"=="1" set AGAIN=%AGAIN% required
:req_done
if "%ALUTA_RELEASE_KEY%"=="" (
  echo.
  echo No ALUTA_RELEASE_KEY in this window - opening the uploader page.
  echo Version %NAME%, build %BUILD%. Files are in dist\
  if "%REQ%"=="1" echo REQUIRED: put %BUILD% in "Lowest build that may keep working" on the page.
  if "%CH%"=="beta" echo BETA: choose "beta" as the Channel on the page.
  if "%DEPLOY%"=="1" if "%CH%"=="beta" git push origin HEAD:main
  if "%DEPLOY%"=="1" if not "%CH%"=="beta" call deploy_web.bat
  start "" "%URL%/admin/release"
  exit /b 0
)
REM Universal first: the arm64 publish is what announces the update, and
REM older phones must find their file already there when they look.
call :publish android-universal aluta-%NAME%-universal.apk || goto :pubfail
call :publish android aluta-%NAME%-arm64.apk || goto :pubfail
call :publish windows aluta-%NAME%-windows.zip || goto :pubfail
echo == what phones see now ==
curl.exe -s "%URL%/app/latest?platform=android"
echo.
if "%DEPLOY%"=="1" if "%CH%"=="beta" (
  echo == server only - the web waits for "release.bat promote" ==
  git push origin HEAD:main || goto :err
  for /f %%b in ('git rev-parse --abbrev-ref HEAD') do if not "%%b"=="main" git push origin %%b
  goto :done
)
if "%DEPLOY%"=="1" (
  echo == web + server ==
  call deploy_web.bat || goto :err
)
if not "%DEPLOY%"=="1" echo Still to do, once: %TODO%

:done
echo.
echo ============================================================
if "%CH%"=="beta" (
  echo  Aluta %NAME% ^(build %BUILD%^) is out to the BETA CIRCLE.
  echo  When they've lived with it a few days:  release.bat promote
  echo ============================================================
  goto :eof
)
echo  Aluta %NAME% (build %BUILD%) is out.
echo  Open apps get an "is ready" toast now; closed phones get a
echo  notification; anyone else sees it at next open.
echo  Check: %URL%/app/latest?platform=android shows build %BUILD%
if "%REQ%"=="1" echo  REQUIRED: older builds are blocked until they update.
echo ============================================================
goto :eof

:promote
if "%ALUTA_RELEASE_KEY%"=="" (
  echo Promoting needs ALUTA_RELEASE_KEY in this window.
  exit /b 1
)
for /f "delims=" %%v in ('node tools\bump_version.js show') do set VER=%%v
call :split_version
echo.
echo  ************************************************************
echo   PROMOTE: the beta build becomes everyone's Aluta, and the web
echo   is deployed from THIS folder (version %NAME%, build %BUILD%).
echo   If you've changed code since the beta, the web gets those
echo   changes too - promote first, or commit them later.
echo  ************************************************************
set /p OKPRO=Type YES to promote: 
if /i not "%OKPRO%"=="YES" (echo Not promoted. & exit /b 0)
REM Universal first (quiet), then arm64 - it must work, and it's what tells
REM everyone - then Windows. A missing universal / Windows beta only warns.
call :promote_one android-universal || echo   (no universal beta build - skipped)
call :promote_one android || goto :pubfail
call :promote_one windows || echo   (no Windows beta build - skipped)
echo == what phones see now ==
curl.exe -s "%URL%/app/latest?platform=android"
echo.
echo == web + server ==
call deploy_web.bat || goto :err
set CH=public
set REQ=
goto :done

:promote_one
echo == promoting %1 ==
curl.exe -sS --fail-with-body -X POST "%URL%/admin/release/promote" ^
  -H "X-Release-Key: %ALUTA_RELEASE_KEY%" -F "platform=%1" || exit /b 1
echo.
exit /b 0

:pubfail
echo.
echo *** Publishing failed - the build is safe in dist\.
echo     Fix the cause above, then run:  %AGAIN%
echo     (it goes on from where it stopped)
exit /b 1

:split_version
for /f "tokens=1,2 delims=+" %%a in ("%VER%") do (
  set NAME=%%a
  set BUILD=%%b
)
exit /b 0

:publish
echo == publishing %1 ==
REM In small pieces: Railway cuts an upload that takes over 5 minutes, and
REM this way a weak line goes on from where it broke.
node tools\publish_release.js %1 "dist\%2" %NAME% %BUILD% %CH% %MINB% || exit /b 1
echo.
exit /b 0

:err
echo.
echo *** RELEASE FAILED - see the error above. ***
if exist pubspec.yaml.bak (
  copy /y pubspec.yaml.bak pubspec.yaml >nul
  del /f /q pubspec.yaml.bak
  echo The version in pubspec.yaml was put back.
)
exit /b 1
