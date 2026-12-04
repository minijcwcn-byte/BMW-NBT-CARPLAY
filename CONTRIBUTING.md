# 参与贡献

欢迎 PR，尤其是**实测反馈**——这个项目最缺的不是代码，是「哪些车真的装成了」。

## 提交之前

1. 先在 [Discussions](https://github.com/minijcwcn-byte/BMW-NBT-CARPLAY/discussions) 说一声你要做什么，避免白写
2. 改动请聚焦一件事，别把「修 bug」和「重写排版」塞进同一个 PR
3. 在真车上验证过再提，纯静态改动除外

## 硬性要求

- **不要提交任何二进制**：`.so`、`.exe`、`.bin`、`.zip` 一律走 Release。CI 会拦。
- **不要提交密钥、授权文件、任何车辆的 root 密码**。CI 会拦。
- **不要提交真实公网 IP、域名、端口**。示例地址统一用 `203.0.113.10`（TEST-NET-3，RFC 5737 保留段）。
- **不要改上游协议行为**：`nbt_aa_driver.py` 只负责把参数传给上游安装器，落盘逻辑（`.tmp` → 回读 → 逐字节比对 → 改名）是上游的，不要在这里重写。
- 注释和提示文字用中文，跟现有风格保持一致；变量名、函数名用英文。

## 实测反馈怎么给

最有价值的一条贡献，是这句话加一张表：

```
车型：F18 528i 2014
主机：原厂 NBT，I-Step F020-15-07-504
手机：iPhone 16 Pro Max / iOS 18.3
结果：Android Auto ✔  CarPlay ✔  音频 ✔
异常：CarPlay 首次连接约 3 分钟，之后 15 秒
```

直接开一个 [适配报告 issue](https://github.com/minijcwcn-byte/BMW-NBT-CARPLAY/issues/new/choose)，我会汇总进 README 的适配表。

## 代码风格

- PowerShell：保持现有 `Say / Ok / Warn / Bad` 输出函数，不直接 `Write-Host` 上色
- Python：3.8+ 兼容，标准库优先，不引入新依赖（`paramiko` 除外，包里自带）
- 提交信息用 `feat:` / `fix:` / `docs:` / `chore:` 前缀

## 许可

提交 PR 即表示你同意以 **GPL-3.0-only** 授权你的贡献。若你的改动涉及上游代码，请确认其原始许可允许这样组合（见 [NOTICE.md](NOTICE.md)）。
