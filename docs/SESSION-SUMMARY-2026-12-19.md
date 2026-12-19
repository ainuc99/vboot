# vboot 修改代码与流程复核 + 本次会话总结（2026-12-19）

> 复核对象：vboot 主分支 `main`（本地领先 `origin/main` 5 个提交，未推送）
> 复核日期：2026-12-19 深夜

---

## 1. 修改点复核清单（逐项对源码核实）

| # | 修改点 | 现状 | 核实结果 |
|---|---|---|---|
| C1 | `ventoy_check_official_device` 官方强校验删除 | `grep -c` = 0 | ✅ 已删净 |
| C2 | `vt_find_iso_part` 标记自动探测（`/ventoy/ventoy.json` 或 `/vboot/vboot.json`） | 4 处实现 + 命令注册（6897 行） | ✅ 写 `vtoy_iso_part`/`vtoy_iso_disk` 环境变量；fail 时 unset，cfg 走停住提示路径 |
| C3 | `ventoy_load_part_table` 去掉 `(disk,1)` 校验 + part_size 动态化 | 无 `dev`/P1 校验；slot0=实际 ISO 分区，slot1=0 | ✅ 两处载入点（5017/5091）一致 |
| C4 | vlnk 跳过规则按实际 ISO 分区号 | `partition->number == g_vtoy_iso_part_no`（1585 行） | ✅ 去掉了 `number<2` 常数 |
| C5 | `ventoy_compatible` 语义 | 无标记兜底残留（grep=0），已回退上游语义 | ✅ `a034746` |
| C6 | OS 参数以 ISO 盘派生 | 随 C3 自然成立 | ✅ 无附加代码 |
| C7 | `vtoy_efi_part` 用 `$root` | cfg 2571 行 `set vtoy_efi_part=($root)` | ✅ |
| C8 | `VTOY_CMD_CHECK` 32MB 硬编码 | def.h 非零检查 + 两处调用切 slot0（2774/4248） | ✅ |
| 构建 | install.sh prefix | 5 处全部 `' /grub'`（grep=5） | ✅ |
| 运行流 | grub.cfg 主流程 | `vt_find_iso_part` 调用存在；tftp 分支删除 | ✅ |
| 打包 | `deploy/cpio-pack/mkcpio.sh` 离线重建双 cpio | 构建产物与实测一致；vtchmod 自建、上游工具集齐 | ✅ |

## 2. 错误可能性清单（含已定位/未定论）

1. **修改版 KVM 桌面黑屏（已定位确认，已修复部署物）**：ESP 上部署的 `ventoy.cpio` 是**取证期改过的测试包**——`sbin/init` 顶部含 `exec </dev/ttyS0 >/dev/ttyS0 2>&1` 串口重定向（该包内 grep `ttyS0` = 4），把所有控制台输出硬抓到串口，VGA 因此黑屏；标准版（用户 VHD）用原装注入包无此重定向，故能正常显示到桌面。仓库 vendored 树与重建产物均为 0 残留。**处置：ESP 已换回仓库正式重建包；重跑修改版桌面验收应恢复可见。**
2. **`grub_platform` 告警**（已观察，未定论）：串口出现一次 `error: can't find command 'grub_platform'`，cfg 仅在 `[ "$grub_platform" … ]` 里引用，理论不该当命令执行；怀疑与 `normal` 模块加载时机或 cfg 行解析有关，影响面未知。
3. **`serial` 终端模块缺失**（已观察，未定位）：`vtoy_display_mode=serial` 时报 `terminal 'serial' isn't found`。模块列表含 `serial`，故疑点在模块名/ventoy 补丁的 term 注册；GUI 路径不受影响。
4. **菜单条目渲染空白**（已观察）：gfxmenu 下菜单框/选中栏渲染而条目文字常不渲染（底栏文字正常）。theme.txt 无字体指令、font 已 loadfont。暂以零按键默认镜像路径绕过，未定位根因。
5. **手搓 FAT16 VTOYEFI 分区不被 OVMF/grub 识别**（已定位，未完全闭环）：两次踩坑——partition table 与格式化偏移错位（ghost 分区）；mformat BPB `hidden` 字段错（应为 P2 起始扇区 33488896）。最终改用 mkfs.vfat 于 loop 分区设备，此前实现均以宿主 fake 介质为主，真实安装件（用户 VHD）始终可读。
6. **动态链接工具**（已定位，未修）：`vblade_32/64`、`unsquashfs_32/64`、`veritysetup32/64` 上游预编译件为动态链接，加密/特殊 FS ISO 路径可用，普通路径不受影响；需静态重建。
7. **compat 回退后 Native 模式缺失**（已共识）：原封 ISO 走注入路径为正确行为；VentoyWeb 处理过的 ISO 仍可直启。
8. **构建前置**（已定）：autopoint 依赖、GCC≥12 需 `--disable-werror`、tarball 叠加配方（见 `deploy/UPSTREAM.txt`）。

## 3. 实测结论矩阵（哪一步证明了什么）

| 场景 | 结果 | 证据 |
|---|---|---|
| 标准原版 ventoy（用户 VHD）+ Ubuntu ISO（F2 浏览） | ✅ 用户确认到桌面 | `uv1..uv4` 序列 + 用户"到桌面了" |
| 修改版跨盘自动识别 | ✅ `vtoy_iso_part=(hd1,1)` exFAT 枚举/镜像选取 | grub `set` 变量截图 |
| 修改版链到内核注入 | ✅ 内核执行注入 init（127/vtoydump 均发生在其后）+ systemd 用户态 | `shotF08`/`uv12` 类帧 |
| 修改版到桌面 | ❌ 黑屏未证实 | 用户窗口观察 |
| arch ISO 对照 | 未独立跑通至桌面 | 早期阶段曾到内核 panic |

## 4. 收尾建议（下一步最小路径）

1. 修改版桌面验收重跑：ESP 注入包已换正式构建（黑屏根因已除）；同一 KVM 双盘脚本
   `runM.sh` 直接复用，验收标准 = 用户窗口目视 + screendump 桌面帧，二者齐才算过。
2. `grub_platform` 告警与菜单条目渲染空白两个未定位项，用 A/B（仅换 BOOTX64/cfg）
   隔离后续查。
3. 测试产物全部在 `/tmp/vboot-test/`；仓库源码/文档已 local 提交（未推送）。

---
*Written per "最后复核一下修改代码和流程，检查错误可能性，写入本次总结"*