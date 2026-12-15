#Requires -Version 7.0
<#
.SYNOPSIS
    用 Enigma Virtual Box 把 Release 目录打成一个单文件 exe。
.DESCRIPTION
    Release 目录里的 exe、DLL 与 data\ 会被收进同一个可执行文件，运行时由
    Enigma 的虚拟文件系统提供，磁盘上不再出现 app.so、flutter_windows.dll 等
    可被单独替换的文件。

    这不是加密保护：开源工具 evbunpack 可以还原内容。它能挡住的是"换 DLL 打补丁"
    这类初级做法，配合 Flutter 的标识符混淆一起使用才有意义。

    脚本必须用 PowerShell 7（pwsh）运行：中文注释与提示按 UTF-8 无 BOM 保存，
    Windows PowerShell 5.1 无法解析这类文件。
.PARAMETER ReleaseDir
    Flutter 发布产物目录；默认 build\windows\x64\runner\Release，
    只在与 -SkipBuild 一起使用时才能指定其它目录。
.PARAMETER Output
    输出文件；默认 dist\Notemark-<版本>-boxed.exe。
.PARAMETER ProjectFile
    Enigma Virtual Box 工程文件；默认 installer\notemark-box.evb。
.PARAMETER SkipBuild
    跳过发布构建，直接打包现有的 Release 目录。Release 必须已经带混淆构建过。
.EXAMPLE
    pwsh -File apps\notemark_desktop\installer\build-boxed.ps1
.EXAMPLE
    apps\notemark_desktop\installer\build-boxed.cmd -SkipBuild
#>
[CmdletBinding()]
param(
    [string]$ReleaseDir,
    [string]$Output,
    [string]$ProjectFile,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'

$InstallerDir = $PSScriptRoot
$AppRoot = (Resolve-Path (Join-Path $InstallerDir '..')).Path
$RepoRoot = (Resolve-Path (Join-Path $AppRoot '..\..')).Path
$DefaultReleaseDir = Join-Path $AppRoot 'build\windows\x64\runner\Release'
. (Join-Path $InstallerDir 'build-app.ps1')
if (-not $ReleaseDir) {
    $ReleaseDir = $DefaultReleaseDir
}
if (-not $Output) {
    $version = '1.0.0'
    $pubspec = Get-Content (Join-Path $AppRoot 'pubspec.yaml') -Raw -Encoding UTF8
    if ($pubspec -match '(?m)^version:\s*(\d+\.\d+\.\d+)') {
        $version = $Matches[1]
    }
    $Output = Join-Path $AppRoot "dist\Notemark-$version-boxed.exe"
}
# 相对路径按当前 PowerShell 位置解析：.NET 与打包器的基准目录是进程工作目录，
# 交互式会话里换过目录后两者会不一致。
if (-not [System.IO.Path]::IsPathRooted($Output)) {
    $Output = Join-Path (Get-Location).Path $Output
}
if (-not $ProjectFile) {
    $ProjectFile = Join-Path $InstallerDir 'notemark-box.evb'
}
if (-not [System.IO.Path]::IsPathRooted($ProjectFile)) {
    $ProjectFile = Join-Path (Get-Location).Path $ProjectFile
}

function Write-Step {
    param([string]$Message)
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Resolve-EnigmaConsole {
    $command = Get-Command enigmavbconsole -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }

    $candidates = @(
        'C:\Program Files (x86)\Enigma Virtual Box\enigmavbconsole.exe',
        'C:\Program Files\Enigma Virtual Box\enigmavbconsole.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\Enigma Virtual Box\enigmavbconsole.exe'),
        (Join-Path $InstallerDir 'tools\enigmavbconsole.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return $candidate }
    }
    throw '找不到 enigmavbconsole.exe。先安装：winget install -e --id Enigma.VirtualBox'
}

$console = Resolve-EnigmaConsole

$mainExe = Join-Path $ReleaseDir 'notemark_desktop.exe'

if (-not $SkipBuild) {
    # 发布构建固定写入默认 Release 目录，指定其它目录只会打包到一份过期的产物。
    $packDir = if ([System.IO.Path]::IsPathRooted($ReleaseDir)) {
        $ReleaseDir
    }
    else {
        Join-Path (Get-Location).Path $ReleaseDir
    }
    if ([System.IO.Path]::GetFullPath($packDir).TrimEnd('\') -ne
        [System.IO.Path]::GetFullPath($DefaultReleaseDir).TrimEnd('\')) {
        throw "自定义 -ReleaseDir 只能与 -SkipBuild 一起使用：发布构建写入 $DefaultReleaseDir。"
    }
    Invoke-NotemarkReleaseBuild -AppRoot $AppRoot -RepoRoot $RepoRoot
}
else {
    # 跳过构建时必须自己确认拿到的是一份完整且已混淆的产物，否则会打出一个
    # 内含明文标识符、缺运行资源的单文件 exe，而且不会有任何提示。
    Assert-NotemarkReleaseArtifacts -ReleaseDir $ReleaseDir
}

if (-not (Test-Path $ProjectFile)) {
    throw "缺少 Enigma 工程文件：$ProjectFile。先执行 installer\new-box-project.ps1 生成。"
}

# 工程文件按绝对路径登记每一个文件：Release 里增删文件后必须重新生成，
# 否则新文件打不进去、已删除的文件会让打包直接失败。
Write-Step '同步 Enigma 工程文件'
& (Join-Path $InstallerDir 'new-box-project.ps1') -ReleaseDir $ReleaseDir -Output $ProjectFile
if (-not (Test-Path $ProjectFile)) {
    throw "生成 Enigma 工程文件失败：$ProjectFile"
}

$outputDir = Split-Path -Parent $Output
if ($outputDir) {
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
}
if (Test-Path $Output) { Remove-Item $Output -Force }

# Enigma 按工程文件所在目录解析相对路径，这里统一传绝对路径。
$console = (Resolve-Path $console).Path
$ProjectFile = (Resolve-Path $ProjectFile).Path
$mainExe = (Resolve-Path $mainExe).Path
$Output = [System.IO.Path]::GetFullPath($Output)

Write-Step 'Enigma Virtual Box 打包'
& $console $ProjectFile -input $mainExe -output $Output
if ($LASTEXITCODE -ne 0) {
    throw "Enigma Virtual Box 打包失败（退出码 $LASTEXITCODE）。"
}
if (-not (Test-Path $Output)) {
    throw "未找到打包产物：$Output"
}

# 单文件形态的收益要靠"被收进去的文件内容搜不到"来确认。
# 主 exe 本身会保留 `data\flutter_assets`、`app.so` 这类**路径字符串**，以及它
# 静态链接进来的 Flutter 引擎导出名，这些都不是泄漏；这里只查被收进虚拟文件
# 系统的内容特征串。
$bytes = [System.IO.File]::ReadAllBytes($Output)
$text = [System.Text.Encoding]::ASCII.GetString($bytes)
$leaks = @()
foreach ($marker in @('_kDartIsolateSnapshotData', '_kDartVmSnapshotData')) {
    if ($text.Contains($marker)) { $leaks += $marker }
}

$file = Get-Item $Output
Write-Host ''
Write-Host '打包完成' -ForegroundColor Green
Write-Host "  路径：$($file.FullName)"
Write-Host "  大小：$([math]::Round($file.Length / 1MB, 1)) MB"
Write-Host "  SHA256：$((Get-FileHash $Output -Algorithm SHA256).Hash)"
if ($leaks.Count -gt 0) {
    Write-Host "  注意：成品里仍能搜到 $($leaks -join '、')；未启用文件加密或压缩。" -ForegroundColor Yellow
} else {
    Write-Host '  自检：核心资源未以明文出现。'
}
Write-Host ''
Write-Host '发行前必须在干净虚拟机（无 VC++ 运行库）双击验证启动与主流程。'
