# NBT Android Auto / CarPlay 中文一键刷入

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)
[![Head unit: NBT only](https://img.shields.io/badge/%E9%80%82%E9%85%8D-F%20%E5%BA%95%E7%9B%98%20NBT%20%C2%B7%20%E9%9D%9E%20EVO%2FCIC-orange.svg)](#二适配范围)
[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](#二适配范围)
[![Docs](https://img.shields.io/badge/Docs-%E4%B8%AD%E6%96%87%20%7C%20English-lightgrey.svg)](README.en.md)

> English: [README.en.md](README.en.md)

把原厂 BMW **NBT** 主机（**F 底盘**，QNX 6.5 / x86，2012–2016）的**有线 Android Auto 与有线 CarPlay** 装进车里的一键工具。

一根 ENET 网线、一个 root 密码、双击一个 `.cmd`，剩下的自检、探测车机、写包、回读校验、音频层收尾、重启全部自动完成，全程 3~6 分钟。

本仓库只包含**封装层**：一键流程、中文界面汉化、音频层收尾。安装器与 payload 本体不在这里，运行时从上游 Release 获取。

---

## 一、先说清楚：这个项目和上游的关系

底层能力来自开源项目 [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto)（作者 JayJay3071，其中 `nbt_decoder`、`nbt_carplay`、`nbt_reset` 来自 [valinet](https://github.com/valinet)，NBT-AAD 部分来自 [nanaisu](https://github.com/Sq00ky/Supra-iDrive6-Android-Auto)）。

本仓库在它之上补了三件上游没做的事：

| 补的东西 | 文件 | 解决什么问题 |
| --- | --- | --- |
| 一键流程 | `NBT-AA-Deploy.ps1`、`一键刷NBT.cmd` | 上游要装 Python、配环境、填参数；这里双击即跑，先自检再动车机 |
| 中文界面 | `assets/nbt_aa_zh.py` | 上游只有英/德/法/西/意/葡/俄，中文车装完还是英文 |
| 音频层 | `assets/a2i_post.py` | CarPlay/AA 音频不经蓝牙、直接写进功放，延迟约 150 ms |

**上游 Release 里的安装器与 payload 采用 PolyForm Noncommercial 1.0.0 授权（禁止商业使用），所以本仓库不收录、也不再分发这些二进制**，只在你运行时从上游官方地址拉取，或由你自己用 `-PackageZip` 指定本地包。详见 [NOTICE.md](NOTICE.md)。

本仓库同样不包含任何 BMW 原厂固件、密钥或受版权保护的文件。

---

## 二、适配范围

| 项目 | 要求 |
| --- | --- |
| 主机 | **原厂 NBT**（F 底盘，CIC 之后、NBT Evo 之前，2012–2016） |
| 不支持 | NBT Evo（DSI 库不同）、CIC |
| 系统 | QNX 6.5 / x86 |
| 前提 | 车机已开通 **SSH root 访问**并有 root 密码（本工具不负责开 SSH） |
| 线材 | ENET 网线（车机通常应答 `169.254.199.99`） |
| 手机 | USB 有线连接，一台；Android 任意机型 / iPhone |
| 电脑 | Windows 10/11 + PowerShell 5.1 或 7 |

**F 底盘的原厂 NBT 通用**——F18、F10、F11、F07、F20、F22、F25、F26、F30、F32、F35、F36、F15、F16 都在范围内。
判定依据是**主机是不是 NBT**，不看底盘号：同一底盘也可能选装 NBT Evo 或 CIC，那种装不上。程序在写包前会自己做机型 preflight，不是 NBT 就直接停，不会动车机。

> 一次冷启动只认一种手机（Android 或 iPhone），要换就点「重启 NBT」。无线 AA / 无线 CarPlay 都没有。

---

## 三、三步装完

**1. 上车接线**：ENET 网线插 OBD 诊断口，钥匙拧到 ON（不用启动发动机）。

**2. 双击 `一键刷NBT.cmd`**，黑窗口会问一句车机地址，三种写法：

```
回车                  = 自动探测（网线直连，最常用）
169.254.79.184        = 直接连这个地址
203.0.113.10:4022     = 走公网映射 / FRP 隧道时，IP 和端口一起写（此处为占位示例）
```

接着输一次 root 密码（不回显、不保存）。然后它自己往下跑：找包 → 自检 → 找车机 → 机型 preflight → 写包 → 回读逐字节比对 → 音频层收尾 → 重启 iDrive。

**3. 找菜单**：多媒体 → **Android Auto / CarPlay**。

自检不通过时它会直接停下并在窗口里写明原因，**车机一个字节都不会被改**。日志在 `_work\logs`。

---

## 四、命令行用法

```powershell
.\NBT-AA-Deploy.ps1                       # 傻瓜模式：只问一次地址
.\NBT-AA-Deploy.ps1 -Check                # 只准备环境和包，不联车（先验一遍）
.\NBT-AA-Deploy.ps1 -Offline              # 只用本地的东西，绝不联网
.\NBT-AA-Deploy.ps1 -Ip 169.254.79.184    # 指定车机地址
.\NBT-AA-Deploy.ps1 -Ip 203.0.113.10:4022 # 公网映射 / 隧道
.\NBT-AA-Deploy.ps1 -EnglishUi            # 保留车机原版英文界面
.\NBT-AA-Deploy.ps1 -PackageZip D:\pkg.zip -NoRestart
```

`-Action` 支持这些：

| Action | 作用 |
| --- | --- |
| `auto` | 默认，全自动装机 |
| `flash` | 老的手动模式：问 IP、问密码 |
| `status` | 看装没装、开关状态 |
| `perf` | 查卡顿与音频指标 |
| `find` | 扫网段找车机 IP（默认 `169.254.0.0/16`） |
| `logs` | 保存诊断日志 |
| `uninstall` | 从车机卸载 |
| `reboot` | 重启 iDrive |
| `net` | 检查本机网卡与链路 |
| `gui` | 打开上游原版图形界面（需要带 tkinter 的完整 Python） |
| `credits` | 打印上游版权信息 |

其它参数：`-Port 22`、`-User root`、`-Password xxx`、`-Gateway <网关IP>`、`-ScanCidr`、`-Auto`。

---

## 五、声音怎么走（音频层）

这一版**不靠蓝牙放歌**。音频层把 CarPlay / AA 的 PCM 直接写进功放，绕开蓝牙与 AUX，导航播报不卡顿，语音延迟约 150 ms。

链路怎么走、为什么挂在 `/bin/sleep` 上、`stat:` 指标怎么读——**设计细节全部公开在 [docs/音频层原理.md](docs/音频层原理.md)**。

- **iPhone**：插数据线、保持解锁，点「信任」，首次 2~3 分钟出画面。声音走 USB，插上就有。
- **安卓**：先插 USB，再连蓝牙（反了没声音）。

**音频层免费，装完即出声。** 不绑车机、不要激活码、不联网校验，换车换机重刷都不用重新授权。

装完窗口会用「音乐能不能放出来」自检，正常会打印：

```
结论：正常（48.0 kHz 稳定输出，无丢块）
```

画面正常但没声音时，先查这三样：

- iPhone 插的是**数据线**，不是只能充电的线，手机保持解锁并点了「信任」
- 安卓是**先插 USB 再连蓝牙**，反了就没声音
- 车机上如果残留旧的 `a2i.license` 文件，不会影响出声，忽略即可

音频层二进制不在本仓库，随 Release 附件发布，原因是二进制更新频繁、不适合进版本库。

直接下载：[**v1.2.0 — 音频层二进制（免激活）**](https://github.com/minijcwcn-byte/BMW-NBT-CARPLAY/releases/tag/v1.2.0)

| 文件 | 大小 | SHA256 |
| --- | --- | --- |
| [`a2i_usb.so`](https://github.com/minijcwcn-byte/BMW-NBT-CARPLAY/releases/download/v1.2.0/a2i_usb.so) | 17208 B | `8625da263b9b35064a38a3c84e649ab6c15d777d7b6892e0fb65a616035c90da` |
| [`a2i_usb.conf`](https://github.com/minijcwcn-byte/BMW-NBT-CARPLAY/releases/download/v1.2.0/a2i_usb.conf) | 101 B | `c4ea1b8b14daca74219af5654171bac2aa1d8eb5c934c3722c6e1eabc1840d6e` |

放进主机 `/fs/ram3/nbt-aa-native/` 即可。不需要激活码，不绑定车机编号，运行时不读取 `a2i.license`，不联网。

下载后建议核对：

```bash
echo "8625da263b9b35064a38a3c84e649ab6c15d777d7b6892e0fb65a616035c90da  a2i_usb.so" | sha256sum -c
```

---

## 六、常见问题

**问：提示登录失败 / 密码不对？**
密码是刷机时那台车的 root 密码，不是通用值。本工具不再内置任何默认密码，第 4 个参数或环境变量 `A2I_PASSWORD` 都可以传。

**问：找不到车机？**
先跑 `-Action net` 看网卡有没有拿到 `169.254.x.x`；没有就手动设：`netsh interface ipv4 set address name="网卡名" static 169.254.199.100 255.255.0.0`。或者跑 `-Action find` 扫一遍。

**问：CarPlay 插上没反应？**
iPhone 要解锁状态插线并点「信任」，首次 2~3 分钟。热连接之后是 10~20 秒。另外别开着热点，实测会掉 USB。

**问：装完菜单里没有？**
`-Action reboot` 重启一次 iDrive；还不行跑 `-Action status` 看插件有没有起来，日志在 `_work\logs`。

**问：想回滚？**
优先 `-Action uninstall`。它无效时用车上的原厂备份还原，或把 `_work\logs` 发给技术支持。

---

## 七、许可与免责

- 本仓库自有代码：**GPL-3.0-only**（见 [LICENSE](LICENSE)）。上游为 GPLv3 且含 NBT-AAD 的 PolyForm 部分，衍生封装保持同协议发布。
- 上游安装器与 payload 二进制：**PolyForm Noncommercial 1.0.0**，禁止商业使用；本项目不分发，只按官方地址获取。
- 第三方版权与署名：见 [NOTICE.md](NOTICE.md)。

**免责声明**：本项目仅供技术研究与学习交流。刷写车机存在风险，请先备份并在理解流程后再操作。因使用本项目造成的设备损坏、数据丢失、保修失效或其他损失，作者不承担任何责任。BMW、iDrive、Android Auto、CarPlay 为其各自权利人的商标，本项目与 BMW AG、Google LLC、Apple Inc.、Harman 无任何关联。

---

## 八、联系

装机服务、其他车型程序与定制需求：**[www.minijcw.cn](https://www.minijcw.cn)**

技术问题走 issue，报障请带上主机类型、I-Step 和 `_work\logs`。

## 九、致谢

- [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto) — 安装器、payload、AA/CarPlay 主链路
- [valinet](https://github.com/valinet) — `nbt_decoder`、`nbt_carplay`、`nbt_reset`
- [nanaisu / Supra-iDrive6-Android-Auto](https://github.com/Sq00ky/Supra-iDrive6-Android-Auto) — NBT-AAD
