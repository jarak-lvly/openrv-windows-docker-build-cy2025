# =============================================================================
# OpenRV CY2025 Windows development environment bootstrap
# =============================================================================

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

# =============================================================================
# Project configuration
#
# Keep project-selected and tested versions here. Some are exact OpenRV CY
# compatibility requirements; others are the versions selected for this PoC.
# =============================================================================

$CMakeVersion = "3.31.7"
$PythonVersion = "3.11.9"
$PythonInstallRoot = "C:\Program Files\Python311"
$StrawberryPerlVersion = "5.42.2.1"
$GitVersion = "2.51.0"
$SccacheVersion = "0.15.0"
$AqtInstallVersion = "3.3.0"
$QtVersion = "6.5.3"
$QtArchitecture = "win64_msvc2019_64"
$JomVersion = "1_1_7"
$RequiredMsvcToolsetPrefix = "14.40"
$WindowsSdkVersion = "10.0.26100.0"

$OEM = "C:\OEM"
$Downloads = Join-Path $OEM "downloads"
$TranscriptPath = Join-Path $OEM "openrv-cy2025-install.log"
$Msys2Root = "C:\msys64"
$QtRoot = "C:\Qt"
$QtInstallRoot = Join-Path $QtRoot "$QtVersion\msvc2019_64"
$JomInstallRoot = "C:\Qt\Tools\QtCreator\bin\jom"

$QtModules = @(
    "qtquick3d",
    "qtshadertools",
    "qtcharts",
    "qtdatavis3d",
    "qtimageformats",
    "qtmultimedia",
    "qtnetworkauth",
    "qtpositioning",
    "qtvirtualkeyboard",
    "qtwebchannel",
    "qtwebengine",
    "qtwebsockets",
    "qtquicktimeline"
)

# =============================================================================
# Downloads
# This script downloads installers directly from their official vendors over HTTPS. 
# Optional checksum verification could further improve robustness, 
# but it is not included for this proof-of-concept.
# =============================================================================

New-Item -ItemType Directory -Force $Downloads | Out-Null
Start-Transcript -Path $TranscriptPath -Append

function Download-File {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$OutFile
    )

    $tempFile = "$OutFile.part"

    if (Test-Path $OutFile) {
        Write-Host "Already downloaded: $OutFile"
        return
    }

    # Remove an incomplete download left by a previous failed run.
    if (Test-Path $tempFile) {
        Write-Warning "Removing incomplete download: $tempFile"
        Remove-Item -Force $tempFile
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    Write-Host "Downloading $Url"

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest `
                -Uri $Url `
                -OutFile $tempFile `
                -UseBasicParsing

            Move-Item -Force $tempFile $OutFile
            return
        }
        catch {
            Write-Warning "Download attempt $attempt failed: $($_.Exception.Message)"

            if (Test-Path $tempFile) {
                Remove-Item -Force $tempFile
            }

            if ($attempt -lt 3) {
                Start-Sleep -Seconds 10
            }
        }
    }

    throw "Failed to download $Url"
}

function Invoke-CheckedProcess {
    param(
        [Parameter(Mandatory = $true)][string]$Description,
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int[]]$SuccessExitCodes = @(0)
    )

    Write-Host "--- $Description"
    $process = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -Wait -PassThru

    if ($SuccessExitCodes -notcontains $process.ExitCode) {
        throw "$Description failed with exit code $($process.ExitCode)"
    }

    if ($process.ExitCode -in @(1641, 3010)) {
        Write-Warning "$Description completed successfully but requested a restart (exit code $($process.ExitCode))."
    }
}

function Invoke-CheckedNative {
    param(
        [Parameter(Mandatory = $true)][string]$Description,
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int[]]$SuccessExitCodes = @(0)
    )

    Write-Host "--- $Description"
    & $FilePath @ArgumentList
    $exitCode = $LASTEXITCODE

    if ($null -eq $exitCode) {
        $exitCode = 0
    }

    if ($SuccessExitCodes -notcontains $exitCode) {
        throw "$Description failed with exit code $exitCode"
    }
}

function Invoke-CheckedBash {
    param(
        [Parameter(Mandatory = $true)][string]$Description,
        [Parameter(Mandatory = $true)][string]$Command
    )

    Invoke-CheckedNative `
        -Description $Description `
        -FilePath "$Msys2Root\usr\bin\bash.exe" `
        -ArgumentList @("-lc", $Command)
}

function Add-SystemPath {
    param([Parameter(Mandatory = $true)][string]$PathToAdd)

    $current = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $entries = $current -split ';' | Where-Object { $_ }

    if ($entries -notcontains $PathToAdd) {
        [Environment]::SetEnvironmentVariable("Path", "$PathToAdd;$current", "Machine")
    }
}

function Assert-PathExists {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Description = $Path
    )

    if (!(Test-Path $Path)) {
        throw "Required path was not found: $Description ($Path)"
    }
}

try {
    Write-Host "=== OpenRV CY2025 Windows dev bootstrap ==="

    # 1. Visual Studio Build Tools 2022
    $vsInstaller = Join-Path $Downloads "vs_BuildTools.exe"
    Download-File "https://aka.ms/vs/17/release/vs_BuildTools.exe" $vsInstaller
    Invoke-CheckedProcess `
        -Description "Installing Visual Studio Build Tools 2022" `
        -FilePath $vsInstaller `
        -ArgumentList @(
            "--quiet",
            "--wait",
            "--norestart",
            "--config", (Join-Path $OEM "openrv-cy2025.vsconfig")
        ) `
        -SuccessExitCodes @(0, 3010)

    # 2. CMake
    $cmakeMsi = Join-Path $Downloads "cmake-$CMakeVersion-windows-x86_64.msi"
    $cmakeUrl = "https://github.com/Kitware/CMake/releases/download/v$CMakeVersion/cmake-$CMakeVersion-windows-x86_64.msi"
    Download-File $cmakeUrl $cmakeMsi
    Invoke-CheckedProcess `
        -Description "Installing CMake $CMakeVersion" `
        -FilePath "msiexec.exe" `
        -ArgumentList @("/i", $cmakeMsi, "/qn", "ADD_CMAKE_TO_PATH=System") `
        -SuccessExitCodes @(0, 1641, 3010)

    # 3. Python
    $pythonExe = Join-Path $Downloads "python-$PythonVersion-amd64.exe"
    $pythonUrl = "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-amd64.exe"
    Download-File $pythonUrl $pythonExe

    if (Test-Path "$PythonInstallRoot\python.exe") {
        Write-Host "Python already installed at $PythonInstallRoot; skipping."
    }
    else {
        Invoke-CheckedProcess `
            -Description "Installing Python $PythonVersion" `
            -FilePath $pythonExe `
            -ArgumentList @(
                "/quiet",
                "InstallAllUsers=1",
                ('TargetDir="{0}"' -f $PythonInstallRoot),
                "PrependPath=1",
                "Include_pip=1"
            )
    }

    Assert-PathExists "$PythonInstallRoot\python.exe" "Python executable"
    if (!(Test-Path "$PythonInstallRoot\python3.exe")) {
        Copy-Item "$PythonInstallRoot\python.exe" "$PythonInstallRoot\python3.exe"
    }

    # 4. Strawberry Perl
    $perlVersionToken = $StrawberryPerlVersion -replace '\.', ''
    $perlReleaseToken = "SP_$($perlVersionToken.Substring(0, 5))_64bit"
    $perlMsi = Join-Path $Downloads "strawberry-perl-$StrawberryPerlVersion-64bit.msi"
    $perlUrl = "https://github.com/StrawberryPerl/Perl-Dist-Strawberry/releases/download/$perlReleaseToken/strawberry-perl-$StrawberryPerlVersion-64bit.msi"
    Download-File $perlUrl $perlMsi
    Invoke-CheckedProcess `
        -Description "Installing Strawberry Perl $StrawberryPerlVersion" `
        -FilePath "msiexec.exe" `
        -ArgumentList @("/i", $perlMsi, "/qn") `
        -SuccessExitCodes @(0, 1641, 3010)

    # 5. Rust (current stable toolchain at install time)
    $rustup = Join-Path $Downloads "rustup-init.exe"
    Download-File "https://win.rustup.rs/x86_64" $rustup
    Invoke-CheckedProcess `
        -Description "Installing the Rust stable toolchain" `
        -FilePath $rustup `
        -ArgumentList @("-y")

    # 6. Git
    $gitExe = Join-Path $Downloads "Git-$GitVersion-64-bit.exe"
    $gitUrl = "https://github.com/git-for-windows/git/releases/download/v$GitVersion.windows.1/Git-$GitVersion-64-bit.exe"
    Download-File $gitUrl $gitExe
    Invoke-CheckedProcess `
        -Description "Installing Git for Windows $GitVersion" `
        -FilePath $gitExe `
        -ArgumentList @("/VERYSILENT", "/NORESTART") `
        -SuccessExitCodes @(0, 3010)

    # 7. MSYS2
    $msys2Exe = Join-Path $Downloads "msys2-x86_64-latest.exe"
    Download-File "https://github.com/msys2/msys2-installer/releases/latest/download/msys2-x86_64-latest.exe" $msys2Exe
    Invoke-CheckedProcess `
        -Description "Installing MSYS2" `
        -FilePath $msys2Exe `
        -ArgumentList @(
            "in", "--confirm-command", "--accept-messages",
            "--root", $Msys2Root
        )

    Assert-PathExists "$Msys2Root\usr\bin\bash.exe" "MSYS2 bash"
    Invoke-CheckedBash "Updating MSYS2 packages (pass 1)" "pacman -Syuu --noconfirm"
    Invoke-CheckedBash "Updating MSYS2 packages (pass 2)" "pacman -Syuu --noconfirm"

    $pkgText = Get-Content (Join-Path $OEM "msys2-packages.txt") |
        Where-Object { $_ -and $_ -notmatch '^\s*#' }
    $pkgList = $pkgText -join " "
    Invoke-CheckedBash "Installing required MSYS2 packages" "pacman -S --needed --noconfirm $pkgList"

    # 8. sccache
    $sccacheArchive = Join-Path $Downloads "sccache-v$SccacheVersion-x86_64-pc-windows-msvc.tar.gz"
    $sccacheUrl = "https://github.com/mozilla/sccache/releases/download/v$SccacheVersion/sccache-v$SccacheVersion-x86_64-pc-windows-msvc.tar.gz"
    $sccacheDestDir = "$Msys2Root\mingw64\bin"
    $sccacheDest = Join-Path $sccacheDestDir "sccache.exe"

    if (Test-Path $sccacheDest) {
        Write-Host "sccache already installed at $sccacheDest; skipping."
    }
    else {
        Download-File $sccacheUrl $sccacheArchive

        $sccacheTemp = Join-Path $Downloads "sccache-extract"
        Remove-Item $sccacheTemp -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $sccacheTemp | Out-Null
        New-Item -ItemType Directory -Force $sccacheDestDir | Out-Null

        Invoke-CheckedNative `
            -Description "Extracting sccache $SccacheVersion" `
            -FilePath "tar.exe" `
            -ArgumentList @("-xf", $sccacheArchive, "-C", $sccacheTemp)

        $sccacheExe = Get-ChildItem $sccacheTemp -Recurse -Filter "sccache.exe" |
            Select-Object -First 1

        if (!$sccacheExe) {
            throw "sccache.exe was not found after extraction"
        }

        Copy-Item $sccacheExe.FullName $sccacheDest -Force
        Assert-PathExists $sccacheDest "Installed sccache executable"
        Write-Host "Installed sccache to $sccacheDest"
    }

    # 9. Qt (aqtinstall)
    if (Test-Path "$QtInstallRoot\bin\qmake.exe") {
        Write-Host "Qt already installed at $QtInstallRoot; skipping."
    }
    else {
        Invoke-CheckedNative `
            -Description "Upgrading pip" `
            -FilePath "$PythonInstallRoot\python.exe" `
            -ArgumentList @("-m", "pip", "install", "--upgrade", "pip")

        Invoke-CheckedNative `
            -Description "Installing aqtinstall $AqtInstallVersion" `
            -FilePath "$PythonInstallRoot\python.exe" `
            -ArgumentList @("-m", "pip", "install", "aqtinstall==$AqtInstallVersion")

        New-Item -ItemType Directory -Force $QtRoot | Out-Null

        $aqtArguments = @(
            "-m", "aqt",
            "install-qt",
            "windows", "desktop",
            $QtVersion,
            $QtArchitecture,
            "-O", $QtRoot,
            "-m"
        ) + $QtModules

        Write-Host "Installing Qt $QtVersion ($QtArchitecture) to $QtRoot"
        Write-Host "Qt modules: $($QtModules -join ', ')"

        $qtInstalled = $false
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            Write-Host "aqtinstall attempt $attempt of 3"
            & "$PythonInstallRoot\python.exe" @aqtArguments
            $aqtExitCode = $LASTEXITCODE

            if (($aqtExitCode -eq 0) -and (Test-Path "$QtInstallRoot\bin\qmake.exe")) {
                $qtInstalled = $true
                break
            }

            Write-Warning "Qt installation attempt $attempt failed with exit code $aqtExitCode"
            if ($attempt -lt 3) {
                Start-Sleep -Seconds 15
            }
        }

        if (!$qtInstalled) {
            throw "Qt installation failed. Expected: $QtInstallRoot\bin\qmake.exe"
        }

        Write-Host "Installed Qt to $QtInstallRoot"
    }

    # 10. jom
    $jomZip = Join-Path $Downloads "jom_$JomVersion.zip"
    $jomUrl = "https://download.qt.io/official_releases/jom/jom_$JomVersion.zip"

    if (Test-Path "$JomInstallRoot\jom.exe") {
        Write-Host "jom already installed at $JomInstallRoot; skipping."
    }
    else {
        Download-File $jomUrl $jomZip
        New-Item -ItemType Directory -Force $JomInstallRoot | Out-Null
        Expand-Archive -Path $jomZip -DestinationPath $JomInstallRoot -Force
        Assert-PathExists "$JomInstallRoot\jom.exe" "jom executable"
        Write-Host "Installed jom to $JomInstallRoot"
    }

    # 11. System environment
    Add-SystemPath "C:\Program Files\CMake\bin"
    Add-SystemPath $PythonInstallRoot
    Add-SystemPath "C:\Users\$env:USERNAME\.cargo\bin"
    Add-SystemPath "$Msys2Root\mingw64\bin"
    Add-SystemPath "C:\Strawberry\perl\bin"
    Add-SystemPath "$Msys2Root\usr\bin"
    Add-SystemPath "$QtInstallRoot\bin"
    Add-SystemPath "C:\Program Files\Git\cmd"
    Add-SystemPath $JomInstallRoot

    [Environment]::SetEnvironmentVariable("QT_HOME", $QtInstallRoot, "Machine")
    [Environment]::SetEnvironmentVariable("CMAKE_PREFIX_PATH", $QtInstallRoot, "Machine")
    [Environment]::SetEnvironmentVariable("ACLOCAL_PATH", "$Msys2Root\usr\share\aclocal", "Machine")

    # 12. Generate MSYS2 bash profile
    $msysUser = $env:USERNAME
    $msysHome = "$Msys2Root\home\$msysUser"
    New-Item -ItemType Directory -Force $msysHome | Out-Null

    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    Assert-PathExists $vswhere "vswhere.exe"

    $vsInstallPath = & $vswhere `
        -latest `
        -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -property installationPath

    if ($LASTEXITCODE -ne 0) {
        throw "vswhere failed with exit code $LASTEXITCODE"
    }

    if (!$vsInstallPath) {
        throw "Could not find a Visual Studio installation containing the VC tools"
    }

    $msvcRoot = Join-Path $vsInstallPath "VC\Tools\MSVC"
    Write-Host "Using VS install path: $vsInstallPath"
    Write-Host "Using MSVC root: $msvcRoot"

    $msvcToolset = Get-ChildItem $msvcRoot -Directory |
        Where-Object { $_.Name -like "$RequiredMsvcToolsetPrefix*" } |
        Sort-Object Name -Descending |
        Select-Object -First 1

    if (!$msvcToolset) {
        throw "Could not find MSVC $RequiredMsvcToolsetPrefix.x under $msvcRoot"
    }

    function Convert-ToMsysPath {
        param([Parameter(Mandatory = $true)][string]$WinPath)

        $path = $WinPath -replace '\\', '/'
        $path = $path -replace '^([A-Za-z]):', '/$1'
        return $path.ToLower()
    }

    $msysVsPath = Convert-ToMsysPath $vsInstallPath
    $msysQtPath = Convert-ToMsysPath $QtInstallRoot

    $requiredCompilerPaths = @(
        (Join-Path $msvcToolset.FullName "bin\HostX64\x64\cl.exe"),
        (Join-Path $msvcToolset.FullName "bin\HostX64\x64\link.exe"),
        (Join-Path $msvcToolset.FullName "include"),
        "C:\Program Files (x86)\Windows Kits\10\Include\$WindowsSdkVersion\ucrt",
        "C:\Program Files (x86)\Windows Kits\10\Include\$WindowsSdkVersion\um",
        "C:\Program Files (x86)\Windows Kits\10\Include\$WindowsSdkVersion\shared",
        "C:\Program Files (x86)\Windows Kits\10\Lib\$WindowsSdkVersion\ucrt\x64",
        "C:\Program Files (x86)\Windows Kits\10\Lib\$WindowsSdkVersion\um\x64"
    )

    foreach ($requiredPath in $requiredCompilerPaths) {
        Assert-PathExists $requiredPath
    }

    $profile = @"
export QT_HOME=$msysQtPath
export CMAKE_PREFIX_PATH=$msysQtPath
export ACLOCAL_PATH=/c/msys64/usr/share/aclocal

export PATH="/c/Program Files/CMake/bin:/c/Program Files/Python311:/c/Users/$msysUser/.cargo/bin:/c/msys64/mingw64/bin:/usr/bin:/c/Strawberry/perl/bin:`$QT_HOME/bin:`$PATH"

export PATH="$msysVsPath/VC/Tools/MSVC/$($msvcToolset.Name)/bin/HostX64/x64:`$PATH"

export LIB="$msysVsPath/VC/Tools/MSVC/$($msvcToolset.Name)/lib/x64:/c/Program Files (x86)/Windows Kits/10/Lib/$WindowsSdkVersion/ucrt/x64:/c/Program Files (x86)/Windows Kits/10/Lib/$WindowsSdkVersion/um/x64"

export INCLUDE="$msysVsPath/VC/Tools/MSVC/$($msvcToolset.Name)/include:/c/Program Files (x86)/Windows Kits/10/Include/$WindowsSdkVersion/ucrt:/c/Program Files (x86)/Windows Kits/10/Include/$WindowsSdkVersion/um:/c/Program Files (x86)/Windows Kits/10/Include/$WindowsSdkVersion/shared"
"@

    Set-Content -Path "$msysHome\.bash_profile" -Value $profile -Encoding ASCII
    Write-Host "Wrote MSYS2 profile: $msysHome\.bash_profile"

    # 13. Verification
    Write-Host "=== Verification ==="
    Invoke-CheckedNative "Verifying CMake" "C:\Program Files\CMake\bin\cmake.exe" @("--version")
    Invoke-CheckedNative "Verifying Python" "$PythonInstallRoot\python.exe" @("--version")
    Invoke-CheckedNative "Verifying Strawberry Perl" "C:\Strawberry\perl\bin\perl.exe" @("-v")
    Invoke-CheckedNative "Verifying Rust" "$env:USERPROFILE\.cargo\bin\rustc.exe" @("--version")
    Invoke-CheckedBash "Verifying MSYS2 package database" "pacman -Qeq | wc -l"
    Invoke-CheckedNative "Verifying Git" "C:\Program Files\Git\cmd\git.exe" @("--version")
    Invoke-CheckedBash "Verifying MSYS2 patch" "source ~/.bash_profile; which patch; patch --version | head -1"
    Invoke-CheckedNative "Verifying jom" "$JomInstallRoot\jom.exe" @("/VERSION")
    Invoke-CheckedNative "Verifying Qt" "$QtInstallRoot\bin\qmake.exe" @("--version")
    Invoke-CheckedBash "Verifying MSVC tools in the generated profile" "source ~/.bash_profile; which cl; which link; cl 2>&1 | head -3"

    Write-Host "=== OPENRV CY2025 BOOTSTRAP COMPLETED SUCCESSFULLY ==="
    Write-Host "Log: $TranscriptPath"
}
catch {
    Write-Error "BOOTSTRAP FAILED: $($_.Exception.Message)"
    throw
}
finally {
    try {
        Stop-Transcript | Out-Null
    }
    catch {
        # Transcript may already be stopped or unavailable during early failure.
    }
}
