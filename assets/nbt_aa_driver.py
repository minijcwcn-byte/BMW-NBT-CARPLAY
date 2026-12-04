#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""nbt_aa_driver - 极简驱动：把上游 nbt_aa_installer.py 当模块用，不复制不改写它的落盘逻辑。

上游负责：.tmp -> 回读 -> 逐字节比对 -> 改名、preflight 机型检查、网关广播探测。
这里只负责：把参数传进去、把日志吐出来、用退出码告诉 PowerShell 出了哪类错。

退出码：0 成功 / 2 密码错 / 3 连不上 / 4 不是原厂 NBT / 5 包坏了 / 1 其它
"""

import argparse
import ipaddress
import os
import re
import sys
from pathlib import Path

RT_DIR = '/var/opt/hmi/data/rw/NbtAndroidAutoRT'
PLUGIN_DIR = '/var/opt/hmi/data/rw/Plugins/NbtAndroidAuto'

OK, ERR, AUTH, NET, UNIT, PAYLOAD = 0, 1, 2, 3, 4, 5

# 上游安装器的提示全是英文/德文（它本来给德国人用）。这里把英文那列换成中文，
# tr() 的调用点会自动用上；install() 里直接拼的英文行由下面的 RULES 翻。
ZH_T = {
    'host': '车机 IP 地址',
    'port': '端口',
    'user': '用户名',
    'password': '密码',
    'install': '安装 / 更新',
    'uninstall': '卸载',
    'logs': '保存诊断日志',
    'credits': '版权 / 许可',
    'intro': '用网线（ENET）把笔记本接到车上，点火 ON，填 IP 和 root 密码。',
    'confirm_uninstall': '确定要从 NBT 上删掉 Android Auto？',
    'done_install': '写完了。现在重启 iDrive，然后多媒体 → Android Auto / CarPlay。',
    'done_uninstall': '已卸载。下次重启 iDrive 后菜单项消失。',
    'busy': '请稍等…',
    'sound_hint': '声音：CarPlay/AirPlay 音频经 USB 直接进功放，不经过蓝牙。iPhone 插数据线、点“信任”就有声；蓝牙只留给电话。',
    'carplay_hint': 'CarPlay：iPhone 插 USB 并点“信任”，画面和声音都走数据线，不用配对蓝牙放歌。首次连接要等 2~3 分钟。',
    'decoder_hint': '画面：1280 宽走车上硬件解码。切软件：页面上的“Decoder”按钮，重启 NBT 后生效。',
    'gateway_found': '找到并保存了车上网关（用于“重启 NBT”）：%s',
    'gateway_missing': '没找到车上网关：“重启 NBT”要填了它的 IP 才能用。把网关地址填到上面“Gateway”栏再装一次。',
    'gateway': '网关（用于“重启 NBT”）',
    'gateway_search': '搜索',
    'gateway_searching': '正在找车上网关…',
    'gateway_search_found': '找到网关：%s',
    'gateway_search_none': '没找到网关。线插好了吗？点火 ON？也可以手动填地址。',
    'gateway_bad': '网关地址不是 IPv4：%s',
    'gateway_stored': '已保存网关（用于“重启 NBT”）：%s',
    'no_paramiko': '缺 Python 包 paramiko：pip install paramiko',
    'error': '错误',
}

_CHECK_NAMES = {
    'HMI data directory /var/opt/hmi/data/rw': 'HMI 数据目录',
    'Cinemo NmeCmdLine (video decoder)': 'Cinemo 播放器（NmeCmdLine）',
    'Cinemo configuration': 'Cinemo 配置',
    'DSI library (iDrive controller)': 'DSI 库（iDrive 旋钮）',
    'DisplayManager': '显示管理（DisplayManager）',
}

RULES = [
    (r'^Package (\S+), (\d+) files$', r'安装包 \1，共 \2 个文件'),
    (r'^  write (\S+)\s+(\d+) bytes$', r'  写入 \1（\2 字节）'),
    (r'^System: (.*)$', r'系统：\1'),
    (r'^  ok      (.*)$', r'  ok      \1'),
    (r'^  MISSING (.*)$', r'  缺失    \1'),
    (r'^  warning (.*)$', r'  注意    \1'),
    (r'^SSH (\S+)  host key (\S+) (\S+)$', r'SSH 已连上 \1，主机密钥 \2 \3'),
    (r'^  stopping the Android Auto service$', '  正在停止 Android Auto 服务'),
    (r'^  NOT removed (.*)$', r'  没删掉 \1'),
    (r'^  removed (.*)$', r'  已删除 \1'),
    (r'^(\d+) files saved: (.*)$', r'已保存 \1 个文件：\2'),
    (r'^Login failed: wrong user or password\.$', '登录失败：账号或密码不对'),
    (r'^No connection to (\S+) \((.*)\)\. Cable, IP address and ignition\?$',
     r'连不上 \1（\2）。查网线 / IP / 点火'),
    (r'^This is not a QNX head unit \(uname: (.*)\)\.$', r'这不是原装 NBT（QNX）：uname=\1'),
    (r'^Unsupported head unit: (.*) not found\. Only the original NBT is supported\.$',
     r'不支持的机型：找不到 \1。只支持原装 NBT'),
    (r'^The HMI data directory is read-only\.$', '车机 HMI 目录是只读的'),
    (r'^HMI data directory not found\.$', '没找到车机 HMI 数据目录'),
    (r'^Payload missing: (.*)$', r'安装包缺文件：\1'),
    (r'^Payload damaged: (.*)$', r'安装包损坏（哈希不对）：\1'),
    (r'^Read-back mismatch: (.*)$', r'回读不一致（车机上的字节和包里的不一样）：\1'),
    (r'^Timeout: (.*)$', r'车机命令超时：\1'),
    (r'^Command failed \((\d+)\): (.*)$', r'车机命令失败（\1）：\2'),
    (r'^Could not remove (.*)$', r'删不掉 \1'),
    (r'^The NBT only offers ssh-rsa host keys.*$', '车机的 SSH 只支持 ssh-rsa 主机密钥，paramiko 版本太新不支持'),
    (r'^SSH error: (.*)$', r'SSH 出错：\1'),
]


def zh_line(text):
    """把上游打印的英文行换成中文；认不出的原样返回。"""
    s = str(text)
    lead = ''
    m = re.match(r'^(?:ERROR|WARNING|WARN|INFO)\s+', s)
    if m:
        lead = {'ERROR': '错误：', 'WARNING': '注意：', 'WARN': '注意：', 'INFO': ''}[m.group(0).split()[0]]
        s = s[m.end():]
    for name, cn in _CHECK_NAMES.items():
        if s.endswith(name):
            return lead + s[:-len(name)] + cn
    flags = re.MULTILINE | (re.DOTALL if '\n' in s else 0)
    for pattern, repl in RULES:
        if re.match(pattern, s, flags):
            return lead + re.sub(pattern, repl, s, count=1, flags=flags)
    return lead + s


_LS_LINE = re.compile(r'^[-d][rwx-]{9}\s')
_ls_count = 0


def emit(text=''):
    """所有输出都过一遍中文翻译；上游那串 ls -l 文件清单压成一行，别糊客户一屏。"""
    global _ls_count
    s = zh_line(text)
    lines = s.splitlines()
    if lines and _LS_LINE.match(lines[0]):
        _ls_count += sum(1 for ln in lines if _LS_LINE.match(ln))
        return
    if _ls_count:
        print('车机文件清单：%d 个（要细节用 -Action status）' % _ls_count, flush=True)
        _ls_count = 0
    print(s, flush=True)


def read_password():
    pwd = os.environ.get('NBT_AA_PASSWORD')
    if pwd:
        return pwd
    try:
        if not sys.stdin.isatty():
            line = sys.stdin.readline()
            # 不是终端又没有内容：不要落进 getpass，否则在管道里会一直等
            return line.rstrip('\r\n') if line else ''
    except Exception:
        return ''
    import getpass
    return getpass.getpass('root password: ')


def classify(text):
    low = text.lower()
    if 'login failed' in low or 'authentication' in low:
        return AUTH
    if 'no connection to' in low or 'timed out' in low or 'timeout' in low or 'ssh error' in low:
        return NET
    if 'not a qnx' in low or 'unsupported head unit' in low:
        return UNIT
    if 'payload' in low or 'read-back mismatch' in low or 'missing' in low:
        return PAYLOAD
    return ERR


def do_check(inst, nbt):
    """只读体检：不建目录、不写文件。任何一项不过就不该往下刷。"""
    code, out, _ = nbt.run('uname -s; uname -m; uname -r', check=False)
    if code != 0:
        emit('ERROR 连上了但读不到系统信息（命令返回 %d），当连接问题处理' % code)
        return NET
    info = out.decode('utf-8', 'replace').split()
    emit('系统        %s' % (' '.join(info) or '?'))
    if not info or info[0] != 'QNX':
        emit('ERROR 这不是原厂 NBT（uname 不是 QNX）：%s' % (' '.join(info) or '空'))
        return UNIT
    checks = [
        ("test -d '/var/opt/hmi/data/rw'", 'HMI 数据目录 /var/opt/hmi/data/rw'),
        ("test -x '/opt/mm/bin/NmeCmdLine'", 'Cinemo 播放器 NmeCmdLine'),
        ("test -f '/opt/mm/lib/cinemo/cinemo_classes.xml'", 'Cinemo 配置'),
    ]
    missing = []
    for cmd, name in checks:
        ok = nbt.run(cmd, check=False)[0] == 0
        emit('  %s %s' % ('ok     ' if ok else '缺     ', name))
        if not ok:
            missing.append(name)
    if missing:
        emit('ERROR 缺关键组件，不支持：%s' % '、'.join(missing))
        return UNIT
    code, out, _ = nbt.run("cat '%s/VERSION'" % RT_DIR, check=False)
    ver = out.decode('utf-8', 'replace').strip() if code == 0 else ''
    emit('已装版本    %s' % (ver or '未安装（这是首次装）'))
    if nbt.run('test -d /opt/hmi/ID5/data/ro/Plugins/NbtAad -o -d /var/opt/hmi/data/rw/Plugins/NbtAad',
               check=False)[0] == 0:
        emit('WARN 车机上还有另一套 NbtAad，两者别同时用')
    emit('体检通过：可以刷')
    return OK


def do_status(inst, nbt):
    code, out, _ = nbt.run("cat '%s/VERSION'" % RT_DIR, check=False)
    ver = out.decode('utf-8', 'replace').strip() if code == 0 else ''
    code, out, _ = nbt.run("uname -s", check=False)
    sysname = out.decode('utf-8', 'replace').strip()
    emit('系统        %s' % (sysname or '?'))
    emit('已装版本    %s' % (ver or '未安装'))
    if ver:
        code, out, _ = nbt.run("ls -l '%s' '%s'" % (RT_DIR, PLUGIN_DIR), check=False)
        if code == 0:
            files = [ln for ln in out.decode('utf-8', 'replace').splitlines()
                     if ln[:1] in ('-', 'd') and 'total' not in ln]
            emit('文件数      %d' % len(files))
        for flag, note in (('decoder.hw', '硬件解码'), ('decoder.off', '已强制软解'),
                           ('iap.off', '声音通道关闭'), ('disabled', '包被禁用')):
            if nbt.run("test -f '%s/%s'" % (RT_DIR, flag), check=False)[0] == 0:
                emit('开关        %s（%s）' % (flag, note))
        code, out, _ = nbt.run("cat '%s/gateway'" % RT_DIR, check=False)
        if code == 0:
            emit('网关        %s' % out.decode('utf-8', 'replace').strip())
    return OK


def first_ip(text):
    """第一行有效的 IPv4（网关地址）；不是合法 IPv4 就返回 ''。"""
    for line in (text or '').splitlines():
        line = line.strip()
        if line:
            try:
                return str(ipaddress.IPv4Address(line))
            except ValueError:
                return ''
    return ''


def do_reboot(inst, nbt, gateway, host):
    gw = (gateway or '').strip()
    if gw:
        # 命令行给的地址必须先是合法 IPv4：它会被拼进远端 shell 命令
        gw = first_ip(gw)
        if not gw:
            emit('ERROR -Gateway 不是 IPv4 地址，拒绝执行')
            return ERR
    if not gw:
        code, out, _ = nbt.run("cat '%s/gateway'" % RT_DIR, check=False)
        gw = first_ip(out.decode('utf-8', 'replace')) if code == 0 else ''
    if not gw:
        emit('网关未知，从笔记本这边发 HSFZ 广播问一下 ...')
        gw = first_ip(inst.find_gateway(host) or '')
        if gw:
            try:
                nbt.put((gw + '\n').encode('ascii'), RT_DIR + '/gateway', '644')
                emit('网关已存到车机（%s）' % gw)
            except Exception:
                pass
    if not gw:
        emit('ERROR 找不到网关地址，无法远程重启。用 -Gateway 指定，或自己长按 iDrive 电源键 30 秒。')
        return ERR
    emit('发送 UDS 11 01（hardReset，和作者页面那个按钮同一个请求）到网关 %s ...' % gw)
    cmd = ("LD_LIBRARY_PATH=/lib:/opt/sys/lib:/boot/lib:/opt/hmi/lib '%s/nbt_reset' '%s'" % (RT_DIR, gw))
    try:
        code, out, err = nbt.run(cmd, check=False, timeout=40)
    except Exception as exc:
        emit('SSH 在复位过程中断开（%s）：通常说明车机已经在重启' % type(exc).__name__)
        emit('屏幕没反应就长按 iDrive 电源键 30 秒，效果一样')
        return OK
    text = (out + err).decode('utf-8', 'replace').strip()
    emit('nbt_reset 返回 %d  %s' % (code, text))
    if code == OK:
        emit('复位已接受（UDS 51 01），车机开始重启')
        return OK
    if code == 2:
        emit('网关拒绝了这个复位请求（上面的 7F 11 xx）。别反复试，直接长按 iDrive 电源键 30 秒。')
        return ERR
    if code == 3:
        emit('网关没有应答，复位没发出去。查一下 -Gateway 地址，或长按 iDrive 电源键 30 秒。')
        return ERR
    emit('和网关连不上，复位没发出去。查线/点火/-Gateway，或长按电源键 30 秒。')
    return ERR


STATS_RE = re.compile(
    r'stats ([0-9.]+) s: (\d+) decoded \(([0-9.]+)/s\), (\d+) shown \((\d+) repeats\), '
    r'(\d+) replaced, (\d+) while hidden, (\d+) errors; decode ([0-9.]+) ms \(max ([0-9.]+)\), '
    r'upload ([0-9.]+) ms \(max ([0-9.]+)\)')

PERF_FLAGS = (
    ('decoder.hw', '硬解（车机自己的 H.264 解码器）'),
    ('decoder.off', '解码器关掉，走原厂老画面路径'),
    ('decoder.args', '解码器加了自定义参数'),
    ('carplay.off', 'CarPlay 关掉'),
    ('split800', '分屏 800'),
    ('anamorph', '拉伸全屏'),
    ('classic', '老 800x300'),
    ('res720', '手机发 720p'),
)


def do_perf(inst, nbt):
    """只读：把车机上的解码统计抓回来，直接给“卡在哪一段”的结论。"""
    def sh(command):
        code, out, _err = nbt.run(command, check=False)
        return code, out.decode('utf-8', 'replace')

    # 一条一条单独取，不拼复合 shell 脚本：老 dropbear 上更稳，出问题也知道是哪一条
    _c, dec_args = sh("cat '%s/decoder.args'" % RT_DIR)
    _c, cp_args = sh("cat '%s/carplay.args'" % RT_DIR)
    _c, fps = sh("cat '%s/video.fps'" % RT_DIR)
    ls_code, ls_out = sh("ls -l '%s'" % RT_DIR)
    log_code, log_out = sh("cat /fs/ram3/nbt-aa-native/nbt_decoder.log")

    flags = []
    for line in ls_out.splitlines():
        s = line.strip()
        if not s or s[:1] not in ('-', 'd'):
            continue
        name = s.split()[-1]
        if name in [k for k, _ in PERF_FLAGS]:
            flags.append(name)

    args = []
    for label, body in (('decoder.args', dec_args), ('carplay.args', cp_args)):
        body = (body or '').strip()
        if body:
            args.append('%s: %s' % (label, body.splitlines()[0][:200]))

    fps = (fps or '').strip()
    tail = [ln.strip() for ln in log_out.splitlines() if 'stats ' in ln]

    for key, note in PERF_FLAGS:
        if key in flags:
            emit('开关        %s（%s）' % (key, note))
    for a in args:
        emit('参数        %s' % a)

    stats = [m for m in (STATS_RE.match(ln) for ln in tail) if m]
    if not stats:
        emit('没抓到解码统计：可能这会儿没在投屏，或服务没起来（先开一次 Android Auto / CarPlay 页面再测）')
        if log_code != 0:
            emit('ERROR 车机上连这个日志都读不到（cat 返回 %d）' % log_code)
            if ls_code != 0:
                emit('ERROR 连插件目录都列不出来（ls 返回 %d），这包可能没装在这台车上' % ls_code)
            return ERR
        return OK

    last = stats[-1]
    recent = stats[-3:]
    dec_s = float(last.group(3))
    dec_ms = sum(float(m.group(9)) for m in recent) / len(recent)
    up_ms = sum(float(m.group(11)) for m in recent) / len(recent)
    repeats = int(last.group(5))
    shown = int(last.group(4)) or 1
    errors = int(last.group(8))
    hw = 'decoder.hw' in flags

    emit('解码方式    %s' % ('车机硬解（decoder.hw）' if hw else 'CPU 软解（FFmpeg，没开 decoder.hw）'))
    emit('出帧        %.1f 帧/秒（源 30）' % dec_s)
    emit('解码耗时    平均 %.1f ms（最近 3 次统计）' % dec_ms)
    emit('上传耗时    平均 %.1f ms' % up_ms)
    emit('重复帧      %d / %d（%.0f%%）' % (repeats, shown, repeats * 100.0 / shown))
    emit('解码错误    %d' % errors)
    if fps:
        emit('video.fps   %s' % fps)

    if dec_ms >= 20 and not hw:
        emit('结论        CPU 软解跟不上（每帧 %.0f ms）' % dec_ms)
        emit('            解决：车机页面上的 Decoder 按钮切「硬件」，或给 %s/decoder.hw，然后重启 NBT' % RT_DIR)
    elif dec_ms >= 20 and hw:
        emit('结论        开了硬解还是慢（每帧 %.0f ms），先对比老画面路径' % dec_ms)
        emit('            试：touch %s/decoder.off 重启 NBT，看是否变流畅（流畅说明硬解路径本身有问题）' % RT_DIR)
    elif dec_s < 22:
        emit('结论        手机/线这一侧供帧不足（不是车机解码的锅）')
        emit('            查：MFi 或原装短粗线、直插车机 USB 口（别过 hub/延长线）、iPhone 关低电量模式并重启一次')
    elif up_ms >= 12:
        emit('结论        解码没问题，是画面合成/上传慢（每帧 %.0f ms）' % up_ms)
        emit('            解决：touch %s/split800（分屏，少画一块）或 classic（老 800x300），重启 NBT 再看' % RT_DIR)
    elif errors:
        emit('结论        有 %d 个解码错误（坏帧），多半是线材/接触，换线试' % errors)
    else:
        emit('结论        链路和解码都正常（%.1f 帧/秒，解码 %.1f ms，上传 %.1f ms），卡顿来自手机或蓝牙音频抢占' % (dec_s, dec_ms, up_ms))
        emit('            查：蓝牙只勾 Audio、先插 USB 再连蓝牙；iPhone 别同时无线充电（发热降频）')
    return OK


def main():
    ap = argparse.ArgumentParser(description='NBT Android Auto driver')
    ap.add_argument('--pkg', required=True)
    ap.add_argument('--action', required=True,
                    choices=['selftest', 'check', 'install', 'uninstall', 'logs', 'status', 'perf',
                             'reboot', 'credits'])
    ap.add_argument('--host', default='169.254.199.99')
    ap.add_argument('--port', type=int, default=22)
    ap.add_argument('--user', default='root')
    ap.add_argument('--gateway', default='')
    ap.add_argument('--output', default='')
    args = None
    try:
        args = ap.parse_args()
    except SystemExit:
        # argparse 用 2 退出，和我们“密码错”的 2 撞了；参数错必须走 1，别让外层误报密码
        return ERR

    pkg = Path(args.pkg).resolve()
    gw = (args.gateway or '').strip()
    if gw and not first_ip(gw):
        # 连车之前就挡住：这个字符串最终会进远端 shell 命令
        emit('ERROR -Gateway 不是 IPv4 地址：%r' % gw)
        return ERR
    if not (pkg / 'nbt_aa_installer.py').is_file():
        emit('ERROR 包里没有 nbt_aa_installer.py：%s' % pkg)
        return PAYLOAD
    if not (pkg / 'payload' / 'manifest.json').is_file():
        emit('ERROR 包里没有 payload/manifest.json：%s' % pkg)
        return PAYLOAD
    sys.path.insert(0, str(pkg))

    try:
        import nbt_aa_installer as inst
    except Exception as exc:
        emit('ERROR 导入上游安装器失败：%s: %s' % (type(exc).__name__, exc))
        return ERR

    # 用户给的可能是别的同名文件/改过的包：缺接口要当场说，不要甩一串 Python 回溯
    missing = [n for n in ('Nbt', 'install', 'load_manifest', 'InstallError', 'paramiko') if not hasattr(inst, n)]
    if missing:
        emit('ERROR 这个包里没有上游安装器接口（缺 %s），不是官方安装包' % ', '.join(missing))
        return PAYLOAD
    if not hasattr(inst, 'PAYLOAD_OVERRIDE'):
        emit('ERROR 上游安装器版本不对：没有 PAYLOAD_OVERRIDE，装不了外部 payload')
        return PAYLOAD

    inst.PAYLOAD_OVERRIDE = str(pkg / 'payload')
    inst.GERMAN = False
    # 把上游 tr() 的“英文”那列直接换成中文：tr('done_install') 之类全变中文
    try:
        if hasattr(inst, 'T'):
            for k, cn in ZH_T.items():
                if k in inst.T and isinstance(inst.T[k], (tuple, list)) and len(inst.T[k]) >= 2:
                    inst.T[k] = (inst.T[k][0], cn)
    except Exception:
        pass

    if args.action == 'credits':
        emit(inst.credits_text())
        return OK

    if args.action == 'selftest':
        try:
            manifest = inst.load_manifest()
        except inst.InstallError as exc:
            emit('ERROR %s' % exc)
            return PAYLOAD
        emit('包 %s，%d 个文件，本地 SHA-256 全过' % (manifest.get('version', '?'), len(manifest['files'])))
        return OK

    if inst.paramiko is None:
        emit('ERROR 缺少 paramiko')
        return ERR

    password = read_password() or None
    try:
        nbt = inst.Nbt(args.host, args.port, args.user, password=password, log=emit)
    except inst.InstallError as exc:
        emit('ERROR %s' % exc)
        return classify(str(exc))
    except Exception as exc:
        emit('ERROR %s: %s' % (type(exc).__name__, exc))
        return classify(str(exc))

    try:
        if args.action == 'install':
            try:
                gateway = inst.checked_gateway(args.gateway)
            except inst.InstallError as exc:
                emit('ERROR %s' % exc)
                return ERR
            inst.install(nbt, emit, '', gateway)
            return OK
        if args.action == 'uninstall':
            inst.uninstall(nbt, emit, '')
            return OK
        if args.action == 'logs':
            target = args.output or 'nbt-aa-logs.zip'
            inst.save_logs(nbt, emit, target, '')
            emit('ZIP %s' % target)
            return OK
        if args.action == 'status':
            return do_status(inst, nbt)
        if args.action == 'perf':
            return do_perf(inst, nbt)
        if args.action == 'check':
            return do_check(inst, nbt)
        if args.action == 'reboot':
            return do_reboot(inst, nbt, args.gateway, args.host)
    except inst.InstallError as exc:
        emit('ERROR %s' % exc)
        return classify(str(exc))
    except Exception as exc:
        emit('ERROR %s: %s' % (type(exc).__name__, exc))
        return classify(str(exc))
    finally:
        try:
            nbt.close()
        except Exception:
            pass
    return ERR


if __name__ == '__main__':
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        emit('ERROR 已中断')
        sys.exit(1)
    except Exception as exc:                      # 别把 Python 回溯糊到用户脸上
        emit('ERROR 未处理异常：%s: %s' % (type(exc).__name__, exc))
        sys.exit(1)
