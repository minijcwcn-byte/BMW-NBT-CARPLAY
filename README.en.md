# NBT Android Auto / CarPlay — Chinese one-click installer

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)
[![Head unit: NBT only](https://img.shields.io/badge/Head%20unit-original%20NBT%20%C2%B7%20not%20EVO%2FCIC-orange.svg)](#requirements)
[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](#requirements)
[![Docs](https://img.shields.io/badge/Docs-%E4%B8%AD%E6%96%87%20%7C%20English-lightgrey.svg)](README.md)

Wired **Android Auto** and wired **Apple CarPlay** on the original BMW **NBT** head unit (**F-chassis**, QNX 6.5 / x86, 2012–2016), installed from a single double-click on Windows.

One ENET cable, one root password, one `.cmd`. Everything else is automatic: preflight checks, head unit discovery, payload write, byte-for-byte read-back verification, audio layer finalisation, iDrive restart. 3–6 minutes end to end.

This repository contains the **wrapper layer only**: the one-click pipeline, the Chinese UI localisation, and the audio-layer finalisation / activation client. The installer and payload themselves live upstream — see below.

---

## Relationship to upstream

Everything underneath comes from the open-source project [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto) by JayJay3071, which builds on `nbt_decoder` / `nbt_carplay` / `nbt_reset` by [valinet](https://github.com/valinet) and on NBT-AAD by [nanaisu](https://github.com/Sq00ky/Supra-iDrive6-Android-Auto).

This repository adds the three things upstream does not have:

| Addition | Files | What it solves |
| --- | --- | --- |
| One-click pipeline | `NBT-AA-Deploy.ps1`, `一键刷NBT.cmd` | Upstream needs a Python install, a venv and hand-typed arguments; here you double-click, and nothing is written to the car until all checks pass |
| Chinese UI | `assets/nbt_aa_zh.py` | Upstream ships EN/DE/FR/ES/IT/PT/RU only — a Chinese-language car stays English after install |
| Audio layer + activation | `assets/a2i_post.py`, `assets/a2i_activate.py`, `激活码激活.cmd` | CarPlay / AA audio bypasses Bluetooth and goes straight into the amplifier, ~150 ms voice latency |

**The upstream installer and payload are licensed under PolyForm Noncommercial 1.0.0 (no commercial use), so this repository neither contains nor redistributes those binaries.** They are fetched at runtime from the upstream official release, or supplied locally via `-PackageZip`. See [NOTICE.md](NOTICE.md).

This repository contains no BMW firmware, no keys and no copyrighted BMW files.

---

## Requirements

| Item | Requirement |
| --- | --- |
| Head unit | **Original NBT** (F-chassis, after CIC, before NBT Evo, 2012–2016) |
| Not supported | NBT Evo (different DSI library), CIC |
| System | QNX 6.5 / x86 |
| Prerequisite | **SSH root access** on the head unit and its root password (this tool does not enable SSH) |
| Cable | ENET Ethernet cable (the unit usually answers on `169.254.199.99`) |
| Phone | One phone, USB only — any Android device, or iPhone |
| PC | Windows 10/11 with PowerShell 5.1 or 7 |

**All F-chassis original NBT units work** — F18, F10, F11, F07, F20, F22, F25, F26, F30, F32, F35, F36, F15, F16 are all in scope.
The deciding factor is **whether the head unit is an NBT**, not the chassis code: the same chassis may have been specced with NBT Evo or CIC, and those are not supported. The tool runs a model preflight before writing and stops without touching the car if it is not an NBT.

> One cold boot accepts one phone family (Android **or** iPhone). Use "Reboot NBT" to switch. Wireless AA and wireless CarPlay are not supported.

---

## Three steps

**1. Connect.** ENET cable into the OBD diagnostic port, ignition to ON (engine off).

**2. Double-click `一键刷NBT.cmd`.** It asks once for the head unit address, three accepted forms:

```
Enter                 = auto-detect (direct ENET, the usual case)
169.254.79.184        = use this address
203.0.113.10:4022     = public port mapping / FRP tunnel (placeholder example)
```

Then it asks once for the root password (not echoed, never stored). After that it runs on its own: fetch payload → preflight → find the unit → model check → write → byte-for-byte read-back → audio layer → restart iDrive.

**3. Find the menu.** Multimedia → **Android Auto / CarPlay**.

If a preflight check fails it stops and states the reason — **not a single byte is written to the car**. Logs land in `_work\logs`.

---

## Command line

```powershell
.\NBT-AA-Deploy.ps1                       # default: asks for the address once
.\NBT-AA-Deploy.ps1 -Check                # prepare environment and payload, do not touch the car
.\NBT-AA-Deploy.ps1 -Offline              # use only local resources, never go online
.\NBT-AA-Deploy.ps1 -Ip 169.254.79.184    # fixed address
.\NBT-AA-Deploy.ps1 -Ip 203.0.113.10:4022 # public mapping / tunnel, host and port together
.\NBT-AA-Deploy.ps1 -EnglishUi            # keep the original English UI
.\NBT-AA-Deploy.ps1 -PackageZip D:\pkg.zip -NoRestart
```

`-Action` accepts:

| Action | Purpose |
| --- | --- |
| `auto` | Default, fully automatic install |
| `flash` | Legacy manual mode: ask for IP and password |
| `status` | Installed? Service running? |
| `perf` | Check stutter and audio metrics |
| `find` | Scan a subnet for the head unit (default `169.254.0.0/16`) |
| `logs` | Collect diagnostic logs |
| `uninstall` | Remove from the head unit |
| `reboot` | Restart iDrive |
| `net` | Inspect local NIC and link state |
| `gui` | Launch the upstream GUI (needs a full Python with tkinter) |
| `credits` | Print upstream credits |

Other parameters: `-Port 22`, `-User root`, `-Password xxx`, `-Gateway <ip>`, `-ScanCidr`, `-Auto`.

---

## How sound works

This build does **not** stream music over Bluetooth. The audio layer writes CarPlay / AA PCM straight into the amplifier, bypassing both Bluetooth and AUX: no stutter on navigation prompts, roughly 150 ms voice latency.

- **iPhone** — plug in the cable, keep it unlocked, tap Trust. First connection takes 2–3 minutes; audio comes over USB immediately.
- **Android** — plug in USB first, then connect Bluetooth (reversed order means no sound).

The audio layer is licensed per head unit via a signed `a2i.license` (HMAC-SHA256). The signing key is not in this repository and not in the customer package. After install the window prints:

```
Unit ID: 001CD721DB3E (source: head unit ...)
License: ok
```

If it prints `audio layer unlicensed` the picture works and the sound is muted: send the 12-hex unit ID to your provider, get a 20-hex activation code, run `激活码激活.cmd` and paste it. **No reflash required.**

> Classic failure mode: a VPN or virtual NIC answers ARP for the whole `169.254` range and the tool used to pick up a bogus gateway MAC, so codes never matched. This version only trusts ARP from the NIC the cable is plugged into. You can also pass the ID by hand:
>
> ```cmd
> 激活码激活.cmd 169.254.199.99 <code> 001CD721DB3E
> ```

Full design write-up (chain topology, why the layer is injected into `/bin/sleep`, FIFO on a RAM disk, pace control, `stat:` metrics): [docs/音频层原理.md](docs/音频层原理.md) *(Chinese)*.

---

## FAQ

**Login failed / wrong password.**
It is that specific car's root password, not a default. This tool ships no built-in credentials; pass it as the 4th argument or via `A2I_PASSWORD`.

**The head unit is not found.**
Run `-Action net` and check whether the NIC has a `169.254.x.x` address. If not, set it manually: `netsh interface ipv4 set address name="<nic>" static 169.254.199.100 255.255.0.0`. Or scan with `-Action find`.

**CarPlay does not react when plugged in.**
Keep the iPhone unlocked and tap Trust; the first connection takes 2–3 minutes, later ones 10–20 seconds. Turn the hotspot off — it was observed to drop USB roughly once a minute.

**No menu entry after install.**
`-Action reboot`, then `-Action status`, then check `_work\logs`.

**How do I roll back?**
`-Action uninstall` first. If that fails, restore from the factory backup of the head unit, or send `_work\logs` to your provider.

---

## License and disclaimer

- Code in this repository: **GPL-3.0-only** (see [LICENSE](LICENSE)), matching upstream so the two can be combined.
- Upstream installer and payload binaries: **PolyForm Noncommercial 1.0.0**, no commercial use; not distributed here, fetched from the official release.
- Third-party notices: [NOTICE.md](NOTICE.md).

**Disclaimer.** This is a hobby and research project. Flashing a head unit carries risk; back up first and only proceed if you understand the pipeline. The authors accept no liability for damaged hardware, data loss, voided warranty or any other loss. BMW, iDrive, Android Auto and CarPlay are trademarks of their respective owners. This project is not affiliated with, endorsed by or connected to BMW AG, Google LLC, Apple Inc. or Harman.

---

## Contact

Commercial installation, audio-layer activation codes and custom work: **[www.minijcw.cn](https://www.minijcw.cn)**

Technical issues go to the issue tracker; activation codes and quotes are not handled there.

## Credits

- [JayJay3071/nbt-android-auto](https://github.com/JayJay3071/nbt-android-auto) — installer, payload, AA/CarPlay main path
- [valinet](https://github.com/valinet) — `nbt_decoder`, `nbt_carplay`, `nbt_reset`
- [nanaisu / Supra-iDrive6-Android-Auto](https://github.com/Sq00ky/Supra-iDrive6-Android-Auto) — NBT-AAD
