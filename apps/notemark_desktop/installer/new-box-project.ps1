#Requires -Version 7.0
<#
.SYNOPSIS
    由 Flutter 发布产物生成 Enigma Virtual Box 工程文件（.evb）。
.DESCRIPTION
    工程把 Release 目录里的全部文件登记进虚拟文件系统：运行时由 Enigma 从
    单一 exe 内部提供，磁盘上不再散落 flutter_windows.dll、data\app.so 等可被
    单独替换或读取的文件。

    工程文件是稳定产物，随仓库保存；打包用 build-boxed.ps1，不需要每次重新生成。
    脚本必须用 PowerShell 7（pwsh）运行：中文注释与提示按 UTF-8 无 BOM 保存，
    Windows PowerShell 5.1 无法解析这类文件。
.PARAMETER ReleaseDir
    Flutter 发布产物目录；默认 build\windows\x64\runner\Release。
.PARAMETER Output
    生成的工程文件；默认 installer\notemark-box.evb。
#>
[CmdletBinding()]
param(
    [string]$ReleaseDir,
    [string]$Output
)

$ErrorActionPreference = 'Stop'

$InstallerDir = $PSScriptRoot
$AppRoot = (Resolve-Path (Join-Path $InstallerDir '..')).Path
if (-not $ReleaseDir) {
    $ReleaseDir = Join-Path $AppRoot 'build\windows\x64\runner\Release'
}
if (-not $Output) {
    $Output = Join-Path $InstallerDir 'notemark-box.evb'
}
# 写文件用的是 .NET API，基准目录是进程工作目录；交互式会话里换过目录后
# 它与 PowerShell 当前位置不一致，因此这里先锚定成绝对路径。
if (-not [System.IO.Path]::IsPathRooted($Output)) {
    $Output = Join-Path (Get-Location).Path $Output
}

$ReleaseDir = (Resolve-Path $ReleaseDir).Path
$mainExe = Join-Path $ReleaseDir 'notemark_desktop.exe'
if (-not (Test-Path $mainExe)) {
    throw "Release 产物不存在：$mainExe。请先执行 flutter build windows --release。"
}

# 主程序本身由 InputFile 指定，不重复登记进虚拟文件系统。
$mainExeName = Split-Path $mainExe -Leaf
$stringBuilder = [System.Text.StringBuilder]::new()

function Add-Text {
    param([string]$Text)
    [void]$stringBuilder.AppendLine($Text)
}

# Enigma 的 <Type> 取值：2 = 普通文件，3 = 文件夹。
# <Name> 只写当前一级的名字，层级由嵌套 <Files> 表达；写成完整相对路径会导致
# 运行时找不到文件。
function Add-Entry {
    param(
        [System.IO.FileSystemInfo]$Item,
        [int]$Depth
    )
    $indent = ('  ' * ($Depth + 2))
    $name = $Item.Name
    $relative = $Item.FullName.Substring($ReleaseDir.Length).TrimStart('\')

    if ($Item.PSIsContainer) {
        Add-Text "$indent<File>"
        Add-Text "$indent  <Type>3</Type>"
        Add-Text "$indent  <Name>$name</Name>"
        Add-Text "$indent  <Action>0</Action>"
        Add-Text "$indent  <OverwriteDateTime>False</OverwriteDateTime>"
        Add-Text "$indent  <OverwriteAttributes>False</OverwriteAttributes>"
        Add-Text "$indent  <HideFromDialogs>0</HideFromDialogs>"
        Add-Text "$indent  <Files>"
        foreach ($child in Get-ChildItem -LiteralPath $Item.FullName -Force) {
            Add-Entry -Item $child -Depth ($Depth + 1)
        }
        Add-Text "$indent  </Files>"
        Add-Text "$indent</File>"
        return
    }

    if ($relative -eq $mainExeName) { return }

    Add-Text "$indent<File>"
    Add-Text "$indent  <Type>2</Type>"
    Add-Text "$indent  <Name>$name</Name>"
    Add-Text "$indent  <File>$($Item.FullName)</File>"
    Add-Text "$indent  <ActiveX>False</ActiveX>"
    Add-Text "$indent  <ActiveXInstall>False</ActiveXInstall>"
    Add-Text "$indent  <Action>0</Action>"
    Add-Text "$indent  <OverwriteDateTime>False</OverwriteDateTime>"
    Add-Text "$indent  <OverwriteAttributes>False</OverwriteAttributes>"
    Add-Text "$indent  <PassCommandLine>False</PassCommandLine>"
    Add-Text "$indent  <HideFromDialogs>0</HideFromDialogs>"
    Add-Text "$indent</File>"
}

Add-Text '<?xml version="1.0" encoding="windows-1252"?>'
Add-Text '<>'
Add-Text "  <InputFile>$mainExe</InputFile>"
Add-Text "  <OutputFile>$(Join-Path $AppRoot 'dist\Notemark-boxed.exe')</OutputFile>"
Add-Text '  <Files>'
Add-Text '    <Enabled>True</Enabled>'
Add-Text '    <DeleteExtractedOnExit>True</DeleteExtractedOnExit>'
Add-Text '    <CompressFiles>True</CompressFiles>'
Add-Text '    <Files>'
Add-Text '      <File>'
Add-Text '        <Type>3</Type>'
Add-Text '        <Name>%DEFAULT FOLDER%</Name>'
Add-Text '        <Action>0</Action>'
Add-Text '        <OverwriteDateTime>False</OverwriteDateTime>'
Add-Text '        <OverwriteAttributes>False</OverwriteAttributes>'
Add-Text '        <HideFromDialogs>0</HideFromDialogs>'
Add-Text '        <Files>'
foreach ($item in Get-ChildItem -LiteralPath $ReleaseDir -Force) {
    Add-Entry -Item $item -Depth 0
}
Add-Text '        </Files>'
Add-Text '      </File>'
Add-Text '    </Files>'
Add-Text '  </Files>'
Add-Text '  <Options>'
Add-Text '    <ShareVirtualSystem>False</ShareVirtualSystem>'
Add-Text '    <MapExecutableWithTemporaryFile>False</MapExecutableWithTemporaryFile>'
Add-Text '    <TemporaryFileMask/>'
Add-Text '    <AllowRunningOfVirtualExeFiles>True</AllowRunningOfVirtualExeFiles>'
Add-Text '    <ProcessesOfAnyPlatforms>False</ProcessesOfAnyPlatforms>'
Add-Text '  </Options>'
Add-Text '  <Storage>'
Add-Text '    <Files>'
Add-Text '      <Enabled>True</Enabled>'
Add-Text '      <Folder>%DEFAULTFOLDER%\</Folder>'
Add-Text '      <RandomFileNames>True</RandomFileNames>'
Add-Text '      <EncryptContent>True</EncryptContent>'
Add-Text '    </Files>'
Add-Text '  </Storage>'
Add-Text '</>'

# 工程文件声明 windows-1252，但内容含中文路径时会失真；这里统一写成 UTF-8，
# Enigma 两个版本都能读取。
[System.IO.File]::WriteAllText($Output, $stringBuilder.ToString(), [System.Text.UTF8Encoding]::new($false))
Write-Host "已生成工程文件：$Output" -ForegroundColor Green
Write-Host "  主程序：$mainExe"
Write-Host "  登记文件数：$(($stringBuilder.ToString() | Select-String '<Type>2</Type>' -AllMatches).Matches.Count)"
