# -*- coding: utf-8 -*-
"""
NBT Android Auto 安装后的音频层收尾（A2I / CarPlay 直入功放）

做的事：
  1. 确保 iap.off 存在（关掉「AA 音频走蓝牙 iPod」，否则不会用 USB 直入功放）
  2. 清掉残留播放器与锁
  3. 重启服务
  4. 读日志给出结论

用法：python a2i_post.py --ip 169.254.199.99 --password xxx
退出码：0 = 音频层正常或暂无可测数据；1 = 文件缺失/链路异常
"""
import argparse
import hashlib
import hmac
import os
import re
import subprocess
import sys
import time

try:
    import paramiko
except Exception:
    print("paramiko 不可用，跳过音频层自检")
    sys.exit(0)

P = "/var/opt/hmi/data/rw/NbtAndroidAutoRT"
R = "/fs/ram3/nbt-aa-native"
FILES = ["nbt_a2i_play", "nbt_carplay", "nbt_carplay.bin", "a2i_usb.so", "cp_pace.so", "a2i_usb.conf"]


class Car(object):
    def __init__(self, ip, user, pwd, port=22):
        self.ip, self.user, self.pwd = ip, user, pwd
        self.port = int(port or 22)

    def __enter__(self):
        self.c = paramiko.SSHClient()
        self.c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        self.c.connect(self.ip, self.port, self.user, self.pwd, timeout=10,
                       banner_timeout=25, auth_timeout=25,
                       look_for_keys=False, allow_agent=False)
        return self

    def __exit__(self, *a):
        try:
            self.c.close()
        except Exception:
            pass

    def sh(self, cmd, timeout=40):
        try:
            _, o, e = self.c.exec_command(cmd, timeout=timeout)
            return (o.read() + e.read()).decode("utf-8", "replace").strip()
        except Exception as ex:
            return "TIMEOUT %r" % (ex,)

    def put_bytes(self, data, remote):
        stdin, o, _ = self.c.exec_command("cat > %s" % remote, timeout=60)
        stdin.write(data)
        stdin.channel.shutdown_write()
        o.channel.recv_exit_status()


def mac_from_arp(ip, iface_ip=""):
    """从 PC 的 ARP 表取车机 MAC。

    iface_ip 是“插网线那块网卡”的地址：只认这一段 ARP，别段一律不看。
    不加这个限制会出事——VPN / 虚拟网卡也占着 169.254 段时，它替整段应答，
    全局扫 arp -a 拿到的是假网关的 MAC（例如 00:0a:08:60:0d:25），
    按这个编号发的激活码永远对不上。
    """
    try:
        out = subprocess.run(["arp", "-a"], capture_output=True, text=True,
                             errors="replace", timeout=15).stdout
    except Exception:
        return ""
    section = ""
    for line in out.splitlines():
        m = re.search(r"(?:Interface|接口)\s*:\s*(\d+\.\d+\.\d+\.\d+)", line)
        if m:
            section = m.group(1)
            continue
        if iface_ip and section and section != iface_ip:
            continue          # 这一段的接口不是插网线那块网卡：跳过
        if ip in line:
            mm = re.search(r"([0-9a-fA-F]{2}[-:]){5}[0-9a-fA-F]{2}", line)
            if mm:
                return mm.group(0).replace("-", ":").lower()
    return ""


def mac_from_car(car):
    """车机自己报的编号最可信：授权文件 → 运行日志 → 它自己的网卡。返回 (mac, 来源)"""
    txt = car.sh("cat %s/a2i.license 2>/dev/null" % P)
    m = re.search(r"ID=([0-9a-fA-F:]{17})", txt or "")
    if m:
        return m.group(1).lower(), "车机上已有的授权文件"
    log = car.sh("tail -n 200 %s/nbt_a2i_usb.log 2>/dev/null" % R)
    m = re.search(r"(?:id|ID|mac|MAC)\s*[=:]\s*([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})", log or "")
    if m:
        return m.group(1).lower(), "车机运行日志"
    out = car.sh("LD_LIBRARY_PATH=/opt/mm/lib:/opt/mm/lib/cinemo:/lib:/usr/lib ifconfig 2>/dev/null")
    m = re.search(r"(?:ether|HWaddr)\s+([0-9a-fA-F:]{17})", out or "")
    if m:
        return m.group(1).lower(), "车机网卡"
    return "", ""


def find_key(explicit):
    here = os.path.dirname(os.path.abspath(__file__))
    home = os.environ.get("USERPROFILE") or os.path.expanduser("~")
    cands = [explicit, os.environ.get("A2I_KEY_FILE"),
             os.path.join(home, ".a2i", "a2i.key"),
             os.path.join(here, "..", "_private", "a2i.key"),
             os.path.join(here, "_private", "a2i.key")]
    for p in cands:
        if p and os.path.isfile(p):
            return os.path.abspath(p)
    return ""


def sign_license(keyfile, car_id, note):
    key = bytes.fromhex(open(keyfile, "r", encoding="utf-8").read().strip())
    msg = ("A2I1|%s|%s" % (car_id, note)).encode("utf-8")
    sig = hmac.new(key, msg, hashlib.sha256).hexdigest()
    return "A2I1\nID=%s\nNOTE=%s\nSIG=%s\n" % (car_id, note, sig)


def find_license(explicit, mac):
    """没私钥时，找一份现成的授权文件（作者签好后放进 _private 一起发给客户）"""
    here = os.path.dirname(os.path.abspath(__file__))
    cands = [explicit, os.environ.get("A2I_LICENSE")]
    for d in (os.path.join(here, "..", "_private"), os.path.join(here, "_private")):
        cands.append(os.path.join(d, "a2i.license"))
        cands.append(os.path.join(d, mac.replace(":", "-") + ".license"))
        cands.append(os.path.join(d, mac.replace(":", "") + ".license"))
    for p in cands:
        if p and os.path.isfile(p):
            txt = open(p, "r", encoding="utf-8", errors="replace").read()
            if ("ID=%s" % mac) in txt:
                return os.path.abspath(p), txt
    return "", ""


def ensure_license(car, ip, keyfile, note, licfile="", iface_ip="", forced_id=""):
    """给这台车准备授权：有私钥就现签；没有就用现成的授权文件；都没有就静音

    编号取值顺序：命令行 --id → 车机自己 → 插网线那块网卡的 ARP（还要校验不是假网关）
    """
    cur = car.sh("cat %s/a2i.license 2>/dev/null" % P)
    mac, src = "", ""
    if forced_id:
        mac, src = forced_id.lower(), "你指定的编号"
    if not mac:
        mac, src = mac_from_car(car)
    if not mac:
        mac = mac_from_arp(ip, iface_ip)
        if mac:
            src = "本机 ARP（网线网卡 %s）" % (iface_ip or "未知接口")
    if not mac:
        print("! 取不到车机编号：车机里没有授权文件、日志里也没有，ARP 里也没有 %s" % ip)
        print("  别拿 ping 或全局 ARP 当证据（VPN/虚拟网卡会把 169.254 整段替它应答，报出来的是假 MAC）")
        print("  两个办法：① 重启刷一次并指定 -Ip 直连；② 把车机那 12 位编号手输进来：")
        print("     激活码激活.cmd 里可以手输编号，或跑 a2i_post.py --id 001CD721DB3E")
        return ""
    print("本机编号：%s（来源：%s）" % (mac.replace(":", "").upper(), src))
    if keyfile:
        text = sign_license(keyfile, mac, note or "OEM")
        car.put_bytes(text.encode("utf-8"), "%s/a2i.license" % P)
        print("授权：已按本机 %s 签发并写入" % mac)
        return mac
    lp, ltext = find_license(licfile, mac)
    if lp:
        car.put_bytes(ltext.encode("utf-8"), "%s/a2i.license" % P)
        print("授权：已用现成授权文件（%s）写入" % os.path.basename(lp))
        return mac
    if ("ID=%s" % mac) in cur:
        print("授权：车上已有本机授权（%s），沿用" % mac)
        return mac
    print("! 音频层未授权：本机编号 %s（画面正常，声音静音）" % mac.replace(":", "").upper())
    print("  把这串编号发给技术，拿到 20 位激活码后双击「激活码激活.cmd」粘贴即可，不用重刷")
    return ""


def stat_line(txt):
    d = None
    for line in txt.splitlines():
        if line.startswith("stat:"):
            d = {}
            for tok in line.split():
                if "=" in tok:
                    k, v = tok.split("=", 1)
                    if v.lstrip("-").isdigit():
                        d[k] = int(v)
    return d


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ip", default="169.254.199.99")
    ap.add_argument("--port", type=int, default=22)
    ap.add_argument("--user", default="root")
    ap.add_argument("--password", default="")
    ap.add_argument("--key", default="", help="授权私钥 a2i.key（只在作者电脑上，不进客户包）")
    ap.add_argument("--license", default="", help="现成的授权文件（没有私钥时用）")
    ap.add_argument("--note", default="", help="授权备注，例如客户名/车型")
    ap.add_argument("--id", default="", help="直接指定车机编号（001CD721DB3E 或 00:1c:d7:21:db:3e）")
    ap.add_argument("--arp-iface", default="", help="插网线那块网卡的地址：只认这一段 ARP，避免拿到 VPN 假网关的 MAC")
    args = ap.parse_args()

    forced = re.sub(r"[^0-9a-fA-F]", "", args.id or "").lower()
    forced = ":".join(forced[i:i+2] for i in range(0, 12, 2)) if len(forced) == 12 else ""

    car = Car(args.ip, args.user, args.password, args.port)
    try:
        car.__enter__()
    except Exception as exc:
        name = type(exc).__name__
        if "Authentication" in name:
            print("× 登录失败：这台车的 root 密码跟刷机时输的不一样（音频层收尾跳过，插件本体已经刷好了）")
        else:
            print("× 连不上车机 %s:%d（%s: %s）" % (args.ip, args.port, name, exc))
        return 1
    try:
        missing = [f for f in FILES if not car.sh("test -f %s/%s && echo y" % (P, f)).endswith("y")]
        if missing:
            print("× 缺文件：%s（包没写全？重跑一次安装）" % ", ".join(missing))
            return 1
        print("音频层文件齐全（%d 个）" % len(FILES))

        ensure_license(car, args.ip, find_key(args.key), args.note,
                       licfile=args.license, iface_ip=args.arp_iface, forced_id=forced)

        print("关掉蓝牙 iPod 模式（iap.off）")
        car.sh("touch %s/iap.off" % P)

        pids = car.sh("pidin ar | sed -n '/\\/bin\\/sleep 2000000000/p' | cut -d' ' -f1")
        n = 0
        for line in pids.splitlines():
            pid = line.strip()
            if pid.isdigit():
                car.sh("kill -9 %s 2>/dev/null" % pid)
                n += 1
        car.sh("rm -f %s/a2i_usb.lock" % R)
        if n:
            print("清掉 %d 个残留播放器" % n)

        print("重启服务")
        car.sh("sh %s/restart.sh" % P, timeout=50)
        for _ in range(15):
            time.sleep(2)
            if "state=" in car.sh("cat %s/status.txt 2>/dev/null" % R):
                break
        time.sleep(6)

        st = car.sh("cat %s/status.txt 2>/dev/null" % R).replace("\n", " / ")
        a = stat_line(car.sh("tail -n 60 %s/nbt_a2i_usb.log 2>/dev/null" % R))
        time.sleep(3)
        b = stat_line(car.sh("tail -n 60 %s/nbt_a2i_usb.log 2>/dev/null" % R))
        s = b or a
        lic = ""
        for line in car.sh("tail -n 80 %s/nbt_a2i_usb.log 2>/dev/null" % R).splitlines():
            if "[lic]" in line:
                lic = line.split("[lic]", 1)[1].strip()
        if lic:
            print("授权状态：%s" % lic)
        print("状态：%s" % st)
        if not s:
            print("结论：服务起来了，等手机连上才有音频数据")
            return 0
        print("统计：fill=%s played=%s prod=%s skip=%s hold=%s strip=%s"
              % (s.get("fill"), s.get("played"), s.get("prod"), s.get("skip"), s.get("hold"), s.get("strip")))
        flow = (b or {}).get("played", 0) - (a or {}).get("played", 0)
        if flow <= 0:
            print("结论：暂无音频数据（手机没连或没放音）。插上手机放首歌即可")
            return 0
        prod = s.get("prod", 0)
        if 340000 <= prod <= 430000 and s.get("skip", 1) == 0 and s.get("hold", 1) == 0:
            print("结论：正常（48.0 kHz 稳定输出，无丢块）")
            return 0
        print("结论：数据在流动但指标不对（prod=%s），拔插手机后再跑一次 自检" % prod)
        return 1
    finally:
        try:
            car.__exit__()
        except Exception:
            pass


if __name__ == "__main__":
    sys.exit(main())
