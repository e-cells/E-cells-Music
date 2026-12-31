param(
    [string]$Version = "2.3.0",
    [switch]$SkipFrontend,
    [switch]$SkipInstaller,
    [switch]$UseSystemGo
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$Root = Split-Path -Parent $PSScriptRoot
$FrontendDir = Join-Path $Root "frontend"
$DistDir = Join-Path $Root "dist"
$Go120Cache = Join-Path $env:LOCALAPPDATA "ecells-go120"
$Go120Exe = Join-Path $Go120Cache "go\bin\go.exe"

Write-Host "=== 易格音乐 Windows 端三架构极小化构建 (v$Version) ===" -ForegroundColor Cyan

# 1. Build embedded frontend
if (-not $SkipFrontend) {
    Write-Host "[1/5] 构建轻量级前端 UI..." -ForegroundColor Yellow
    Push-Location $FrontendDir
    try {
        if (-not (Test-Path "node_modules")) {
            npm install --no-audit --no-fund
        }
        npm run typecheck
        npm run build
    } finally {
        Pop-Location
    }
}

# 2. Resolve Go 1.20.14 toolchain for true Windows 7 SP1 compatibility
$GoBin = "go"
if (-not $UseSystemGo) {
    if ($env:GO120_BIN -and (Test-Path $env:GO120_BIN)) {
        $GoBin = $env:GO120_BIN
    } elseif (Test-Path $Go120Exe) {
        $GoBin = $Go120Exe
    } else {
        Write-Host "[2/5] 正在获取 Go 1.20.14 (最后一个官方支持 Windows 7 的版本)..." -ForegroundColor Yellow
        New-Item -ItemType Directory -Force -Path $Go120Cache | Out-Null
        $ZipPath = Join-Path $Go120Cache "go1.20.14.windows-amd64.zip"
        $Urls = @(
            "https://golang.google.cn/dl/go1.20.14.windows-amd64.zip",
            "https://go.dev/dl/go1.20.14.windows-amd64.zip"
        )
        $Downloaded = $false
        foreach ($u in $Urls) {
            try {
                Write-Host "  尝试下载: $u"
                Invoke-WebRequest -Uri $u -OutFile $ZipPath -TimeoutSec 60
                $Downloaded = $true
                break
            } catch {
                Write-Host "  下载失败，尝试下一个镜像..." -ForegroundColor DarkYellow
            }
        }
        if ($Downloaded -and (Test-Path $ZipPath)) {
            Write-Host "  正在解压 Go 1.20.14 到 $Go120Cache ..."
            Expand-Archive -Path $ZipPath -DestinationPath $Go120Cache -Force
            Remove-Item $ZipPath -Force -ErrorAction SilentlyContinue
            if (Test-Path $Go120Exe) {
                $GoBin = $Go120Exe
            }
        } else {
            Write-Warning "无法自动下载 Go 1.20.14，将回退使用系统 Go（注意：Go 1.21+ 产物不支持 Win7）"
        }
    }
}

$GoVer = & $GoBin version
Write-Host "使用 Go 工具链: $GoBin ($GoVer)" -ForegroundColor Green

# 3. Run unit tests
Write-Host "[3/5] 运行 Go 单元测试..." -ForegroundColor Yellow
Push-Location $Root
try {
    $env:CGO_ENABLED = "0"
    & $GoBin mod tidy
    & $GoBin test -v ./internal/...
    if ($LASTEXITCODE -ne 0) { throw "单元测试失败" }

    # 3.5 Generate Windows .ico + 3-arch COFF .syso (RT_ICON + RT_GROUP_ICON + RT_MANIFEST)
    $OutIco = Join-Path $Root "installer\app.ico"
    $CmdDir = Join-Path $Root "cmd\ecellsmusic"
    Write-Host "[3.5/5] 生成经典圆角纯色图标与三架构资源文件 (.ico/.syso)..." -ForegroundColor Yellow
    $env:GOARCH = "amd64"
    & $GoBin run ./scripts/gen_win_icon.go builtin $OutIco $CmdDir
    if ($LASTEXITCODE -ne 0) { throw "图标资源生成失败" }

    # 4. Cross-compile x86 (386), x64 (amd64), arm64
    New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
    $Targets = @(
        @{ Arch = "386";   Label = "x86"   },
        @{ Arch = "amd64"; Label = "x64"   },
        @{ Arch = "arm64"; Label = "arm64" }
    )
    $BuiltExes = @()
    Write-Host "[4/5] 交叉编译三架构单文件可执行程序..." -ForegroundColor Yellow
    foreach ($t in $Targets) {
        $OutExe = Join-Path $DistDir ("ecells-music-v{0}-windows-{1}.exe" -f $Version, $t.Label)
        $env:GOOS = "windows"
        $env:GOARCH = $t.Arch
        $env:CGO_ENABLED = "0"
        Write-Host ("  -> 构建 windows/{0} => {1}" -f $t.Arch, (Split-Path -Leaf $OutExe))
        & $GoBin build -trimpath -ldflags="-s -w -H=windowsgui" -o $OutExe ./cmd/ecellsmusic
        if ($LASTEXITCODE -ne 0) { throw "编译 $($t.Arch) 失败" }
        $BuiltExes += $OutExe

        # Package compact portable ZIP
        $ZipOut = Join-Path $DistDir ("ecells-music-v{0}-windows-{1}-portable.zip" -f $Version, $t.Label)
        if (Test-Path $ZipOut) { Remove-Item $ZipOut -Force }
        Compress-Archive -Path $OutExe -DestinationPath $ZipOut -CompressionLevel Optimal
    }

    # 5. Win7 PE Import Table Verification + Checksums
    Write-Host "[5/5] 执行 Win7 PE 导入表兼容性校验与 SHA256 生成..." -ForegroundColor Yellow
    $env:GOARCH = "amd64"
    & $GoBin run ./scripts/check_win7_imports.go @BuiltExes
    $CheckCode = $LASTEXITCODE

    $ChecksumFile = Join-Path $DistDir "checksums.txt"
    $Lines = @()
    Get-ChildItem -Path $DistDir -File | Where-Object { $_.Name -ne "checksums.txt" } | Sort-Object Name | ForEach-Object {
        $h = (Get-FileHash -Path $_.FullName -Algorithm SHA256).Hash.ToLower()
        $mb = [math]::Round($_.Length / 1MB, 2)
        $Lines += "$h  $($_.Name)  ($mb MB)"
    }
    $Lines | Set-Content -Path $ChecksumFile -Encoding UTF8
    Write-Host "`n构建产物清单 ($DistDir):" -ForegroundColor Cyan
    $Lines | ForEach-Object { Write-Host "  $_" }

    if ($CheckCode -ne 0) {
        throw "PE Win7 兼容性校验未通过！请确认使用了 Go 1.20.14 工具链。"
    }

    # 6. Optional Inno Setup installer build (auto-detected)
    if (-not $SkipInstaller) {
        $InstallerScript = Join-Path $PSScriptRoot "build_installer.ps1"
        if (Test-Path $InstallerScript) {
            try {
                & $InstallerScript -Version $Version
            } catch {
                Write-Warning "Inno Setup 安装包构建跳过: $($_.Exception.Message)"
            }
        }
    }

    Write-Host "`n全部构建与 Win7 兼容性验证通过！" -ForegroundColor Green
} finally {
    Pop-Location
}
