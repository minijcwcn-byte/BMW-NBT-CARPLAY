# 安全策略

## 报告问题

**不要用公开 issue 报告安全问题。** 请通过以下任一方式私下联系：

- 官网：https://www.minijcw.cn
- GitHub：[@minijcwcn-byte](https://github.com/minijcwcn-byte) 的私信

请附上：问题描述、复现步骤、影响范围、你的车型与主机 I-Step（如相关）。收到后会尽快确认，修完之后在 CHANGELOG 里致谢（你要求的话可以匿名）。

## 范围

属于本仓库范围内的：

- 一键脚本中的命令注入、路径穿越、参数未校验（例如 `-Ip` / `-Gateway` / `-PackageZip` 被构造成危险输入）
- 下载的 payload 未校验完整性、或校验可被绕过
- 脚本以管理员权限运行时可能被利用的行为
- 文档中错误的操作指引，可能导致车机变砖

**不属于**本仓库范围的：

- NBT 主机固件本身的漏洞（找 BMW）
- 上游 Android Auto / CarPlay 主链路的漏洞（找 [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto)）
- 如何绕过车机 SSH 权限、如何获取 root 密码
- 刷机失败导致的变砖索赔 —— 见 README 免责声明

## 已知的、设计上的取舍

刷写类工具天然要拿到车机 root 权限并执行远程命令，这不是漏洞，是前提。所以本工具的所有远程命令都做了参数校验（IP 必须能被 `IPAddress.TryParse` 解析、网关必须是纯 IPv4），并拒绝把未校验的字符串拼进车机命令。

## 支持的版本

只对 `main` 分支的最新提交提供安全修复。旧 tag 不再回补。
