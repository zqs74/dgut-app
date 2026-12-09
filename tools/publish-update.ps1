# 发版：build apk → 放进 release/ → 打印 SHA256 → 校验本机清单已指向这一版。
#
# 为什么物料放 release/ 而不是 build/：`flutter clean` 会把 build 整个删掉，
# 而 build/app/outputs 里的 apk 每次同名覆盖；release/dgut-app-<版本>.apk 是
# 文件名带版本的固定留档，update-feed.mjs 按文件名挑最高版本对外发布。
#
# APK 不进 git（26 MB/版），GitHub 只作源码备份，物料就在这台机器上。

param(
    [switch]$SkipBuild,
    [string]$FeedUrl = 'http://127.0.0.1:8791'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$flutter = 'D:\16037\Dev\flutter\bin\flutter.bat'

$m = [regex]::Match((Get-Content (Join-Path $root 'pubspec.yaml') -Raw), '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+(\d+)')
if (-not $m.Success) { throw 'pubspec.yaml 里没找到 version: x.y.z+n' }
$ver = $m.Groups[1].Value
$code = $m.Groups[2].Value
Write-Host "目标版本 $ver ($code)"

if (-not $SkipBuild) {
    Write-Host 'flutter analyze ...'
    Push-Location $root
    try {
        & $flutter analyze
        if ($LASTEXITCODE -ne 0) { throw 'flutter analyze 有 issue，按项目纪律不发版' }
        Write-Host 'flutter build apk --release ...'
        & $flutter build apk --release
        if ($LASTEXITCODE -ne 0) { throw 'flutter build 失败' }
    } finally {
        Pop-Location
    }
}

$src = Join-Path $root 'build\app\outputs\flutter-apk\app-release.apk'
if (-not (Test-Path $src)) { throw "构建产物不存在：$src" }

$outDir = Join-Path $root 'release'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$dst = Join-Path $outDir "dgut-app-$ver.apk"
Copy-Item $src $dst -Force

$hash = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower()
$size = (Get-Item $dst).Length
Write-Host ''
Write-Host "已发布物料 $dst"
Write-Host ("  {0:N1} MB  ({1} 字节)" -f ($size / 1MB), $size)
Write-Host "  sha256 $hash"

# 本机清单应当已经指向这一版（update-feed 现读目录，不需要手动改任何文件）
try {
    $r = Invoke-WebRequest "$FeedUrl/update/manifest.json" -UseBasicParsing -TimeoutSec 15
    $j = $r.Content | ConvertFrom-Json
    $okVer = $j.version -eq $ver
    $okSha = $j.sha256 -eq $hash
    $verText = if ($okVer) { 'OK' } else { '不一致' }
    $shaText = if ($okSha) { '一致' } else { '不一致' }
    Write-Host ''
    Write-Host "清单自检：version=$($j.version) $verText；sha256 $shaText"
    if (-not ($okVer -and $okSha)) { Write-Host '  （服务可能有 5 秒缓存，重试一次即可）' -ForegroundColor Yellow }
} catch {
    Write-Host ''
    Write-Host "清单自检跳过：本机更新服务没在 $FeedUrl 运行（先 pwsh -File tools\feed-up.ps1）" -ForegroundColor Yellow
}
