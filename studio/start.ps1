# Celestia Studio 启动（Windows）。
# 在本机目录启动 Node，避免 wsl.exe 翻译 UNC 工作目录失败。
# 设备 IP 在打开的页面上填写并连接。
# 用法: .\start.ps1
#       .\start.ps1 -Port 8081
#       .\start.ps1 -Llm openai -Model gpt-4o-mini -ApiKey <key> -BaseUrl https://api.openai.com/v1

param(
    [int]$Port = 8081,
    [string]$Llm = '',
    [string]$Model = '',
    [string]$ApiKey = '',
    [string]$BaseUrl = ''
)

$ErrorActionPreference = 'Stop'
$server = Join-Path $PSScriptRoot 'server.mjs'
$url = "http://localhost:$Port"
# wsl.exe 会把当前目录翻译进发行版。UNC，或开机后尚未连上的网络盘，会让这一步失败。
$runDir = $env:USERPROFILE
if (-not $runDir -or -not (Test-Path -LiteralPath $runDir)) {
    Write-Host "找不到当前用户目录。请在已登录的 Windows 用户下运行 start-windows.cmd。"
    exit 1
}
Set-Location -LiteralPath $runDir
Write-Host "[studio] 正在检查环境…"

function Fail([string]$msg) {
    Write-Host $msg
    exit 1
}

function Show-LanUrls([int]$p) {
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        ForEach-Object { Write-Host "[studio] LAN -> http://$($_.IPAddress):$p" }
}
function Allow-LanPort([int]$p) {
    $name = "Celestia Studio $p"
    try {
        $rule = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
        if ($rule) { return }
        New-NetFirewallRule -DisplayName $name -Direction Inbound -Action Allow -Protocol TCP -LocalPort $p | Out-Null
        Write-Host "[studio] 已放行 TCP $p，局域网可通过 IP 打开"
    } catch {
        Write-Host "[studio] 未能添加防火墙规则，请用管理员运行: netsh advfirewall firewall add rule name=`"$name`" dir=in action=allow protocol=TCP localport=$p"
    }
}

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    Fail "未找到 node。请安装 Node.js 18 或更新版本：https://nodejs.org/  安装后重新打开终端，再运行 start-windows.cmd"
}
$node = (Get-Command node).Source
$major = 0
try { $major = [int](& node -p "parseInt(process.versions.node,10)") } catch { $major = 0 }
if ($major -lt 18) {
    Fail "当前 Node.js 主版本是 $major，需要 18 或更新。请到 https://nodejs.org/ 安装后重新打开终端。"
}
if (-not (Test-Path $server)) {
    Fail "找不到 $server"
}
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    Fail "未找到 wsl.exe。请用管理员打开 PowerShell，运行：wsl --install`n安装完成后重启电脑，再运行 start-windows.cmd。"
}
function Invoke-Wsl([string]$bash, [int]$seconds = 25) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'wsl.exe'
    $psi.Arguments = '-e bash -lc "' + ($bash -replace '"', '\"') + '"'
    $psi.WorkingDirectory = $env:USERPROFILE
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($seconds * 1000)) {
        try { $p.Kill() } catch { }
        return ''
    }
    [void]$errTask
    return $outTask.Result
}
# 开机后第一次调用会等 Ubuntu 用户会话。实测约 28 秒才打印 OK，25 秒超时会把这次启动杀掉，后面每次重试也起不来。
Write-Host "[studio] 正在启动 WSL。开机后第一次会等用户会话起来，请稍候。"
$bashOk = Invoke-Wsl 'echo OK' 90
if ($bashOk -notmatch 'OK') {
    Fail "WSL 里没有可用的 bash，或 90 秒内没有响应。请运行：wsl --install`n然后打开一次 Ubuntu，再运行 start-windows.cmd。"
}

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$tree = ''
if ($repo -notlike '\\*') {
    $unix = (Invoke-Wsl "wslpath -u '$repo'" 20).Trim()
    if ($unix) {
        $probe = Invoke-Wsl "test -f '$unix/scripts/studio/wsl_build.sh' && echo OK" 20
        if ($probe -match 'OK') { $tree = $unix }
    }
}
if (-not $tree) {
    $probe = Invoke-Wsl "test -f ~/celestia/develop/scripts/studio/wsl_build.sh && echo OK" 20
    if ($probe -match 'OK') { $tree = '~/celestia/develop' }
}
if (-not $tree) {
    Fail @"
WSL 里找不到这份源码，无法编译和推送。
请把仓库放到 WSL 的 ~/celestia/develop，或让 wslpath 能转换当前目录。
当前 Windows 目录：$repo
"@
}

if ($Llm -or $Model -or $ApiKey -or $BaseUrl) {
    $env:NOVA_LLM_PROVIDER = $Llm
    $env:NOVA_LLM_MODEL = $Model
    $env:NOVA_LLM_KEY = $ApiKey
    $env:NOVA_LLM_BASE = $BaseUrl
    & node (Join-Path $PSScriptRoot 'llm-config.mjs')
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Remove-Item Env:NOVA_LLM_PROVIDER, Env:NOVA_LLM_MODEL, Env:NOVA_LLM_KEY, Env:NOVA_LLM_BASE -ErrorAction SilentlyContinue
}

function PortUp([int]$p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $c.BeginConnect('127.0.0.1', $p, $null, $null)
        if (-not $wait.AsyncWaitHandle.WaitOne(400)) { return $false }
        $c.EndConnect($wait)
        return $true
    } catch {
        return $false
    } finally {
        $c.Close()
    }
}

function Stop-OldStudio([int]$p) {
    $owners = @(Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty OwningProcess -Unique)
    foreach ($procId in $owners) {
        $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if (-not $proc) { continue }
        if ($proc.ProcessName -ne 'node') {
            Fail "端口 $p 被 $($proc.ProcessName)（PID $procId）占用，不是 Studio。请换端口：.\start.ps1 -Port 8082"
        }
        $cmd = (Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue).CommandLine
        if ($cmd -and $cmd -notmatch 'server\.mjs') {
            Fail "端口 $p 被另一个 node 程序（PID $procId）占用，不是 Studio。请换端口：.\start.ps1 -Port 8082"
        }
        Write-Host "[studio] 停掉正在运行的 Studio（PID $procId，启动于 $($proc.StartTime)）"
        try {
            Stop-Process -Id $procId -Force -ErrorAction Stop
        } catch {
            # 上次是管理员窗口启动的，普通权限结束不了，申请一次提权。
            Write-Host "[studio] 当前权限停不掉它，正在请求管理员权限结束进程…"
            try {
                Start-Process taskkill -ArgumentList "/PID $procId /F" -Verb RunAs -WindowStyle Hidden -Wait -ErrorAction Stop
            } catch {
                Fail "没能停掉旧的 Studio（PID $procId）。请在任务管理器里结束这个 node.exe，再运行 start-windows.cmd。"
            }
        }
    }
    $deadline = (Get-Date).AddSeconds(10)
    while ((PortUp $p) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    if (PortUp $p) {
        Fail "旧的 Studio 已结束，但端口 $p 10 秒内没有释放。请稍后重新运行 start-windows.cmd。"
    }
}

Show-LanUrls $Port
if (PortUp $Port) {
    Stop-OldStudio $Port
}

Write-Host "[studio] UI $url"
Write-Host "[studio] 源码树 $tree"
Write-Host "[studio] 设备 IP 在页面上填写后连接"
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $node
$psi.Arguments = '"' + $server + '" --port ' + $Port + ' --tree "' + $tree + '"'
$psi.WorkingDirectory = $runDir
$psi.UseShellExecute = $false
$proc = [System.Diagnostics.Process]::Start($psi)
$deadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 200
    if (PortUp $Port) { break }
    if ($proc.HasExited) {
        Fail "页面没有起来，Node 已退出（代码 $($proc.ExitCode)）。请看上方输出。常见原因：端口被占用，或 server.mjs 启动时报错。"
    }
} while ((Get-Date) -lt $deadline)
if (-not (PortUp $Port)) {
    try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    Fail "30 秒内没有监听到端口 $Port，页面未打开。"
}
Start-Process $url
Allow-LanPort $Port
Wait-Process -Id $proc.Id
exit $proc.ExitCode
