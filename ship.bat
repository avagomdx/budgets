@echo off
setlocal
rem Ship the latest changes: commit, sync with GitHub and push.
rem GitHub then builds and releases the new version by itself.
cd /d "%~dp0"
title Budget - ship changes
echo === Budget: ship changes ===
echo.

set "MSG=Update"
if exist ".commit-message.txt" set /p MSG=<".commit-message.txt"
echo Message: %MSG%
echo.

git add -A || goto :error
git diff --cached --quiet
if errorlevel 1 (
    git commit -q -m "%MSG%" || goto :error
    echo Committed.
) else (
    echo Nothing new to commit.
)

git pull --rebase -q || goto :error
git push -q || goto :error
if exist ".commit-message.txt" del ".commit-message.txt"

echo.
echo Done. GitHub is building the new version now; it shows up in AltStore in a few minutes.
echo Progress: https://github.com/avagomdx/budgets/actions
echo.
pause
exit /b 0

:error
echo.
echo Something went wrong (see above). Send a screenshot of this window to Claude.
echo.
pause
exit /b 1
