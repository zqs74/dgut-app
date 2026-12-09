# 起/停「一莞通更新物料服务」。
#
# 只管 node 这一个进程：对外入口是全局那条 utask-feed tunnel（config.yml 里已经
# 给 dgutwater.yaokan.bond 指到 8791），tunnel 由 UTask 那套 feed-up.ps1 / 自启负责，
# 这里不再拉第二个 cloudflared —— 同一个 tunnel 跑两份会互相踢线。

param(
    [int]$Port = 8791,
    [string]$PublicBase = 'https://dgutwater.yaokan.bond',
    [switch]$Stop
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path $here -Parent
$logDir = Join-Path $here 'feed-logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Test-Port([int]$p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $p); return $true } catch { return $false } finally { $c.Dispose() }
}

if ($Stop) {
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
        Where-Object { $_.CommandLine -like '*update-feed.mjs*' } |
        ForEach-Object { Write-Host "停 node PID $($_.ProcessId)"; Stop-Process -Id $_.ProcessId -Force }
    return
}

if (Test-Port $Port) {
    Write-Host "更新服务已在 127.0.0.1:$Port 运行"
} else {
    $server = Join-Path $here 'update-feed.mjs'
    if (-not (Test-Path $server)) { throw "缺少 $server" }
    $env:UF_PORT = "$Port"
    $env:UF_ROOT = $root
    $env:UF_PUBLIC_BASE = $PublicBase
    Start-Process -FilePath 'node' -ArgumentList "`"$server`"" -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $logDir 'update-feed.log') `
        -RedirectStandardError (Join-Path $logDir 'update-feed.err.log')
    $ok = $false
    for ($i = 0; $i -lt 20; $i++) { Start-Sleep -Milliseconds 300; if (Test-Port $Port) { $ok = $true; break } }
    if (-not $ok) { throw "更新服务没起来，看 $logDir\update-feed.err.log" }
    Write-Host "更新服务已启动 127.0.0.1:$Port（物料 $root\release，对外 $PublicBase）"
}

Write-Host ''
Write-Host '本机自检：'
try {
    $r = Invoke-WebRequest "http://127.0.0.1:$Port/update/manifest.json" -UseBasicParsing -TimeoutSec 15
    $j = $r.Content | ConvertFrom-Json
    Write-Host "  manifest.json 可读，version=$($j.version) $([math]::Round($j.size/1MB,1)) MB sha256=$($j.sha256.Substring(0,12))…"
} catch {
    Write-Host "  manifest.json 读取失败：$($_.Exception.Message)" -ForegroundColor Yellow
}
