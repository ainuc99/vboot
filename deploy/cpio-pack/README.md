# vboot ventoy injection cpio pack

`ventoy.cpio`（基础注入包）与 `ventoy_x86.cpio`（x86 架构包）是 Ventoy UEFI 启动
Linux ISO（compat=NO）时注入 initrd 的载荷，**上游 git 仓库不提交成品**——它们由
Ventoy 发布打包管线生成。本目录存放可离线重建所需的全部上游物与自建脚本：

| 路径 | 内容 | 来源 |
|---|---|---|
| `IMG/cpio/` | 基础包源树（sbin/init 脚本、loop/hook/chain 脚本） | 上游 `IMG/cpio/`（a54d7d2，逐文件一致） |
| `IMG/cpio_x86/` | x86 架构包源树（busybox 静态二进制 64h/ash、busybox*.xz、xzminidec*、工具占位） | 上游 `IMG/cpio_x86/` |
| `BUSYBOX/` | busybox 构建配置、chmod 工具（vtchmod.c/build.sh） | 上游 `BUSYBOX/`（chmod 目录） |
| `tools/` | 上游预编译工具二进制（vtoytool 00/、dmsetup、unsquashfs、vtoy_fuse_iso、lunzip、lz4cat、zstdcat、veritysetup、vblade） | 上游 `VtoyTool/vtoytool/00/`、`DMSETUP/`、`SQUASHFS/`、`FUSEISO/`、`LZIP/`、`ZSTD/`、`cryptsetup/`、`VBLADE/vblade-master/` |
| `mkcpio.sh.upstream` | 上游 `IMG/mkcpio.sh` 原版（参考） | 上游 |
| `mkcpio.sh` | 本目录构建脚本：vtchmod 自建（gcc -static）+ base/x86 两段按上游配方打包，输出到 `../INSTALL/ventoy/` | 自建 |

## 构建

```bash
cd deploy/cpio-pack && ./mkcpio.sh
# -> ../INSTALL/ventoy/ventoy.cpio + ventoy_x86.cpio
```

依赖：宿主机 `gcc`（含 `-m32` 用 gcc-multilib；无 32 位编译器时 vtchmod32 复用
64 位版）、`cpio`、`xz`。

## 与官方包的差分（已知）

1. **vtchmod 自建**：上游用 dietlibc/musl 静态交叉编译；这里用宿主 gcc glibc
   -static，行为一致（`chmod 0777`，`-6` 探测 x86_64）。
2. **动态链接工具照抄**：`vblade_32/64`、`unsquashfs_32/64`、`veritysetup32/64`
   的上游仓库预编译件是动态链接（需 glibc），在 initramfs 环境实际无法执行；
   按上游 mkcpio.sh 原样打包以保持清单一致。init_chain 对这些工具的探测失败
   无害（会走 fallback 分支或干脆不用——archiso 场景实测未用到 unsquashfs）。
   真正需要时（squashfs 类 ISO/加密卷）要重建静态版。
3. **arm64/mips64 段不打包**：vboot 首版仅 x64。
4. ESP 部署侧还缺 `serial` 终端模块（grub.cfg serial 显示模式报
   `terminal 'serial' isn't found`，不影响默认 GUI 路径），以及 grub2 模式
   二级菜单会先出一个空菜单（回车后 `error: unknown error` 再进真实菜单，
   待修）。

## 验证记录（2026-12-19）

- 宿主机 chroot 模拟注入链（busybox 64h 直跑 `/init`）：未打包 vtchmod 前在
  `vtchmod64: not found` → busybox 无执行位 → 全链 not found → exit 127
  （对应真实机上 arch 内核恐慌 `exitcode=0x7f00`）；打包后 `vtoytool_64 OK`、
  `vtoydump` 符号链接生成、假 initrd 交接 `HANDOVER_OK` 通过。
- **官方几何对照（决定性）**：单盘 16G usb.img（P1 exFAT 数据@2048 + P2 32MB
  FAT16 VTOYEFI）+ 解耦 BOOTX64 + 本目录重建的双 cpio + Ubuntu 26.04.1 ISO，
  零按键控制（`VTOY_DEFAULT_IMAGE + VTOY_MENU_TIMEOUT=1 +
  VTOY_SECONDARY_BOOT_MENU=0`）自动流到 `Booting 'Try or Install Ubuntu'` 并进入
  **Ubuntu live 桌面**（画面证据：dbus/gtk 激活、`apt file:/cdrom` 读注入挂起的
  ISO、`systemd type=boot`）。全链可用。
- 已知怪癖：`-nographic` + `vtoy_display_mode=serial` 会在 `Loading initrd`
  之后停摆（GUI 路径无此问题，见 `vboot-qemu-orchestration-timeout-900s`）。