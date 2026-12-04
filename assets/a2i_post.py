# -*- coding: utf-8 -*-
"""
NBT Android Auto 安装后的音频层收尾（A2I / CarPlay 直入功放）

做的事：
  1. 确保 iap.off 存在（关掉「AA 音频走蓝牙 iPod」，否则不会用 USB 直入功放）
  2. 清掉残留播放器与锁
  3. 重启服务
  4. 读日志给出结论

免费版：音频层不做任何授权校验，装完即出声。本文件不含签名、密钥、授权文件等任何实现。

用法：python a2i_post.py --ip 169.254.199.99
退出码：0 = 音频层正常或暂无可测数据；1 = 文件缺失/链路异常
"""
import argparse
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
    args = ap.parse_args()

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
