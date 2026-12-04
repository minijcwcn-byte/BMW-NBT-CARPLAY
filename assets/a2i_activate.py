# -*- coding: utf-8 -*-
"""客户机上的“激活码激活”：把作者给的 20 位激活码写进车机，不用改任何文件、不用重刷"""
import argparse
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import a2i_post as A


def norm_code(s):
    s = re.sub(r"[^0-9a-fA-F]", "", s or "")
    return s.lower()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ip", default="169.254.199.99")
    ap.add_argument("--port", type=int, default=22)
    ap.add_argument("--user", default="root")
    ap.add_argument("--password", default="")
    ap.add_argument("--code", default="")
    ap.add_argument("--id", default="", help="直接指定车机编号（001CD721DB3E），不走 ARP")
    ap.add_argument("--arp-iface", default="", help="插网线那块网卡的地址，只认这段 ARP，避免 VPN 假网关的 MAC")
    args = ap.parse_args()

    code = norm_code(args.code)
    if not code:
        code = norm_code(input("把技术给的激活码粘到这里，回车："))
    if len(code) != 20:
        print("× 激活码应该是 20 位（现在 %d 位），检查一下有没有多复制空格或者少字符" % len(code))
        return 2

    mac = ""
    if args.id:
        t = re.sub(r"[^0-9a-fA-F]", "", args.id).lower()
        mac = ":".join(t[i:i+2] for i in range(0, 12, 2)) if len(t) == 12 else ""
    mac = mac or A.mac_from_arp(args.ip, args.arp_iface)
    car = A.Car(args.ip, args.user, args.password, args.port)
    if not mac:
        # 走公网映射/隧道时本机 ARP 里没有车机，直接问车机要它自己的编号（已装过的车机里就有）
        try:
            with car as c:
                for line in c.sh("cat %s/a2i.license 2>/dev/null" % A.P).splitlines():
                    if line.strip().upper().startswith("ID="):
                        mac = line.split("=", 1)[1].strip().lower()
                        break
        except Exception:
            mac = ""
    if not mac:
        mac = (input("读不到车机编号，把技术给的那 12 位编号打进来（例如 001CD721DB3E）：") or "").strip()
        mac = re.sub(r"[^0-9a-fA-F]", "", mac).lower()
        mac = ":".join(mac[i:i+2] for i in range(0, len(mac), 2)) if len(mac) == 12 else ""
    if not mac:
        print("× 读不到车机编号：先把网线插上、钥匙拧到 ON，再试一次")
        return 3
    print("本机编号：%s" % mac.replace(":", "").upper())

    text = "A2I1\nID=%s\nNOTE=\nSIG=%s\n" % (mac, code)
    with car as car:
        car.put_bytes(text.encode("utf-8"), "%s/a2i.license" % A.P)
        car.sh("touch %s/iap.off" % A.P)
        car.sh("sh %s/restart.sh" % A.P, timeout=50)
        time.sleep(10)
        lic = ""
        for line in car.sh("tail -n 60 %s/nbt_a2i_usb.log 2>/dev/null" % A.R).splitlines():
            if "[lic]" in line:
                lic = line.split("[lic]", 1)[1].strip()
        print("授权状态：%s" % (lic or "（还没起来，等 10 秒再插手机）"))
        if lic.startswith("ok"):
            print("OK：已经激活，插上手机就有声音了")
            return 0
        print("× 没通过：%s" % lic)
        print("  这串激活码不是这台车的，把本机编号 %s 重新发给技术" % mac.replace(":", "").upper())
        return 1


if __name__ == "__main__":
    sys.exit(main())
