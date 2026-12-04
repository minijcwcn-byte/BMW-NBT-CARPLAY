#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把车机上的插件界面改成中文（两处，缺一处就会留英文）。

1) plugin/NbtAndroidAuto_ALL_Texts.zip —— 页面状态文字（"Phone connected" 这类）。
   每个语言一个 txt，第一行 100000=<语言>，后面是 编号=文字；官方没有中文，
   所以中文车也显示英文。做法：认识的字换成中文，不认识的原样留着，再补 zh-CN / zh。

2) plugin/NbtAndroidAuto.xml —— 菜单名和页面上的静态标签（"Android Auto / CarPlay"、
   "NBT neu starten"、"Decoder: Software"…），这些是 XML 里的 text="..." 属性，
   文本包管不到，所以必须单独改。

改完必须同步 payload/manifest.json 里这两个文件的 size/sha256，
否则上游 load_manifest() 直接 raise Payload damaged。
"""
import hashlib
import io
import json
import os
import re
import sys
import zipfile

ZIP_NAME = 'NbtAndroidAuto_ALL_Texts.zip'
XML_NAME = 'NbtAndroidAuto.xml'

# 编号 -> 中文（编号含义见官方 en-US.txt）
TEXTS = {
    '1': 'Android Auto / CarPlay',
    '2': '用 USB 连接手机',
    '3': '未连接手机',
    '4': '正在连接…',
    '5': '手机已连接',
    '6': '请重新连接手机',
    '7': '没有 Android Auto 设备',
    '8': '服务未运行',
    '9': '只连接手机',
    '10': '解码方式',
    '11': '解码：软件',
    '12': '解码：硬件',
    '13': '重启 NBT 后生效',
    '14': '请先重启 NBT',
    '19': '重启 Android Auto',
    '20': 'Android Auto 正在重启',
    '21': '重启 NBT',
    '22': '现在重启主机？',
    '23': '立即重启',
    '24': '正在重启…',
    '25': '刚开机，30 秒后才能重启',
    '26': '已在重启',
    '27': '请重新打开此页面',
    '28': '连不上网关',
    '29': '主机拒绝了复位',
    '30': '网关无应答',
}

# XML 里 text="..." 的原文（德语/英语）-> 中文；长的写前面，用单次正则替换，避免连锁替换
XML_TEXTS = {
    'Android Auto / CarPlay': '安卓投屏 / CarPlay',
    'Android Auto startet neu': 'Android Auto 正在重启…',
    'Android Auto neu starten': '重启 Android Auto 服务',
    'NBT jetzt neu starten?': '现在重启 NBT？',
    'Telefon per USB verbinden': '用 USB 连接手机',
    'Gilt nach NBT-Neustart': '重启 NBT 后生效',
    'Decoder: Software': '解码方式：软件',
    'Jetzt neu starten': '现在重启',
    'Startet neu ...': '正在重启…',
    'NBT neu starten': '重启 NBT',
    'Android Auto': '安卓投屏',
}


def _decode(data):
    for enc in ('utf-8-sig', 'utf-8', 'cp1252', 'latin-1'):
        try:
            return data.decode(enc), enc
        except UnicodeDecodeError:
            continue
    return data.decode('utf-8', 'replace'), 'utf-8'


def _patch_text(text):
    lines = text.splitlines()
    header = ''
    body = {}
    order = []
    for line in lines:
        if not line.strip():
            continue
        if '=' not in line:
            continue
        k, v = line.split('=', 1)
        k = k.strip()
        if k == '100000':
            header = line.strip()
            continue
        body[k] = v
        order.append(k)
    for k, v in TEXTS.items():
        if k not in body:
            order.append(k)
        body[k] = v
    out = [header or '100000=en-US']
    out += ['%s=%s' % (k, body[k]) for k in order]
    return '\n'.join(out) + '\n'


_ATTR = re.compile(r'text="([^"]*)"')


def _patch_xml(data):
    """只替换 text="..." 这个属性值（整串精确匹配），注释和不认识的属性一律不动。

    精确匹配 = 幂等：同一份 XML 打第二遍不会再动一个字节。
    """
    text, _enc = _decode(data)
    hits = [0]

    def repl(m):
        val = m.group(1)
        if val in XML_TEXTS:
            hits[0] += 1
            return 'text="%s"' % XML_TEXTS[val]
        return m.group(0)

    new_text = _ATTR.sub(repl, text)
    return new_text.encode('utf-8'), hits[0], 0


def _xml_left(text):
    """还有哪些 text="..." 是官方原文（没换成中文的）。"""
    left = {}
    for m in _ATTR.finditer(text):
        val = m.group(1)
        if val in XML_TEXTS:
            left[val] = left.get(val, 0) + 1
    return left


def _sync_manifest(payload_dir, rels):
    """把 payload/manifest.json 里这些文件的 size/sha256 按磁盘上的真实内容刷新。"""
    manifest_path = os.path.join(payload_dir, 'manifest.json')
    with open(manifest_path, 'r', encoding='utf-8') as fh:
        manifest = json.load(fh)
    changed = 0
    for entry in manifest['files']:
        src = entry['source'].replace('\\', '/')
        for rel in rels:
            if src.endswith(rel):
                path = os.path.join(payload_dir, src)
                with open(path, 'rb') as fh:
                    blob = fh.read()
                entry['size'] = len(blob)
                entry['sha256'] = hashlib.sha256(blob).hexdigest()
                changed += 1
    with open(manifest_path, 'w', encoding='utf-8', newline='\n') as fh:
        fh.write(json.dumps(manifest, ensure_ascii=False, indent=2))
    return changed


def _backup(path):
    orig = path + '.orig'
    if not os.path.isfile(orig):
        with open(path, 'rb') as fh:
            data = fh.read()
        with open(orig, 'wb') as fh:
            fh.write(data)


def patch(payload_dir, quiet=False):
    zip_path = os.path.join(payload_dir, 'plugin', ZIP_NAME)
    xml_path = os.path.join(payload_dir, 'plugin', XML_NAME)
    if not os.path.isfile(zip_path):
        print('找不到 %s，没法改界面语言' % zip_path)
        return 2, {}

    _backup(zip_path)

    src = zipfile.ZipFile(zip_path, 'r')
    entries = [(i.filename, src.read(i.filename)) for i in src.infolist() if not i.is_dir()]
    src.close()

    langs = []
    new_entries = []
    for name, data in entries:
        if not name.lower().endswith('.txt'):
            new_entries.append((name, data))
            continue
        text, _ = _decode(data)
        langs.append(name[:-4])
        new_entries.append((name, _patch_text(text).encode('utf-8')))

    existing = {n for n, _ in new_entries}
    for lang in ('zh-CN', 'zh'):
        name = lang + '.txt'
        if name in existing:
            continue
        body = '\n'.join('%s=%s' % (k, v) for k, v in TEXTS.items())
        new_entries.append((name, ('100000=%s\n%s\n' % (lang, body)).encode('utf-8')))

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w', zipfile.ZIP_DEFLATED) as out:
        for name, data in new_entries:
            zi = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = 0o644 << 16
            out.writestr(zi, data)
    with open(zip_path, 'wb') as fh:
        fh.write(buf.getvalue())

    xml_changed = 0
    if os.path.isfile(xml_path):
        _backup(xml_path)
        with open(xml_path, 'rb') as fh:
            raw = fh.read()
        new_xml, xml_changed, _left = _patch_xml(raw)
        if xml_changed and new_xml != raw:
            with open(xml_path, 'wb') as fh:
                fh.write(new_xml)

    # manifest 里这两个文件的 size/sha256 必须跟着改，否则上游 load_manifest 判为损坏
    changed = _sync_manifest(payload_dir, ['plugin/' + ZIP_NAME, 'plugin/' + XML_NAME])
    if not quiet:
        print('中文界面：文本包 %d 个语言（%s）+ 补 zh-CN / zh；XML 标签换了 %d 处；manifest 同步 %d 个文件'
              % (len(langs), ', '.join(langs), xml_changed, changed))
    return (0 if changed >= 2 else 3), {'langs': langs, 'xml_changed': xml_changed}


def restore(payload_dir, source_zip=None, quiet=False):
    """-EnglishUi 用：把官方原版的文本包和 XML 放回去。

    优先直接从官方发布 zip 里取（最准，连 manifest 一起还原）；拿不到才用本地 .orig 备份。
    """
    zip_path = os.path.join(payload_dir, 'plugin', ZIP_NAME)
    xml_path = os.path.join(payload_dir, 'plugin', XML_NAME)
    if source_zip and os.path.isfile(source_zip):
        got = {}
        with zipfile.ZipFile(source_zip) as z:
            for name in z.namelist():
                flat = name.replace('\\', '/')
                if flat.endswith('payload/plugin/' + ZIP_NAME) or flat.endswith('payload/plugin/' + XML_NAME):
                    got[flat.rsplit('/', 1)[-1]] = z.read(name)
                elif flat.endswith('payload/manifest.json'):
                    got['manifest.json'] = z.read(name)
        if ZIP_NAME in got and 'manifest.json' in got:
            with open(zip_path, 'wb') as fh:
                fh.write(got[ZIP_NAME])
            if XML_NAME in got:
                with open(xml_path, 'wb') as fh:
                    fh.write(got[XML_NAME])
            with open(os.path.join(payload_dir, 'manifest.json'), 'wb') as fh:
                fh.write(got['manifest.json'])
            if not quiet:
                print('已从官方发布包还原文本包 + XML 标签（英/德/…），manifest 一并还原')
            return 0

    done = 0
    for path in (zip_path, xml_path):
        orig = path + '.orig'
        if os.path.isfile(orig):
            with open(orig, 'rb') as fh:
                data = fh.read()
            with open(path, 'wb') as fh:
                fh.write(data)
            done += 1
    if not done:
        if not quiet:
            print('找不到官方包，也没有原版备份，保持现状')
        return 0
    changed = _sync_manifest(payload_dir, ['plugin/' + ZIP_NAME, 'plugin/' + XML_NAME])
    if not quiet:
        print('已还原本地备份（%d 个文件），manifest 已同步' % done)
    return 0 if changed else 3


def check(payload_dir):
    with zipfile.ZipFile(os.path.join(payload_dir, 'plugin', ZIP_NAME)) as z:
        names = [i.filename for i in z.infolist()]
        hit = 0
        for name in names:
            if name.endswith('.txt'):
                body = z.read(name).decode('utf-8', 'replace')
                if '用 USB 连接手机' in body:
                    hit += 1
    print('文本包：中文 %d / %d，条目: %s' % (hit, len(names), ', '.join(names)))
    xml_path = os.path.join(payload_dir, 'plugin', XML_NAME)
    if os.path.isfile(xml_path):
        with open(xml_path, 'r', encoding='utf-8', errors='replace') as fh:
            xml = fh.read()
        left = _xml_left(xml)
        if left:
            print('XML 还剩原文（没换中文）：%s' % left)
        else:
            print('XML：text= 标签已全部中文')
    return 0


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ('--apply', '--check', '--restore'):
        print('用法: nbt_aa_zh.py --apply|--check|--restore <解包后的包目录> [官方zip]')
        return 1
    pkg = os.path.abspath(sys.argv[2])
    payload = os.path.join(pkg, 'payload')
    if not os.path.isdir(payload):
        print('不是解包后的包目录（缺 payload）：%s' % pkg)
        return 1
    if sys.argv[1] == '--check':
        return check(payload)
    if sys.argv[1] == '--restore':
        src = sys.argv[3] if len(sys.argv) > 3 else None
        return restore(payload, src)
    rc, _ = patch(payload)
    return rc


if __name__ == '__main__':
    sys.exit(main())
