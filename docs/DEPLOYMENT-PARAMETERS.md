# vboot 安装/部署参数一览与部署清单

> 用途：回答"代码里包含了哪些安装时需要设置的参数"；对照官方 Ventoy2Disk
> 安装过程说明差异；给出 vboot 部署的最低文件清单与验证要点。
> 日期：2026-12-19；对应代码基线：main @ 3efe8ca

---

## 1. 顶层结论

vboot（解耦后）**不需要 Ventoy2Disk 式的"安装步骤"**。官方安装器写入的
参数动作分为三类，已被以下方式取代：

| 官方安装器动作 | vboot 处置 |
|---|---|
| MBR 引导码指纹、预留带 `"VENTOY COMPATIBLE"`、`ventoy.dat` | 对应校验已删/不写；compat 恒 NO 走注入路径 |
| 固定分区布局（P1@2048 数据 + P2 32MB VTOYEFI、卷标） | 已改为运行期按标记探测（`vt_find_iso_part`） |
| EFI/grub/ventoy 文件树 + `ventoy.cpio` 双包 | 变成**纯文件拷贝**（清单见 §4），cpio 由构建产出 |

部署 = 拷贝文件 + 放一个 `ventoy.json` + 预生成两个 tar 包。

---

## 2. 构建期嵌入的参数（决定"从哪读配置"）

| 参数 | 位置 | 值 | 说明 |
|---|---|---|---|
| grub prefix | `src/grub-2.04/install.sh`（5 处 mkimage） | `'/grub'`（设备无关） | 官方是 `'(,2)/grub'`；无设备前缀由固件引导位置补全 root |
| 主题路径 | `deploy/INSTALL/grub/grub.cfg`（GUI 分支） | `$prefix/themes/ventoy/theme.txt` | ESP 需带 themes 全树 |
| 菜单语言/帮助资源 | cfg（`ventoy_load_menu_lang_file` 等） | `$prefix/menu.tar.gz`、`$prefix/help.tar.gz` | **部署期预生成物**，缺件报 `(vt_menu_tarfs)` 打开失败 |
| 版本串 | cfg | `VENTOY_VERSION="1.1.19"` | 随上游基线保留 |
| 控制缺省 | C `g_ctrl_vars`（ventoy_plugin.c） | `VTOY_DEFAULT_MENU_MODE` 等 | `ventoy.json` 的 control 项可覆盖 |

---

## 3. 运行期探测/配置项（安装时"要设的"仅剩这些）

| 项 | 位置 | 说明 |
|---|---|---|
| ISO 分区标记 | C `vt_find_iso_part` | `/ventoy/ventoy.json`（或 `/vboot/vboot.json`）于任意盘任意分区 |
| EFI 分区 | cfg `set vtoy_efi_part=($root)` | 即 grub 自身被加载的分区，天然支持共用 ESP |
| 用户控制 | 数据分区 `/ventoy/ventoy.json` | `control` 项：`VTOY_DEFAULT_IMAGE`、`VTOY_MENU_TIMEOUT`、`VTOY_SECONDARY_BOOT_MENU`、`VTOY_DEFAULT_MENU_MODE` 等 |
| 注入载荷 | ESP `/ventoy/ventoy.cpio` + `/ventoy/ventoy_x86.cpio` | 构建产物（`deploy/cpio-pack/mkcpio.sh`），缺件报 chain empty / vtoydump 等（见 §5） |

---

## 4. 最低部署清单（纯文件拷贝）

```
ESP（可与其他系统的 EFI 引导共存）:
  /EFI/vboot/vbootx64.efi            ← 构建产物 BOOTX64（可另拷成 /EFI/BOOT/BOOTX64.EFI 接管默认引导）
  /grub/grub.cfg + *.cfg             ← deploy/INSTALL/grub/ 全树
  /grub/{fonts,themes,menu,help,distro}/
  /grub/menu.tar.gz /grub/help.tar.gz  ← 部署前预生成：
      tar czf menu.tar.gz -C deploy/INSTALL/grub/menu .
      tar czf help.tar.gz -C deploy/INSTALL/grub/help .
  /ventoy/ 工具全集 + ventoy.cpio + ventoy_x86.cpio   ← deploy/INSTALL/ventoy/ + 构建产物

数据分区（任意盘任意分区，exFAT 支持 >4G ISO）:
  /ventoy/ventoy.json               ← 标记 + 控制项
  ISOs ...
```

---

## 5. 常见缺件错误签名（部署自检用）

| 现象 | 缺什么 |
|---|---|
| `grub_file_open failed <(vt_menu_tarfs)/menu/*.json>` | `menu.tar.gz` |
| `Can't open file <ESP>/ventoy/ventoy.cpio` → `ventoy not ready` → chain empty | 注入 cpio 缺 |
| `vtchmod64: not found` / 内核恐慌 `exitcode=0x7f00` | x86 包缺 vtchmod（构建期自建） |
| `vtoydump: not found` | x86 包缺 vtoytool 工具集 |
| `error: terminal 'serial' isn't found`（仅串口显示模式） | serial 模块缺口（已记录未修，GUI 不受影响） |
| 菜单条目不可见（框/选中栏在、文字不在） | gfxmenu 渲染缺口（已记录未修；零按键默认镜像路径可绕过） |

---

## 6. 与官方安装器的残余差异（已知，不阻塞常规 ISO）

1. vtchmod 用宿主 gcc glibc-static 构建（官方 dietlibc/musl 交叉编译）；行为已验一致；
2. `vblade/unsquashfs/veritysetup` 上游预编译件为动态链接，initramfs 环境不可执行——
   仅特定 ISO（squashfs 自解压、加密卷等）路径受影响，普通路径不用；
3. compat 模式恒为 NO：原封 ISO 走注入路径（正确）；VentoyWeb 处理过的 ISO 仍可直启。