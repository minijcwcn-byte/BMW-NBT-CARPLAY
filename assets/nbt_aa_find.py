#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""找车机：扫一个网段的 22 端口，把能 SSH 的主机列出来（只连 TCP，不发任何命令）。

用法: python nbt_aa_find.py 169.254.0.0/16 [22]
把 banner 里带 dropbear 的标成「像 NBT 车机」——原厂 NBT 用的就是 dropbear。
"""
import asyncio
import ipaddress
import sys

CIDR = sys.argv[1] if len(sys.argv) > 1 else '169.254.0.0/16'
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 22
SEM = 400
TIMEOUT = 0.6


async def probe(ip, hits):
    try:
        reader, writer = await asyncio.wait_for(asyncio.open_connection(str(ip), PORT), timeout=TIMEOUT)
        banner = ''
        try:
            raw = await asyncio.wait_for(reader.read(64), timeout=1.0)
            banner = raw.decode('ascii', 'replace').split('\n')[0].strip()
        except Exception:
            pass
        writer.close()
        hits.append((str(ip), banner))
    except Exception:
        pass


async def main():
    net = ipaddress.ip_network(CIDR, strict=False)
    targets = list(net.hosts())
    sem = asyncio.Semaphore(SEM)
    hits = []

    async def worker(ip):
        async with sem:
            await probe(ip, hits)

    await asyncio.gather(*(worker(ip) for ip in targets))
    if not hits:
        print('扫了 %d 个地址，没有主机开着 %d 端口。' % (len(targets), PORT))
        print('查：线插在车机 ENET 口、点火 ON、车机屏幕亮、笔记本那张网卡是 169.254.x.x/16')
        return 0
    seen = 0
    for ip, banner in sorted(hits):
        kind = 'NBT 车机（dropbear）' if 'dropbear' in banner.lower() else (banner or '未知服务')
        print('%-16s %s' % (ip, kind))
        seen += 1
    print('共 %d 台（扫了 %d 个地址）' % (seen, len(targets)))
    return 0


if __name__ == '__main__':
    sys.exit(asyncio.run(main()))
