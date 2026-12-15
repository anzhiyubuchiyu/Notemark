#Requires -Version 7.0
<#
.SYNOPSIS
    构建 Notemark Windows 安装包。
.DESCRIPTION
    从 pubspec.yaml 读取版本号，执行带标识符混淆的 flutter 发布构建，
    再用 Inno Setup 的 ISCC 把 Release 目录编译成单文件安装包。
    脚本必须用 PowerShell 7（pwsh）运行：中文注释与提示按 UTF-8 无 BOM 保存，
    Windows PowerShell 5.1 无法解析这类文件。
.PARAMETER SkipBuild
    跳过 flutter build，直接打包现有的 Release 目录；脚本会校验该目录完整且已混淆。
.PARAMETER Version
    覆盖安装包版本号（形如 1.2.3）；默认取 pubspec.yaml 的 version。
.PARAMETER IsccPath
    ISCC.exe 的完整路径；默认从 PATH 和常见安装位置查找。
.EXAMPLE
    pwsh -File apps\notemark_desktop\installer\build-installer.ps1
.EXAMPLE
    apps\notemark_desktop\installer\build-installer.cmd -SkipBuild
#>
[CmdletBinding()]
param(
    [switch]$SkipBuild,
    [string]$Version,
    [string]$IsccPath
)

$ErrorActionPreference = 'Stop'

$InstallerDir = $PSScriptRoot
$AppRoot = (Resolve-Path (Join-Path $InstallerDir '..')).Path
$RepoRoot = (Resolve-Path (Join-Path $AppRoot '..\..')).Path
$ReleaseDir = Join-Path $AppRoot 'build\windows\x64\runner\Release'
$DistDir = Join-Path $AppRoot 'dist'
$IssPath = Join-Path $InstallerDir 'notemark.iss'

function Write-Step {
    param([string]$Message)
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Resolve-Iscc {
    param([string]$ExplicitPath)

    if ($ExplicitPath) {
        if (-not (Test-Path $ExplicitPath)) {
            throw "ISCC 不存在：$ExplicitPath"
        }
        return (Resolve-Path $ExplicitPath).Path
    }

    $command = Get-Command iscc -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
        'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
        'C:\Program Files\Inno Setup 6\ISCC.exe'
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    throw '找不到 ISCC.exe。先安装 Inno Setup 6：winget install -e --id JRSoftware.InnoSetup，或用 -IsccPath 指定路径。'
}

if (-not $Version) {
    $pubspec = Get-Content (Join-Path $AppRoot 'pubspec.yaml') -Raw -Encoding UTF8
    if ($pubspec -notmatch '(?m)^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$') {
        throw '无法从 pubspec.yaml 解析 version（应形如 1.0.0+1）。'
    }
    $Version = $Matches[1]
}

if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "版本号必须形如 1.2.3，当前为：$Version"
}

$iscc = Resolve-Iscc -ExplicitPath $IsccPath

. (Join-Path $InstallerDir 'build-app.ps1')

if (-not $SkipBuild) {
    Invoke-NotemarkReleaseBuild -AppRoot $AppRoot -RepoRoot $RepoRoot
}
else {
    # 复用已有 Release 目录时也必须确认它完整且来自混淆构建，
    # 否则会打出一个内含明文标识符、缺运行资源的安装包，且没有任何提示。
    Assert-NotemarkReleaseArtifacts -ReleaseDir $ReleaseDir
}

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

Write-Step "ISCC 编译安装包（版本 $Version）"
& $iscc "/DAppVersion=$Version" $IssPath
if ($LASTEXITCODE -ne 0) {
    throw "ISCC 编译失败（退出码 $LASTEXITCODE）。"
}

$setupPath = Join-Path $DistDir "Notemark-$Version-setup.exe"
if (-not (Test-Path $setupPath)) {
    throw "未找到安装包：$setupPath"
}

$setup = Get-Item $setupPath
$hash = (Get-FileHash $setupPath -Algorithm SHA256).Hash

Write-Host ''
Write-Host '安装包构建完成' -ForegroundColor Green
Write-Host "  路径：$($setup.FullName)"
Write-Host "  大小：$([math]::Round($setup.Length / 1MB, 1)) MB"
Write-Host "  SHA256：$hash"
Write-Host ''
Write-Host '安装包未签名，Windows SmartScreen 可能提示；正式分发前需要代码签名证书。'