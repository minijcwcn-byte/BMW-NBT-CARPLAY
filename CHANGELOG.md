# 更新记录

## v1.1.0 — 2026-12-04

**音频层改为免费，授权机制整段移除**

- 删除 `assets/a2i_activate.py`、`激活码激活.cmd`。
- `assets/a2i_post.py` 移除 `sign_license` / `find_key` / `find_license` / `ensure_license` / 车机编号取值等全部授权相关实现，只保留音频层自检（缺文件检查、`iap.off`、清残留播放器、重启服务、`stat:` 判读）。不再依赖 `hashlib` / `hmac` / `subprocess`。
- 不再需要激活码：装完即出声，不绑车机、不联网校验、换车换机重刷都不用重新授权。
- `docs/音频层原理.md` 的授权章节改写为「免费：没有授权这一层」。
- 中英 README、`客户操作卡.txt` 删除激活码流程，改为三条自查项（数据线、连接顺序、残留授权文件无害）。
- 音频层二进制改为以 Release 附件发布，不进版本库。

## v1.0.2 — 2026-12-04

**新增**

- `README.en.md`：完整英文版 README，方便海外用户与上游社区直接使用。
- README 顶部加四个 badge：License、适配主机、PowerShell 版本、文档语言切换。
- `.github/ISSUE_TEMPLATE/bug_report.yml`：故障报障表单，强制填写主机类型、I-Step、车型年款、`_work\logs` 日志、音频层授权状态，其余为现象、复现步骤、已尝试项。
- `.github/ISSUE_TEMPLATE/config.yml`：把底层问题导向上游 issue、使用讨论导向 Discussions、授权与商业需求导向官网。

**修订**

- 适配范围明确为 **F 底盘原厂 NBT**（F18/F10/F11/F07/F20/F22/F25/F26/F30/F32/F35/F36/F15/F16），并说明判定依据是主机类型而非底盘号。
- 官网地址统一为 `www.minijcw.cn`，中英 README 增加「联系」段落。

## v1.0.1 — 2026-12-04

**新增**

- `docs/音频层原理.md`：音频层完整设计说明——链路拓扑、`LD_PRELOAD` 挂 `/bin/sleep` 注入、FIFO 落 RAM 盘的原因、`cp_pace.so` 节拍控制、`stat:` 指标判读、`iap.off` 作用、授权格式与编号三级兜底、为什么不开源不发布二进制。

**说明**

- 音频层二进制（`a2i_usb.so` / `cp_pace.so` / `nbt_a2i_play`）不发布：设备端对称 HMAC 校验，密钥随二进制可被提取，公开等于交出授权体系。
- `nbt_carplay.bin` 不属于本项目（上游 valinet，GPLv3），不在本仓库与 Release 中出现。

## v1.0.0 — 2026-12-04

首次开源发布（封装层）。

**新增**

- `NBT-AA-Deploy.ps1`：一键装机流程，自检不通过即中止，车机零写入；支持 `auto/flash/status/perf/find/logs/uninstall/reboot/net/gui/credits` 十一类动作。
- `一键刷NBT.cmd`：双击入口，自动挑 `pwsh` 或系统自带 PowerShell 5.1。
- `assets/nbt_aa_driver.py`：把上游安装器当模块调用，不复制其落盘逻辑（`.tmp` → 回读 → 逐字节比对 → 改名）；用退出码区分密码错、连不上、非原厂 NBT、包损坏。
- `assets/nbt_aa_zh.py`：汉化补丁，改 `NbtAndroidAuto_ALL_Texts.zip` 与 `NbtAndroidAuto.xml`，并同步 `manifest.json` 的 size/sha256。
- `assets/a2i_post.py`：音频层收尾（`iap.off`、清残留播放器、重启服务、读 `stat:` 指标给结论）。
- `assets/a2i_activate.py` + `激活码激活.cmd`：按车机编号写 20 位激活码，不用重刷。
- 车机编号取值优先级：命令行 `--id` → 车机自报（授权文件 / 运行日志 / 网卡）→ 插网线那块网卡的 ARP，规避 VPN 假网关的假 MAC。

**安全整理**

- 移除脚本内硬编码的 root 密码，改为参数 / `A2I_PASSWORD` 环境变量 / 交互输入，三选一，均不落盘。
- 文档与示例中的真实公网映射地址替换为占位地址 `203.0.113.10:4022`。
- 不含任何私钥、授权文件、BMW 原厂固件与上游二进制。
