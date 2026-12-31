param(
    [string]$Version = "2.3.0",
    [string[]]$Archs = @("x86", "x64", "arm64"),
    [string]$IsccPath = ""
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$InstallerDir = Join-Path $Root "installer"
$DistDir = Join-Path $Root "dist"
$IssFile = Join-Path $InstallerDir "setup.iss"

# Locate ISCC.exe
if (-not $IsccPath -or -not (Test-Path $IsccPath)) {
    $candidates = @()
    $cmd = Get-Command iscc -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $candidates += @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
        "C:\Program Files\Inno Setup 6\ISCC.exe",
        "C:\Program Files (x86)\Inno Setup 5\ISCC.exe",
        "C:\Program Files\Inno Setup 5\ISCC.exe"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) {
            $IsccPath = $c
            break
        }
    }
}

if (-not $IsccPath -or -not (Test-Path $IsccPath)) {
    throw "未找到 Inno Setup 编译器 (ISCC.exe)，请安装 Inno Setup 6 或通过 -IsccPath 指定路径。"
}

Write-Host "=== 易格音乐 Inno Setup 安装包构建 (v$Version) ===" -ForegroundColor Cyan
Write-Host "使用编译器: $IsccPath" -ForegroundColor Green

foreach ($arch in $Archs) {
    $exePath = Join-Path $DistDir ("ecells-music-v{0}-windows-{1}.exe" -f $Version, $arch)
    if (-not (Test-Path $exePath)) {
        throw "缺少对应架构的可执行文件: $exePath（请先运行 build_windows.ps1）"
    }
    Write-Host ("  -> 编译 {0} 安装包..." -f $arch) -ForegroundColor Yellow
    & $IsccPath /Q "/DAppVersion=$Version" "/DArch=$arch" "/DExePath=$exePath" $IssFile
    if ($LASTEXITCODE -ne 0) {
        throw "Inno Setup 编译 $arch 安装包失败 (exit code: $LASTEXITCODE)"
    }
    $outSetup = Join-Path $DistDir ("ecells-music-v{0}-windows-{1}-setup.exe" -f $Version, $arch)
    $mb = [math]::Round((Get-Item $outSetup).Length / 1MB, 2)
    Write-Host ("     完成: {0} ({1} MB)" -f (Split-Path -Leaf $outSetup), $mb) -ForegroundColor Green
}

# Refresh checksums.txt in dist/
$ChecksumFile = Join-Path $DistDir "checksums.txt"
$Lines = @()
Get-ChildItem -Path $DistDir -File | Where-Object { $_.Name -ne "checksums.txt" } | Sort-Object Name | ForEach-Object {
    $h = (Get-FileHash -Path $_.FullName -Algorithm SHA256).Hash.ToLower()
    $mb = [math]::Round($_.Length / 1MB, 2)
    $Lines += "$h  $($_.Name)  ($mb MB)"
}
$Lines | Set-Content -Path $ChecksumFile -Encoding UTF8

Write-Host "`n已更新校验清单 ($ChecksumFile):" -ForegroundColor Cyan
$Lines | ForEach-Object { Write-Host "  $_" }
