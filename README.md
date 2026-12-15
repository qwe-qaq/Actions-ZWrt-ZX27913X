# Actions-ZWRT — ZWRT 云编译流程

把 [qwe-qaq/Actions-OpenWrt-AN758X](https://github.com/qwe-qaq/Actions-OpenWrt-AN758X/tree/main) 的云编译流程，改写为面向 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 的 GitHub Actions 工作流。

ZWRT 是标准 ImmortalWrt 树（`v25.12.1` + Linux 7.3.8，`zte/zx279133` subtarget，兼容 ZX279133 / ZX279132），README 明确说明**无需额外脚本或自定义 defconfig**，`make menuconfig` 选机型即可出固件。因此本流程保留了参考仓库的「滚动缓存 + 预热 + 配置闭环校验 + 日志聚合 + 滚动 Release」骨架，把与 Airoha ponwrt 绑定的部分全部替换掉。

## 目录结构

```
.github/workflows/
  zwrt-build-reusable.yml   可复用构建主体（workflow_call）
  build-zwrt.yml            单机型入口（手动 / repository_dispatch）
  Build-ZWRT-all.yml        批量矩阵入口（按分支机型清单展开）
  warm-cache.yml            工具链预热 + 每周保活
  cache-clean.yml           缓存清理（rollover / backup / prefix / all / runs）
  pr-guard.yml              PR 的 ZFP 指令槽「登记·注册·销毁」闭环静态检查
scripts/
  zwrt-cache.sh             缓存助手：key / prefix / prepare / freeze / rollover / pack / unpack / status
  defconfig.sh              make defconfig 唯一调用口（失败不被管道吞掉）
  validate-config.sh        机型 / 关键包 / DEVICE_PACKAGES 闭环校验
  stamp-firmware.sh         sysupgrade 时间戳 + profiles.json / sha256sums 同步
  prepare-build-host.sh     runner 预装 Go / BPF / Python 注入（prebuilt 模式）
  prepare-rust.sh           runner Rust 工具链注入（prebuilt 模式）
  rust-prebuilt.mk          跳过 rust 自举的 HostBuild 覆盖
  patch-cargo-offline.sh    放宽 cargo --offline/--frozen
configs/
  profiles-next.txt            next 分支全量机型清单（16 个）
  profiles-next-wifi.txt       带 WiFi 机型（8 个）
  profiles-next-nowifi.txt     不带 WiFi 机型（8 个）
  extra-wifi.config          带 WiFi 机型专用 diffconfig
  extra-nowifi.config        不带 WiFi 机型专用 diffconfig
  extra.config.example       自定义配置的索引说明
```

## 与参考流程的对应关系

| 参考（AN758X / ponwrt） | 本流程（ZWRT） |
| --- | --- |
| 源站 fork / pbs05/ponwrt，分支 master | 固定 `fxfall/ZWRT`，分支 `next` 进缓存前缀 |
| SoC `an7581` / `an7583` 选择 | 固定 `CONFIG_TARGET_zte_zx279133`（两个 SoC 共用 subtarget），机型不进缓存 key |
| 12 份 `configs/<profile>.config` diffconfig | 按 ZWRT README「方式二」现生成最小 `.config`，可选 `extra_config` 追加差异 |
| `CONFIG_TARGET_DEVICE_airoha_${SOC}_DEVICE_${PROFILE}` | `CONFIG_TARGET_zte_zx279133_DEVICE_${PROFILE}` |
| `diy-part1.sh` / `diy-part2.sh` / FTTR 私库 / 加密增强 | 全部移除；可选 `configs/extra.config` 与 `files/` 覆盖 |
| PON 关键包 / 状态插件 / LED 校验 | NPU / SEC / 控制包与 `DEVICE_PACKAGES` 闭环校验（`validate-config.sh`） |
| `ponwrt-<源站>-<分支>-<SoC>-<host_mode>-<commit>` | `zwrt-<源站>-<分支>-<subtarget>-<host_mode>-<commit>` |
| Release 滚动 tag `ponwrt-...` | `zwrt-zx279133-<profile>-<host_mode>-<branch>` |

保留下来的核心机制：双通道缓存（actions/cache + Release `cache-backup`）、`-early` 早期保存、`freeze` 冻结 build_dir host 戳、`prepare` 刷新非 target 戳、`CACHE_EXACT` 判定、旧代 rollover、dl 按周缓存、编译失败日志聚合与 artifact、sysupgrade 文件名时间戳、滚动 Release + 自动清理旧 run / 旧 tag。

## 部署

1. 新建（或直接推到 ZWRT 的 fork）一个仓库，把本目录内容作为仓库根。
2. 仓库 Settings → Actions → General → Workflow permissions 勾 **Read and write permissions**；`secrets.GITHUB_TOKEN` 自动可用，无需额外 Secret。
3. 首次使用按下面顺序跑，避免 350 分钟超时：

```
Warm Build Cache (ZWRT)  →  branch=next、host_mode=prebuilt
Build ZWRT (single profile) →  profile=机型、scope=firmware
```

4. 从 run 页的 **Artifacts** 或 Releases 取 `bin/targets/zte/zx279133/` 下的固件。

> 预热与主流程必须同 `branch`、同 `host_mode`：两者都进缓存前缀，不一致就会预热到另一条缓存线上白跑一趟。

> 上游 ZWRT 的 `master` 分支已删除，本流程统一用 `next`（ZWRT v4.0 / ZFP V4.0）：三个入口的 `branch` 只剩 `next` 一个选项，缓存前缀、dl 缓存 key、Release tag 里的分支段也固定为 `next`，机型清单只保留 `profiles-next*.txt` 三份。

## 输入项

**build-zwrt.yml**

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `branch` | next | ZWRT v4.0（ZFP V4.0）主线；master 分支已删除 |
| `profile` | zte_g7615av5 | 机型 `Target Profile`，清单见 `configs/profiles-next.txt` |
| `extra_config` | 空 | 自定义 diffconfig 路径，显式指定优先于自动套用 |
| `auto_extra_config` | auto | 按机型 WiFi 分组自动套 `extra-wifi.config` / `extra-nowifi.config`；`off` = 纯上游配置（带 WiFi 机型仍会强制开启无线） |
| `scope` | firmware | `toolchain-only` 只建缓存、不出固件 |
| `prebuilt_host` | true | `false` = Go/Rust/LLVM 从源码编译，首次 +1.5~2.5 小时 |
| `ignore_cache` | false | 跳过恢复强制重编，仍会存新一代 |
| `release_backup` | true | Release 长期缓存备份 |
| `upload_release` | true | `false` 只传 Artifact |
| `fw_ts_name` | true | 给 sysupgrade 加时间戳（同步 profiles.json / sha256sums） |
| `ssh` | false | 仅仓库所有者可开 tmate 调试会话 |

`Build-ZWRT-all.yml` 额外有 `wifi_group`（默认 `all`，可选 `wifi` / `nowifi`）、`profiles`（逗号/空格/分号分隔，留空或 `all` 展开所选分组全部机型）、`auto_extra_config`、`max_parallel`（默认 3）、`prune_release`（默认 true）；批量 job 只传 Artifact，由 `publish` job 聚合到固定 tag `zwrt-batch-<branch>`。

## WiFi 分组配置

`configs/` 里的机型清单与 diffconfig 都按「带 WiFi / 不带 WiFi」分开，单一数据源是三份 `next` 清单（全量 + wifi + nowifi），`auto_extra_config=auto` 时流程按机型自动套用对应配置：

| 分组 | 机型数 | 配置 | 典型机型 |
| --- | --- | --- | --- |
| 带 WiFi | 8 | `configs/extra-wifi.config` | `zte_g7615av5`（MT7916 Wi-Fi 6）、`zte_g7715v5`（QCN9224 Wi-Fi 7） |
| 不带 WiFi | 8 | `configs/extra-nowifi.config` | `zte_zxslc-sr1010`、`star_sg350h`、`zte_f7005tv3` |

**规则（按当前要求）**：带 WiFi 分组的机型，无线**一律开启，不管机型实测状态正常还是不正常**，不做机型特判。`configs/extra-wifi.config` 的 `WIFI_FORCE` 区块列出全量无线符号（`kmod-mac80211` / `kmod-cfg80211` / `kmod-mt7915e` / `kmod-mt7916-firmware` / `kmod-ath12k` / `ath12k-firmware-qcn9274` / `wpad-openssl` / `zte-wlan-caldata` / `iw` / `iwinfo`），由「Generate .config」步骤无条件补齐进 `.config` —— 即使 `auto_extra_config=off` 或用了自定义 `extra_config` 也照样生效。

不带 WiFi 配置**完全不出现无线符号**，只放通用诊断工具（`tcpdump` / `iperf3` / `ethtool-full` / `i2c-tools` / UBI/NAND 工具）。给错组会触发 `validate-config.sh` 的分组一致性 warning。

⚠ 已知后果（要求如此，接受）：给不对应硬件的机型写 `=y`，`make defconfig` 会静默剔除并报 `WARNING:`，个别符号可能把另一套无线栈拉进镜像。CI 侧不做机型级裁剪，最终以 defconfig 展开后的 `.config` 为准。

细节说明：

- **不再做机型特判**：`skyworth_sk-d849n-cu`（按需启用）、`zte_g7715v5`（Wi-Fi 7 / ath12k）、仅产 `initramfs.itb` 的机型等，一律套同一份 `WIFI_FORCE` 全量清单。
- `zte_g7615`、`zte_g7715v5`、`zte_f7615mv3` 等仅产 `initramfs.itb`，属带 WiFi 组但没有 sysupgrade 固件，时间戳脚本会提示而不改名。
- 新增机型若没登记进 `profiles-next-wifi.txt` / `profiles-next-nowifi.txt`，流程按「不带 WiFi」处理并给 warning，同时提示补登清单（全量清单也要同步）。

想自定义：复制一份改名为 `configs/extra.config`，在 `extra_config` 里填该路径（显式指定优先）；想关掉自动附加配置用 `auto_extra_config=off`（带 WiFi 机型的无线强制补齐不受影响）。批量构建选 `wifi_group=wifi` / `nowifi` 只编对应那一组，且显式 `profiles` 列表会与所选分组取交集并提示被剔除的机型。

## 构建流程（zwrt-build-reusable.yml）

```
释放磁盘（删预装大件 + 8G swap；依赖按 ZWRT README 安装）
→ clone fxfall/ZWRT --depth=1
→ 算 key = zwrt-fxfall-ZWRT-<分支>-zx279133-<host_mode>-<40位提交号>
→ 恢复缓存（actions/cache → Release 备份）→ prepare（刷新 stamp / tmp/.build）
→ 恢复 dl 周缓存 → feeds update/install
→ 判定 WiFi 分组 → 生成 .config（README 方式二）+ 自动/显式附加配置 + files 覆盖
→ 带 WiFi 机型按 WIFI_FORCE 区块强制补齐无线全量符号（不分机型状态）
→ prepare host（Go/BPF/Python、Rust）→ cargo 离线补丁
→ make defconfig + validate-config.sh 闭环校验
→ tools/toolchain download + install（缓存命中则跳过）→ -early 保存缓存
→ make download（3 次重试）→ 编译前存 dl 缓存
→ make -jN（按可用内存定并发；失败取首个失败子目录 V=s 重跑、聚合日志）
→ 存正式缓存 + Release .tzst 备份
→ 整理 bin/targets/zte/zx279133/ → sysupgrade 加时间戳 → 静态自检包检查
→ Artifact + 滚动 Release（含 sha256、实机自检命令、脱敏提醒）
→ cache-rollover 删旧代
```

## 关键校验

- **机型**：`CONFIG_TARGET_zte_zx279133_DEVICE_<profile>=y` 与 `tmp/.targetinfo` 里的 `Target-Profile: DEVICE_<profile>` 双重校验；机型名写错或分支不匹配在编译前就失败。
- **关键包**：`kmod-zte-npu`、`kmod-zte-fnoffload`、`zte-core`、`zx-sec-ctl`、`kmod-npu-tun`、`kmod-nf-flow`、`kmod-nft-offload` 必须仍在 `.config`（由 `target/linux/zte/image/Config.in` 与 `target.mk` 自动 select，defconfig 静默剔除时提前点名）。
- **DEVICE_PACKAGES 闭环**：解析 `tmp/.targetinfo` 的 `Target-Profile-Packages`，处理 `-pkg` 减项、`pkg:variant`、`~pkg`，符号整个缺失就失败，避免镜像组装阶段才报缺包。
- **WiFi 分组一致性**：不带 WiFi 机型的 `.config` 若出现 `kmod-mt7915e` / `kmod-ath12k` / `wpad-openssl` 等无线包 → warning；带 WiFi 机型 defconfig 后一个核心无线符号都检不出 → 提示「CI 已强制写入但被上游剔除」，可核对 `.targetinfo` 与 defconfig 的 `WARNING:` 汇总。只提醒不硬失败。
- **ZFP 自检链路**：`next` 分支提示 `/usr/sbin/zwrt-ppu-selftest`；CI 只做静态验收，实机必须跑 `zwrt-ppu-selftest --all` / `--all --json`。

## PR 门禁（pr-guard.yml）

对触及 `zfp` / `ppu` / `zx279133-np.c` / `zx279133.h` / `patches-7.3` 等微码路径的 PR，输出「登记 → 注册 → 销毁」矩阵：

| 环节 | 静态依据 |
| --- | --- |
| 登记 | 台账 / ZFP 指令槽申请表 / `docs/new-device-and-pr-guide.md` 同步更新；禁新增 `D-23+` 编号与 `< 8192` 黄金区硬编码 PC |
| 注册 | `ZFP_<MOD>_PC` / `_WORDS` 宏、`static_assert`（4 指令对齐、防重叠防越界）、`-ESTALE` 原子覆写 |
| 销毁 | `usleep_range(10, 20)` 排空 + 100% 刷回 `IDLE`（`0x0018000000000040ULL`） |

默认只发 `::warning::` 与 Summary；把 `env.STRICT` 改成 `'true'` 即升级为硬门禁。补丁 0-offset / 7 包边界 / 首版机型 `IMAGES :=` 仅 `initramfs.itb` 红线在 Summary 里一并提示。

## 已知限制与注意事项

- 免费 runner 单次上限 6 小时（job 350 分钟），冷编译工具链 + 全量 kmod 大概率超时，务必先预热；仍超时就精简 `extra.config`。
- `USE_CCACHE` 默认 false，缓存路径里的 `.ccache` 多数时候是空目录；要开需在 `zwrt-build-reusable.yml` 与 `warm-cache.yml` 同步改 `env` 并补装 `tools/ccache`，否则命中旧缓存会报 `ccache: not found`。
- 单机型 Release 是滚动页且 sysupgrade 带时间戳，历史资产会累积，靠 `Remove old releases` 与 `cache-clean.yml` 兜底；批量流程有 `prune_release`。
- 部分机型（如 `zte_g7615`、`zte_g7715v5` 某些阶段）**只产 `initramfs.itb`**，没有 `squashfs-sysupgrade.bin` 是正常的，`stamp-firmware.sh` 会提示"没有 sysupgrade 固件"而不改动任何文件名。
- CI 无法运行实机自检；`zwrt-ppu-selftest` 的 9 大测试域、`zte-onu-diag snapshot` 必须在设备 SSH 上执行。公开发帖前请先脱敏光猫 SN、LOID / Password、PPPoE 宽带账号密码、公网 IP 与真实 MAC 后三段，切勿上传未脱敏的 `parameter tags` 或整机编程器备份。
- 刷机有变砖风险，按 ZWRT `docs/README.md` 先备份原厂 flash 与 PON / 校准数据。

## 致谢

- [P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt) — CI 模板
- [VIKINGYFY/OpenWRT-CI](https://github.com/VIKINGYFY/OpenWRT-CI) — 滚动构建缓存方案
- [qwe-qaq/Actions-OpenWrt-AN758X](https://github.com/qwe-qaq/Actions-OpenWrt-AN758X) — 本流程的骨架与脚本蓝本
- [fxfall/ZWRT](https://github.com/fxfall/ZWRT) — 源码与机型/构建规范
