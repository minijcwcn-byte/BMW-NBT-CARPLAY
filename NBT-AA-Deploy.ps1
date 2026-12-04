#Requires -Version 5.0
<#
  照上游作者的做法，最少步骤把 NBT Android Auto 写进车机：
    1) 问 IP（默认 169.254.199.99，回车就是它）
    2) 问 root 密码
    3) 直接装 —— 不折腾网卡、不做链路门槛、不等待轮询

  落盘逻辑（.tmp -> 回读 -> 逐字节比对 -> 改名）、机型 preflight、网关探测
  全部是上游 nbt_aa_installer.py 本体，本脚本只负责把环境备好、把参数传进去。
#>

[CmdletBinding()]
param(
    [ValidateSet('auto', 'flash', 'status', 'perf', 'find', 'logs', 'uninstall', 'reboot', 'net', 'gui', 'credits', 'help')]
    [string]$Action = 'auto',

    [string]$Ip = '169.254.199.99',
    [int]$Port = 22,
    [string]$User = 'root',
    [string]$Password = '',            # 不填就交互输入；不进命令行历史
    [string]$Gateway = '',
    [string]$PackageZip = '',
    [switch]$NoRestart,
    [switch]$RestartNbt,
    [switch]$Check,                    # 只准备环境和包，不联车
    [switch]$Auto,                      # 自动选探测到的车机 IP，不再问
    [switch]$Offline,                   # 只用手里的离线资源，绝不访问网络
    [switch]$EnglishUi,                  # 不改车机界面语言（默认改成中文）
    [string]$ScanCidr = '169.254.0.0/16' # -Action find 扫的网段
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$Work       = Join-Path $Root '_work'
$DirZip     = Join-Path $Work 'download'
$DirPkg     = Join-Path $Work 'package'
$DirVenv    = Join-Path $Work 'venv'
$DirLogs    = Join-Path $Work 'logs'
$DirOffline = Join-Path $Root 'offline'
$DirWheels  = Join-Path $DirOffline 'wheels'
$OfflinePy  = Join-Path $DirOffline 'python\python.exe'
$Driver     = Join-Path $Root 'assets\nbt_aa_driver.py'
$LogFile    = Join-Path $DirLogs ('run-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$PkgDir     = ''
$IpFixed    = $PSBoundParameters.ContainsKey('Ip')   # 你自己指定了 IP 就别自作主张换掉
foreach ($d in @($Work, $DirZip, $DirPkg, $DirVenv, $DirLogs)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

# 地址写法三种都认：169.254.79.184  /  169.254.79.184:22  /  203.0.113.10:4022（公网映射、隧道就用最后这种）
if ($Ip -match '^(?<h>[^:\s]+)\s*:\s*(?<p>\d{1,5})$') {
    if (-not $PSBoundParameters.ContainsKey('Port')) { $Port = [int]$Matches['p'] }
    $Ip = $Matches['h']; $IpFixed = $true
}
# IP 写错当场说，别等到连车那一刻（注意 .NET 的 TryParse 会接受 "169.254.199" 这种半截写法，必须先用正则卡死）
if ($IpFixed) {
    $parsed = [System.Net.IPAddress]::Any
    $ipLike = ($Ip -match '^\d{1,3}(\.\d{1,3}){3}$') -and [System.Net.IPAddress]::TryParse($Ip, [ref]$parsed)
    if (-not $ipLike) {
        Write-Host "  -Ip 不是合法地址：'$Ip'（写成 169.254.79.184，或 203.0.113.10:4022 这种带端口）" -ForegroundColor Red
        exit 1
    }
}
if ($Port -lt 1 -or $Port -gt 65535) {
    Write-Host "  -Port 不在 1~65535：'$Port'" -ForegroundColor Red
    exit 1
}
if ($Gateway) {
    $gp = [System.Net.IPAddress]::Any
    if (($Gateway -notmatch '^\d{1,3}(\.\d{1,3}){3}$') -or -not [System.Net.IPAddress]::TryParse($Gateway, [ref]$gp)) {
        Write-Host "  -Gateway 不是合法 IPv4：'$Gateway'（这个地址最后会拼进车机上的命令，必须是纯 IP）" -ForegroundColor Red
        exit 1
    }
}

function Say  { param([string]$t, [string]$c = 'Gray')  Write-Host $t -ForegroundColor $c; try { Add-Content -LiteralPath $LogFile -Value $t -Encoding UTF8 } catch {} }
function Ok   { param([string]$t) Say ("  OK  " + $t) 'Green' }
function Warn { param([string]$t) Say ("  !   " + $t) 'Yellow' }
function Bad  { param([string]$t) Say ("  X   " + $t) 'Red' }
function Step { param([string]$t) Say ""; Say ("== " + $t) 'Cyan' }

function Get-VenvPython {
    $p = Join-Path $DirVenv 'Scripts\python.exe'
    if (Test-Path -LiteralPath $p) { return $p }    return $null
}

function Get-BundledPython {
    # 随包的嵌入式 Python（offline\python），里面已经装好 paramiko：不用装 Python、不用联网
    if (-not (Test-Path -LiteralPath $OfflinePy)) { return $null }
    $probe = & $OfflinePy -c "import paramiko;print(paramiko.__version__)" 2>$null
    if ($LASTEXITCODE -eq 0 -and $probe) { return $OfflinePy }
    return $null
}

function Get-ActivePython {
    $bp = Get-BundledPython
    if ($bp) { return $bp }
    return (Get-VenvPython)
}

function Find-Python {
    foreach ($exe in @('python', 'py', 'python3')) {
        $cmd = Get-Command $exe -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        $pre = if ($exe -eq 'py') { @('-3') } else { @() }
        try {
            $v = & $exe @pre -c "import sys;sys.stdout.write('%d.%d'%sys.version_info[:2])" 2>$null
            if ($LASTEXITCODE -ne 0) { continue }
            if ([version]"$v".Trim() -ge [version]'3.8') { return @{ Exe = $exe; Pre = $pre; Ver = "$v".Trim() } }
        } catch { }
    }
    return $null
}

function Ensure-Venv {
    # 1) 先用随包的离线 Python（绿色，不依赖系统装过什么）
    $bp = Get-BundledPython
    if ($bp) { Ok '离线 Python：offline\python（不装 Python、不联网）'; return $bp }

    $v = Get-VenvPython
    if ($v) {
        $probe = & $v -c "import paramiko;print(paramiko.__version__)" 2>$null
        if ($LASTEXITCODE -eq 0 -and $probe) { return $v }
    }
    $py = $null
    if (-not $v) {
        $py = Find-Python
        if (-not $py) {
            Bad '这台机器没有可用的 Python，offline\python 也没了。把整个文件夹（含 offline\）复制过来即可'
            return $null
        }
        Say "  建独立环境 _work\venv ..." 'DarkGray'
        & $py.Exe @($py.Pre) -m venv $DirVenv 2>&1 | Out-Null
        $v = Get-VenvPython
        if (-not $v) { Bad 'venv 建不起来'; return $null }
    }

    # 2) 先离线装：offline\wheels 里的轮子，一个字节都不上外网
    if (Test-Path -LiteralPath $DirWheels) {
        Say '  用 offline\wheels 离线装 paramiko ...' 'DarkGray'
        & $v -m pip install --disable-pip-version-check --no-input --quiet --no-index --find-links $DirWheels 'paramiko>=3.4,<4' 2>&1 | Out-Null
        $probe = & $v -c "import paramiko;print(paramiko.__version__)" 2>$null
        if ($LASTEXITCODE -eq 0 -and $probe) { Ok "paramiko $probe（离线轮子）"; return $v }
    }
    if ($Offline) {
        Bad '离线模式：offline\wheels 里没有能装的 paramiko。把整个文件夹（含 offline\）复制过来即可'
        return $null
    }

    # 3) 实在没有再上网（第一次在这台机器上跑才会走到这里）
    Say '  装 paramiko（第一次几十秒，别关窗口）...' 'DarkGray'
    foreach ($idx in @('https://pypi.tuna.tsinghua.edu.cn/simple', 'https://mirrors.aliyun.com/pypi/simple', '')) {
        $args0 = @('-m', 'pip', 'install', '--disable-pip-version-check', '--no-input', '--quiet', '--retries', '3',
                   'paramiko>=3.4,<4')
        if ($idx) { $args0 += @('-i', $idx) }
        & $v @args0 2>&1 | Out-Null
        $probe = & $v -c "import paramiko;print(paramiko.__version__)" 2>$null
        if ($LASTEXITCODE -eq 0 -and $probe) { Ok "paramiko $probe"; return $v }
    }
    Bad 'paramiko 装不上。可以先手动：_work\venv\Scripts\pip install "paramiko>=3.4,<4"'
    return $null
}

# ---------------------------------------------------------------- 包
function Get-Tag {
    try {
        $r = Invoke-WebRequest -Uri 'https://github.com/JayJay3071/nbt-android-auto/releases.atom' -UseBasicParsing -TimeoutSec 30
        $t = "$($r.Content)"
        if ($t -match 'tag:github\.com,2008:Repository/[0-9]+/([^<]+)') { return $Matches[1].Trim() }
    } catch { }
    return ''
}

function Test-ZipUsable {
    param([string]$Path)
    # 只判断「能当 zip 打开且里面有安装器」：半截文件/HTML 错误页都会在这里被挡掉
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $z = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try {
            $names = @($z.Entries | ForEach-Object { $_.FullName })
            return [bool]($names | Where-Object { $_ -match '(^|/)nbt_aa_installer\.py$' })
        } finally { $z.Dispose() }
    } catch { return $false }
}

function Get-Package {
    if ($PackageZip) {
        if (-not (Test-Path -LiteralPath $PackageZip)) { Bad "指定的 zip 不存在：$PackageZip"; return $false }
        $full = (Resolve-Path -LiteralPath $PackageZip).Path
        if (-not (Test-ZipUsable -Path $full)) { Bad "指定的 zip 打不开或不是安装包：$PackageZip"; return $false }
        Warn '  你自己指定的包：只验结构 + payload 内每文件 SHA-256，不跟官方 SHA256SUMS 比（来源你自己负责）'
        # 显式指定的包一律重新解，别用同名旧解包目录顶替（否则你换了个包也照样装老的）
        return (Expand-Zip -Path $full -Force)
    }
    $cacheDirs = @($DirOffline, $DirZip, $Root)
    foreach ($d in $cacheDirs) {
        $zips = @(Get-ChildItem -Path $d -Filter '*NBT-AndroidAuto*.zip' -ErrorAction SilentlyContinue |
                  Sort-Object LastWriteTime -Descending)
        foreach ($cached in $zips) {
            if (Test-ZipUsable -Path $cached.FullName) {
                Say "  用本地包：$($cached.Name)" 'DarkGray'
                return (Expand-Zip -Path $cached.FullName)
            }
            Warn "本地这个 zip 打不开（可能没下完）：$($cached.Name)"
            if ($cached.DirectoryName -eq (Resolve-Path -LiteralPath $Root).Path) {
                # 主目录里可能是你自己下的文件：不删，改名留个证据
                $bad = $cached.FullName + '.bad'
                try { Move-Item -LiteralPath $cached.FullName -Destination $bad -Force; Warn "  已改名成 $($cached.Name).bad，你自己确认要不要删" } catch { }
            } elseif ($cached.DirectoryName -ne (Resolve-Path -LiteralPath $DirOffline).Path) {
                Remove-Item -LiteralPath $cached.FullName -Force -ErrorAction SilentlyContinue
            }
        }
    }

    if ($Offline) {
        Bad '离线模式：offline\ 里没有可用的安装包（缺 zip，或者那个 zip 打不开）。放一个 NBT-AndroidAuto-Python-*.zip 进去再试'
        return $false
    }

    $tag = Get-Tag
    if (-not $tag) {
        Bad '没网也本地没包。手动下载 NBT-AndroidAuto-Python-*.zip 放到本目录，再跑一次。'
        return $false
    }
    $ver = $tag -replace '^v', ''
    $zipName = "NBT-AndroidAuto-Python-$ver.zip"
    $url = "https://github.com/JayJay3071/nbt-android-auto/releases/download/$tag/$zipName"
    $dest = Join-Path $DirZip $zipName
    Say "  下载 $tag 安装包 ..." 'DarkGray'
    $done = $false
    for ($i = 1; $i -le 3 -and -not $done; $i++) {
        try {
            Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -TimeoutSec 90
            $done = (Test-Path -LiteralPath $dest) -and ((Get-Item -LiteralPath $dest).Length -gt 0)
        } catch {
            if ($i -eq 3) { Bad "下载失败：$($_.Exception.Message)" }
            Start-Sleep -Seconds 2
        }
    }
    if (-not $done) {
        Bad '下载失败。手动下 NBT-AndroidAuto-Python-*.zip 放本目录也行。'
        return $false
    }
    if (-not (Test-ZipUsable -Path $dest)) {
        Bad '下回来的不是有效 zip（可能被网关页/半截文件顶替），已删除，重跑一次'
        Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
        return $false
    }
    # 官方 SHA256SUMS 能取到就核一遍；取不到只是没校验，不影响继续
    try {
        $s = Invoke-WebRequest -Uri "https://github.com/JayJay3071/nbt-android-auto/releases/download/$tag/SHA256SUMS.txt" -UseBasicParsing -TimeoutSec 20
        $line = @("$($s.Content)" -split "`n" | Where-Object { $_ -match [regex]::Escape($zipName) })
        if ($line.Count -gt 0 -and $line[0] -match '^([0-9a-fA-F]{64})') {
            $want = $Matches[1].ToUpper()
            $got = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
            if ($got -ne $want) {
                Bad "SHA-256 不匹配（官方 $($want.Substring(0,16))… / 本地 $($got.Substring(0,16))…），已删除"
                Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
                return $false
            }
            Ok "SHA-256 与官方 SHA256SUMS 一致"
        } else { Say '  官方 SHA256SUMS 里没这条记录，跳过哈希核对' 'DarkGray' }
    } catch { Say '  取不到 SHA256SUMS（网络），跳过哈希核对' 'DarkGray' }
    Ok "已下载 $zipName"
    return (Expand-Zip -Path $dest)
}

# 车机界面语言：官方只带 de/en/es/fr/it/pt/ru，没有中文，所以车机上全是英文/德文。
# 刷之前把文本包换成中文（同时改 manifest 的 size/sha256，否则上游会判“包损坏”）。
function Set-ChineseUi {
    $py = Get-ActivePython
    $script = Join-Path $Root 'assets\nbt_aa_zh.py'
    if (-not $py -or -not (Test-Path -LiteralPath $script)) {
        Warn '  界面语言没处理（缺 Python 或 assets\nbt_aa_zh.py）'
        return
    }
    if ($EnglishUi) {
        $srcZip = $PackageZip
        if (-not $srcZip) {
            foreach ($d in @($DirOffline, $DirZip, $Root)) {
                $z = @(Get-ChildItem -Path $d -Filter '*NBT-AndroidAuto*.zip' -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1)
                if ($z.Count -gt 0) { $srcZip = $z[0].FullName; break }
            }
        }
        & $py $script --restore $PkgDir $srcZip 2>&1 | Out-Null
        Say '  车机界面：官方原版文字（-EnglishUi）' 'DarkGray'
        return
    }
    $out = @(& $py $script --apply $PkgDir 2>&1)
    if ($LASTEXITCODE -eq 0) {
        Ok '车机界面：中文（状态文字 + 菜单/按钮标签都换了，manifest 已同步）'
    } else {
        Warn "  中文界面没打上（脚本返回 $LASTEXITCODE），继续刷，车机界面会是英文"
        foreach ($line in $out) { Say ("  " + $line) 'DarkGray' }
    }
}

function Get-PackageZh {
    if (-not (Get-Package)) { return $false }
    Set-ChineseUi
    return $true
}

function Expand-Zip {
    param([string]$Path, [switch]$Force)
    $ver = if ($Path -match 'NBT-AndroidAuto-Python-([0-9\.]+)\.zip$') { $Matches[1] } else { 'local' }
    $target = Join-Path $DirPkg $ver
    $stamp = Join-Path $target '.ok'
    # 缓存戳带上 zip 的哈希：同一个版本号但包内容换了（改过 .so / 补丁），必须重新解包，
    # 否则会拿旧缓存刷车（2026-11-28 踩过：换了 a2i_usb.so 却刷进旧包）
    $zipHash = try { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() } catch { '' }
    $stampOk = $false
    if (Test-Path -LiteralPath $stamp) {
        $old = (Get-Content -LiteralPath $stamp -Raw -ErrorAction SilentlyContinue)
        if ($old) { $stampOk = ($old.Trim() -eq "$ver|$zipHash") }
    }
    if ($Force -or (-not $stampOk) -or (-not (Test-Path -LiteralPath (Join-Path $target 'nbt_aa_installer.py')))) {
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip = $null
        try {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
            $entries = @($zip.Entries | Where-Object { $_.Name -ne '' })
            $tops = @($entries | ForEach-Object { ($_.FullName -split '/')[0] } | Sort-Object -Unique)
            $strip = ($tops.Count -eq 1 -and ($entries | Where-Object { $_.FullName -match '/' }))
            $skipped = 0
            foreach ($e in $entries) {
                $rel = if ($strip) { $e.FullName -replace '^[^/]+/', '' } else { $e.FullName }
                if (-not $rel) { continue }
                # zip 里带 .. 或绝对路径可以写到包目录外面，直接跳过
                if (($rel -match '^[\\/]') -or ($rel -match '(^|[\\/])\.\.([\\/]|$)') -or ($rel -match '^[A-Za-z]:')) { $skipped++; continue }
                $dst = Join-Path $target ($rel -replace '/', '\')
                $dir = Split-Path -Parent $dst
                if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dst, $true)
            }
            if ($skipped -gt 0) { Warn "包里 $skipped 个条目路径不正常（.. 或绝对路径），已跳过" }
        } catch {
            Bad ("解包失败：" + $_.Exception.Message)
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
            return $false
        } finally {
            if ($zip) { try { $zip.Dispose() } catch { } }
        }
        if (-not (Test-Path -LiteralPath (Join-Path $target 'nbt_aa_installer.py'))) {
            Bad '解包后没有 nbt_aa_installer.py，包结构不对'
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
            return $false
        }
        Set-Content -LiteralPath $stamp -Value "$ver|$zipHash" -Encoding ASCII
    }
    $PkgDir = $target
    Set-Variable -Name PkgDir -Value $target -Scope Script
    Ok "包就绪：$ver"
    return $true
}

# ---------------------------------------------------------------- 车机地址
function Test-Port {
    param([string]$Target, [int]$P, [int]$Ms = 2000, [string]$Local = '')
    # -Local：强制从插网线那块网卡的源 IP 发出去，避免 VPN/虚拟网卡抢 169.254 路由导致假“拒绝/超时”
    $s = $null
    try {
        $s = New-Object System.Net.Sockets.Socket([System.Net.Sockets.AddressFamily]::InterNetwork,
            [System.Net.Sockets.SocketType]::Stream, [System.Net.Sockets.ProtocolType]::Tcp)
        if ($Local) { $s.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Local), 0))) }
        $iar = $s.BeginConnect($Target, $P, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($Ms, $false)) { return $false }
        $s.EndConnect($iar)
        return $true
    } catch { return $false } finally { try { if ($s) { $s.Close() } } catch {} }
}

function Get-WiredState {
    # 返回：插着 ENET 那块网卡的状态摘要；link=Down 时说明线/车机没连上，不必去扫 65534 个地址
    # Fakes：VPN/虚拟/蓝牙这类网卡也在 169.254 网段时会抢路由，让 ping 假通，必须单独点出来
    $r = [pscustomobject]@{ Link = 'Unknown'; Name = ''; Ip = ''; Fakes = @() }
    try {
        $all = @(Get-NetAdapter -ErrorAction SilentlyContinue)
        $nics = @($all | Where-Object {
            $_.InterfaceDescription -notmatch 'Wi-Fi|Wireless|802\.11|Bluetooth|VPN|Virtual|Loopback|Hyper-V'
        })
        $fakes = @()
        foreach ($a in @($all | Where-Object { $_.InterfaceDescription -match 'Bluetooth|VPN|Virtual|Loopback|Hyper-V|TAP|WAN Miniport' })) {
            foreach ($ip in @(Get-NetIPAddress -InterfaceIndex $a.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { $_.IPAddress -like '169.254.*' })) {
                $fakes += [pscustomobject]@{ Name = $a.Name; Desc = $a.InterfaceDescription; Ip = $ip.IPAddress; Up = ($a.Status -eq 'Up') }
            }
        }
        $r.Fakes = $fakes
        $up = @($nics | Where-Object { $_.Status -eq 'Up' })
        $pick = $null
        foreach ($n in $up) {
            $ip = @(Get-NetIPAddress -InterfaceIndex $n.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -like '169.254.*' })
            if ($ip) { $pick = $n; $r.Ip = $ip[0].IPAddress; break }
        }
        if (-not $pick -and $up) { $pick = $up[0] }
        if ($pick) {
            $r.Link = 'Up'; $r.Name = $pick.Name
            if (-not $r.Ip) { $r.Link = 'NoIp' }
        } else {
            $r.Link = 'Down'
            if ($nics) { $r.Name = ($nics | ForEach-Object { $_.Name }) -join '/' }
        }
    } catch { }
    return $r
}

function Show-FakeWarn {
    param($St)
    foreach ($f in @($St.Fakes)) {
        if ($f.Up) {
            Warn "  注意：$($f.Name)（$($f.Desc)）也占着 169.254 网段（$($f.Ip)），它会抢路由，让 ping 假通"
            Say '        判定只看网线那块网卡的链路灯，不看 ping；要彻底干净就把这张虚拟网卡禁用' 'DarkGray'
        }
    }
}

function Find-CarHost {
    # 默认地址不通时，只看「插着网线那块网卡」的同网段邻居里，哪台开了 22（车机是 dropbear）
    $self = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.IPAddress })
    $wired = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.IPAddress -notlike '169.254.*') { return }
        $a = Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue
        if (-not $a -or $a.Status -ne 'Up') { return }
        if ($a.InterfaceDescription -match 'Wi-Fi|Wireless|802\.11|Bluetooth|VPN|Virtual|Loopback|Hyper-V') { return }
        $_.IPAddress
    })
    if (-not $wired) { $wired = @($self | Where-Object { $_ -like '169.254.*' }) }

    $cands = @()
    try {
        $arp = & "$env:SystemRoot\System32\arp.exe" -a 2>&1 | Out-String
        $cur = ''
        foreach ($ln in ($arp -split "`n")) {
            if ($ln -match '(?:Interface|接口)\s*:\s*(\d+\.\d+\.\d+\.\d+)') { $cur = $Matches[1]; continue }
            if (($wired -contains $cur) -and ($ln -match '\s(169\.254\.\d+\.\d+)\s')) { $cands += $Matches[1] }
        }
    } catch { }
    $cands = @($cands | Where-Object { $self -notcontains $_ -and $_ -ne '169.254.255.255' } | Sort-Object -Unique)
    foreach ($h in $cands) {
        if (Test-Port -Target $h -P $Port -Ms 1500) {
            Say "  网线那头发现一台开了 22 端口的设备：$h" 'Yellow'
            return $h
        }
    }
    return ''
}

# ---------------------------------------------------------------- 驱动
function Invoke-Driver {
    param([string]$DriverAction, [string[]]$Extra = @(), [string]$Pwd = '')
    if (-not (Test-Path -LiteralPath $Driver)) { Bad "缺文件：$Driver"; return 1 }
    $venvPy = Get-ActivePython
    if (-not $venvPy) { Bad 'Python 环境没准备好'; return 1 }
    $argv = @('-X', 'utf8', $Driver, '--pkg', $PkgDir, '--action', $DriverAction, '--host', $Ip, '--port', "$Port", '--user', $User)
    if ($Extra) { $argv += $Extra }
    $env:PYTHONUTF8 = '1'; $env:PYTHONUNBUFFERED = '1'
    if ($Pwd) { $Pwd | & $venvPy @argv 2>&1 | ForEach-Object { Say ("  " + $_) 'DarkGray' } }
    else { & $venvPy @argv 2>&1 | ForEach-Object { Say ("  " + $_) 'DarkGray' } }
    $rc = $LASTEXITCODE
    if ($null -eq $rc) { return 1 }
    return [int]$rc
}

function Invoke-A2iPost {
    # 上游包本身不含音频层收尾：安装完必须关掉 iap.off（否则 AA 音频走蓝牙 iPod），
    # 再清残留播放器、重启、读日志。全部由 assets\a2i_post.py 干，这里只管调它和转述结果。
    param([string]$Pwd)
    $post = Join-Path $Root 'assets\a2i_post.py'
    if (-not (Test-Path -LiteralPath $post)) { Warn '  没找到 assets\a2i_post.py，跳过音频层收尾'; return 0 }
    $py = Get-ActivePython
    if (-not $py) { Warn '  Python 环境不可用，跳过音频层收尾'; return 1 }
    Step '音频层：CarPlay 直入功放（A2I）'
    $argv = @('-X', 'utf8', $post, '--ip', $Ip, '--port', "$Port", '--password', $Pwd)
    if ($Ip -like '169.254.*') {
        # 把“插网线那块网卡”的地址给它：只认这一段 ARP，免得拿到 VPN 假网关的 MAC 当车机编号
        $wsA = Get-WiredState
        if ($wsA.Ip) { $argv += @('--arp-iface', $wsA.Ip) }
    }
    $out = @(& $py @argv 2>&1)
    foreach ($line in $out) { Say ("  " + $line) 'DarkGray' }
    $rc = $LASTEXITCODE
    if ($null -eq $rc) { $rc = 1 }
    if ([int]$rc -ne 0) {
        Warn '  音频层没完全起来：先拔插手机再跑一次；仍不行长按 iDrive 电源键 30 秒重来'
        return [int]$rc
    }
    Ok '音频层 OK：CarPlay 音频走 USB 直入功放，不走蓝牙'
    return 0
}

function Fail-Hint {
    param([int]$Code)
    switch ($Code) {
        2 { Warn '密码不对。用户固定 root，密码照 supramkv 那篇 SSH 指南。' }
        3 {
            Warn '连不上车机。按顺序查：'
            Say  '      1. ENET 线插在车机 OBD/ENET 口' 'DarkGray'
            Say  '      2. 点火开关 ON（不用着车）' 'DarkGray'
            Say  '      3. 笔记本这块网卡是 169.254.x.x/16（插上自动就是）' 'DarkGray'
            Say  '      4. 车机 SSH 已解锁（未解锁先打 FeatureInstaller 补丁）' 'DarkGray'
        }
        4 { Warn '这不是原厂 NBT（QNX）。NBT Evo / CIC 不支持。' }
        5 { Warn '本地包坏了。删掉 _work\package 和 _work\download 重跑。' }
        default { Warn "出错，日志：$LogFile" }
    }
}

function Ask {
    param([string]$Prompt, [string]$Default = '')
    if ([Console]::IsInputRedirected) { return $Default }
    $a = Read-Host $Prompt
    if ([string]::IsNullOrWhiteSpace($a)) { return $Default }
    return $a.Trim()
}

function Get-Password {
    if ($Password) { return $Password }
    if ($env:NBT_AA_PASSWORD) { return $env:NBT_AA_PASSWORD }
    if ([Console]::IsInputRedirected) { return '' }   # 管道/自动化下不弹交互，免得挂住
    Say ''
    Say '  请输入车机 root 密码（输入不回显、不保存；输错可以重输）' 'Yellow'
    $sec = Read-Host -Prompt '  > ' -AsSecureString
    if (-not $sec -or $sec.Length -eq 0) { return '' }
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringAuto($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Ask-Host {
    # 车机地址自己定：回车＝自动找；敲 IP＝连这个；敲 IP:端口＝走公网映射/隧道
    if ($IpFixed -or $Auto -or $Check) { return }
    if ([Console]::IsInputRedirected) { return }
    Say ''
    Say '  车机地址（不想填就回车）' 'Cyan'
    Say "    回车        ＝ 自动找（ENET 直连用这个，先试 $Ip）" 'DarkGray'
    Say '    169.254.79.184 ＝ 直接连这个地址' 'DarkGray'
    Say '    203.0.113.10:4022 ＝ 走公网映射/隧道时，IP 和端口一起写' 'DarkGray'
    for ($i = 0; $i -lt 5; $i++) {
        $a = Read-Host '  车机 IP'
        if ([string]::IsNullOrWhiteSpace($a)) { return }
        $a = $a.Trim()
        $h = $a; $p = 0
        if ($a -match '^(?<h>[^:\s]+)\s*[: ]\s*(?<p>\d{1,5})$') { $h = $Matches['h']; $p = [int]$Matches['p'] }
        $tmp = [System.Net.IPAddress]::Any
        if (-not (($h -match '^\d{1,3}(\.\d{1,3}){3}$') -and [System.Net.IPAddress]::TryParse($h, [ref]$tmp))) {
            Warn "  '$h' 不是合法 IP，重输一次（或直接回车＝自动找）"
            continue
        }
        if ($p -gt 65535) { Warn '  端口最多 65535，重输'; continue }
        $script:Ip = $h
        if ($p -gt 0) { $script:Port = $p }
        $script:IpFixed = $true
        $tail = ''
        if ($script:Port -ne 22) { $tail = ':' + $script:Port }
        Ok "这次连 $h$tail"
        return
    }
    Warn "  连着 5 次都不对，改成自动找 $Ip"
}

function Show-CarSteps {
    Say ''
    Say '==== 装完了，车里做这几下 ====' 'Cyan'
    Say '  1) iDrive：多媒体 → 安卓投屏 / CarPlay（就是原来那行 Android Auto）' 'White'
    Say '  2) 建议 OPTION → 关闭分屏，画面才是全屏 1280x480' 'White'
    Say '  3) 安卓：先插 USB，再连蓝牙（反了没声音）' 'White'
    Say '  4) iPhone：插上保持解锁，首次 2~3 分钟，出现「信任」点信任' 'White'
    Say '  5) iPhone 声音：插着线直接就有声（USB 直入功放），不用为放歌配蓝牙' 'White'
    Say '  6) 画面不对：车机页面上的 Decoder 按钮切硬解/软解，切换后重启 NBT' 'White'
    Say '  7) 车机这几页的文字已经是中文（菜单、按钮、提示都换了）' 'White'
    Say ''
    Say '  只支持有线；CarPlay 声音走 USB（蓝牙只用于电话）；一次冷启动只认一种手机。' 'DarkGray'
    Say '  画面不出：车机上 touch /var/opt/hmi/data/rw/NbtAndroidAutoRT/decoder.off 再重启（回退 800x480）。' 'DarkGray'
}

function Refuse {
    param([int]$Code, [string]$Why)
    Say ''
    Bad '自检没过：什么都没有写进车机。'
    Bad ("原因：" + $Why)
    Say ("  日志：" + $LogFile) 'DarkGray'
    Say '  把上面这条修好，再双击一次就行。' 'DarkGray'
    return $Code
}

function Invoke-Auto {
    Say ''
    Say '  傻瓜模式：先自检，全过才开始刷；有一项不过就停下，不动车机' 'Cyan'
    Say ''

    Step '1/5 本机准备（离线优先，不联网）'
    if (-not (Ensure-Venv)) { return (Refuse 7 '本机环境起不来（offline\python 和系统 Python 都不能用）') }
    if (-not (Get-PackageZh)) {
        $why = '安装包不可用（offline\ 里缺 zip，本地缓存也坏了）'
        if ($PackageZip) { $why = "你指定的安装包打不开或不是安装包：$PackageZip" }
        return (Refuse 6 $why)
    }

    Step '2/5 自检安装包'
    $code = Invoke-Driver -DriverAction 'selftest'
    if ($code -ne 0) { Fail-Hint $code; return (Refuse 6 '安装包里的文件不对（哈希没全过）') }
    Ok '安装包 OK：payload 每个文件都核过 SHA-256，上游安装器能加载'

    if ($Check) {
        Ok '本机自检全过（-Check 到此为止，没联车、没写车机）'
        Say '  下一步：插 ENET 线、点火 ON，双击 一键刷NBT.cmd；到时只会让你输一次 root 密码' 'DarkGray'
        return 0
    }

    $tag = $Ip; if ($Port -ne 22) { $tag = "$Ip`:$Port" }
    Step "3/5 找车机（$tag）"
    $remote = ($Ip -notlike '169.254.*')   # 公网映射/隧道：本机没插网线也正常，不能拿网卡链路拦它
    $ws = Get-WiredState
    $srcIp = ''
    if ($remote) {
        Say '  目标是远端地址（公网映射/隧道），不检查本机的 ENET 网线' 'DarkGray'
    } else {
        Show-FakeWarn $ws
        if ($ws.Link -eq 'Down') {
            Bad "  这台电脑的网线网卡没连上（$($ws.Name) 显示未连接）：ENET 线没插紧，或者车机关着"
            if (@($ws.Fakes | Where-Object { $_.Up })) {
                Bad "  别拿 ping 当证据：现在回你包的是 $((@($ws.Fakes | Where-Object { $_.Up })[0]).Name)，不是车机"
            }
            Say '  插紧车机 ENET 口那一头、钥匙打到 ON，网卡灯亮，再双击一次' 'Yellow'
            Say '  车机接在别的电脑上、走公网映射？那就敲 IP:端口 那种写法（例如 203.0.113.10:4022）' 'DarkGray'
            return (Refuse 3 "电脑这头网卡没连上（$($ws.Name) 未连接）：先看线，不是车机的问题")
        }
        $srcIp = $ws.Ip
    }
    $portOk = Test-Port -Target $Ip -P $Port -Ms 3000 -Local $srcIp
    if (-not $portOk) {
        # dropbear 忙/刚落连接时会短暂拒绝，给两次重试，别一次就判死
        foreach ($i in 1..2) { Start-Sleep -Milliseconds 1200; if (Test-Port -Target $Ip -P $Port -Ms 3000 -Local $srcIp) { $portOk = $true; break } }
    }
    if (-not $portOk -and $remote) {
        return (Refuse 3 "$tag 连不上：映射/隧道那头断了，或者车机不在线。先在中继机上确认插 ENET 的网卡是 Up、车机能通，再重试")
    }
    if (-not $portOk) {
        # 只在「网线那块网卡」上查邻居：ARP 里有车、才算车机活着，绝不用全局 ping（会被 VPN 骗）
        $neigh = @()
        try {
            $nics = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
                $_.Status -eq 'Up' -and $_.InterfaceDescription -notmatch 'Wi-Fi|Wireless|802\.11|Bluetooth|VPN|Virtual|Loopback|Hyper-V'
            })
            foreach ($n in $nics) {
                $neigh += @(Get-NetNeighbor -InterfaceIndex $n.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { $_.IPAddress -like '169.254.*' -and $_.LinkLayerAddress -and $_.State -ne 'Unreachable' })
            }
        } catch { }
        $mac = ''
        $hit = @($neigh | Where-Object { $_.IPAddress -eq $Ip }) | Select-Object -First 1
        if ($hit) { $mac = $hit.LinkLayerAddress }
        $alive = [bool]$hit
        if ($alive) {
            Bad "  $Ip 在网线这头有 ARP（$mac），但 22 端口连不上：车机在线，SSH 没起来或被上次会话占满"
            Say '  解决：长按音量键约 20 秒重启主机（或断电重启），等屏幕回来后再双击一次' 'Yellow'
            Say '  如果还是不行：车机里 SSH 开关要重新打开（工程模式/USB 以太网解锁）' 'DarkGray'
            return (Refuse 3 "车机在线（$mac）但 SSH 连不上：重启主机后重试，别去查网线和点火")
        }
        if ($IpFixed) {
            Fail-Hint 3
            return (Refuse 3 "你指定的 $Ip 连不上；上面 4 条逐条查（线 / 点火 ON / 网段 / SSH 解锁）")
        }
        Warn "  $Ip 的 22 端口不通，在插着网线那块网卡的同网段里找 ..."
        $found = Find-CarHost
        if (-not $found) {
            Fail-Hint 3
            return (Refuse 3 "没找到能连的车机；上面 4 条逐条查（线 / 点火 ON / 网段 169.254 / SSH 解锁）")
        }
        $Ip = $found
        Ok "改用 $Ip"
    } else {
        Ok "车机 $Ip 的 22 端口是通的"
    }

    Step '4/5 登录 + 只读体检（不改车机）'
    $code = 1
    $canPrompt = -not [Console]::IsInputRedirected
    for ($try = 1; $try -le 3; $try++) {
        $pwd = Get-Password
        if (-not $pwd) {
            Bad '  没输入密码（或输入被重定向），不刷'
            return (Refuse 9 '没有密码就不动车机；重新双击并输入 root 密码')
        }
        $env:NBT_AA_PASSWORD = $pwd
        try { $code = Invoke-Driver -DriverAction 'check' }
        finally { $env:NBT_AA_PASSWORD = $null }
        if ($code -eq 0) { break }
        if ($code -eq 2 -and $try -lt 3 -and $canPrompt) {
            Warn "  密码不对，再输一次（第 $try/3 次失败，最多 3 次）"
            $Password = ''          # 让下一轮重新问，而不是拿同一个错密码再撞三次
            continue
        }
        if ($code -eq 2) {
            if ($canPrompt) {
                Bad '  root 密码不对（试了 3 次）。没刷任何东西；密码确认后再双击'
            } else {
                Bad '  root 密码不对（-Password 给的那个）。没刷任何东西'
            }
            if (-not $IpFixed) { Say "  如果 $Ip 不是你车机（自动扫出来的），用 -Ip <车机IP> 指定真地址" 'DarkGray' }
            return 2
        }
        if ($code -eq 4) {
            Bad '  这台不是原厂 NBT（QNX），或缺少 Cinemo 组件 —— 不支持，已停止，没有写任何东西'
            if (-not $IpFixed) { Say "  如果真正车机在别的地址，用 -Ip <车机IP> 指定后再跑" 'DarkGray' }
            return 4
        }
        Fail-Hint $code
        return (Refuse $code '连上了但体检没过')
    }

    Step '5/5 开始刷'
    Say '  写入只在两个目录：NbtAndroidAutoRT / Plugins\NbtAndroidAuto（上游逻辑）' 'DarkGray'
    $extra = @(); if ($Gateway) { $extra = @('--gateway', $Gateway) }
    $env:NBT_AA_PASSWORD = $pwd
    try { $code = Invoke-Driver -DriverAction 'install' -Extra $extra }
    finally { $env:NBT_AA_PASSWORD = $null }
    if ($code -ne 0) {
        Warn '安装中断了：上游把插件 manifest 放在最后写，所以车机不会加载半成品'
        Warn '按上面的原因修好（密码/线/内存），再双击一次即可，重复写是安全的'
        Fail-Hint $code
        return $code
    }
    Ok '刷完了：上游每个文件都 .tmp → 回读 → 逐字节比对 → 改名'

    # 这一步只是打印状态。刚刷完 dropbear 常常一次连不上（会话还没腾出来），
    # 拿一次瞬时拒绝去报「登录失败：账号或密码不对」是误报，会把人吓一跳，所以重试 + 只提示。
    $st = 1
    $env:NBT_AA_PASSWORD = $pwd
    try {
        foreach ($i in 1..3) {
            $st = Invoke-Driver -DriverAction 'status'
            if ($st -eq 0) { break }
            Start-Sleep -Seconds 2
        }
    } finally { $env:NBT_AA_PASSWORD = $null }
    if ($st -ne 0) { Warn '  状态查询这一步没连上（刷进去的东西已经写好并校验过了，不影响使用）；想看状态就再跑一次 -Action status' }
    Invoke-A2iPost -Pwd $pwd | Out-Null

    if (-not $NoRestart) {
        Say ''
        Say '  5 秒后自动重启车机让菜单生效（按任意键跳过，之后自己长按 iDrive 电源键 30 秒）' 'Yellow'
        $skip = $false
        if ([Console]::IsInputRedirected) {
            Start-Sleep -Seconds 5
        } else {
            $t0 = Get-Date
            while (((Get-Date) - $t0).TotalSeconds -lt 5) {
                Start-Sleep -Milliseconds 100
                try { if ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true); $skip = $true; break } } catch { }
            }
        }
        if ($skip) {
            Say '  跳过重启：自己长按 iDrive 电源键 30 秒，或熄火锁车再上电' 'DarkGray'
        } else {
            $gw = @(); if ($Gateway) { $gw = @('--gateway', $Gateway) }
            $rc = Invoke-Driver -DriverAction 'reboot' -Extra $gw -Pwd $pwd
            if ($rc -eq 0) {
                Say '  等车机回来（最多 3 分钟）...' 'DarkGray'
                $end = (Get-Date).AddMinutes(3)
                $back = $false
                while ((Get-Date) -lt $end) {
                    Start-Sleep -Seconds 5
                    if (Test-Port -Target $Ip -P $Port -Ms 2000) { Ok '车机回来了'; $back = $true; break }
                    Write-Host '.' -NoNewline -ForegroundColor DarkGray
                }
                Write-Host ''
                if (-not $back) { Warn '3 分钟没等到 22 端口，屏幕可能还在启动；稍后自己长按电源键 30 秒也一样' }
            } else {
                Warn '自动重启没成：长按 iDrive 电源键 30 秒，效果一样'
            }
        }
    }

    Say ''
    Ok '全部完成'
    Show-CarSteps
    Say ("  日志：" + $LogFile) 'DarkGray'
    return 0
}

# ---------------------------------------------------------------- 主流程
function Invoke-Flash {
    Say ''
    Say '  NBT Android Auto —— 照上游作者的做法：IP + 密码，直接刷' 'Cyan'
    Say ''

    Step '准备环境'
    if (-not (Ensure-Venv)) { return 7 }
    if (-not (Get-PackageZh)) { return 6 }
    $code = Invoke-Driver -DriverAction 'selftest'
    if ($code -ne 0) { Fail-Hint $code; return 6 }
    Ok '上游安装器加载正常'

    if ($Check) {
        Ok '自检完成（-Check 到此为止，没联车）'
        Say '  下一步：插 ENET 线、点火 ON，直接跑 .\NBT-AA-Deploy.ps1，只问密码' 'DarkGray'
        return 0
    }

    Step '找车机'
    $tag = $Ip; if ($Port -ne 22) { $tag = "$Ip`:$Port" }
    Say "  地址 $tag" 'DarkGray'
    $remote = ($Ip -notlike '169.254.*')
    $srcIp = ''
    if ($remote) { Say '  远端地址（公网映射/隧道），不看本机网线' 'DarkGray' }
    else { $ws2 = Get-WiredState; Show-FakeWarn $ws2; if ($ws2.Link -ne 'Down') { $srcIp = $ws2.Ip } }
    if (-not (Test-Port -Target $Ip -P $Port -Local $srcIp)) {
        $found = Find-CarHost
        if ($found) {
            if ($Auto) { $Ip = $found; Ok "改用 $Ip" }
            else {
                $ans = Ask "  用这台 $found 吗？(y/N，或直接输入车机 IP)" ""
                if ($ans -match '^\d{1,3}(\.\d{1,3}){3}$') {
                    $tmp = [System.Net.IPAddress]::Any
                    if ([System.Net.IPAddress]::TryParse($ans, [ref]$tmp)) { $Ip = $ans }
                    else { Warn "  IP 写得不对，仍用 $Ip" }
                }
                elseif ($ans -match '^(y|Y)$') { $Ip = $found }
            }
        } else {
            Warn "  $Ip 的 22 端口现在不通，仍然直接试（上游也是这样：连不上就报错，不会拦着你）"
        }
    } else { Ok "$Ip 的 22 端口是通的" }

    $extra = @()
    if ($Gateway) { $extra = @('--gateway', $Gateway) }
    $code = 1
    $pwd = ''
    $canPrompt = -not [Console]::IsInputRedirected
    for ($try = 1; $try -le 3; $try++) {
        Step '密码'
        $pwd = Get-Password
        if (-not $pwd) { Warn '没给密码，结束'; return 9 }

        Step "写入车机 ($Ip)"
        $env:NBT_AA_PASSWORD = $pwd
        try { $code = Invoke-Driver -DriverAction 'install' -Extra $extra }
        finally { $env:NBT_AA_PASSWORD = $null }
        if ($code -eq 0) { break }
        if ($code -eq 2 -and $try -lt 3 -and $canPrompt) {
            Warn '密码不对，再来一次（最多 3 次）'
            $Password = ''
            continue
        }
        Fail-Hint $code
        return $code
    }
    if ($code -ne 0) { return $code }
    Ok '写入完成（上游已逐个回读比对）'

    Step '装完看一眼'
    $st = 1
    $env:NBT_AA_PASSWORD = $pwd
    try {
        foreach ($i in 1..3) {
            $st = Invoke-Driver -DriverAction 'status'
            if ($st -eq 0) { break }
            Start-Sleep -Seconds 2
        }
    } finally { $env:NBT_AA_PASSWORD = $null }
    if ($st -ne 0) { Warn '  状态查询这一步没连上（写入已完成并回读校验，不影响使用）' }
    Invoke-A2iPost -Pwd $pwd | Out-Null

    if (-not $NoRestart) {
        $doIt = $RestartNbt
        if (-not $RestartNbt) {
            $doIt = (Ask '  现在远程重启 NBT 让菜单出现？(Y/n)' 'Y') -notmatch '^(n|no)$'
        }
        if ($doIt) {
            Step '远程重启'
            Say '  给网关发 UDS 11 01（作者页面「Restart now」同一个请求），不是断电' 'DarkGray'
            $gw = @(); if ($Gateway) { $gw = @('--gateway', $Gateway) }
            $rc = Invoke-Driver -DriverAction 'reboot' -Extra $gw -Pwd $pwd
            if ($rc -eq 0) {
                Say '  等车机回来（最多 3 分钟）...' 'DarkGray'
                $end = (Get-Date).AddMinutes(3)
                $back = $false
                while ((Get-Date) -lt $end) {
                    Start-Sleep -Seconds 5
                    if (Test-Port -Target $Ip -P $Port -Ms 2000) { Ok '车机回来了'; $back = $true; break }
                    Write-Host '.' -NoNewline -ForegroundColor DarkGray
                }
                Write-Host ''
                if (-not $back) { Warn '3 分钟没等到 22 端口，屏幕可能还在启动；稍后 -Action status 再看' }
            } else { Warn '远程重启没成功：长按 iDrive 电源键 30 秒也一样' }
        } else {
            Say '  那就自己长按 iDrive 电源键 30 秒，或熄火锁车再上电' 'DarkGray'
        }
    }

    Show-CarSteps
    Say ''
    Ok "日志：$LogFile"
    return 0
}

function Prepare-Pkg {
    if (-not (Ensure-Venv)) { return $false }
    if (-not (Get-PackageZh)) { return $false }
    return $true
}

function Invoke-Status {
    if (-not (Prepare-Pkg)) { return 6 }
    $pwd = Get-Password; if (-not $pwd) { return 9 }
    return (Invoke-Driver -DriverAction 'status' -Pwd $pwd)
}
function Invoke-Perf {
    if (-not (Prepare-Pkg)) { return 6 }
    $pwd = Get-Password; if (-not $pwd) { return 9 }
    return (Invoke-Driver -DriverAction 'perf' -Pwd $pwd)
}
function Invoke-Find {
    $ws = Get-WiredState
    Show-FakeWarn $ws
    if ($ws.Link -eq 'Down') {
        Bad "  网线网卡没连上（$($ws.Name) 未连接）：先插紧 ENET 线 / 点火 ON，扫也没用"
        if (@($ws.Fakes | Where-Object { $_.Up })) {
            Bad "  ping 通不代表车机在：回你包的是 $((@($ws.Fakes | Where-Object { $_.Up })[0]).Name)"
        }
        return 3
    }
    if ($ws.Link -eq 'Up') {
        Say ("  网线网卡：$($ws.Name)  本机 $($ws.Ip)/16") 'DarkGray'
        if (Test-Port -Target $Ip -P $Port -Ms 2500 -Local $ws.Ip) { Ok "  默认地址 $Ip 的 $Port 端口通，就是它"; return 0 }
        $found = Find-CarHost
        if ($found) { Ok "  网线那头是 $found"; return 0 }
    }
    $py = Get-ActivePython
    $script = Join-Path $Root 'assets\nbt_aa_find.py'
    if (-not $py -or -not (Test-Path -LiteralPath $script)) {
        Bad ' 找不到 Python 或 assets\nbt_aa_find.py，跑不了扫描'
        return 7
    }
    Say ("  扫 $ScanCidr 的 $Port 端口，约 1 分钟（只连 TCP，不登录、不改任何东西）") 'DarkGray'
    $out = @(& $py $script $ScanCidr $Port 2>&1)
    foreach ($line in $out) { Say ("  " + $line) 'Gray' }
    return 0
}
function Invoke-Logs {
    if (-not (Prepare-Pkg)) { return 6 }
    $pwd = Get-Password; if (-not $pwd) { return 9 }
    $zip = Join-Path $DirLogs ('nbt-logs-{0}.zip' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $code = Invoke-Driver -DriverAction 'logs' -Extra @('--output', $zip) -Pwd $pwd
    if ($code -eq 0) { Ok "日志：$zip" }
    return $code
}
function Invoke-Uninstall {
    if (-not (Prepare-Pkg)) { return 6 }
    if (-not ((Ask '  卸载只删那两个目录，确认？(y/N)' 'N') -match '^(y|Y)$')) { Say '  已取消，车机没动' 'DarkGray'; return 0 }
    $pwd = Get-Password; if (-not $pwd) { return 9 }
    return (Invoke-Driver -DriverAction 'uninstall' -Pwd $pwd)
}
function Invoke-Reboot {
    if (-not (Prepare-Pkg)) { return 6 }
    $pwd = Get-Password; if (-not $pwd) { return 9 }
    $ex = @(); if ($Gateway) { $ex = @('--gateway', $Gateway) }
    return (Invoke-Driver -DriverAction 'reboot' -Extra $ex -Pwd $pwd)
}
function Invoke-Net {
    Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -notmatch 'Wi-Fi|Wireless|802\.11|Bluetooth|VPN|Virtual|Loopback' } |
        ForEach-Object {
            $n = $_.Name
            $a = (Get-NetIPAddress -InterfaceAlias $n -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                  ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ', '
            Say ("  $n | $($_.InterfaceDescription) | $a") 'Gray'
        }
    Say ''
    Say '  插着 ENET 线的那张网卡只要是 169.254.x.x/16 就行（插上一般自动就是）。' 'DarkGray'
    Say '  要手动设成 169.254.199.100/16，管理员命令行执行：' 'DarkGray'
    Say '    netsh interface ipv4 set address name="网卡名" static 169.254.199.100 255.255.0.0' 'DarkGray'
    return 0
}
function Invoke-Gui {
    if (-not (Ensure-Venv)) { return 7 }
    if (-not (Get-PackageZh)) { return 6 }
    $guiPy = Get-VenvPython
    if (-not $guiPy) {
        Warn '图形界面要用 tkinter，随包的离线 Python 没带 tkinter，开不了；用命令行就行（-Action status/logs/...），或装个 python.org 的完整版'
        return 1
    }
    Say '  打开上游作者原版图形界面（填 IP + 密码，点 Install）' 'Cyan'
    Push-Location $PkgDir
    try { & $guiPy (Join-Path $PkgDir 'nbt_aa_installer.py') }
    finally { Pop-Location }
    return 0
}
function Invoke-Credits {
    if (-not (Ensure-Venv)) { return 7 }
    if (-not (Get-PackageZh)) { return 6 }
    return (Invoke-Driver -DriverAction 'credits')
}

function Show-Help {
    Say 'NBT Android Auto 一键工具（照上游作者的用法）'
    Say ''
    Say '  .\NBT-AA-Deploy.ps1                 傻瓜模式（默认）：问一句车机地址（可回车＝自动），其余不问'
    Say '  .\NBT-AA-Deploy.ps1 -Offline        只用手里的东西，绝不联网'
    Say '  .\NBT-AA-Deploy.ps1 -Check          只准备环境+包，不联车（先验一遍用）'
    Say '  .\NBT-AA-Deploy.ps1 -Ip 169.254.79.184        直接指定车机地址，不再问'
    Say '  .\NBT-AA-Deploy.ps1 -Ip 203.0.113.10:4022    走公网映射/隧道：IP 和端口一起写'
    Say '  .\NBT-AA-Deploy.ps1 -Action flash   老的手动模式：问 IP、问密码'
    Say '  .\NBT-AA-Deploy.ps1 -Action status|perf|find|logs|uninstall|reboot|net|gui|credits|help'
    Say '     status 看装没装/开关；perf 查卡顿；find 扫网段找车机 IP（默认 169.254.0.0/16）'
    Say ''
    Say '  参数：-Port 22  -User root  -Password xxx  -Gateway <网关IP>  -PackageZip <本地zip>  -NoRestart  -Auto'
    Say '  语言：默认把车机界面换成中文（官方只有英/德/法/西/意/葡/俄）；要原版加 -EnglishUi'
    Say '  密码：运行时自己输 root 密码（不回显、不保存）；脚本里用 -Password 传'
    Say '  离线：offline\python（自带 paramiko）+ offline\wheels + offline\NBT-AndroidAuto-Python-*.zip'
}

# ---------------------------------------------------------------- 入口
Say ''
Say ("NBT Android Auto  " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$hasPy = Test-Path -LiteralPath $OfflinePy
$hasPkgOffline = @(Get-ChildItem -Path $DirOffline -Filter '*NBT-AndroidAuto*.zip' -ErrorAction SilentlyContinue).Count -gt 0
Say ("  离线资源：Python " + $(if ($hasPy) { '有' } else { '无' }) + "  /  安装包 " + $(if ($hasPkgOffline) { '有' } else { '无' }) + $(if ($Offline) { '  （-Offline：不联网）' } else { '' })) 'DarkGray'
try {
    switch ($Action) {
        'auto'      { Ask-Host; exit (Invoke-Auto) }
        'flash'     { Ask-Host; exit (Invoke-Flash) }
        'status'    { Ask-Host; exit (Invoke-Status) }
        'perf'      { Ask-Host; exit (Invoke-Perf) }
        'find'      { exit (Invoke-Find) }
        'logs'      { Ask-Host; exit (Invoke-Logs) }
        'uninstall' { Ask-Host; exit (Invoke-Uninstall) }
        'reboot'    { Ask-Host; exit (Invoke-Reboot) }
        'net'       { exit (Invoke-Net) }
        'gui'       { exit (Invoke-Gui) }
        'credits'   { exit (Invoke-Credits) }
        default     { Show-Help; exit 0 }
    }
} catch {
    Bad ("异常：" + $_.Exception.Message)
    Say ("  " + $_.ScriptStackTrace) 'DarkGray'
    exit 1
}
