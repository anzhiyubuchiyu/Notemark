#Requires -Version 7.0
<#
.SYNOPSIS
    Notemark Windows 发布构建的公共步骤。
.DESCRIPTION
    由 build-installer.ps1 与 build-boxed.ps1 点源引入，避免两条打包路径各自
    维护一份构建逻辑。发布构建包含两步：组装单文件 Pi worker，再执行带标识符
    混淆的 Flutter 发布构建，最后校验产物可分发。

    脚本必须用 PowerShell 7（pwsh）运行。中文注释与提示按 UTF-8 无 BOM 保存，
    Windows PowerShell 5.1 会按本地代码页解析这类文件，脚本连加载都做不到。
#>

function Write-BuildStep {
    param([string]$Message)
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

# 二进制文件按字节 1:1 映射解码后做子串查找。要查的资源名与标识符名都是 ASCII，
# 与文件内容实际使用的编码无关，这样不必引入文本解码的歧义。
function Get-NotemarkBinaryText {
    param([Parameter(Mandatory)][string]$Path)

    return [System.Text.Encoding]::GetEncoding(28591).GetString([System.IO.File]::ReadAllBytes($Path))
}

# Dart 快照里的类名与方法名是逆向的主要入口，发布构建必须混淆。
# 下列类名属于应用自有代码，未混淆时会以明文留在 app.so 中。
function Assert-NotemarkReleaseObfuscated {
    param([Parameter(Mandatory)][string]$AppSoPath)

    $text = Get-NotemarkBinaryText -Path $AppSoPath
    $probes = @('AssistantService', 'WorkbenchLayout', 'PiWorkerGateway', 'NotemarkAiPathsImpl')
    $found = @()
    foreach ($probe in $probes) {
        if ($text.Contains($probe)) { $found += $probe }
    }
    if ($found.Count -gt 0) {
        throw "发布构建未混淆：app.so 中仍能搜到 $($found -join '、')。确认 flutter build 带了 --obfuscate。"
    }
}

# 发布构建后校验 Pi worker 里确实带了运行资源。
# 资源都在 SEA 体内，只看文件存在无法确认；缺任一项时对应能力会静默降级
# （codemode 能注册但第一次调用失败，图片则全部被替换成文本提示），
# 因此这里把构建阶段的问题提前到打包时报出来。
function Assert-NotemarkWorkerHasRuntimeAssets {
    param([Parameter(Mandatory)][string]$WorkerPath)

    # 资源名由 scripts/build-sea.mjs 与 scripts/sea-boot.cjs 共同约定。
    $text = Get-NotemarkBinaryText -Path $WorkerPath
    foreach ($asset in @('worker.js', 'quickjs.wasm', 'photon_rs_bg.wasm')) {
        if (-not $text.Contains($asset)) {
            throw "Pi worker 缺少运行资源：$asset。"
        }
    }
}

# Release 目录是整份分发的：主程序、AOT 快照与 Pi worker 缺一不可，
# 且 AOT 快照必须来自混淆构建。复用已有产物时同样要过这一关。
function Assert-NotemarkReleaseArtifacts {
    param([Parameter(Mandatory)][string]$ReleaseDir)

    $mainExe = Join-Path $ReleaseDir 'notemark_desktop.exe'
    if (-not (Test-Path $mainExe)) {
        throw "Release 产物缺少主程序：$mainExe。请先执行 flutter build windows --release。"
    }

    $appSo = Join-Path $ReleaseDir 'data\app.so'
    if (-not (Test-Path $appSo)) {
        throw "发布产物缺少 app.so：$appSo"
    }
    Assert-NotemarkReleaseObfuscated -AppSoPath $appSo

    $worker = Join-Path $ReleaseDir 'notemark_pi_worker\notemark_pi_worker.exe'
    if (-not (Test-Path $worker)) {
        throw "发布产物缺少 Pi worker：$worker"
    }
    Assert-NotemarkWorkerHasRuntimeAssets -WorkerPath $worker
    foreach ($name in 'codebase-memory-mcp.exe', 'LICENSE', 'THIRD_PARTY_NOTICES.md', 'skills\codebase-memory\SKILL.md') {
        if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDir "notemark_codebase\$name") -PathType Leaf)) {
            throw "缺少项目认知发布文件 $name"
        }
    }
    # 两种打包方式都会递归收集发布目录，不能混入增量构建遗留的辅助程序。
    $helpers = Get-ChildItem -LiteralPath $ReleaseDir -Directory -Force -Filter 'notemark_*'
    foreach ($helper in $helpers) {
        if ($helper.Name -notin 'notemark_pi_worker', 'notemark_codebase') {
            throw "发布目录存在未登记的辅助程序目录 $($helper.Name)，请先核对 Release 目录。"
        }
    }
}

function Invoke-NotemarkReleaseBuild {
    param(
        [Parameter(Mandatory)][string]$AppRoot,
        [Parameter(Mandatory)][string]$RepoRoot
    )

    $workerExe = Join-Path $RepoRoot 'packages\notemark_pi_worker\dist\notemark_pi_worker.exe'
    $nodeRuntime = Join-Path $RepoRoot 'packages\notemark_pi_worker\node-runtime\node.exe'
    if (-not (Test-Path $nodeRuntime)) {
        throw "缺少内置 Node 运行时：$nodeRuntime。发布构建需要它来组装单文件 Pi worker。"
    }

    Write-BuildStep '打包 Pi worker 单文件'
    Push-Location (Join-Path $RepoRoot 'packages\notemark_pi_worker')
    try {
        # 用内置运行时跑构建脚本：路径上不需要另装 Node，注入运行时就是这一份。
        & $nodeRuntime scripts\build-sea.mjs $workerExe --node $nodeRuntime
        if ($LASTEXITCODE -ne 0) {
            throw "Pi worker 单文件打包失败（退出码 $LASTEXITCODE）。"
        }
    }
    finally {
        Pop-Location
    }

    Write-BuildStep 'flutter build windows --release（混淆标识符）'
    Push-Location $AppRoot
    try {
        # 符号映射留在 build\symbols，用于还原混淆后的崩溃栈。
        & flutter build windows --release --obfuscate --split-debug-info=build\symbols
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build windows --release 失败（退出码 $LASTEXITCODE）。"
        }
    }
    finally {
        Pop-Location
    }

    Assert-NotemarkReleaseArtifacts -ReleaseDir (Join-Path $AppRoot 'build\windows\x64\runner\Release')
}
