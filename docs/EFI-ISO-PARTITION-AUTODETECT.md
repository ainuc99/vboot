# vboot：EFI/ISO 分区强绑定解耦 —— 现状分析与自动识别设计

- 版本：v0.2（分析稿；§6/§7 已实现并实测，见 §12 实现状态）
- 日期：2026-12-19
- 基准：vboot 仓库 vendored 源码（= ventoy 1.1.12）+ 上游 ventoy GitHub（master = 1.1.19）
- 上游获取路径：`https://github.com/ventoy/Ventoy`（浅克隆于 `/tmp/ventoy-upstream`，
  另在 `/tmp/ventoy-1.1.12` 建了 v1.1.12 tag 的 worktree 做版本对照）

---

## 1. 目标

去除 ventoy 启动时对 EFI 分区与 ISO（数据）分区的**强绑定**（同盘、固定分区号、
固定布局/卷标/MBR 指纹的校验），改为：

1. **自动识别**：启动时按分区内容（标记文件）在任意盘、任意分区上找到 EFI 分区与
   ISO 分区，不再要求二者同盘或位于固定分区号。
2. **共用 ESP**：vboot 的 EFI 引导文件可以放进一个已有 ESP，与其它系统（Windows
   bootmgfw、发行版 grub 等）的 EFI 引导文件共存，不独占 ESP、不强占
   `\EFI\BOOT\BOOTX64.EFI`。

---

## 2. 现状基线

- `vboot` 仓库 = 上游 ventoy 1.1.12 的 `GRUB2/MOD_SRC/grub-2.04` vendored 完整 grub 树
  + 少量自定义 README/install.sh。
- 全树 diff 结论：`grub-core/ventoy/` 与 `include/grub/ventoy.h` 与上游 1.1.12
  **逐字节一致**（唯一差异是 `miniz.c` 的纯排版改动）。即：README 声称的
  "no partition restrictions and flexible usage" 目前**尚未在代码中实现**，存量代码
  仍是原版 ventoy 的强绑定版本。
- 上游 master（当前 1.1.19）的强绑定点与 1.1.12 **完全相同**（见 §4 对照），因此
  "先解耦、再升级"与"先升级、再解耦"两条路线面对的代码结构一致。用户已确认本仓库
  可以升级到 ventoy 最新版，§7 给出升级路径。

---

## 3. 启动链路全景（UEFI）

```
UEFI 固件
  └─ 加载 ESP 上的 BOOTX64.EFI (= grub-mkimage 产物，vboot 侧叫 grubx64_real.efi)
       │   ◄── 构建期注入: --prefix '(,2)/grub'     ★绑定①（构建期）
       │       → $prefix 被写死为“同盘第 2 分区上的 /grub 目录”
       └─ grub 内核从 $prefix 找到 /grub/grub.cfg 并执行（normal.mod）
            │   grub.cfg 主流程（上游 INSTALL/grub/grub.cfg）:
            │     vt_device $root vtoy_dev                 # 从 $root 解析盘名（如 hd0）
            │     set vtoy_path=($root)/ventoy             # 工具目录 = EFI 分区 /ventoy
            │     set vtoy_iso_part=($vtoy_dev,1)          ★绑定②（运行期）ISO=同盘P1
            │     set vtoy_efi_part=($vtoy_dev,2)          ★绑定②（运行期）EFI=同盘P2
            │     vt_load_part_table $vtoydev              ★绑定③（C 层强校验，见 §4.3）
            │     vt_load_plugin $vtoy_iso_part            # 读 /ventoy/ventoy.json
            │     vt_list_img  $vtoy_iso_part  ...
            └─ 用户选 ISO → vt_..._menu / vt_vcfg / chainloader
                 └─ ventoy_x64.efi (链式第二级，处理 isoefi/memdisk, 注入 os_param)
```

链式第二级 `ventoy_${arch}.efi` 与工具集（`vtoyutil`、`iso9660/udf` 驱动、
`wimboot`、`ventoy_efiboot.img.xz`、`common_bcd.xz` 等）都在 EFI 分区
`/ventoy/` 目录（上游 `INSTALL/ventoy/` 部署物）。

上游标准磁盘布局（由 Ventoy2Disk 安装器建立，C 校验代码推断 + 安装器行为）：

```
Partition 1 (数据/ISO):  起始扇区 2048 (1MB), /ventoy/ventoy.json + ISO 文件
Partition 2 (EFI):      32MB (65536 扇区) FAT, 卷标 VTOYEFI, 紧接 P1
                         /EFI/BOOT/BOOTX64.EFI, /grub/grub.cfg+themes+fonts,
                         /ventoy/ 工具集
预留带: 1MB 区域(扇区 4~2047) + MBR 引导码内的版本/盘签名指纹
```

---

## 4. 强绑定清单（代码事实）

### 4.1 构建期：mkimage 前缀写死分区 2

`src/grub-2.04/install.sh`（vboot 本仓库，与上游 `GRUB2/MOD_SRC/grub-2.04/install.sh`
完全一致的残留脚本）：

```sh
grub-mkimage ... --prefix '(,2)/grub' --output .../grubx64_real.efi --format 'x86_64-efi' ...
```

x86_64、i386、arm64、mips64el 四个分支全部写死 `'(,2)/grub'`。含义：无论 EFI 文件
放在什么盘、什么分区，grub 内核永远去"**被加载盘的第 2 分区**"找 `/grub/grub.cfg`。
这是"EFI 分区 = 同盘第 2 分区"绑定的根源。

> 上游 master（1.1.19）同处不变，仍是 `--prefix '(,2)/grub'`。

### 4.2 运行期：grub.cfg 写死同盘 P1/P2

上游 `INSTALL/grub/grub.cfg` 主流程（1.1.12 约 2500-2545 行；master 2591-2608 行
**逐行同构**）：

```cfg
vt_device $root  vtoy_dev
if [ "$prefix" = "(ventoydisk)/grub" ]; then
    set vtoy_path=(ventoydisk)/ventoy
else
    set vtoy_path=($root)/ventoy
fi
set vtoydev=$vtoy_dev
set vtoy_iso_part=($vtoy_dev,1)     # ★ ISO 分区 = 同盘第 1 分区
set vtoy_efi_part=($vtoy_dev,2)     # ★ EFI 分区 = 同盘第 2 分区
...
vt_load_part_table $vtoydev         # ★ 触发 C 层官方设备强校验
```

- ISO 分区与 EFI 分区必须**同盘**，且固定在 P1/P2。
- 唯一的例外路径是 PXE（`vtoy_dev=tftp` 时按 `hd0..3` 遍历找
  `(hdN,2)/ventoy/ventoy.cpio`，找到后仍硬编码 `(hdN,1)`/`(hdN,2)`）。

### 4.3 C 层：`ventoy_check_official_device` 官方设备强校验

`src/grub-2.04/grub-core/ventoy/ventoy_cmd.c`（行号以 vboot 仓库为准；master 中
该函数仍在，调用/定义共 2 处）：

| 位置(约) | 校验内容 | 失败后果 |
|---|---|---|
| 576-578 | `(disk,2)` 必须存在 `/ventoy/ventoy.cpio`、`/grub/localboot.cfg`、`/tool/mount.exfat-fuse_aarch64` | `NOT a standard Ventoy device` 卡死 |
| 585-589 | 非 EFI 平台才放行的 `(ventoydisk)` 兜底路径 | 同上 |
| 610-615 | `(disk,2)` 文件系统必须 FAT | 同上 |
| 619-622 | P1 必须是第 1 分区且起始扇区 = 2048（1MB） | 同上 |
| 646-668 | P2 必须紧接 P1、长度恰为 65536 扇区（32MB） | 同上 |
| 664-681 | `(disk,2)` FAT 卷标必须以 `VTOYEFI` 开头 | 同上 |
| 699-703 | MBR 前 0x30 字节 + 0x190-0x1A0 共 16 字节必须等于 ventoy 安装器写入的引导码指纹 `g_check_mbr_data`（55-60 行定义，含 `"VT\0Ge\0HD\0Rd\0 Er\r"` 特征） | 同上 |
| 530-543 | `ventoy_set_check_result`：失败弹 "This is NOT a standard Ventoy device and is NOT supported"，并提示去 ventoy.net 按官方流程安装 | — |

调用点：`ventoy_load_part_table`（5074 起）先读整盘扇区 0 进 `g_ventoy_part_info`，
再打开 `(disk,1)` 调用 `ventoy_check_official_device`（5101-5108），最后把
`g_ventoy_disk_part_size[0..1]` 填成 P1/P2 大小。

> 推论：**不经过 Ventoy2Disk 安装器写入 MBR 指纹与官方布局的盘，一律被这个检查
> 拒绝**——这正是"EFI/ISO 强绑定"最硬的一道闸。

### 4.4 C 层：版本兼容校验 `vt_check_compatible`

`ventoy_cmd.c:1472` `ventoy_cmd_check_compatible`（cfg 命令 `vt_check_compatible`）：

1. 检查 `(loop)/ventoy.dat` 或 `(loop)/VENTOY.DAT`（loop = 正在启动的 ISO）；
2. 否则直接读盘的**扇区 64 起 1KB（32KB 偏移，预留带）**，在偏移 318-703 区间
   内查找字符串 `"VENTOY COMPATIBLE"`（`include/grub/ventoy.h:26` 定义）。

该串由 Ventoy2Disk（或 VentoyWeb 的 "Ventoy Compatible" 处理）写入盘预留带，指示
"此盘是官方安装、可信任兼容"。`ventoy_compatible=NO` 时 grub.cfg 全面走**注入式**
路径（`vt_grub`/wimboot 兜底、`ventoy_unix.cpio` 注入 initrd 等），兼容模式关闭。
这是绑定④：EFI 侧与"官方写过的盘"之间的版本/来源绑定。

### 4.5 C 层：其余分区号硬编码

| 位置 | 内容 | 影响 |
|---|---|---|
| `ventoy_cmd.c:1660-1672` `ventoy_vlnk_iterate_partition` | `if (partition->number < 2 && SelfSig == *pSig) return;` 按"分区号 < 2 + MBR 盘签名"跳过本盘 P1/P2 | vlnk 插件（Ventoy 快捷方式）在自动识别后会把真实 ISO 分区错当 vlnk 目标或漏掉目标分区 |
| `ventoy_cmd.c:476-490` `ventoy_get_vtoy_partsize` + `g_ventoy_disk_part_size[2]`（5115） | 只缓存 P1/P2 大小 | `ventoy_unix.c:1050` 把 `part1_size` 填进注入内核的 `ventoy_image_desc`，OS 侧据此重建 ext 分区认识 |
| `ventoy_cmd.c:3050-3074` `ventoy_get_disk_guid`；`ventoy_unix.c:1051-1052`、`ventoy_cmd.c:3211/3246`、`ventoy_windows.c` 同类 | 盘 GUID/签名取自 MBR BootCode 0x180/0x1B8（Ventoy2Disk 写入的盘签名） | OS 侧（dracut `ventoy` 脚本 / Windows 驱动）引导后按 盘签名+分区ID+路径 重定位 ISO——字段本身是"运行时从实际 ISO 文件所在盘派生"的，**不换协议**，只要继续填真实 ISO 盘数据即可（见 §6.6） |
| `ventoy_cmd.c:4234` `vt_check_mode` | 检查 memdisk/grub2/wimboot 模式文件改名后缀 | 与分区绑定无关，保留 |
| `ventoy_def.h:1219` `VTOY_CMD_CHECK(a)`（**实现期补发现**） | `if (33554432 != g_ventoy_disk_part_size[a]) ventoy_syscall0(exit)` —— 硬编码"分区 2 必须恰为 32MB(65536 扇区)"，`vt_list_img`（2880 行处）与 `vt_dynamic_menu`（4354 行处）调用 `VTOY_CMD_CHECK(1)`；不符即退出 grub | 该宏是除官方设备校验外的第二条 32MB 强绑定，解耦时必须一并改 |

### 4.6 上游 1.1.12 vs master 对照小结

| 绑定点 | 1.1.12（vboot 现状） | master（1.1.19） |
|---|---|---|
| mkimage `--prefix '(,2)/grub'` | 有 | 有（不变） |
| cfg `vtoy_iso_part=($vtoy_dev,1)` / `vtoy_efi_part=($vtoy_dev,2)` | 有 | 有（不变） |
| `ventoy_check_official_device` | 有 | 有（不变） |
| `vt_check_compatible` 预留带版本串 | 有 | 有 |
| vlnk 跳过 P1/P2 | 有 | 有 |

结论：**解耦改造在任何版本基线上都是同一组修改点**，先升级后改造不会废弃任何
分析结论。

---

## 5. 本仓库缺失、需从 ventoy GitHub 补齐的文件

vendored 树只有 grub 源码，**没有任何运行期配置与部署物**。要从上游获取：

| 上游路径 | 部署目标 | 作用 |
|---|---|---|
| `INSTALL/grub/grub.cfg` | EFI 分区 `/grub/grub.cfg` | 主菜单/启动链（强绑定核心所在） |
| `INSTALL/grub/{checksum,debug,hwinfo,keyboard,menulang,power,localboot}.cfg`、`menu/`、`distro/`、`help/` | EFI 分区 `/grub/` | F2-F6 各功能页 |
| `INSTALL/grub/fonts/`、`INSTALL/grub/themes/` | EFI 分区 `/grub/` | 字体/主题 |
| `INSTALL/ventoy/`（`ventoy_x64.efi`、`vtoyutil_*.efi`、`iso9660_*.efi`、`udf_*.efi`、`ventoy_efiboot.img.xz`、`wimboot.*.xz`、`vtoyjump*.exe`、`common_bcd.xz`/`common_bootmgr.xz`、`ventoy_unix.cpio`、`dragonfly.mfs.xz`、`ipxe.krn` 等） | EFI 分区 `/ventoy/` | 链式第二级与注入工具 |
| `INSTALL/EFI/BOOT/`（`BOOTX64.EFI` 等） | ESP `/EFI/BOOT/`（或按 §6 重新命名） | 一级入口 |
| `INSTALL/grub/*-efi/`、`*-pc/` 模块目录 | EFI 分区 `/grub/` | grub 外部模块 |
| `GRUB2/buildgrub.sh` | 构建脚本 | 全包构建（vboot 现只有 vendored install.sh） |
| `INSTALL/ventoy_pack.sh`、`INSTALL/tool/` | 打包工具 | /ventoy 目录打包 |
| `INSTALL/Ventoy2Disk.sh` + `Ventoy2Disk_X64.exe` 等 | 安装器 | 分区建立/MBR 指纹写入（解耦后可退役，见 §6.5） |
| `INSTALL/ventoy/version`、plugin 语言文件 | — | 版本与多语言 |

获取命令：

```bash
git clone --depth 1 --filter=blob:none https://github.com/ventoy/Ventoy /tmp/ventoy-upstream
cd /tmp/ventoy-upstream && git sparse-checkout set --no-cone INSTALL GRUB2
# 需要 1.1.12 对照时：
#   git fetch --depth 1 origin refs/tags/v1.1.12:refs/tags/v1.1.12
#   git worktree add /tmp/ventoy-1.1.12 v1.1.12
```

> 本次分析已在 `/tmp/ventoy-upstream`（master=1.1.19）与 `/tmp/ventoy-1.1.12`
> 两个 worktree 上完成上述获取与对照，文档中的 cfg/C 层行号均按实际文件核实。

---

## 6. 解耦设计（自动识别 + 共用 ESP）

### 6.1 识别模型：内容标记代替位置/指纹

| 角色 | 识别标记（分区根目录下） | 约定 |
|---|---|---|
| ISO（数据）分区 | `/ventoy/ventoy.json`（兼容上游）+ 可选 vboot 自有 `/vboot/vboot.json` | 含标记即视为 vboot 数据分区；多盘时取第一个命中 |
| EFI/配置分区 | 不扫描 —— 它就是 **grub 自身被加载的分区**（`$root`/`$cmdpath`） | EFI 文件放哪个 ESP，EFI 分区就是哪个，天然支持共用 |

原则：EFI 侧定位靠"我从哪里被加载"（固件已告诉我们），数据侧定位靠"哪个分区带
标记"。**不读卷标、不校验分区号、不比对 MBR 指纹、不要求同盘**。

### 6.2 构建层改造（★绑定①解除）

`src/grub-2.04/install.sh` 四个分支的 `--prefix '(,2)/grub'` 改为不带盘/分区号：

```sh
grub-mkimage -v -d "$INSTALL/lib/grub/x86_64-efi" \
  --prefix '/grub' --output .../vbootx64.efi --format 'x86_64-efi' \
  --compression 'auto' $all_modules_uefi
```

`/grub`（root 相对）在 EFI 平台上解析为"$root 上的 /grub"。**已读码确证**
（`grub-core/kern/main.c` 的 `grub_set_prefix_and_root`）：EFI 内核从嵌入的 prefix
模块取设备与路径；当 prefix **不含设备部分**且固件提供了 boot location
（`grub_machine_get_bootlocation`，即 EFI 文件所在分区）时，直接以该分区为 root
（`if (!device && fwdevice) device = fwdevice;`）——于是 **EFI 文件在哪，配置就在哪**，
**无需 embed.cfg**（vboot 实现为裸 `--prefix '/grub'`，QEMU 实测通过）。

### 6.3 运行期 grub.cfg 改造（★绑定②解除）

主流程替换（等价于上游 grub.cfg 2500-2545 行）：

```cfg
# EFI 分区 = prefix 所在分区（grub 内核已把 root 设好）
set vtoy_efi_part=($root)
set vtoy_path=($root)/ventoy
vt_device $vtoy_efi_part vtoy_dev

# ISO 分区 = 全盘扫描标记（新命令 vt_find_iso_part，见 §6.4），
# 不再限定同盘 P1
vt_find_iso_part
if [ -z "$vtoy_iso_part" ]; then
    echo "No vboot data partition found (need /ventoy/ventoy.json)."
    ...   # 按既有失败风格：停住提示 + 按键重启
fi

# 分区表以 ISO 分区所在盘为准（OS 参数一致性，见 §6.6）
vt_load_part_table $vtoy_iso_disk
```

其余（plugin 加载、wimboot/vhdboot 双路径查找、菜单、F2/F4/F5/F6）不变——
`vtoy_iso_part`/`vtoy_efi_part` 是 cfg 层的单一事实来源，改赋值点即全局生效。

### 6.4 C 层改造清单（★绑定③④⑤逐点解除）—— 已实现

> 实现状态：全部完成并实测（commit `4234fc8`）；C3 的 slot 语义见 t 表下方说明。
> 实测补发现：除下表 C1-C7 外还有 **C8 = `VTOY_CMD_CHECK` 32MB 宏**（见 §4.5 表末行），
> 已一并解除（改为非零检查 + 调用点切 slot 0）。

| # | 位置 | 现行为 | 改造 |
|---|---|---|---|
| C1 | `ventoy_cmd.c` `ventoy_check_official_device`（558-703） | 官方设备强校验（§4.3 全套） | **整体删除或不再调用**；保留 `g_ventoy_part_info` 读取（OS 参数与 vlnk 还要用 MBR/GPT 数据） |
| C2 | 新增命令 `vt_find_iso_part`（注册进 `ventoy_register_all_cmd`） | 无 | 遍历 `grub_disk_dev_iterate` 所有盘 → `grub_partition_iterate` 所有分区 → 每分区 `grub_fs_probe` 后检查 `/ventoy/ventoy.json`（或 vboot 标记）存在；首个命中即 `grub_env_set("vtoy_iso_part","(hdX,N)")`、`vtoy_iso_disk=hdX`、`vtoy_iso_fs`。可选支持多盘/多命中时弹选择菜单（v1 先只取第一个） |
| C3 | `ventoy_load_part_table`（5074-5117） | 打开 `(disk,1)` 触发官方校验；`g_ventoy_disk_part_size[0..1]` 固定 P1/P2 | 删掉官方校验调用；`part_size` 改为动态记录"ISO 分区大小 + EFI 分区大小"（由 cfg 按 `vtoy_iso_disk`/`vtoy_efi_part` 传入）；参数 `diskname` 改接 `vtoy_iso_disk` |
| C4 | `ventoy_vlnk_iterate_partition`（1660-1672） | 跳过 `number < 2` 且盘签名匹配的分区 | 改为跳过"当前 `vtoy_iso_part`/`vtoy_efi_part` 实际分区"（比较 `partition->number` 与两分区号，不再用 1/2 常数） |
| C5 | `ventoy_cmd_check_compatible`（1472-1532） | 读预留带 `"VENTOY COMPATIBLE"` 版本串 | **保持原语义**（v0.1 曾提出"分区标记即 YES"，实测推理后被否，`a034746` 回退）：`YES` 表示 **ISO 本身** ventoy 兼容（含 `ventoy.dat` 或内嵌串），此时可直接启动 ISO 原生条目；原封 ISO 恒为 `NO`，走 `ventoy_unix.cpio` 注入路径（shim 全部从 `vtoy_path`/`vtoy_efi_part` = ESP 取，解耦布局已齐备）。**分区级标记不能替代 ISO 侧标记**——错置 YES 会让原封 ISO 跳过 initrd 注入、initramfs 阶段找不到 ISO |
| C6 | `ventoy_get_disk_guid`（3050）、`ventoy_fill_os_param`（3211/3246）、`ventoy_unix.c:1050-1052`、`ventoy_windows.c` 同类 | 盘 GUID/签名取 `g_ventoy_part_info`（即 `vt_load_part_table` 传入盘） | 不需要改代码——只要 C3 保证 `g_ventoy_part_info` 是 **ISO 分区所在盘**的分区表，衍生字段自动正确（见 §6.6） |
| C7 | `ventoy_load_efiboot_template`（500） | `%s/ventoy/ventoy_efiboot.img.xz` 用 `vtoy_efi_part` | 不变（cfg 已把 `vtoy_efi_part` 指向真实 EFI 分区） |

### 6.5 部署形态（共用 ESP）

解耦后不需要 Ventoy2Disk 的磁盘级安装动作（分区布局、MBR 指纹、预留带）。部署改为
**纯文件级**：

```
ESP（可已有，含 Windows/发行版引导）:
  /EFI/vboot/vbootx64.efi        ← vboot 主入口（不霸占 /EFI/BOOT/BOOTX64.EFI）
  /grub/grub.cfg, themes/, fonts/ ...     ← 上游 INSTALL/grub/ 内容
  /ventoy/ ...                   ← 上游 INSTALL/ventoy/ 工具集
  可选: efibootmgr -c -d <disk> -p <esp-no> -l '\EFI\vboot\vbootx64.efi' -L vboot
  可选: 需要接管整机默认引导时，才额外拷贝 vbootx64.efi → /EFI/BOOT/BOOTX64.EFI

数据盘（任意盘任意分区，exFAT/NTFS/ext4 皆可）:
  /ventoy/ventoy.json            ← ISO 分区标记 + 插件配置
  /ventoy/ventoy.disk.img.xz 等  ← 上游数据目录内容
  ISOs ...
```

注意点：
- ESP 上 `/grub`、`/ventoy` 目录名可能与其他 grub 安装冲突，可选全部收敛到
  `/vboot/` 前缀（cfg 与 mkimage prefix 同步改 `/vboot`）。
- 数据分区标记长期兼容上游 `/ventoy/ventoy.json`，使 vboot 可直接吃掉现有 ventoy
  数据盘（用户迁移成本为零）。
- 预留带 `"VENTOY COMPATIBLE"` 串可选由一个小工具写入（复用上游写入段逻辑），
  让 C5 继续走原版校验；v0.1 直接用标记文件方案即可。

**部署预生成物**（实现期补发现）：上游 `INSTALL/grub/` 目录**不含**运行时所需的
打包文件，部署到 ESP 前必须准备（上游由 Ventoy2Disk 安装器在部署时打包/带入）：

```bash
tar czf menu.tar.gz -C <deploy>/INSTALL/grub/menu .     # -> ESP /grub/menu.tar.gz
tar czf help.tar.gz -C <deploy>/INSTALL/grub/help .     # -> ESP /grub/help.tar.gz
# ventoy.cpio / ventoy_x86.cpio：注射路径 initrd 载荷（compat=NO 的 Linux
#   引导必需，缺失报 Can't open file .../ventoy.cpio + chain empty）。
#   两者都不是上游 git 内容，也不是发布包里的文件——上游打包管线生成。
#   本仓库已把重建所需全部上游物 vendored 进 deploy/cpio-pack/
#   （IMG/cpio、IMG/cpio_x86、BUSYBOX、预编译工具集），一键重建：
cd deploy/cpio-pack && ./mkcpio.sh        # -> ../INSTALL/ventoy/{ventoy,ventoy_x86}.cpio
```

`grub.cfg` 在 `ventoy_load_menu_lang_file` / F1 帮助页分别按 `$prefix/menu.tar.gz`、
`$prefix/help.tar.gz` 取用；缺包会报 `grub_file_open failed <(vt_menu_tarfs)/menu/*.json>`
且菜单语言失效（不影响主菜单与引导）。`ventoy.cpio`/`ventoy_x86.cpio` 缺失则选
ISO 启动时报 `Can't open file <ESP>/ventoy/ventoy.cpio` → `ventoy not ready` →
chain empty。另外注意 x86 包必须带全套工具（vtoytool→vtoydump、vtchmod、dmsetup
等），缺 `vtchmod64` 会让注入 initramfs 的 busybox 无执行位，最终 arch 内核恐慌
`Attempted to kill init! exitcode=0x00007f00`（127=命令未找到）；缺 `vtoytool`
则报 `vtoydump: not found`。差分清单见 `deploy/cpio-pack/README.md`。

### 6.6 OS 侧（引导后重定位）一致性

Linux dracut `ventoy` 模块 / Windows 驱动按注入参数里的
`disk_uuid + disk_signature + part_id + img_path` 找回 ISO 文件。这些值全部在
`ventoy_fill_os_param` 里从 **实际 ISO 文件所在盘/分区** 派生（`file->device->disk`、
`file->name`），唯一引入整盘数据的入口是 `g_ventoy_part_info`。因此：

- 只要 C3 保证 `vt_load_part_table` 读取的是 **ISO 分区所在盘**（而非 EFI 盘），
  OS 参数在"异盘/跨盘"形态下依然正确；
- 无需修改 dracut 脚本或 Windows 驱动，无需协议/文档变更。

---

## 7. 升级到 ventoy 最新版的路径（用户已确认可升级）

当前上游 master = **1.1.19**（`INSTALL/grub/grub.cfg` 内 `VENTOY_VERSION="1.1.19"`；
tag 列表已到 v1.1.19）。建议顺序：**先同步升级，在同一基线实施解耦**（§4.6 证明
两版绑定点相同，改造不因版本而变）。

1. **vendored grub 树同步**：diff 上游 `GRUB2/MOD_SRC/grub-2.04`（1.1.12 → master），
   把 `grub-core/ventoy/`、`include/grub/ventoy.h` 及上游对 grub 本体的全部改动
   整体抬入 `vboot/src/grub-2.04/`（注意 vboot 树是全量 grub 源码，比上游 MOD_SRC
   多 autogen/docs 等，合并时只同步重名文件）；miniz.c 的本地重排版在重排后无实质
   影响，可保留。
2. **部署物引入**：把 `INSTALL/grub/`、`INSTALL/ventoy/`、`INSTALL/EFI/`、
   `GRUB2/buildgrub.sh` 拉进 vboot 仓库（如 `vboot/deploy/` 目录），并登记版本号与
   SHA256，形成可复现的发布树。
3. **构建链**：以 `GRUB2/buildgrub.sh` 为蓝本改造 vboot 构建（应用 §6.2 的 prefix
   修改与 §6.5 的部署目录布局）。
4. **实施 §6.3/§6.4 解耦改造**（cfg 补丁 + C1-C7 补丁）。
5. 全量重建 + §8 验证矩阵回归。

剩余版本检索命令：

```bash
git ls-remote --tags https://github.com/ventoy/Ventoy 'refs/tags/v1.1.*' | tail
```

---

## 8. 验证方案（QEMU + 系统 OVMF）

环境：`/usr/share/OVMF/OVMF_CODE.fd` + 可写 `OVMF_VARS.fd` 副本；`-drive
file=fat:rw:hdd0` 造 ESP，另加 1~2 个 qcow2 数据盘；串口 `-serial file:serial.log`
并开 vtdebug_flag 核对关键字。

| # | 场景 | 期望 |
|---|---|---|
| T1 | 回归：原布局 P1 数据/P2 EFI 32MB | 与原版行为一致（baseline） |
| T2 | 同盘 P1 数据 + P3 共享 ESP（ESP 含 Windows bootmgfw.efi + vbootx64.efi） | vboot 正常出菜单；bootmgfw 共存可进 |
| T3 | 异盘：ESP 在盘 A，ISO 分区在盘 B 第 5 分区（GPT） | 自动识别盘 B；启动 ISO 成功 |
| T4 | MBR 格式盘 + NTFS 数据分区 | 同上 |
| T5 | ISO 分区标记缺失 | 按失败路径停住提示，不卡死 |
| T6 | 多盘多标记 | v1 取第一个匹配（或菜单，若实现） |
| T7 | 冒烟集：Windows ISO（wimboot）、Linux ISO（G1/G2）、vlnk、F2 浏览器、checksum、主题 | 全功能无回归 |
| T8 | `ventoy_compatible` 语义：原封 ISO 走注入路径（NO）、VentoyWeb 处理过的 ISO 走直启（YES） | 两类 ISO 各自启动成功 |

判据以串口日志 `vt_`/`ventoy_` 调试输出 + 菜单可达性为准，不依赖图形断言。

### 8.1 首轮实测记录（2026-12-19，QEMU/OVMF）

- 场景：T2/T3 融合——`esp.img`（GPT EF00 FAT32，hd0，含解耦版 BOOTX64.EFI
  + /grub 全配置 + /ventoy 工具集）与 `data.img`（GPT 0700 FAT32，hd1，分区 1
  放 `/ventoy/ventoy.json` + `dummy.iso`）。
- 结果（serial.log 实测行）：
  - `[VTOY]: vboot: ISO partition (hd1,1) (marker file) partno=0` —— **跨盘标记自动识别通过**
  - 菜单标题渲染 `Ventoy 1.1.19 UEFI www.ventoy.net`；无任何
    "NOT a standard Ventoy device" 拦截（官方校验已删）
  - `ventoy.json` 的 `VTOY_MENU_TIMEOUT: 3` 生效（3 秒自动选单并进入
    `Booting 'dummy.iso'` 链式流程：custom boot → UDF → ISO is Linux）
- 曾卡点（已解）：缺 `menu.tar.gz`/`help.tar.gz` 导致 `(vt_menu_tarfs)` 打开失败；
  无头取证需 control 里加 `vtoy_display_mode: serial`（gfxterm 在 serial-only 无输出）。

---

## 9. 风险与影响面

1. **`ventoy_compatible` 语义**（C5，v0.2 已修正回退 `a034746`）：`YES` 只由 **ISO 内**
   标记授予（ventoy.dat/内嵌串），表示可直启该 ISO 原生条目；原封 ISO 恒 `NO` 走
   `ventoy_unix.cpio` 注入。v0.1 曾提出"分区标记置 YES"——已证错：错置 YES 会让
   原封 ISO 跳过 initrd 注入、initramfs 期找不到 ISO。回归 T8 专项覆盖。
2. **vlnk 跨盘解析**：vlnk 按"盘签名 + 分区偏移"定位；共享 ESP + 异盘 ISO 时 vlnk
   目标盘与启动盘不同，`g_vlnk_part_list` 已全盘枚举（1674 行起
   `ventoy_vlnk_iterate_disk` 遍历所有盘），C4 改完后天然支持，但需 T7 专项验证。
3. **`g_ventoy_part_info` 换盘**：所有读取它填 OS 参数的点（§4.5 表）隐式假定
   "EFI 盘 = ISO 盘"。C3 已把基准盘换成 ISO 盘；必须 grep 确认没有遗漏的第三处
   消费方（当前已知：`ventoy_cmd.c`、`ventoy_unix.c`、`ventoy_window.c`、
   `ventoy_vhd.c:235/284`）。
4. **vhd 引导**（`ventoy_vhd.c` 用 `g_ventoy_part_info` 给 VHD(X) 磁盘补 GPT/
   MBR）：换基准盘后同逻辑，低风险。
5. **Secure Boot**：与上游一致不支持；共享 ESP 时注意不要覆盖其他系统已签名文件。
6. **/EFI/BOOT/BOOTX64.EFI 命名**：不自动占用（§6.5 默认 `/EFI/vboot/vbootx64.efi`），
   避免在用户生产 ESP 上改变默认引导项。
7. **目录名冲突**：`/grub`/`/ventoy` 可整体改 `/vboot` 前缀（cfg + mkimage 同步）。

---

## 10. 开放问题（待定案）

1. 标记文件兼容范围：只认 `/ventoy/ventoy.json`，还是同时支持 vboot 自有
   `/vboot/vboot.json`？
2. 多数据分区命中时：v1 取第一个，还是要分区选择界面？
3. 目录前缀是否索性改 `/vboot`（彻底避开共享 ESP 上的 `/grub` 冲突）？
4. EFI 文件名 `vbootx64.efi` 与否；发布是否包含"接管 BOOTX64.EFI"的可选安装包？
5. `ventoy_compatible` 最终形态：纯标记文件方案，还是补一个写预留带版本串的小工具
   以保持与上游 VentoyWeb "Ventoy Compatible ISO" 生态互通？

---

## 11. 参考资料

- 上游：`https://github.com/ventoy/Ventoy`（master 1.1.19；`/tmp/ventoy-upstream`）
- v1.1.12 对照：`/tmp/ventoy-1.1.12`（worktree，tag dba7530）
- vboot 仓库：`/home/wave/vboot`（`src/grub-2.04/grub-core/ventoy/`、`src/grub-2.04/install.sh`）
- 关键代码坐标汇总：§4 各表（文件名后行号均按上述文件实测）

---

## 12. 实现状态（2026-12-19）

| 事项 | 提交 | 状态 |
|---|---|---|
| 分析文档 v0.1 | `691e5a9` | ✓ |
| §7 升级到 ventoy 1.1.19 | `f06d64c`（含 `deploy/` 部署物引入 + 构建配方登记） | ✓ 构建通过 |
| §6 解耦（C1-C8 + 构建层 + cfg 层） | `4234fc8` | ✓ QEMU 双盘跨盘冒烟通过（§8.1） |
| compat 语义回退（分区标记不置 YES） | `a034746` | ✓ 实测：原封 ISO 走注入路径 |
| cpio 注入载荷离线重建链 vendored | `deploy/cpio-pack/` | ✓ 官方几何对照实测全链到系统用户态 |
| 全矩阵回归（§8 T1/T4-T8） | 未做 | 待后续 |
| §10 开放问题定案 | — | 待用户拍板 |

**决定性实测（2026-12-19，官方几何对照）**：单盘 16G usb.img（官方布局：P1 exFAT
数据@2048 + P2 32MB FAT16 VTOYEFI 尾接；P1 放 `ventoy.json` + Ubuntu 26.04.1 ISO）
+ 解耦 BOOTX64（prefix '/grub'）+ 重建的双 cpio，零按键控制
（`VTOY_DEFAULT_IMAGE + VTOY_MENU_TIMEOUT=1 + VTOY_SECONDARY_BOOT_MENU=0`）：
grub 自动流到 `Booting 'Try or Install Ubuntu'` → 注入 → Ubuntu live 桌面
（画面实测：dbus/gtk 会话激活、`apt file:/cdrom` 从注入挂起的 ISO 读包、
`systemd type=boot` 用户态日志）。**证明 vboot 解耦链在官方几何上完整可用**；
此前串口显示模式的 "Loading initrd" 停摆属串口模式怪癖（GUI 路径无此问题）。

构建/部署关键事实（均已写入 `deploy/UPSTREAM.txt` 或 `deploy/cpio-pack/README.md`）：
- 构建前需把官方 grub-2.04 tarball 叠覆进 `src/grub-2.04`（补 autotools/gnulib
  生成物，md5 `5aaca6713b47ca2456d8324a58755ac7`；vtoytoolchain 同名包与之逐字节相同）
- 宿主机需 `autoconf automake bison flex python3 gettext(autopoint) gcc make`；
  新 GCC（≥12）须 `--disable-werror`（mdraid1x array-bounds 假阳性）
- ESP 部署前预生成 `menu.tar.gz`/`help.tar.gz`（§6.5）；注入双 cpio 走
  `deploy/cpio-pack/mkcpio.sh`（vtchmod 自建 + 上游预编译工具集）

实测链（2026-12-19，arch ISO，后续步骤续验）：
- 宿主机 chroot 模拟注入链：补 vtchmod/vtoytool 后 `vtoytool_64 OK` +
  `vtoydump` 链接 + 假 initrd 交接通过（补前 exit 127 复现用户内核恐慌）；
- QEMU 实机：ESP(GPT EF00)/数据盘(MBR FAT32) 双盘 → 主菜单自动选 ISO → 二级菜单
  RET（monitor sendkey）→ `Loading kernel / Loading initrd`（内核阶段 420s 窗口
  未取完证，900s 续验轮次在跑）。

> 全部提交仅落本地（`main` 领先 `origin/main` 若干提交），未推送。