<#
.SYNOPSIS
    下载 MongoDB 社区版 Linux 官方 tarball（服务端、mongosh、数据库工具），
    并把官方 tgz 无损重压缩为 mongodb.tar.xz / mongosh.tar.xz / tools.tar.xz 放入应用包目录 fnmongodb/app（减小 fpk 体积）。

.DESCRIPTION
    飞牛 fnOS 官方没有提供 MongoDB 运行时（文档中的运行时环境仅有 Python / Node.js / Java，
    中间件服务仅有 Redis / MinIO / RabbitMQ），因此本应用把 MongoDB 官方 tarball 一并打包。
    MongoDB 只提供按发行版构建的包（不再有通用 linux 包）；本工程使用 ubuntu2204 构建
    （要求 glibc >= 2.35 与 OpenSSL 3.x，与 Debian 12 基座兼容）。本脚本只负责下载与校验，
    不执行包内任何程序；官方 tgz 完整保留，安装时由 cmd/install_callback 解压。

    MongoDB 5.0+ 在 x86_64 上要求 CPU 支持 AVX 指令集；ARM64 无此限制。

.PARAMETER Version
    MongoDB 服务端版本号（默认 8.0.34，8.0 LTS 系列）。CDN 不提供目录列表，
    更新版本请先核实 https://www.mongodb.com/download-center/community。

.PARAMETER MongoshVersion
    mongosh 版本号（默认 2.6.0），来自 downloads.mongodb.com/compass。

.PARAMETER ToolsVersion
    Database Tools 版本号（默认 100.13.0）。

.PARAMETER Arch
    x86 对应 x86_64，arm 对应 aarch64。一个应用包只能包含一种架构，
    脚本会同步修改 manifest 的 platform 字段。

.PARAMETER Tarball / MongoshTarball / ToolsTarball
    可选。指定本地已下载的 .tgz，跳过对应下载（适用于内网构建）。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/fetch-mongodb.ps1 -Arch x86
#>
[CmdletBinding()]
param(
    [string]$Version = "8.0.34",
    [string]$MongoshVersion = "2.6.0",
    [string]$ToolsVersion = "100.13.0",
    [ValidateSet("x86", "arm")]
    [string]$Arch = "x86",
    [string]$Tarball = "",
    [string]$MongoshTarball = "",
    [string]$ToolsTarball = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$vendorDir = Join-Path $root "_vendor"
$packApp = Join-Path $root "fnmongodb\app"

$platform = if ($Arch -eq "arm") { "aarch64" } else { "x86_64" }
$mongoshArch = if ($Arch -eq "arm") { "arm64" } else { "x64" }

# mongosh / tools 的发行版标识：server 为 ubuntu2204；mongosh 为无发行版前缀的 linux-x64/arm64；
# tools 为 ubuntu2204（arm64 包名为 arm64 而非 aarch64，已实测核实）
$mongoshBase = "mongosh-$MongoshVersion-linux-$mongoshArch"
$toolsBase = "mongodb-database-tools-ubuntu2204-$platform"
if ($Arch -eq "arm") { $toolsBase = "mongodb-database-tools-ubuntu2204-arm64" }

New-Item -ItemType Directory -Force -Path $vendorDir | Out-Null

# 返回下载后的文件路径；下载失败抛错
function Get-MongoArchive([string[]]$Urls, [string]$FileName) {
    $outFile = Join-Path $vendorDir $FileName
    foreach ($url in @($Urls)) {
        Write-Host "下载 $url"
        # -C - 支持断点续传；--retry 处理 CDN 偶发重置
        & curl.exe -L --fail --retry 5 --retry-all-errors --retry-delay 3 `
            --connect-timeout 20 -C - -o $outFile $url
        if ($LASTEXITCODE -eq 0 -and (Test-Path $outFile)) {
            $len = (Get-Item $outFile).Length
            if ($len -gt 1MB) {
                Write-Host "完成：$([math]::Round($len / 1MB, 1)) MB"
                return $outFile
            }
        }
        Write-Warning "下载失败或文件过小，尝试下一个地址"
    }
    throw "无法下载 $FileName。请确认版本号存在，或用 -Tarball / -MongoshTarball / -ToolsTarball 指定本地文件。"
}

if ($Tarball -ne "") {
    if (-not (Test-Path $Tarball)) { throw "指定的 tarball 不存在：$Tarball" }
    $serverArchive = (Resolve-Path $Tarball).Path
}
else {
    $serverUrl = "https://fastdl.mongodb.org/linux/mongodb-linux-$platform-ubuntu2204-$Version.tgz"
    $serverArchive = Get-MongoArchive -Urls @($serverUrl) -FileName "mongodb-linux-$platform-ubuntu2204-$Version.tgz"
}

if ($MongoshTarball -ne "") {
    if (-not (Test-Path $MongoshTarball)) { throw "指定的 mongosh tarball 不存在：$MongoshTarball" }
    $mongoshArchive = (Resolve-Path $MongoshTarball).Path
}
else {
    $mongoshUrl = "https://downloads.mongodb.com/compass/$mongoshBase.tgz"
    $mongoshArchive = Get-MongoArchive -Urls @($mongoshUrl) -FileName "$mongoshBase.tgz"
}

if ($ToolsTarball -ne "") {
    if (-not (Test-Path $ToolsTarball)) { throw "指定的 tools tarball 不存在：$ToolsTarball" }
    $toolsArchive = (Resolve-Path $ToolsTarball).Path
}
else {
    $toolsUrl = "https://fastdl.mongodb.org/tools/db/$toolsBase-$ToolsVersion.tgz"
    $toolsArchive = Get-MongoArchive -Urls @($toolsUrl) -FileName "$toolsBase-$ToolsVersion.tgz"
}

# 完整保留官方二进制：下载官方 tgz 后用 convert-to-xz.py 无损重压缩为 tar.xz
# （只替换压缩层，tar 条目原样保留），随包分发以减小 fpk 体积，安装时解压。
$python = Get-Command python -ErrorAction SilentlyContinue
if ($null -eq $python) {
    throw "未找到 Python，无法把官方归档重压缩为 tar.xz（scripts/convert-to-xz.py）"
}

foreach ($item in @(
        @{ In = $serverArchive;  Out = Join-Path $packApp "mongodb.tar.xz" },
        @{ In = $mongoshArchive; Out = Join-Path $packApp "mongosh.tar.xz" },
        @{ In = $toolsArchive;   Out = Join-Path $packApp "tools.tar.xz" }
    )) {
    # 输出已存在且比输入新时跳过，避免重复压缩
    if ((Test-Path $item.Out) -and ((Get-Item $item.Out).LastWriteTime -ge (Get-Item $item.In).LastWriteTime)) {
        Write-Host "跳过（已转换）：$($item.Out)"
        continue
    }
    Write-Host "重压缩为 tar.xz：$($item.In)"
    & $python.Source -I (Join-Path $root "scripts\convert-to-xz.py") $item.In $item.Out 9e
    if ($LASTEXITCODE -ne 0) { throw "tar.xz 重压缩失败：$($item.In)" }
}

# 校验各归档可读且包含关键二进制
# 用 Windows 自带的 bsdtar（System32），避免 PATH 里的 GNU tar 把 "C:\..." 当远程主机
$tarExe = Join-Path $env:SystemRoot "System32\tar.exe"
if (-not (Test-Path $tarExe)) { $tarExe = "tar.exe" }

foreach ($item in @(
        @{ File = Join-Path $packApp "mongodb.tar.xz";  Need = "/bin/mongod" },
        @{ File = Join-Path $packApp "mongosh.tar.xz";  Need = "/bin/mongosh" },
        @{ File = Join-Path $packApp "tools.tar.xz";    Need = "/bin/mongodump" }
    )) {
    $listing = & $tarExe -tJf $item.File 2>&1
    if ($LASTEXITCODE -ne 0) { throw "归档无法读取：$($item.File)" }
    if (-not ($listing -match [regex]::Escape($item.Need))) {
        throw "归档中未找到 $($item.Need)：$($item.File)"
    }
}
if (-not ((& $tarExe -tJf (Join-Path $packApp "mongodb.tar.xz")) -match '/LICENSE')) {
    Write-Warning "未在服务端压缩包中找到 LICENSE 文件，发布前请手动补充 MongoDB 的许可证文本（SSPL）"
}

# 同步 manifest 的 platform，避免声明与二进制架构不一致；用无 BOM 写入
$manifestPath = Join-Path $root "fnmongodb\manifest"
$manifest = [System.IO.File]::ReadAllText($manifestPath)
$manifest = [regex]::Replace($manifest, "(?m)^platform=.*$", "platform=$Arch")
[System.IO.File]::WriteAllText($manifestPath, $manifest, (New-Object System.Text.UTF8Encoding($false)))

$totalMb = 0
foreach ($f in @("mongodb.tar.xz", "mongosh.tar.xz", "tools.tar.xz")) {
    $totalMb += (Get-Item (Join-Path $packApp $f)).Length
}
Write-Host ""
Write-Host "完成：三个官方归档已放入 fnmongodb/app（合计 $([math]::Round($totalMb / 1MB, 1)) MB）"
Write-Host "manifest.platform 已设为 $Arch"
Write-Host "安装时由 cmd/install_callback 解压到 APPDEST/{mongodb,mongosh,tools}"
Write-Host "下一步：powershell -ExecutionPolicy Bypass -File scripts/build.ps1"
