# 用 NAS 和另一台 SSH 主机验证 Relayium

目标是在空白测试目录证明两端文件能合并、增量传输和恢复，遇到冲突时原件仍在。完成所有检查前请勿使用真实资料。测试只在发起端运行一个同步进程。

## 0. 安装并核对版本

本教程以 [CLI v0.29.4](https://github.com/relayium/relayium/releases/tag/v0.29.4) 为准。两端分别执行下面的命令。使用普通账号，确认有 curl、OpenSSL 和 tar。测试目录用完后可以保留此独立安装。若已有同版本，直接检查版本即可。

```bash
mkdir -p "$HOME/.local/relayium-lab/bin"
curl -fsSL https://relayium.com/install.sh -o "$HOME/.local/relayium-lab/install.sh" &&
  RELAYIUM_INSTALL_DIR="$HOME/.local/relayium-lab/bin" \
  RELAYIUM_BASE_URL=https://github.com/relayium/relayium/releases/download/v0.29.4 sh "$HOME/.local/relayium-lab/install.sh"
export PATH="$HOME/.local/relayium-lab/bin:$PATH"
relayium version
```

安装器应显示 Verified release signature，版本应为 0.29.4（可能带 v 前缀）。签名失败就停止。对端需要将安装目录加入该账号的非交互 PATH，单次 export 只影响当前终端。若 NAS 架构没有对应安装包，请勿强行运行其他架构的二进制。

## 1. 准备两个独立目录

以下示例适合在 NAS 的终端发起，也可以在 Mac 上用挂载的 NAS 目录发起。后者只能证明挂载卷的行为，不能替代 NAS 原生测试。对端使用一台有 OpenSSH 的 Linux 机器。两端使用普通账号。提前从可信渠道核对主机指纹，配置只用于测试的 SSH 别名和非交互登录。不要关闭主机密钥校验。对端登录后和非交互命令都应能找到同版 relayium。

在发起端开一个 Bash 终端，逐段运行。把下面两行改成实际值，NAS_BASE 应是已经挂载且专用于测试的父目录。先用 df 核对卷名和可用空间。命令报错或路径不符就停下，切勿继续执行下一段。

```bash
NAS_BASE=/volume1/relayium-lab
PEER=sync-lab
df -h "$NAS_BASE"
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$PEER" 'command -v relayium && relayium version && df -h "$HOME"'
relayium sync --help
ssh "$PEER" 'relayium sync --help'
```

检查两端都有 --two-way、--init、--preview 和 --interval。若 SSH 提示未知主机、密钥变化、口令或找不到命令，先处理登录和非交互 PATH。

```bash
umask 077
L=$(mktemp -d "$NAS_BASE/relayium-lab.XXXXXXXX") || exit 1
R=$(ssh "$PEER" 'umask 077 && mktemp -d "$HOME/relayium-lab.XXXXXXXX"') || exit 1
[[ "$L" == /*/relayium-lab.???????? && "$R" =~ ^/[a-zA-Z0-9_./-]+/relayium-lab\.[a-zA-Z0-9]{8}$ ]] || exit 1
DEST="$PEER:$R"
printf '本地 %s\n远端 %s\n' "$L" "$DEST"
```

记下打印的两个路径。先用独立目录验证直传，随后只同步两端的 data 子目录。

```bash
mkdir "$L/out" "$L/back" "$L/data" &&
  ssh "$PEER" "mkdir '$R/in' '$R/data'"
printf 'direct test\n' > "$L/out/check.txt"
relayium push "$L/out/check.txt" "$PEER:$R/in" &&
  relayium pull "$PEER:$R/in/check.txt" "$L/back" &&
  cmp "$L/out/check.txt" "$L/back/check.txt" && echo '直传往返一致'
```

看到「直传往返一致」才继续，保留同一个终端。

```bash
L="$L/data"
R="$R/data"
DEST="$PEER:$R"
printf 'from NAS\n' > "$L/nas.txt"
ssh "$PEER" "printf 'from peer\\n' > '$R/peer.txt'"
```

每次重新测试都用新目录。目录内只放普通文件。同步需要文件锁、硬链接和同卷改名能力，遇到不支持的文件系统应停止。

## 2. 首次预览、合并和空跑

```bash
relayium sync --two-way --init --preview "$L" "$DEST"
ls -la "$L"
ssh "$PEER" "ls -la '$R'"
```

预览应显示两个方向的计划。此时本地没有 peer.txt，对端没有 nas.txt。确认路径后只初始化一次。

```bash
relayium sync --two-way --init "$L" "$DEST"
set -o pipefail
compare_pair() {
  ssh "$PEER" "cat '$R/$1'" | cmp - "$L/$1"
}
compare_pair nas.txt && compare_pair peer.txt && echo '两端内容一致'
relayium sync --two-way "$L" "$DEST"
```

第二次运行应传输零个文件。协议控制信息仍会产生流量。保留两端的 .relayium-sync，切勿手动复制或重建索引。

## 3. 双向修改与定时运行

```bash
printf 'NAS changed\n' > "$L/nas.txt"
ssh "$PEER" "printf 'peer changed\\n' > '$R/peer.txt'"
relayium sync --two-way --checksum "$L" "$DEST"
compare_pair nas.txt && compare_pair peer.txt && echo '双向修改一致'
relayium sync --two-way --interval 1m "$L" "$DEST"
```

保持进程前台运行。首轮结束后，用另一个终端或文件管理器分别在两个测试目录创建不同文件，例如 nas-new.txt 和 peer-new.txt。等一轮完成后再等一分钟和扫描时间，检查两边都有这两个文件。再等一轮，确认没有重复传输。按 Ctrl+C 停止，随后在原终端运行下面两行。不要在两端同时启动计划，也不要把 --init 放进定时命令。

```bash
compare_pair nas-new.txt && compare_pair peer-new.txt && echo '定时互传一致'
relayium sync --two-way "$L" "$DEST"
```

## 4. 修改冲突与缺失恢复

同一文件在两端各改一次。以下操作期望返回非零状态，使用普通交互式 Bash 执行。

```bash
printf 'local choice\n' > "$L/nas.txt"
ssh "$PEER" "printf 'remote choice\\n' > '$R/nas.txt'"
relayium sync --two-way "$L" "$DEST"
echo "冲突退出码 $?"
cat "$L/nas.txt"
ssh "$PEER" "cat '$R/nas.txt'"
```

期望退出码 3，两边各自保留原内容。先给对端版本另存一个名字，再让两边的 nas.txt 内容相同，确认重跑时冲突消失。只移动测试文件来模拟缺失。

```bash
ssh "$PEER" "cp '$R/nas.txt' '$R/peer-choice.txt' && printf 'local choice\\n' > '$R/nas.txt'"
relayium sync --two-way "$L" "$DEST"
compare_pair nas.txt && compare_pair peer-choice.txt
mv "$L/peer.txt" "$L/peer-renamed.txt"
relayium sync --two-way "$L" "$DEST"
compare_pair peer.txt && compare_pair peer-renamed.txt
```

默认应恢复 peer.txt，另保留新名字。这里不启用 --trash。历史目录可能持续增长，请预留空间并另做备份。

## 5. 中断、重跑和验收记录

确认两端空间充足后在原终端运行，传输中按 Ctrl+C。若传完才按下，请记录为未覆盖中断。

```bash
dd if=/dev/urandom of="$L/sample.bin" bs=1048576 count=128
relayium sync --two-way "$L" "$DEST"
```

等上次进程退出，保持原路径和索引，再运行。恢复按文件进行，未完成的大文件可能重新发送。

```bash
relayium sync --two-way "$L" "$DEST"
compare_pair sample.bin && echo '大文件逐字节一致'
relayium sync --two-way --checksum "$L" "$DEST"
```

最终应无差异。记录日期、两端版本与架构、NAS 文件系统或挂载方式、每轮文件数和字节数、异常退出码、恢复后校验结果。记录错误时隐去账号、地址和真实路径。若遇到锁错误、目录离线、冲突消失但原件丢失或空跑反复传输，请停用并保留两端测试目录排查。

确认没有定时进程后，用文件管理器核对之前记下的两个随机目录，仅清理这两个测试目录及其内部历史。不要删除父目录或操作真实备份。

## 6. 验收记录表

每行填通过、失败或未覆盖。把环境和观察值一起记录，方便区分 NAS 原生运行和挂载卷测试。

| 检查项 | 预期 | 实测 |
| --- | --- | --- |
| 环境 | 两端版本相同，记录架构、卷类型、可用空间 | |
| 直传 | 拉回副本与原件逐字节相同 | |
| 预览 | 两边只有各自的样本文件 | |
| 初始化 | 两端都能读到两个样本，重跑收发均为 0 | |
| 单轮增量 | 两端各修改一个文件，对端收到修改 | |
| 定时 | 第二轮出现两份新文件，再下一轮没有重复传输 | |
| 冲突 | 退出码 3，原件各自保留，手动解决后恢复 | |
| 改名 | 旧名恢复，新名保留 | |
| 中断 | 在传输中按 Ctrl+C，记下退出码，检查对端没有不完整的成品文件 | |
| 恢复 | 原路径重跑，128 MiB 文件逐字节一致，校验轮收发均为 0 | |

定时进程只在前台存活。退出终端、重启 NAS 或按 Ctrl+C 后，需重新启动不带 --init 的定时命令。本轮不配置开机任务。
