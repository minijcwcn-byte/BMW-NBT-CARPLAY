# NOTICE — 第三方版权与授权

本仓库（`nbt-aa-carplay-cn`）是 [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto) 的**中文一键封装层**，不包含、不再分发上游的安装器与 payload 二进制。上游项目自身的授权结构如下，使用、修改、分发前请逐条确认。

## 1. 上游自有代码

- 授权：**GNU General Public License v3.0 only**（`GPL-3.0-only`），并附有一条允许与 NBT-AAD 及车机自身库组合的例外许可。
- 版权：Copyright (c) 2026 JayJay3071

## 2. Valentin Radu 的程序

涉及 `nbt_decoder`、`nbt_carplay`、`nbt_reset`。

- 授权：**GPL-3.0-only**
- 二进制发布：按其本人对二进制发布的许可条款执行
- 必附声明：

```
Required Notice: Copyright (c) 2026 Valentin Radu <valentin.radu@valinet.ro>
```

## 3. NBT-AAD 部分

- 授权：**PolyForm Noncommercial License 1.0.0**
- 必附声明：

```
Required Notice: Copyright (c) 2026 nanaisu - NBT-AAD
https://github.com/Sq00ky/Supra-iDrive6-Android-Auto
```

**重要**：上游的 Release（安装器与 payload）内含 NBT-AAD 代码，整体按 PolyForm Noncommercial 1.0.0 分发——**私人及其他非商业用途免费，禁止任何商业使用**（包括销售本体，或以预装形式销售）。

因此：

- 本仓库**不收录** `offline/`、`offline/NBT-AndroidAuto-Python-*.zip`、payload 内任何二进制；
- 脚本运行时从上游官方 Release 地址获取，或由使用者通过 `-PackageZip` 指定本地包；
- 若你要把本项目用于商业场景（含收费装机、预装销售），请先自行取得上游及 Valentin Radu、nanaisu 的书面授权。

## 4. 本仓库自有部分

`NBT-AA-Deploy.ps1`、`一键刷NBT.cmd`、`激活码激活.cmd`、`assets/nbt_aa_zh.py`、`assets/a2i_post.py`、`assets/a2i_activate.py`、`assets/nbt_aa_driver.py`、`assets/nbt_aa_find.py`、文档与汉化补丁：

- 授权：**GPL-3.0-only**（见 [LICENSE](LICENSE)），与上游保持一致以便组合分发。

## 5. 不含的内容

本仓库不含 BMW AG 的任何原厂固件、升级包、密钥或受版权保护的文件，也不含任何车辆的 root 密码。车机 SSH root 权限需由使用者自行取得。

BMW、iDrive、Android Auto、CarPlay 分别为 BMW AG、Google LLC、Apple Inc. 的商标。本项目与上述公司及 Harman 无任何关联，未获其认可或背书。
