#!/bin/sh

# ==========================================================
# U-Tools Linux
# Linux Server Management Tool
# Ubuntu / Debian / CentOS / Rocky / AlmaLinux
# ==========================================================

VERSION="1.5.0"

# ==========================================================
# Color
# ==========================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
GRAY='\033[0;37m'
NC='\033[0m'

# ==========================================================
# Basic Functions
# ==========================================================

pause() {
    printf "\n"
    printf "${GRAY}按 Enter 返回...${NC}"
    IFS= read -r dummy || return 0
}
success() {
    printf "${GREEN}[OK]${NC} %s\n" "$1"
}

error() {
    printf "${RED}[ERROR]${NC} %s\n" "$1"
}

warning() {
    printf "${YELLOW}[WARN]${NC} %s\n" "$1"
}

info() {
    printf "${CYAN}[INFO]${NC} %s\n" "$1"
}

confirm() {
    printf "${YELLOW}%s [y/N]: ${NC}" "$1"
    IFS= read -r ans || return 1

    case "$ans" in
        y|Y|yes|YES)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

trim_str() {
    sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

is_ipv4() {
    printf '%s\n' "$1" | awk -F. '
        NF == 4 {
            for (i=1; i<=4; i++) {
                if ($i !~ /^[0-9]+$/ || length($i) > 3 || $i+0 > 255) exit 1
                if (length($i) > 1 && substr($i,1,1) == "0") exit 1
            }
            exit 0
        }
        { exit 1 }
    '
}

is_prefix() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 0 ] && [ "$1" -le 32 ]
}

normalize_port() {
    case "$1" in
        */*) printf '%s' "$1" ;;
        *) printf '%s/tcp' "$1" ;;
    esac
}

is_valid_port_spec() {
    PORT_SPEC="$1"
    case "$PORT_SPEC" in
        */tcp|*/udp) PORT_NUMBER="${PORT_SPEC%/*}" ;;
        *) return 1 ;;
    esac
    case "$PORT_NUMBER" in ''|*[!0-9]*) return 1 ;; esac
    [ "$PORT_NUMBER" -ge 1 ] 2>/dev/null && [ "$PORT_NUMBER" -le 65535 ] 2>/dev/null
}

require_value() {
    [ -n "$1" ] || { error "$2不能为空。"; return 1; }
    return 0
}

get_ssh_port() {
    if [ -n "${SSH_CONNECTION:-}" ]; then
        set -- $SSH_CONNECTION
        [ "$#" -ge 4 ] && { printf '%s\n' "$4"; return 0; }
    fi
    if command -v sshd >/dev/null 2>&1; then
        sshd -T 2>/dev/null | awk '$1 == "port" { print $2; exit }'
        return $?
    fi
    return 1
}

check_disk_in_use() {
    CHECK_DISK="$1"
    if lsblk -nrpo MOUNTPOINT "$CHECK_DISK" 2>/dev/null | grep -q '[^[:space:]]'; then
        error "目标磁盘或其子分区存在挂载点，拒绝操作。"
        lsblk -o NAME,TYPE,FSTYPE,MOUNTPOINTS "$CHECK_DISK" 2>/dev/null
        return 1
    fi
    if lsblk -nrpo TYPE "$CHECK_DISK" 2>/dev/null | grep -Eq 'lvm|raid|crypt|mpath'; then
        error "目标磁盘包含 LVM/RAID/加密/多路径设备，拒绝操作。"
        return 1
    fi
    if command -v swapon >/dev/null 2>&1; then
        DISK_TREE="$(lsblk -s -n -o NAME "$CHECK_DISK" 2>/dev/null)"
        while IFS= read -r SWAP_DEV; do
            [ -n "$SWAP_DEV" ] || continue
            SWAP_REAL="$(readlink -f "$SWAP_DEV" 2>/dev/null)"
            SWAP_TREE="$(lsblk -s -n -o NAME "$SWAP_REAL" 2>/dev/null)"
            if [ "$SWAP_REAL" = "$(readlink -f "$CHECK_DISK" 2>/dev/null)" ] || printf '%s\n' "$SWAP_TREE" | grep -Fxq "$(basename "$CHECK_DISK")"; then
                error "目标磁盘或其子设备正在作为 Swap 使用，拒绝操作。"
                return 1
            fi
        done <<EOF_SWAP
$(swapon --noheadings --raw --show=NAME 2>/dev/null)
EOF_SWAP
    fi
    if [ -d "/sys/class/block/$(basename "$CHECK_DISK")/holders" ] && [ "$(ls -A "/sys/class/block/$(basename "$CHECK_DISK")/holders" 2>/dev/null)" ]; then
        error "目标磁盘存在内核 Holder，可能正被其他设备使用，拒绝操作。"
        return 1
    fi
    return 0
}

# ==========================================================
# OS Detection
# ==========================================================

detect_os() {

    if [ -f /etc/os-release ]; then
        . /etc/os-release

        OS_ID="$ID"
        OS_NAME="$NAME"
        OS_VERSION="$VERSION_ID"
    else
        OS_ID="unknown"
        OS_NAME="Unknown"
        OS_VERSION="Unknown"
    fi

    case "$OS_ID" in

        ubuntu|debian|linuxmint|pop)
            PKG="apt"
            ;;

        centos|rhel|rocky|almalinux|fedora)

            if command -v dnf >/dev/null 2>&1; then
                PKG="dnf"
            else
                PKG="yum"
            fi

            ;;

        *)

            if command -v apt-get >/dev/null 2>&1; then
                PKG="apt"
            elif command -v dnf >/dev/null 2>&1; then
                PKG="dnf"
            elif command -v yum >/dev/null 2>&1; then
                PKG="yum"
            else
                PKG="unknown"
            fi

            ;;

    esac
}

# ==========================================================
# Root
# ==========================================================

ensure_root() {

    if [ "$(id -u)" = "0" ]; then
        return
    fi

    if ! command -v sudo >/dev/null 2>&1; then
        error "当前用户不是 root，并且系统没有 sudo。"
        exit 1
    fi

    echo
    warning "当前操作需要管理员权限。"

    if sudo -v; then
        success "sudo 权限验证成功。"
    else
        error "sudo 权限验证失败。"
        exit 1
    fi
}

run_root() {
    if [ "$(id -u)" = "0" ]; then
        "$@"
    else
        sudo "$@"
    fi
}

docker_cmd() {
    command -v docker >/dev/null 2>&1 || { error "Docker 未安装或不在 PATH 中。"; return 127; }
    if [ "$(id -u)" = "0" ]; then
        docker "$@"
    elif docker info >/dev/null 2>&1; then
        docker "$@"
    else
        run_root docker "$@"
    fi
}

# ==========================================================
# CPU Information
# ==========================================================

get_cpu_name() {

    if command -v lscpu >/dev/null 2>&1; then

        lscpu |
            awk -F: '
            /Model name/ {
                gsub(/^ +/, "", $2)
                print $2
                exit
            }'

    else

        awk -F: '
        /model name/ {
            gsub(/^ +/, "", $2)
            print $2
            exit
        }' /proc/cpuinfo

    fi
}

get_cpu_usage() {

    if command -v top >/dev/null 2>&1; then

        top -bn1 2>/dev/null |
            awk '/Cpu\(s\)/ {
                print 100 - $8
                exit
            }'

    else
        echo "N/A"
    fi
}

get_cpu_cores() {

    if command -v nproc >/dev/null 2>&1; then
        nproc
    else
        echo "N/A"
    fi
}

# ==========================================================
# Memory
# ==========================================================

get_memory_info() {

    free -m 2>/dev/null |
        awk '
        /Mem:/ {
            total=$2
            used=$3

            percent=0
            if(total > 0)
                percent=(used/total)*100

            printf "%dM / %dM (%.1f%%)", used,total,percent
        }'
}

# ==========================================================
# Load
# ==========================================================

get_load() {

    if [ -f /proc/loadavg ]; then
        awk '{print $1 " " $2 " " $3}' /proc/loadavg
    else
        uptime |
            sed 's/.*load average: //'
    fi
}

# ==========================================================
# Disk Usage
# ==========================================================

# ==========================================================
# IP
# ==========================================================

get_ip() {

    if command -v ip >/dev/null 2>&1; then

        ip -4 addr show scope global 2>/dev/null |
            awk '/inet / {
                print $2
                exit
            }'

    else

        hostname -I 2>/dev/null |
            awk '{print $1}'

    fi
}

# ==========================================================
# Header
# ==========================================================

show_header() {

    clear

    printf "${BLUE}"
    printf "============================================================${NC}\n"
    printf "                      U-Tools Linux\n"
    printf "                  ${GREEN}yuyuelink-VX:junwei7344${NC}\n"
    printf "                    Server Management\n"
    printf "            ${RED}%s${NC}\n" "$VERSION"
    printf "${BLUE}============================================================\n"
    printf "${NC}"

    CPU_NAME="$(get_cpu_name)"
    CPU_CORES="$(get_cpu_cores)"
    CPU_USAGE="$(get_cpu_usage)"
    MEMORY_INFO="$(get_memory_info)"
    LOAD_INFO="$(get_load)"
    DISK_INFO="$(get_disk_usage)"
    IP_INFO="$(get_ip)"

    printf "系统     : ${GREEN}%s %s${NC}\n" "$OS_NAME" "$OS_VERSION"
    printf "主机名   : ${GREEN}%s${NC}\n" "$(hostname)"
    printf "用户     : ${GREEN}%s${NC}\n" "$(whoami)"
    printf "架构     : ${GREEN}%s${NC}\n" "$(uname -m)"

    printf "\n"

    printf "CPU      : %s\n" "$CPU_NAME"
    printf "CPU核心  : %s\n" "$CPU_CORES"
    printf "CPU使用  : %s%%\n" "$CPU_USAGE"
    printf "内存     : %s\n" "$MEMORY_INFO"
    printf "负载     : %s\n" "$LOAD_INFO"
    printf "磁盘     : %s\n" "$DISK_INFO"
    printf "IP地址   : %s\n" "$IP_INFO"

    printf "\n"
    printf "${BLUE}"
    printf "============================================================\n"
    printf "${NC}"
}

# ==========================================================
# System Information
# ==========================================================

system_info() {

    show_header

    echo "系统基本信息"
    echo "------------------------------------------------------------"

    printf "操作系统      : %s %s\n" "$OS_NAME" "$OS_VERSION"
    printf "主机名        : %s\n" "$(hostname)"
    printf "内核版本      : %s\n" "$(uname -r)"
    printf "架构          : %s\n" "$(uname -m)"
    printf "Shell         : %s\n" "$SHELL"
    printf "当前用户      : %s\n" "$(whoami)"

    echo
    echo "CPU"
    echo "------------------------------------------------------------"

    printf "CPU型号       : %s\n" "$CPU_NAME"
    printf "CPU核心       : %s\n" "$CPU_CORES"
    printf "CPU使用率     : %s%%\n" "$CPU_USAGE"

    if command -v lscpu >/dev/null 2>&1; then

        lscpu |
            awk -F: '
            /Socket/ {
                gsub(/^ +/, "", $2)
                print "CPU插槽       : " $2
            }
            /Thread/ {
                gsub(/^ +/, "", $2)
                print "线程信息      : " $2
            }'

    fi

    echo
    echo "内存"
    echo "------------------------------------------------------------"

    free -h

    echo
    echo "磁盘"
    echo "------------------------------------------------------------"

    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS

    echo
    echo "文件系统"
    echo "------------------------------------------------------------"

    df -hT

    echo
    echo "网络"
    echo "------------------------------------------------------------"

    ip -br addr 2>/dev/null

    echo
    echo "默认网关"
    echo "------------------------------------------------------------"

    ip route 2>/dev/null |
        awk '/default/ {print $3; exit}'

    echo
    echo "DNS"
    echo "------------------------------------------------------------"

    grep '^nameserver' /etc/resolv.conf 2>/dev/null

    echo
    echo "系统负载"
    echo "------------------------------------------------------------"

    uptime

    echo
    echo "系统启动时间"
    echo "------------------------------------------------------------"

    uptime -s 2>/dev/null

    pause
}

# ==========================================================
# Disk Management
# ==========================================================

disk_list() {

    show_header

    echo "磁盘列表"
    echo "------------------------------------------------------------"

    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,UUID,MODEL

    echo
    echo "磁盘使用情况"
    echo "------------------------------------------------------------"

    df -hT

    pause
}
# Fix: 修正函数名
get_disk_usage() {
    df -h / 2>/dev/null |
        awk 'NR==2 {
            print $3 " / " $2 " (" $5 ")"
        }'
}

disk_partition() {
    show_header

    echo "磁盘分区"
    echo "------------------------------------------------------------"
    warning "此操作会删除目标磁盘上的所有现有分区及数据！"
    echo

    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL
    echo

    printf "请输入目标磁盘路径（例如 /dev/sdb）: "
    read DISK

    # 去除两端空白及末尾多余的斜杠
    DISK="$(echo "$DISK" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//;s#/*$##')"

    # 检查设备类型
    if [ ! -b "$DISK" ]; then
        error "无效的块设备或磁盘不存在：$DISK"
        pause
        return 1
    fi

    # 解析真实物理设备路径（防止软链接绕过检查）
    REAL_DISK="$(readlink -f "$DISK")"

    if [ "$(lsblk -no TYPE "$REAL_DISK" 2>/dev/null | head -n1)" != "disk" ]; then
        error "目标必须是整盘设备，例如 /dev/sdb，而不是分区 /dev/sdb1。"
        pause
        return 1
    fi

    # 安全检查：遍历根目录及启动分区的完整设备树，无法确认时默认拒绝。
    ROOT_DEV="$(findmnt -n -o SOURCE / 2>/dev/null | sed 's/\[.*\]//')"
    REAL_ROOT_DEV="$(readlink -f "$ROOT_DEV" 2>/dev/null)"
    TARGET_DISK_NAME="$(basename "$REAL_DISK")"
    ROOT_DISK_NAMES="$(lsblk -s -n -o NAME "$REAL_ROOT_DEV" 2>/dev/null)"
    if [ -z "$REAL_ROOT_DEV" ] || [ -z "$ROOT_DISK_NAMES" ]; then
        error "无法可靠识别根目录底层磁盘，出于安全考虑禁止分区。"
        pause
        return 1
    fi
    if printf '%s\n' "$ROOT_DISK_NAMES" | grep -Fxq "$TARGET_DISK_NAME"; then
        error "危险操作：目标磁盘属于系统根目录设备树，禁止分区。"
        pause
        return 1
    fi
    for CRITICAL_MOUNT in /boot /boot/efi; do
        CRITICAL_SRC="$(findmnt -n -o SOURCE "$CRITICAL_MOUNT" 2>/dev/null)"
        [ -n "$CRITICAL_SRC" ] || continue
        CRITICAL_REAL="$(readlink -f "$CRITICAL_SRC" 2>/dev/null)"
        CRITICAL_TREE="$(lsblk -s -n -o NAME "$CRITICAL_REAL" 2>/dev/null)"
        if printf '%s\n' "$CRITICAL_TREE" | grep -Fxq "$TARGET_DISK_NAME"; then
            error "目标磁盘承载 $CRITICAL_MOUNT，禁止分区。"
            pause
            return 1
        fi
    done
    if ! check_disk_in_use "$REAL_DISK"; then
        pause
        return 1
    fi

    echo
    warning "正在对目标磁盘操作：$REAL_DISK"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$REAL_DISK"

    echo
    if ! confirm "⚠️ 第一次确认：确定要清空并操作该磁盘吗？"; then
        return
    fi

    if ! confirm "⚠️ 第二次确认：数据即将毁灭，请再次确认！"; then
        return
    fi

    echo
    echo "请选择分区表类型"
    echo "------------------------------------------------------------"
    echo "  1. GPT (推荐，支持 >2TB 磁盘)"
    echo "  2. MBR (msdos)"
    echo "  0. 返回"
    echo

    printf "请选择 [1-2]: "
    read MODE

    case "$MODE" in
        1) LABEL="gpt" ;;
        2) LABEL="msdos" ;;
        0) return ;;
        *)
            warning "无效选项。"
            pause
            return
            ;;
    esac

    printf "${RED}高危确认：请输入 %s 才会继续分区：${NC}" "$REAL_DISK"
    read -r FINAL_DISK
    if [ "$FINAL_DISK" != "$REAL_DISK" ]; then
        warning "确认不一致，已取消分区操作。"
        pause
        return 1
    fi

    # 检查并自动安装 parted 依赖
if ! command -v parted >/dev/null 2>&1; then
    warning "未检测到 parted 工具，正在尝试自动安装..."
    case "$PKG" in
        apt)
            run_root apt-get update -qq && run_root apt-get install -y parted
            ;;
        dnf|yum)
            run_root "$PKG" install -y parted
            ;;
        *)
            error "无法自动安装 parted，请手动安装后重试。"
            pause
            return 1
            ;;
    esac
fi

    echo
    info "正在清除旧分区表并创建 $LABEL 分区表..."

    if ! run_root parted -s -a optimal "$REAL_DISK" mklabel "$LABEL"; then
        error "创建 $LABEL 分区表失败。"
        pause
        return 1
    fi

    info "正在创建全容量主分区..."

    if ! run_root parted -s -a optimal "$REAL_DISK" mkpart primary 1MiB 100%; then
        error "创建分区失败。"
        pause
        return 1
    fi

    info "正在刷新内核分区表..."
    run_root partprobe "$REAL_DISK" 2>/dev/null || true
    run_root udevadm settle 2>/dev/null || true
    sleep 2

    # 获取最新创建的分区路径（通过 lsblk 获取第 1 个子分区，避免正则拼错 p1/1）
    PART_NAME="$(lsblk -no NAME -l "$REAL_DISK" | grep -v "^$(basename "$REAL_DISK")$" | head -n1)"

    if [ -n "$PART_NAME" ]; then
        PART="/dev/$PART_NAME"
    else
        PART=""
    fi

    echo
    if [ -z "$PART" ] || [ ! -b "$PART" ]; then
        error "分区创建完成，但内核未能识别到新分区列表。"
        echo "当前磁盘状态："
        lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$REAL_DISK"
        pause
        return 1
    fi

    success "磁盘分区创建成功！"
    success "新生成的设备分区：$PART"

    echo
    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$REAL_DISK"

    pause
}
disk_format() {
    show_header

    echo "磁盘格式化"
    echo "------------------------------------------------------------"

    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
    echo

    printf "请输入目标分区（例如 /dev/sdb1）: "
    read PART

    PART="$(printf '%s' "$PART" | trim_str)"

    if [ ! -b "$PART" ]; then
        error "分区不存在：$PART"
        pause
        return
    fi

    if [ "$(lsblk -no TYPE "$PART" 2>/dev/null | head -n1)" != "part" ]; then
        error "只允许格式化明确识别的分区，禁止格式化整盘或其他块设备。"
        pause
        return 1
    fi
    if lsblk -nrpo TYPE "$PART" 2>/dev/null | grep -Eq 'lvm|raid|crypt|mpath'; then
        error "目标分区属于 LVM/RAID/加密/多路径设备，拒绝直接格式化。"
        pause
        return 1
    fi
    if command -v swapon >/dev/null 2>&1 && swapon --noheadings --raw --show=NAME 2>/dev/null | grep -Fxq "$PART"; then
        error "目标分区正在作为 Swap 使用，拒绝格式化。"
        pause
        return 1
    fi
    if [ -d "/sys/class/block/$(basename "$PART")/holders" ] && [ "$(ls -A "/sys/class/block/$(basename "$PART")/holders" 2>/dev/null)" ]; then
        error "目标分区存在内核 Holder，拒绝格式化。"
        pause
        return 1
    fi

    MNT="$(findmnt -n -o TARGET --source "$PART" 2>/dev/null | head -n1)"
    if [ -n "$MNT" ]; then
        error "危险操作：目标分区 [$PART] 已挂载到 $MNT。"
        warning "请先卸载后再格式化；脚本不会格式化任何已挂载分区。"
        pause
        return 1
    fi

    printf "${RED}高危确认：请输入 %s 以继续格式化：${NC}" "$PART"
    read -r TYPED_PART
    if [ "$TYPED_PART" != "$PART" ]; then
        warning "确认不一致，已取消格式化。"
        pause
        return 1
    fi

    echo
    echo "1. ext4 (推荐 Ubuntu / Debian)"
    echo "2. xfs  (推荐 CentOS / RHEL)"
    echo "0. 返回"
    echo

    printf "请选择文件系统 [1-2]: "
    read FS

    case "$FS" in
        1) FSTYPE="ext4" ;;
        2) FSTYPE="xfs" ;;
        *) return ;;
    esac

    # 检查 xfs 工具链
    if [ "$FSTYPE" = "xfs" ] && ! command -v mkfs.xfs >/dev/null 2>&1; then
        info "正在安装 xfs 格式化工具包 (xfsprogs)..."
        case "$PKG" in
            apt)
                run_root apt-get update -qq
                run_root apt-get install -y xfsprogs
                ;;
            dnf|yum)
                run_root "$PKG" install -y xfsprogs
                ;;
            *)
                error "无法自动安装 xfsprogs，请手动安装后重试。"
                pause
                return 1
                ;;
        esac
        command -v mkfs.xfs >/dev/null 2>&1 || {
            error "xfsprogs 安装后仍未找到 mkfs.xfs。"
            pause
            return 1
        }
    fi

    echo
    info "正在格式化 $PART 为 $FSTYPE..."
    if [ "$FSTYPE" = "ext4" ]; then
        run_root mkfs.ext4 -F "$PART"
        FORMAT_RC=$?
    else
        run_root mkfs.xfs -f "$PART"
        FORMAT_RC=$?
    fi

    if [ "$FORMAT_RC" -eq 0 ]; then
        success "分区 $PART 格式化完成。"
    else
        error "格式化操作失败。"
    fi

    pause
}

disk_mount() {
    show_header

    echo "磁盘挂载"
    echo "------------------------------------------------------------"

    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,UUID
    echo

    printf "请输入分区路径（例如 /dev/sdb1）: "
    read PART
    PART="$(printf '%s' "$PART" | trim_str)"

    printf "请输入挂载目录（例如 /data）: "
    read MOUNT_POINT
    MOUNT_POINT="$(printf '%s' "$MOUNT_POINT" | trim_str)"

    if [ ! -b "$PART" ]; then
        error "分区不存在：$PART"
        pause
        return
    fi

    case "$MOUNT_POINT" in
        /*) : ;;
        *)
            error "挂载目录必须是绝对路径。"
            pause
            return
            ;;
    esac

    if printf '%s' "$MOUNT_POINT" | grep -q '[[:space:]]'; then
        error "挂载目录暂不支持包含空格。"
        pause
        return
    fi

    if printf '%s' "$MOUNT_POINT" | grep -q '\.\.'; then
        error "挂载目录不能包含 ..。"
        pause
        return
    fi

    if findmnt -n -- "$MOUNT_POINT" >/dev/null 2>&1; then
        error "挂载点 $MOUNT_POINT 已被使用。"
        pause
        return
    fi

    if findmnt -S "$PART" >/dev/null 2>&1; then
        error "分区 $PART 已经挂载到：$(findmnt -n -o MOUNTPOINT -S "$PART" 2>/dev/null | head -n1)"
        pause
        return
    fi

    if ! run_root mkdir -p "$MOUNT_POINT"; then
        error "创建挂载目录失败：$MOUNT_POINT"
        pause
        return
    fi

    UUID="$(blkid -s UUID -o value "$PART")"
    FSTYPE="$(blkid -s TYPE -o value "$PART")"

    if [ -z "$UUID" ] || [ -z "$FSTYPE" ]; then
        error "无法读取该分区的 UUID/文件系统，请确认该分区是否已格式化！"
        pause
        return
    fi

    info "正在挂载 $PART 到 $MOUNT_POINT..."
    if run_root mount "$PART" "$MOUNT_POINT"; then
        success "挂载成功。"
    else
        error "挂载失败，请检查挂载点权限或分区状态。"
        pause
        return
    fi

    if confirm "是否写入 /etc/fstab 配置开机自动挂载？"; then
        if ! grep -q "UUID=$UUID" /etc/fstab 2>/dev/null; then
            FSTAB_MOUNT="$(printf '%s' "$MOUNT_POINT" | sed 's/\\/\\\\/g; s/ /\\040/g; s/\t/\\011/g')"
            if printf 'UUID=%s %s %s defaults,nofail 0 2\n' "$UUID" "$FSTAB_MOUNT" "$FSTYPE" |
                run_root tee -a /etc/fstab >/dev/null; then
                success "/etc/fstab 自动挂载记录添加成功。"
            else
                error "写入 /etc/fstab 失败；当前挂载仍有效，请检查配置。"
            fi
        else
            warning "/etc/fstab 中已存在该分区的配置，已跳过写入。"
        fi
    fi

    echo
    df -hT "$MOUNT_POINT"

    pause
}

disk_unmount() {
    show_header

    echo "当前挂载列表"
    echo "------------------------------------------------------------"

    df -hT
    echo

    printf "请输入挂载目录或分区路径（例如 /data 或 /dev/sdb1）: "
    read TARGET
    TARGET="$(echo "$TARGET" | xargs)"

    if [ -z "$TARGET" ]; then
        error "输入不能为空。"
        pause
        return
    fi

    # 读取取消挂载前对应的设备 UUID
    DEV="$(findmnt -n -o SOURCE "$TARGET" 2>/dev/null)"
    [ -n "$DEV" ] && UUID="$(blkid -s UUID -o value "$DEV")"

    info "正在卸载 $TARGET..."
    if run_root umount "$TARGET"; then
        success "卸载成功。"

        # 同步清理 /etc/fstab 中的残留配置
        if [ -n "$UUID" ] && grep -q "UUID=$UUID" /etc/fstab; then
            if confirm "是否同时清除 /etc/fstab 中的开机自动挂载记录？"; then
                run_root sed -i "/UUID=$UUID/d" /etc/fstab
                success "/etc/fstab 相关条目已清理。"
            fi
        fi
    else
        error "卸载失败！请检查是否有进程正在占用该目录（可尝试使用 lsof 或 fuser）。"
    fi

    pause
}

disk_menu() {

    while true; do

        show_header

        echo "磁盘管理"
        echo "------------------------------------------------------------"

        echo "  1. 磁盘列表"
        echo "  2. 磁盘分区"
        echo "  3. 格式化分区"
        echo "  4. 挂载分区"
        echo "  5. 卸载分区"
        echo "  6. fstab 管理"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1) disk_list ;;
            2) disk_partition ;;
            3) disk_format ;;
            4) disk_mount ;;
            5) disk_unmount ;;

            6)
                show_header
                echo "fstab 管理"
                echo "------------------------------------------------------------"
                cat /etc/fstab
                pause
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                sleep 1
                ;;

        esac

    done
}
# ==========================================================
# Network
# ==========================================================

network_info() {

    show_header

    echo "网络信息"
    echo "------------------------------------------------------------"

    echo "网卡："
    ip -br link

    echo
    echo "IP："
    ip -br addr

    echo
    echo "路由："
    ip route

    echo
    echo "DNS："
    grep '^nameserver' /etc/resolv.conf 2>/dev/null

    pause
}

# ----------------------------------------------------------
# 2. 网卡管理 (启停 / DHCP / 重启)
# ----------------------------------------------------------
network_device_menu() {
    while true; do
        show_header
        echo "网卡管理"
        echo "------------------------------------------------------------"
        echo "  1. 启用网卡 (ip link set up)"
        echo "  2. 禁用网卡 (ip link set down)"
        echo "  3. 切换网卡为 DHCP 动态获取"
        echo "  4. 重启网络服务 / 网卡"
        echo
        echo "  0. 返回"
        echo

        printf "请选择: "
        read DEV_MENU

        case "$DEV_MENU" in
            1)
                show_header
                ip -br link show | grep -v 'lo'
                echo
                printf "请输入要启用的网卡名称: "
                read IFACE
                IFACE="$(echo "$IFACE" | xargs)"
                if [ -n "$IFACE" ]; then
                    run_root ip link set "$IFACE" up && success "网卡 $IFACE 已启用。" || error "操作失败。"
                fi
                pause
                ;;
            2)
                show_header
                ip -br link show | grep -v 'lo'
                echo
                printf "请输入要禁用的网卡名称: "
                read IFACE
                IFACE="$(echo "$IFACE" | xargs)"
                if confirm "确定禁用网卡 $IFACE 吗？(远程连接可能断开)"; then
                    run_root ip link set "$IFACE" down && success "网卡 $IFACE 已禁用。" || error "操作失败。"
                fi
                pause
                ;;
            3)
                show_header
                printf "请输入要切换为 DHCP 的网卡名称: "
                read IFACE
                IFACE="$(echo "$IFACE" | xargs)"

                if [ -z "$IFACE" ] || ! ip link show "$IFACE" >/dev/null 2>&1; then
                    error "网卡不存在。"
                    pause
                    continue
                fi

                info "正在将 $IFACE 配置为 DHCP..."
                if command -v netplan >/dev/null 2>&1 && [ -d /etc/netplan ]; then
                    NETPLAN_FILE="/etc/netplan/99-utools-dhcp-$IFACE.yaml"
                    NETPLAN_BACKUP="/etc/netplan/backup-utools-$(date +%Y%m%d-%H%M%S)-$$"
                    if ! run_root mkdir -p "$NETPLAN_BACKUP" ||
                        ! run_root find /etc/netplan -maxdepth 1 -type f -name '*.yaml' -exec cp -a {} "$NETPLAN_BACKUP/" \;; then
                        error "无法备份现有 Netplan 配置，已取消修改。"
                        pause
                        continue
                    fi
                    run_root rm -f "/etc/netplan/99-utools-static-$IFACE.yaml"
                    if ! run_root tee "$NETPLAN_FILE" >/dev/null <<EOF
network:
  version: 2
  ethernets:
    $IFACE:
      dhcp4: true
EOF
                    then
                        error "写入 DHCP 配置失败。"
                        run_root cp -a "$NETPLAN_BACKUP"/. /etc/netplan/ 2>/dev/null || true
                    elif run_root chmod 600 "$NETPLAN_FILE" && run_root netplan generate && run_root netplan try --timeout 60; then
                        success "Netplan DHCP 配置已确认。"
                    else
                        error "Netplan DHCP 配置失败或未确认，正在恢复原配置。"
                        run_root rm -f "$NETPLAN_FILE" "/etc/netplan/99-utools-static-$IFACE.yaml"
                        run_root cp -a "$NETPLAN_BACKUP"/. /etc/netplan/ 2>/dev/null || error "Netplan 配置自动恢复失败，请手动恢复 $NETPLAN_BACKUP。"
                    fi
                elif command -v nmcli >/dev/null 2>&1; then
                    CONN_NAME="$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null)"
                    [ -z "$CONN_NAME" ] && CONN_NAME="$IFACE"
                    run_root nmcli connection modify "$CONN_NAME" ipv4.method auto && run_root nmcli connection up "$CONN_NAME" && success "NetworkManager 切换 DHCP 成功！" || error "应用失败。"
                else
                    error "系统缺少 Netplan 或 NetworkManager，无法自动配置。"
                fi
                pause
                ;;
            4)
                show_header
                info "正在重启网络服务..."
                if systemctl is-active --quiet NetworkManager; then
                    run_root systemctl restart NetworkManager && success "NetworkManager 已重启。"
                elif systemctl is-active --quiet systemd-networkd; then
                    run_root systemctl restart systemd-networkd && success "systemd-networkd 已重启。"
                else
                    run_root systemctl restart networking 2>/dev/null || run_root systemctl restart network 2>/dev/null
                    success "网络服务已重启。"
                fi
                pause
                ;;
            0) return ;;
            *) warning "无效选项。" ;;
        esac
    done
}

# ----------------------------------------------------------
# 3. 静态 IP 设置 (Netplan / NetworkManager)
# ----------------------------------------------------------
network_static_ip() {
    show_header

    echo "静态 IP 设置"
    echo "------------------------------------------------------------"

    echo "当前可用物理网卡："
    ip -br link show | grep -vE 'lo|docker|veth|br-' | awk '{print $1, "(" $2 ")"}'
    echo

    printf "请输入要配置的网卡名称（例如 eth0 / enp1s0）: "
    read IFACE
    IFACE="$(echo "$IFACE" | xargs)"

    if [ -z "$IFACE" ] || ! ip link show "$IFACE" >/dev/null 2>&1; then
        error "网卡 $IFACE 不存在！"
        pause
        return 1
    fi

    printf "请输入静态 IP 地址（例如 192.168.1.100）: "
    read IPADDR
    IPADDR="$(echo "$IPADDR" | xargs)"

    printf "请输入子网掩码位数 [默认 24]: "
    read PREFIX
    PREFIX="$(echo "$PREFIX" | xargs)"
    [ -z "$PREFIX" ] && PREFIX="24"

    printf "请输入网关地址（例如 192.168.1.1）: "
    read GATEWAY
    GATEWAY="$(echo "$GATEWAY" | xargs)"

    printf "请输入主 DNS [默认 223.5.5.5]: "
    read DNS1
    DNS1="$(echo "$DNS1" | xargs)"
    [ -z "$DNS1" ] && DNS1="223.5.5.5"

    printf "请输入备用 DNS [默认 114.114.114.114]: "
    read DNS2
    DNS2="$(echo "$DNS2" | xargs)"
    [ -z "$DNS2" ] && DNS2="114.114.114.114"

    if ! is_ipv4 "$IPADDR"; then
        error "静态 IP 地址无效：$IPADDR"
        pause
        return 1
    fi

    if ! is_prefix "$PREFIX"; then
        error "子网掩码位数无效：$PREFIX"
        pause
        return 1
    fi

    if ! is_ipv4 "$GATEWAY"; then
        error "网关地址无效：$GATEWAY"
        pause
        return 1
    fi

    if ! is_ipv4 "$DNS1"; then
        error "主 DNS 无效：$DNS1"
        pause
        return 1
    fi

    if [ -n "$DNS2" ] && ! is_ipv4 "$DNS2"; then
        error "备用 DNS 无效：$DNS2"
        pause
        return 1
    fi

    echo
    warning "确认配置信息："
    echo "网卡    : $IFACE"
    echo "静态 IP : $IPADDR/$PREFIX"
    echo "网关    : $GATEWAY"
    echo "DNS     : $DNS1, $DNS2"
    echo

    if ! confirm "确定要应用此静态 IP 配置吗？"; then
        return
    fi

    echo
    info "正在应用网络配置..."

    if command -v netplan >/dev/null 2>&1 && [ -d /etc/netplan ]; then
        NETPLAN_FILE="/etc/netplan/99-utools-static-$IFACE.yaml"
        NETPLAN_BACKUP="/etc/netplan/backup-utools-$(date +%Y%m%d-%H%M%S)-$$"
        if ! run_root mkdir -p "$NETPLAN_BACKUP" ||
            ! run_root find /etc/netplan -maxdepth 1 -type f -name '*.yaml' -exec cp -a {} "$NETPLAN_BACKUP/" \;; then
            error "无法备份现有 Netplan 配置，已取消修改。"
            pause
            return 1
        fi
        run_root rm -f "/etc/netplan/99-utools-dhcp-$IFACE.yaml"

        run_root tee "$NETPLAN_FILE" >/dev/null <<EOF
network:
  version: 2
  ethernets:
    $IFACE:
      dhcp4: no
      addresses:
        - $IPADDR/$PREFIX
      routes:
        - to: default
          via: $GATEWAY
      nameservers:
        addresses: [$DNS1${DNS2:+, $DNS2}]
EOF
        run_root chmod 600 "$NETPLAN_FILE"

        if ! run_root netplan generate; then
            error "Netplan 配置验证失败，正在恢复原配置。"
            run_root rm -f "$NETPLAN_FILE" "/etc/netplan/99-utools-dhcp-$IFACE.yaml"
            run_root cp -a "$NETPLAN_BACKUP"/. /etc/netplan/ 2>/dev/null || error "Netplan 配置自动恢复失败，请手动恢复 $NETPLAN_BACKUP。"
        elif run_root netplan try --timeout 60; then
            success "Netplan 静态 IP 配置已确认。"
        else
            error "Netplan 配置未确认或应用失败，正在恢复原配置。"
            run_root rm -f "$NETPLAN_FILE" "/etc/netplan/99-utools-dhcp-$IFACE.yaml"
            run_root cp -a "$NETPLAN_BACKUP"/. /etc/netplan/ 2>/dev/null || error "Netplan 配置自动恢复失败，请手动恢复 $NETPLAN_BACKUP。"
            run_root netplan generate 2>/dev/null || true
        fi

    elif command -v nmcli >/dev/null 2>&1; then
        CONN_NAME="$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null)"
        [ -z "$CONN_NAME" ] && CONN_NAME="$IFACE"

        run_root nmcli connection modify "$CONN_NAME" \
            ipv4.method manual \
            ipv4.addresses "$IPADDR/$PREFIX" \
            ipv4.gateway "$GATEWAY" \
            ipv4.dns "$DNS1 $DNS2"

        if run_root nmcli connection up "$CONN_NAME"; then
            success "NetworkManager 静态 IP 配置成功！"
        else
            error "NetworkManager 应用失败。"
        fi
    else
        error "未在系统中找到 Netplan 或 NetworkManager，无法自动配置。"
        pause
        return 1
    fi

    echo
    info "更新后的 IP 状态："
    ip -br addr show "$IFACE"

    pause
}

# ----------------------------------------------------------
# 4. DNS 设置
# ----------------------------------------------------------
network_dns_setting() {
    show_header

    echo "DNS 设置"
    echo "------------------------------------------------------------"

    echo "当前 DNS 配置 (/etc/resolv.conf)："
    grep '^nameserver' /etc/resolv.conf 2>/dev/null
    echo

    echo "常用公共 DNS："
    echo "  1. 阿里 DNS (223.5.5.5 / 223.6.6.6)"
    echo "  2. 腾讯 DNS (119.29.29.29 / 1.12.12.12)"
    echo "  3. 114 DNS (114.114.114.114 / 114.114.115.115)"
    echo "  4. Google DNS (8.8.8.8 / 8.8.4.4)"
    echo "  5. 自定义 DNS"
    echo "  0. 返回"
    echo

    printf "请选择: "
    read DNS_CHOICE

    case "$DNS_CHOICE" in
        1) DNS1="223.5.5.5"; DNS2="223.6.6.6" ;;
        2) DNS1="119.29.29.29"; DNS2="1.12.12.12" ;;
        3) DNS1="114.114.114.114"; DNS2="114.114.115.115" ;;
        4) DNS1="8.8.8.8"; DNS2="8.8.4.4" ;;
        5)
            printf "请输入主 DNS: "
            read DNS1
            printf "请输入备用 DNS (可选): "
            read DNS2
            ;;
        0) return ;;
        *) warning "无效选项。"; pause; return ;;
    esac

    DNS1="$(printf '%s' "$DNS1" | trim_str)"
    DNS2="$(printf '%s' "$DNS2" | trim_str)"

    if ! is_ipv4 "$DNS1"; then
        error "主 DNS 无效：$DNS1"
        pause
        return
    fi

    if [ -n "$DNS2" ] && ! is_ipv4 "$DNS2"; then
        error "备用 DNS 无效：$DNS2"
        pause
        return
    fi

    if [ -L /etc/resolv.conf ] || [ ! -f /etc/resolv.conf ]; then
        error "检测到 /etc/resolv.conf 是符号链接或不是普通文件。"
        info "为避免破坏 systemd-resolved/NetworkManager，请改用 netplan、nmcli 或 resolvectl 管理 DNS。"
        pause
        return 1
    fi

    info "正在备份并更新 DNS 为: $DNS1 ${DNS2:+$DNS2}..."

    run_root cp -a /etc/resolv.conf "/etc/resolv.conf.bak.$(date +%Y%m%d-%H%M%S)" || true

    if [ -n "$DNS2" ]; then
        printf 'nameserver %s\nnameserver %s\n' "$DNS1" "$DNS2" |
            run_root tee /etc/resolv.conf >/dev/null
    else
        printf 'nameserver %s\n' "$DNS1" |
            run_root tee /etc/resolv.conf >/dev/null
    fi

    success "DNS 配置完成。"
    pause
}

network_route_menu() {
    while true; do
        show_header
        echo "静态路由管理"
        echo "------------------------------------------------------------"
        echo "当前路由表："
        ip route
        echo
        echo "  1. 添加静态路由"
        echo "  2. 删除静态路由"
        echo "  0. 返回"
        echo

        printf "请选择: "
        read ROUTE_MENU

        case "$ROUTE_MENU" in
            1)
                printf "目标网段/IP (例如 10.0.0.0/8 或 192.168.2.100): "
                read TARGET_NET
                printf "下一跳网关 (Gateway): "
                read NEXT_HOP
                TARGET_NET="$(echo "$TARGET_NET" | xargs)"
                NEXT_HOP="$(echo "$NEXT_HOP" | xargs)"

                if [ -n "$TARGET_NET" ] && [ -n "$NEXT_HOP" ]; then
                    run_root ip route add "$TARGET_NET" via "$NEXT_HOP" && success "路由添加成功。" || error "添加失败。"
                fi
                pause
                ;;
            2)
                printf "要删除的目标网段/IP: "
                read TARGET_NET
                TARGET_NET="$(echo "$TARGET_NET" | xargs)"

                if [ -n "$TARGET_NET" ]; then
                    run_root ip route del "$TARGET_NET" && success "路由删除成功。" || error "删除失败。"
                fi
                pause
                ;;
            0) return ;;
            *) warning "无效选项。" ;;
        esac
    done
}

# ----------------------------------------------------------
# 主菜单逻辑
# ----------------------------------------------------------
network_menu() {

    while true; do

        show_header

        echo "网络管理"
        echo "------------------------------------------------------------"

        echo "  1. 网络信息"
        echo "  2. 网卡管理"
        echo "  3. 静态 IP"
        echo "  4. DNS 设置"
        echo "  5. 路由管理"
        echo "  6. 防火墙"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)
                network_info
                ;;

            2)
                network_device_menu
                ;;

            3)
                network_static_ip
                ;;

            4)
                network_dns_setting
                ;;

            5)
                network_route_menu
                ;;

            6)
                firewall_menu
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                sleep 1
                ;;

        esac

    done
}

# ==========================================================
# Firewall
# ==========================================================
firewall_status() {

    show_header

    if command -v ufw >/dev/null 2>&1; then

        run_root ufw status verbose

    elif command -v firewall-cmd >/dev/null 2>&1; then

        run_root firewall-cmd --state
        echo "------------------------------------------------------------"
        run_root firewall-cmd --list-all

    else

        warning "未检测到 UFW 或 firewalld 防火墙。"
        echo
        if confirm "当前未安装防火墙，是否立即进入安装流程？"; then
            firewall_install
            return
        fi

    fi

    pause
}

firewall_install() {
    show_header

    echo "防火墙安装"
    echo "------------------------------------------------------------"

    if command -v ufw >/dev/null 2>&1 || command -v firewall-cmd >/dev/null 2>&1; then
        info "当前系统已安装防火墙工具："
        command -v ufw >/dev/null 2>&1 && echo "  - UFW (已安装)"
        command -v firewall-cmd >/dev/null 2>&1 && echo "  - firewalld (已安装)"
        echo
        if ! confirm "确定要重新安装或安装另一个防火墙吗？"; then
            return
        fi
    fi

    echo "请选择要安装的防火墙软件："
    echo "  1. UFW       (推荐 Debian / Ubuntu 体系)"
    echo "  2. firewalld (推荐 CentOS / RHEL / Rocky 体系)"
    echo "  0. 返回"
    echo

    printf "请选择 [0-2]: "
    read FW_CHOICE
    FW_CHOICE="$(echo "$FW_CHOICE" | xargs)"

    case "$FW_CHOICE" in
        1)
            info "正在安装 UFW..."
            if [ "$PKG" = "apt" ]; then
                run_root apt-get update >/dev/null 2>&1
                run_root apt-get install -y ufw
            else
                run_root $PKG install -y epel-release 2>/dev/null
                run_root $PKG install -y ufw
            fi

            # ⚠️ 关键操作：启用前先放行 22 端口，防止 SSH 断开失联
            info "正在初始配置 UFW (默认放行 22 端口以防失联)..."
            run_root ufw allow 22/tcp >/dev/null 2>&1
            run_root ufw --force enable >/dev/null 2>&1
            run_root systemctl enable ufw >/dev/null 2>&1

            if command -v ufw >/dev/null 2>&1; then
                success "UFW 安装并启用成功！"
            else
                error "UFW 安装失败，请检查网络或软件源。"
            fi
            ;;
        2)
            info "正在安装 firewalld..."
            if [ "$PKG" = "apt" ]; then
                run_root apt-get update >/dev/null 2>&1
                run_root apt-get install -y firewalld
            else
                run_root $PKG install -y firewalld
            fi

            info "正在启动 firewalld 服务..."
            run_root systemctl enable --now firewalld >/dev/null 2>&1

            if command -v firewall-cmd >/dev/null 2>&1; then
                success "firewalld 安装并启用成功！"
            else
                error "firewalld 安装失败，请检查网络或软件源。"
            fi
            ;;
        0|*)
            return
            ;;
    esac

    pause
}

firewall_menu() {

    while true; do

        show_header

        echo "防火墙管理"
        echo "------------------------------------------------------------"

        echo "  1. 防火墙状态"
        echo "  2. 安装防火墙"
        echo "  3. 开放端口"
        echo "  4. 删除端口"
        echo "  5. 启用防火墙"
        echo "  6. 禁用防火墙"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)
                firewall_status
                ;;

            2)
                firewall_install
                ;;

            3)
                show_header
                if ! command -v ufw >/dev/null 2>&1 && ! command -v firewall-cmd >/dev/null 2>&1; then
                    warning "未安装任何防火墙，请先选择 [2. 安装防火墙]。"
                    pause
                    continue
                fi

                printf "端口 (例如 80 或 8080/tcp): "
                read PORT
                PORT="$(echo "$PORT" | xargs)"
                PORT="$(normalize_port "$PORT")"
                if ! is_valid_port_spec "$PORT"; then
                    error "端口格式无效。请输入 1-65535/tcp 或 1-65535/udp。"
                    pause
                    continue
                fi

                if command -v ufw >/dev/null 2>&1; then
                    if run_root ufw allow "$PORT"; then success "端口规则 [$PORT] 已添加。"; else error "端口规则添加失败。"; fi
                elif command -v firewall-cmd >/dev/null 2>&1; then
                    if run_root firewall-cmd --permanent --add-port="$PORT" && run_root firewall-cmd --reload; then success "端口规则 [$PORT] 已添加。"; else error "端口规则添加或重载失败。"; fi
                fi
                pause
                ;;

            4)
                show_header
                if ! command -v ufw >/dev/null 2>&1 && ! command -v firewall-cmd >/dev/null 2>&1; then
                    warning "未安装任何防火墙。"
                    pause
                    continue
                fi

                printf "要删除的端口 (例如 80 或 8080/tcp): "
                read PORT
                PORT="$(echo "$PORT" | xargs)"
                PORT="$(normalize_port "$PORT")"
                if ! is_valid_port_spec "$PORT"; then
                    error "端口格式无效。请输入 1-65535/tcp 或 1-65535/udp。"
                    pause
                    continue
                fi

                if command -v ufw >/dev/null 2>&1; then
                    if run_root ufw delete allow "$PORT"; then success "端口规则 [$PORT] 已删除。"; else error "端口规则删除失败。"; fi
                elif command -v firewall-cmd >/dev/null 2>&1; then
                    if run_root firewall-cmd --permanent --remove-port="$PORT" && run_root firewall-cmd --reload; then success "端口规则 [$PORT] 已删除。"; else error "端口规则删除或重载失败。"; fi
                fi
                pause
                ;;

            5)
                show_header
                if command -v ufw >/dev/null 2>&1; then
                    SSH_PORT="$(get_ssh_port)"
                    if ! is_valid_port_spec "$SSH_PORT/tcp"; then
                        error "无法可靠确认 SSH 端口，已取消启用防火墙。"
                        pause
                        continue
                    fi
                    if ! run_root ufw allow "$SSH_PORT/tcp"; then
                        error "无法放行 SSH 端口 $SSH_PORT，已取消启用防火墙。"
                        pause
                        continue
                    fi
                    if run_root ufw --force enable; then
                        success "UFW 防火墙已启用，SSH TCP $SSH_PORT 已放行。"
                    else
                        error "UFW 启用失败。"
                    fi
                elif command -v firewall-cmd >/dev/null 2>&1; then
                    SSH_PORT="$(get_ssh_port)"
                    if ! is_valid_port_spec "$SSH_PORT/tcp"; then
                        error "无法可靠确认 SSH 端口，已取消启用防火墙。"
                        pause
                        continue
                    fi
                    if run_root firewall-cmd --permanent --add-port="$SSH_PORT/tcp" &&
                        run_root firewall-cmd --reload &&
                        run_root systemctl enable --now firewalld; then
                        success "firewalld 已启用，SSH TCP $SSH_PORT 已放行。"
                    else
                        error "firewalld 配置或启动失败。"
                    fi
                else
                    warning "未安装任何防火墙。"
                fi
                pause
                ;;

            6)
                show_header
                if command -v ufw >/dev/null 2>&1; then
                    if run_root ufw disable; then warning "UFW 防火墙已禁用。"; else error "UFW 禁用失败。"; fi
                elif command -v firewall-cmd >/dev/null 2>&1; then
                    if run_root systemctl disable --now firewalld; then warning "firewalld 防火墙已禁用。"; else error "firewalld 禁用失败。"; fi
                else
                    warning "未安装任何防火墙。"
                fi
                pause
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                sleep 1
                ;;

        esac

    done
}
# ==========================================================
# Security Management - SSH brute-force protection (Fail2ban)
# ==========================================================

valid_integer_range() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge "$2" ] 2>/dev/null && [ "$1" -le "$3" ] 2>/dev/null
}

ssh_protection_configure() {
    show_header
    echo "SSH 防爆破配置 (Fail2ban)"
    echo "------------------------------------------------------------"

    SSH_PORT="$(get_ssh_port)"
    if ! is_valid_port_spec "$SSH_PORT/tcp"; then
        error "无法可靠识别 SSH 监听端口，已停止配置。"
        pause
        return 1
    fi

    if ! command -v fail2ban-client >/dev/null 2>&1; then
        info "正在安装 Fail2ban..."
        case "$PKG" in
            apt)
                run_root apt-get update && run_root apt-get install -y fail2ban || {
                    error "Fail2ban 安装失败。"
                    pause
                    return 1
                }
                ;;
            dnf|yum)
                if ! run_root "$PKG" install -y fail2ban; then
                    warning "当前软件源未找到 Fail2ban，尝试启用 EPEL 软件源..."
                    if ! run_root "$PKG" install -y epel-release || ! run_root "$PKG" install -y fail2ban; then
                        error "Fail2ban 安装失败，请检查软件源及 EPEL 可用性。"
                        pause
                        return 1
                    fi
                fi
                ;;
            *)
                error "当前系统包管理器不受支持。"
                pause
                return 1
                ;;
        esac
    fi

    printf "连续失败次数上限 [默认 5，范围 1-20]: "
    IFS= read -r SSH_MAXRETRY || return 1
    [ -n "$SSH_MAXRETRY" ] || SSH_MAXRETRY=5
    if ! valid_integer_range "$SSH_MAXRETRY" 1 20; then
        error "失败次数必须是 1-20 之间的整数。"
        pause
        return 1
    fi

    printf "统计失败次数的时间窗口（分钟）[默认 10，范围 1-1440]: "
    IFS= read -r SSH_FINDTIME || return 1
    [ -n "$SSH_FINDTIME" ] || SSH_FINDTIME=10
    if ! valid_integer_range "$SSH_FINDTIME" 1 1440; then
        error "时间窗口必须是 1-1440 之间的整数。"
        pause
        return 1
    fi

    printf "封禁时长（分钟）[默认 60，范围 1-10080]: "
    IFS= read -r SSH_BANTIME || return 1
    [ -n "$SSH_BANTIME" ] || SSH_BANTIME=60
    if ! valid_integer_range "$SSH_BANTIME" 1 10080; then
        error "封禁时长必须是 1-10080 之间的整数。"
        pause
        return 1
    fi

    printf "可信 IPv4 地址（可选，留空跳过；例如 203.0.113.10）: "
    IFS= read -r SSH_TRUSTED_IP || return 1
    SSH_TRUSTED_IP="$(printf '%s' "$SSH_TRUSTED_IP" | trim_str)"
    if [ -n "$SSH_TRUSTED_IP" ] && ! is_ipv4 "$SSH_TRUSTED_IP"; then
        error "可信地址格式无效，目前仅接受单个标准 IPv4 地址。"
        pause
        return 1
    fi

    SSH_CONFIG_DIR="/etc/fail2ban/jail.d"
    SSH_CONFIG_FILE="$SSH_CONFIG_DIR/utools-sshd.local"
    SSH_CONFIG_TMP="$SSH_CONFIG_FILE.tmp.$$"
    SSH_CONFIG_BACKUP=""

    if ! run_root mkdir -p "$SSH_CONFIG_DIR"; then
        error "无法创建 Fail2ban 配置目录。"
        pause
        return 1
    fi

    if run_root test -f "$SSH_CONFIG_FILE"; then
        SSH_CONFIG_BACKUP="$SSH_CONFIG_FILE.bak.$(date +%Y%m%d%H%M%S).$$"
        if ! run_root cp -p "$SSH_CONFIG_FILE" "$SSH_CONFIG_BACKUP"; then
            error "原配置备份失败，已取消修改。"
            pause
            return 1
        fi
    fi

    SSH_IGNOREIP="127.0.0.1/8 ::1"
    [ -n "$SSH_TRUSTED_IP" ] && SSH_IGNOREIP="$SSH_IGNOREIP $SSH_TRUSTED_IP"

    if ! {
        printf '[sshd]\n'
        printf 'enabled = true\n'
        printf 'port = %s\n' "$SSH_PORT"
        printf 'maxretry = %s\n' "$SSH_MAXRETRY"
        printf 'findtime = %sm\n' "$SSH_FINDTIME"
        printf 'bantime = %sm\n' "$SSH_BANTIME"
        printf 'ignoreip = %s\n' "$SSH_IGNOREIP"
        printf 'backend = auto\n'
    } | run_root tee "$SSH_CONFIG_TMP" >/dev/null; then
        error "写入 Fail2ban 配置失败。"
        pause
        return 1
    fi

    if ! run_root mv "$SSH_CONFIG_TMP" "$SSH_CONFIG_FILE"; then
        error "安装 Fail2ban 配置文件失败。"
        pause
        return 1
    fi

    if ! run_root fail2ban-client -t; then
        error "Fail2ban 配置检查失败，正在恢复原配置。"
        if [ -n "$SSH_CONFIG_BACKUP" ]; then
            run_root cp -p "$SSH_CONFIG_BACKUP" "$SSH_CONFIG_FILE"
        else
            run_root rm -f "$SSH_CONFIG_FILE"
        fi
        pause
        return 1
    fi

    if run_root systemctl enable --now fail2ban && run_root fail2ban-client reload; then
        success "SSH 防爆破已启用。"
        info "SSH 端口：$SSH_PORT/tcp；失败上限：$SSH_MAXRETRY；统计窗口：${SSH_FINDTIME} 分钟；封禁时长：${SSH_BANTIME} 分钟。"
        [ -n "$SSH_TRUSTED_IP" ] && info "可信 IPv4 已加入白名单：$SSH_TRUSTED_IP"
        [ -n "$SSH_CONFIG_BACKUP" ] && info "原配置备份：$SSH_CONFIG_BACKUP"
    else
        error "Fail2ban 服务启动或重载失败，请检查服务日志。"
        if [ -n "$SSH_CONFIG_BACKUP" ]; then
            run_root cp -p "$SSH_CONFIG_BACKUP" "$SSH_CONFIG_FILE"
        else
            run_root rm -f "$SSH_CONFIG_FILE"
        fi
        run_root fail2ban-client reload >/dev/null 2>&1
        pause
        return 1
    fi
    pause
}

ssh_protection_status() {
    show_header
    echo "SSH 防爆破状态"
    echo "------------------------------------------------------------"
    if ! command -v fail2ban-client >/dev/null 2>&1; then
        warning "Fail2ban 尚未安装。"
    else
        run_root systemctl status fail2ban --no-pager 2>&1 | sed -n '1,14p'
        echo
        run_root fail2ban-client status
        echo
        run_root fail2ban-client status sshd
    fi
    pause
}

ssh_protection_logs() {
    show_header
    echo "Fail2ban 日志（最近 80 行）"
    echo "------------------------------------------------------------"
    if command -v journalctl >/dev/null 2>&1; then
        run_root journalctl -u fail2ban -n 80 --no-pager
    elif [ -f /var/log/fail2ban.log ]; then
        run_root tail -n 80 /var/log/fail2ban.log
    else
        warning "未找到 Fail2ban 日志。"
    fi
    pause
}

ssh_protection_unban() {
    show_header
    echo "解除 SSH IP 封禁"
    echo "------------------------------------------------------------"
    if ! command -v fail2ban-client >/dev/null 2>&1; then
        error "Fail2ban 尚未安装。"
        pause
        return
    fi
    printf "要解除封禁的 IPv4 地址: "
    IFS= read -r SSH_UNBAN_IP || return
    if ! is_ipv4 "$SSH_UNBAN_IP"; then
        error "IPv4 地址格式无效。"
    elif run_root fail2ban-client set sshd unbanip "$SSH_UNBAN_IP"; then
        success "已提交解除封禁请求：$SSH_UNBAN_IP"
    else
        error "解除封禁失败，请确认该地址是否被 sshd jail 封禁。"
    fi
    pause
}

ssh_protection_disable() {
    show_header
    warning "此操作会停止 SSH 防爆破保护，但不会卸载 Fail2ban。"
    if confirm "确定停止并禁用 Fail2ban 服务吗？"; then
        if run_root systemctl disable --now fail2ban; then
            warning "Fail2ban 已停止并禁用。"
        else
            error "停止或禁用 Fail2ban 失败。"
        fi
    fi
    pause
}

# ==========================================================
# Extended Security Management
# ==========================================================

security_backup_dir="/var/backups/u-tools-security"

security_require_cmd() {
    command -v "$1" >/dev/null 2>&1 || { warning "未安装命令：$1"; return 1; }
}

security_ssh_audit() {
    show_header
    echo "SSH 安全配置审计"
    echo "------------------------------------------------------------"
    if ! command -v sshd >/dev/null 2>&1; then
        warning "未找到 sshd，无法读取 SSH 服务端有效配置。"
    else
        run_root sshd -t 2>&1
        if [ "$?" -eq 0 ]; then success "sshd 配置语法检查通过。"; else error "sshd 配置语法检查失败。"; fi
        echo
        run_root sshd -T 2>/dev/null | awk '
            $1=="port" || $1=="permitrootlogin" || $1=="passwordauthentication" ||
            $1=="pubkeyauthentication" || $1=="maxauthtries" || $1=="logingracetime" ||
            $1=="x11forwarding" || $1=="allowusers" || $1=="allowgroups" {print}
        '
    fi
    echo
    info "建议：优先使用密钥登录；确认密钥可用后再考虑关闭密码登录。"
    info "禁止 root 登录前，先确认存在可 sudo 的普通管理账户。"
    pause
}

security_ssh_harden() {
    show_header
    echo "SSH 安全加固（保守配置）"
    echo "------------------------------------------------------------"
    SSHD_MAIN="/etc/ssh/sshd_config"
    SSHD_DROPIN_DIR="/etc/ssh/sshd_config.d"
    SSHD_DROPIN="$SSHD_DROPIN_DIR/90-utools-security.conf"
    if ! command -v sshd >/dev/null 2>&1 || ! run_root test -f "$SSHD_MAIN"; then
        error "未找到 sshd 或主配置文件，无法加固。"; pause; return 1
    fi
    if ! run_root grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_MAIN"; then
        warning "主配置未明确包含 sshd_config.d/*.conf。为避免配置未生效或产生歧义，本次不自动修改。"
        info "请先使用 SSH 安全配置审计查看有效配置。"; pause; return 1
    fi
    if ! confirm "将设置 PermitRootLogin no、PubkeyAuthentication yes、MaxAuthTries 3、LoginGraceTime 30、X11Forwarding no；不会关闭密码认证。继续吗？"; then pause; return 0; fi
    SSHD_BACKUP="$security_backup_dir/sshd_config.$(date +%Y%m%d%H%M%S).$$"
    if ! run_root mkdir -p "$security_backup_dir" "$SSHD_DROPIN_DIR" || ! run_root cp -a "$SSHD_MAIN" "$SSHD_BACKUP"; then
        error "SSH 配置备份失败，已取消。"; pause; return 1
    fi
    if run_root test -f "$SSHD_DROPIN"; then
        SSHD_DROPIN_BACKUP="$SSHD_BACKUP.dropin"
        if ! run_root cp -a "$SSHD_DROPIN" "$SSHD_DROPIN_BACKUP"; then error "SSH drop-in 备份失败。"; pause; return 1; fi
    else
        SSHD_DROPIN_BACKUP=""
    fi
    if ! {
        printf '# Managed by U-Tools; backup: %s\n' "$SSHD_BACKUP"
        printf 'PermitRootLogin no\nPubkeyAuthentication yes\nMaxAuthTries 3\nLoginGraceTime 30\nX11Forwarding no\n'
    } | run_root tee "$SSHD_DROPIN.tmp.$$" >/dev/null || ! run_root mv "$SSHD_DROPIN.tmp.$$" "$SSHD_DROPIN"; then
        error "写入 SSH 加固配置失败。"; pause; return 1
    fi
    if ! run_root sshd -t; then
        error "SSH 配置检查失败，正在回滚。"
        if [ -n "$SSHD_DROPIN_BACKUP" ]; then run_root cp -a "$SSHD_DROPIN_BACKUP" "$SSHD_DROPIN"; else run_root rm -f "$SSHD_DROPIN"; fi
        pause; return 1
    fi
    if run_root systemctl reload sshd 2>/dev/null || run_root systemctl reload ssh 2>/dev/null; then
        success "SSH 保守加固配置已应用。"
        info "原配置备份：$SSHD_BACKUP"
        warning "请保持当前 SSH 会话，另开新会话验证登录后再退出。"
    else
        error "SSH 服务重载失败，正在回滚配置。"
        if [ -n "$SSHD_DROPIN_BACKUP" ]; then run_root cp -a "$SSHD_DROPIN_BACKUP" "$SSHD_DROPIN"; else run_root rm -f "$SSHD_DROPIN"; fi
        run_root systemctl reload sshd 2>/dev/null || run_root systemctl reload ssh 2>/dev/null
        pause; return 1
    fi
    pause
}

security_firewall_audit() {
    show_header
    echo "防火墙状态与规则审计"
    echo "------------------------------------------------------------"
    if command -v ufw >/dev/null 2>&1; then run_root ufw status verbose
    elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --state; run_root firewall-cmd --list-all-zones
    elif command -v nft >/dev/null 2>&1; then run_root nft list ruleset
    elif command -v iptables >/dev/null 2>&1; then run_root iptables -S; run_root ip6tables -S 2>/dev/null
    else warning "未检测到 UFW、firewalld、nftables 或 iptables。"; fi
    pause
}

security_ip_rule() {
    show_header
    echo "IP 黑名单管理"
    echo "------------------------------------------------------------"
    printf "IPv4 地址: "
    IFS= read -r SEC_IP || return 1
    if ! is_ipv4 "$SEC_IP"; then error "IPv4 地址无效。"; pause; return 1; fi
    echo "  1. 封禁该 IP"
    echo "  2. 删除该 IP 封禁规则"
    printf "请选择: "
    IFS= read -r SEC_ACTION || return 1
    case "$SEC_ACTION" in
        1)
            if ! confirm "确认封禁 $SEC_IP？请确保该地址不是当前管理出口 IP。"; then pause; return 0; fi
            if command -v ufw >/dev/null 2>&1; then run_root ufw deny from "$SEC_IP" to any
            elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --permanent --add-rich-rule="rule family=ipv4 source address=$SEC_IP drop" && run_root firewall-cmd --reload
            elif command -v fail2ban-client >/dev/null 2>&1; then run_root fail2ban-client set sshd banip "$SEC_IP"
            else error "没有可用的受支持封禁后端；未修改防火墙。"; pause; return 1; fi
            [ "$?" -eq 0 ] && success "已提交 $SEC_IP 封禁规则。" || error "封禁操作失败。"
            ;;
        2)
            if command -v ufw >/dev/null 2>&1; then run_root ufw status numbered; info "请从现有编号规则中确认并删除，避免误删其他规则。"
            elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --permanent --remove-rich-rule="rule family=ipv4 source address=$SEC_IP drop" && run_root firewall-cmd --reload
            elif command -v fail2ban-client >/dev/null 2>&1; then run_root fail2ban-client set sshd unbanip "$SEC_IP"
            else error "未检测到可用封禁后端。"; fi
            [ "$?" -eq 0 ] && success "删除/解封请求已执行。" || error "删除/解封操作失败。"
            ;;
        *) warning "无效选项。" ;;
    esac
    pause
}

security_account_audit() {
    show_header
    echo "系统账户与权限审计"
    echo "------------------------------------------------------------"
    echo "UID 0 账户（除 root 外应重点核实）："
    awk -F: '$3==0 {print "  " $1 " (UID=" $3 ")"}' /etc/passwd 2>/dev/null
    echo
    echo "可登录 Shell 的账户："
    awk -F: '$7 !~ /(nologin|false)$/ && $7 != "" {print "  " $1 " (" $7 ")"}' /etc/passwd 2>/dev/null
    echo
    echo "空密码账户检查（仅列出账户名；需 root 读取 shadow）："
    if [ -r /etc/shadow ]; then awk -F: '$2=="" {print "  " $1}' /etc/shadow; else warning "当前无法读取 /etc/shadow，跳过空密码检查。"; fi
    echo
    echo "sudo 配置文件："
    if [ -d /etc/sudoers.d ]; then ls -la /etc/sudoers.d; fi
    if [ -f /etc/sudoers ]; then ls -l /etc/sudoers; fi
    echo
    echo "最近登录："
    if command -v last >/dev/null 2>&1; then run_root last -n 15; fi
    pause
}

security_baseline_audit() {
    show_header
    echo "系统安全基线检查（只读）"
    echo "------------------------------------------------------------"
    if [ -r /proc/sys/kernel/randomize_va_space ]; then printf "ASLR: "; cat /proc/sys/kernel/randomize_va_space; fi
    if [ -r /proc/sys/kernel/yama/ptrace_scope ]; then printf "ptrace_scope: "; cat /proc/sys/kernel/yama/ptrace_scope; fi
    if [ -r /proc/sys/net/ipv4/ip_forward ]; then printf "IPv4 forwarding: "; cat /proc/sys/net/ipv4/ip_forward; fi
    if [ -r /proc/sys/net/ipv4/conf/all/rp_filter ]; then printf "IPv4 rp_filter: "; cat /proc/sys/net/ipv4/conf/all/rp_filter; fi
    echo
    echo "核心文件限制："
    ulimit -c
    echo
    echo "关键文件权限："
    ls -l /etc/passwd /etc/shadow /etc/group /etc/gshadow /etc/ssh/sshd_config 2>/dev/null
    echo
    echo "不必要/高风险服务（仅列状态，不自动停用）："
    for SEC_SERVICE in telnet.socket rsh.socket rexec.socket vsftpd; do
        if command -v systemctl >/dev/null 2>&1; then systemctl is-enabled "$SEC_SERVICE" 2>/dev/null | sed "s/^/  $SEC_SERVICE: /"; fi
    done
    pause
}

security_file_integrity() {
    show_header
    echo "文件完整性检测（AIDE）"
    echo "------------------------------------------------------------"
    if command -v aide >/dev/null 2>&1; then
        if [ -f /var/lib/aide/aide.db ]; then
            info "发现 AIDE 基线数据库，执行检查。"
            run_root aide --check
        elif [ -f /var/lib/aide/aide.db.gz ]; then
            info "发现压缩 AIDE 基线数据库，执行检查。"
            run_root aide --check
        else
            warning "尚未发现标准位置的 AIDE 基线数据库。"
            info "初始化通常需要执行 aide --init，并按发行版说明将 new 数据库设为正式数据库。"
        fi
    else
        warning "AIDE 尚未安装。Debian/Ubuntu 可安装 aide；RHEL 系可安装 aide。"
    fi
    pause
}

security_rootkit_scan() {
    show_header
    echo "Rootkit 检测"
    echo "------------------------------------------------------------"
    if command -v rkhunter >/dev/null 2>&1; then run_root rkhunter --check --sk; 
    elif command -v chkrootkit >/dev/null 2>&1; then run_root chkrootkit
    else warning "未安装 rkhunter 或 chkrootkit。当前只提供已安装工具的扫描，不自动下载或执行第三方脚本。"; fi
    pause
}

security_updates_check() {
    show_header
    echo "系统更新检查（不自动安装）"
    echo "------------------------------------------------------------"
    case "$PKG" in
        apt)
            if command -v apt-get >/dev/null 2>&1; then run_root apt-get update && run_root apt-get -s upgrade | sed -n '1,160p'; fi
            ;;
        dnf|yum)
            if command -v dnf >/dev/null 2>&1; then run_root dnf check-update --security; else run_root yum updateinfo list security; fi
            ;;
        *) warning "当前包管理器不支持安全更新检查。" ;;
    esac
    info "APT 分支显示全部可用升级预览，并非仅安全公告；DNF/YUM 分支尝试筛选 security 更新。不会自动安装软件包。"
    pause
}

security_ports_audit() {
    show_header
    echo "监听端口检查"
    echo "------------------------------------------------------------"
    if command -v ss >/dev/null 2>&1; then run_root ss -lntup
    elif command -v netstat >/dev/null 2>&1; then run_root netstat -lntup
    else warning "未找到 ss/netstat。"; fi
    echo
    info "0.0.0.0 或 :: 代表监听所有对应地址，不等于一定能从公网访问；还需检查防火墙、路由及云安全组。"
    pause
}

security_login_audit() {
    show_header
    echo "登录与 sudo 日志审计"
    echo "------------------------------------------------------------"
    if command -v journalctl >/dev/null 2>&1; then
        run_root journalctl --since "24 hours ago" --no-pager 2>/dev/null | grep -Ei 'sshd|sudo|authentication failure|failed password|invalid user|session opened' | tail -n 120
    elif [ -f /var/log/auth.log ]; then run_root tail -n 200 /var/log/auth.log
    elif [ -f /var/log/secure ]; then run_root tail -n 200 /var/log/secure
    else warning "未找到可读取的认证日志。"; fi
    echo
    if command -v lastb >/dev/null 2>&1; then run_root lastb -n 20 2>/dev/null; fi
    pause
}

security_docker_audit() {
    show_header
    echo "Docker 安全检查"
    echo "------------------------------------------------------------"
    if ! command -v docker >/dev/null 2>&1; then warning "Docker 未安装。"; pause; return; fi
    docker_cmd ps -a --format 'table {{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Status}}'
    echo
    for SEC_CID in $(docker_cmd ps -aq 2>/dev/null); do
        [ -n "$SEC_CID" ] || continue
        SEC_NAME="$(docker_cmd inspect -f '{{.Name}}' "$SEC_CID" 2>/dev/null | sed 's#^/##')"
        SEC_PRIV="$(docker_cmd inspect -f '{{.HostConfig.Privileged}}' "$SEC_CID" 2>/dev/null)"
        SEC_USER="$(docker_cmd inspect -f '{{.Config.User}}' "$SEC_CID" 2>/dev/null)"
        SEC_SOCK="$(docker_cmd inspect -f '{{range .Mounts}}{{.Source}}:{{.Destination}} {{end}}' "$SEC_CID" 2>/dev/null | grep -o '/var/run/docker.sock' | head -n 1)"
        [ "$SEC_PRIV" = "true" ] && warning "容器 $SEC_NAME 使用 privileged 模式。"
        [ -z "$SEC_USER" ] && warning "容器 $SEC_NAME 未显式指定运行用户（通常默认 root，需核实镜像行为）。"
        [ -n "$SEC_SOCK" ] && warning "容器 $SEC_NAME 挂载 Docker Socket，具有极高宿主机控制风险。"
    done
    pause
}

security_kernel_audit() {
    show_header
    echo "内核安全参数检查（只读）"
    echo "------------------------------------------------------------"
    for SEC_KEY in kernel.randomize_va_space kernel.dmesg_restrict kernel.kptr_restrict kernel.yama.ptrace_scope fs.protected_hardlinks fs.protected_symlinks net.ipv4.conf.all.rp_filter net.ipv4.conf.default.rp_filter net.ipv4.tcp_syncookies net.ipv4.ip_forward; do
        sysctl "$SEC_KEY" 2>/dev/null
    done
    echo
    info "此页只报告当前值，不自动覆盖 Docker、VPN、路由或容器网络所需参数。"
    pause
}

security_config_backup() {
    show_header
    echo "安全配置备份"
    echo "------------------------------------------------------------"
    SEC_STAMP="$(date +%Y%m%d-%H%M%S)-$$"
    SEC_BACKUP="$security_backup_dir/security-config-$SEC_STAMP.tar.gz"
    if ! run_root mkdir -p "$security_backup_dir"; then error "无法创建备份目录。"; pause; return 1; fi
    SEC_ITEMS=""
    for SEC_PATH in etc/ssh etc/fail2ban etc/ufw etc/firewalld etc/sysctl.conf etc/sysctl.d; do
        if run_root test -e "/$SEC_PATH"; then SEC_ITEMS="$SEC_ITEMS $SEC_PATH"; fi
    done
    if [ -z "$SEC_ITEMS" ]; then warning "没有找到可备份的安全配置目录。"; pause; return 1; fi
    # Intentional word splitting: SEC_ITEMS contains only fixed, whitespace-free system paths.
    if run_root tar -czpf "$SEC_BACKUP" -C / $SEC_ITEMS; then
        success "安全配置备份完成：$SEC_BACKUP"
        warning "备份包含认证及访问控制配置，请妥善保护文件权限。"
    else error "安全配置备份失败。"; fi
    pause
}

security_config_restore() {
    show_header
    echo "安全配置恢复"
    echo "------------------------------------------------------------"
    if ! run_root test -d "$security_backup_dir"; then warning "尚无安全配置备份。"; pause; return; fi
    run_root ls -1t "$security_backup_dir"/security-config-*.tar.gz 2>/dev/null | sed -n '1,20p'
    printf "输入要恢复的备份文件完整路径: "
    IFS= read -r SEC_RESTORE_FILE || return
    case "$SEC_RESTORE_FILE" in "$security_backup_dir"/security-config-*.tar.gz) ;; *) error "备份文件路径不在受控备份目录内。"; pause; return 1 ;; esac
    if ! run_root test -f "$SEC_RESTORE_FILE"; then error "备份文件不存在。"; pause; return 1; fi
    if ! confirm "恢复将覆盖对应安全配置目录，可能影响 SSH/防火墙。确认继续？"; then pause; return; fi
    if run_root tar -tzf "$SEC_RESTORE_FILE" >/dev/null 2>&1 && run_root tar -xzpf "$SEC_RESTORE_FILE" -C /; then
        success "配置文件已恢复。请分别验证 SSH 与防火墙状态。"
        warning "恢复操作不会自动重启或重载服务。"
    else error "备份校验或恢复失败。"; fi
    pause
}

security_full_report() {
    show_header
    echo "主机安全体检报告（只读）"
    echo "============================================================"
    printf "主机名："; hostname 2>/dev/null
    printf "系统："; . /etc/os-release 2>/dev/null; printf '%s %s\n' "${PRETTY_NAME:-Unknown}" "${VERSION_ID:-}"
    printf "内核："; uname -r
    echo
    printf '[SSH] '
    if command -v sshd >/dev/null 2>&1; then run_root sshd -t >/dev/null 2>&1 && echo "配置语法正常" || echo "配置语法异常"; else echo "未检测到 sshd"; fi
    printf '[Fail2ban] '
    if command -v fail2ban-client >/dev/null 2>&1; then run_root fail2ban-client status sshd 2>&1 | sed -n '1,8p'; else echo "未安装"; fi
    printf '[Firewall] '
    if command -v ufw >/dev/null 2>&1; then run_root ufw status | head -n 3; elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --state 2>&1; else echo "未检测到 UFW/firewalld"; fi
    printf '[ASLR] '; cat /proc/sys/kernel/randomize_va_space 2>/dev/null || echo "未知"
    printf '[UID 0 accounts] '; awk -F: '$3==0 {printf "%s ",$1}' /etc/passwd; echo
    printf '[Listening sockets] '; if command -v ss >/dev/null 2>&1; then run_root ss -lntup 2>/dev/null | wc -l; else echo "ss unavailable"; fi
    printf '[Docker] '; if command -v docker >/dev/null 2>&1; then docker_cmd ps -q 2>/dev/null | wc -l; else echo "未安装"; fi
    echo "============================================================"
    info "该报告是快速基线检查，不等同于漏洞扫描或入侵判定。"
    pause
}


security_ssh_key_audit() {
    show_header
    echo "SSH 公钥授权审计"
    echo "------------------------------------------------------------"
    for SEC_AUTH_FILE in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do
        [ -f "$SEC_AUTH_FILE" ] || continue
        echo "文件：$SEC_AUTH_FILE"
        ls -l "$SEC_AUTH_FILE"
        if command -v ssh-keygen >/dev/null 2>&1; then
            run_root ssh-keygen -lf "$SEC_AUTH_FILE" 2>&1
        else
            warning "未安装 ssh-keygen，无法计算公钥指纹。"
        fi
        echo
    done
    info "只显示指纹，不打印完整公钥内容。请核对每个指纹是否属于已授权管理员。"
    pause
}

security_suid_audit() {
    show_header
    echo "SUID/SGID 文件审计"
    echo "------------------------------------------------------------"
    warning "结果可能较多；这里只列出当前根文件系统中前 150 项。"
    run_root find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run \) -prune -o -type f \( -perm -4000 -o -perm -2000 \) -print 2>/dev/null | sort | sed -n '1,150p'
    info "请结合软件包归属和文件变更时间判断；SUID/SGID 文件并不天然都是恶意文件。"
    pause
}

security_scheduled_audit() {
    show_header
    echo "定时任务与计划任务审计"
    echo "------------------------------------------------------------"
    for SEC_CRON_PATH in /etc/crontab /etc/cron.d /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly /var/spool/cron /var/spool/cron/crontabs; do
        if run_root test -e "$SEC_CRON_PATH"; then
            echo "--- $SEC_CRON_PATH ---"
            run_root ls -la "$SEC_CRON_PATH" 2>/dev/null
        fi
    done
    if command -v systemctl >/dev/null 2>&1; then
        echo
        echo "Systemd timers："
        run_root systemctl list-timers --all --no-pager 2>/dev/null | sed -n '1,100p'
    fi
    info "本功能只列出任务位置和定时器，不执行或删除任务。"
    pause
}

security_ip_allow_rule() {
    show_header
    echo "IP 白名单放行规则"
    echo "------------------------------------------------------------"
    warning "该规则会放行指定 IPv4 来源访问所有端口，不代表仅允许 SSH。请谨慎使用。"
    printf "IPv4 地址: "
    IFS= read -r SEC_ALLOW_IP || return 1
    if ! is_ipv4 "$SEC_ALLOW_IP"; then error "IPv4 地址无效。"; pause; return 1; fi
    echo "  1. 添加全端口来源放行规则"
    echo "  2. 删除全端口来源放行规则"
    printf "请选择: "
    IFS= read -r SEC_ALLOW_ACTION || return 1
    case "$SEC_ALLOW_ACTION" in
        1)
            if ! confirm "确认允许来源 $SEC_ALLOW_IP 访问所有端口？"; then pause; return 0; fi
            if command -v ufw >/dev/null 2>&1; then run_root ufw allow from "$SEC_ALLOW_IP" to any
            elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --permanent --add-rich-rule="rule family=ipv4 source address=$SEC_ALLOW_IP accept" && run_root firewall-cmd --reload
            else error "需要 UFW 或 firewalld；未修改规则。"; pause; return 1; fi
            [ "$?" -eq 0 ] && success "已添加来源放行规则。" || error "添加放行规则失败。"
            ;;
        2)
            if ! confirm "确认删除来源 $SEC_ALLOW_IP 的全端口放行规则？"; then pause; return 0; fi
            if command -v ufw >/dev/null 2>&1; then run_root ufw delete allow from "$SEC_ALLOW_IP" to any
            elif command -v firewall-cmd >/dev/null 2>&1; then run_root firewall-cmd --permanent --remove-rich-rule="rule family=ipv4 source address=$SEC_ALLOW_IP accept" && run_root firewall-cmd --reload
            else error "需要 UFW 或 firewalld。"; pause; return 1; fi
            [ "$?" -eq 0 ] && success "已删除来源放行规则。" || error "删除放行规则失败。"
            ;;
        *) warning "无效选项。" ;;
    esac
    pause
}

ssh_protection_menu() {
    while true; do
        show_header
        echo "SSH 防爆破管理（Fail2ban）"
        echo "------------------------------------------------------------"
        echo "  1. 安装并配置 SSH 防爆破"
        echo "  2. 查看防爆破状态"
        echo "  3. 查看防爆破日志"
        echo "  4. 解除 IP 封禁"
        echo "  5. 停止 SSH 防爆破"
        echo
        echo "  0. 返回安全管理"
        printf "请选择: "
        IFS= read -r F2B_CHOICE || { echo; return; }
        case "$F2B_CHOICE" in
            1) ssh_protection_configure ;;
            2) ssh_protection_status ;;
            3) ssh_protection_logs ;;
            4) ssh_protection_unban ;;
            5) ssh_protection_disable ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

security_menu() {
    while true; do
        show_header
        echo "安全管理"
        echo "------------------------------------------------------------"
        echo "  1. SSH 安全加固"
        echo "  2. SSH 配置审计"
        echo "  3. SSH 防爆破管理（Fail2ban）"
        echo "  4. 防火墙规则审计"
        echo "  5. IP 黑名单管理"
        echo "  6. 系统账户与权限审计"
        echo "  7. 系统安全基线检查"
        echo "  8. 文件完整性检测（AIDE）"
        echo "  9. Rootkit 检测"
        echo " 10. 系统更新检查（不自动安装）"
        echo " 11. 端口与网络安全检查"
        echo " 12. 登录与 sudo 日志审计"
        echo " 13. Docker 安全检查"
        echo " 14. 内核安全参数检查"
        echo " 15. 安全配置备份"
        echo " 16. 安全配置恢复"
        echo " 17. SSH 公钥授权审计"
        echo " 18. SUID/SGID 文件审计"
        echo " 19. 定时任务审计"
        echo " 20. IP 白名单放行规则"
        echo " 21. 一键安全体检报告"
        echo
        echo "  0. 返回"
        echo
        printf "请选择: "
        IFS= read -r SECURITY_CHOICE || { echo; return; }
        case "$SECURITY_CHOICE" in
            1) security_ssh_harden ;;
            2) security_ssh_audit ;;
            3) ssh_protection_menu ;;
            4) security_firewall_audit ;;
            5) security_ip_rule ;;
            6) security_account_audit ;;
            7) security_baseline_audit ;;
            8) security_file_integrity ;;
            9) security_rootkit_scan ;;
            10) security_updates_check ;;
            11) security_ports_audit ;;
            12) security_login_audit ;;
            13) security_docker_audit ;;
            14) security_kernel_audit ;;
            15) security_config_backup ;;
            16) security_config_restore ;;
            17) security_ssh_key_audit ;;
            18) security_suid_audit ;;
            19) security_scheduled_audit ;;
            20) security_ip_allow_rule ;;
            21) security_full_report ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# Software Repository Management
# ==========================================================

SOURCE_BACKUP_DIR="/etc/u-tools/sources-backup"

source_timestamp() {
    date "+%Y%m%d-%H%M%S" | sed "s/$/-$$/"
}

source_backup() {
    TIMESTAMP="$(source_timestamp)"
    if ! run_root mkdir -p "$SOURCE_BACKUP_DIR"; then
        error "无法创建软件源备份目录。"
        return 1
    fi
    BACKUP_OK=1
    case "$PKG" in
        apt)
            if [ -f /etc/apt/sources.list ]; then
                run_root cp -a /etc/apt/sources.list "$SOURCE_BACKUP_DIR/sources.list.$TIMESTAMP.bak" || BACKUP_OK=0
            else
                run_root touch "$SOURCE_BACKUP_DIR/sources.list.absent.$TIMESTAMP" || BACKUP_OK=0
            fi
            if [ -d /etc/apt/sources.list.d ]; then
                run_root tar -czf "$SOURCE_BACKUP_DIR/sources.list.d.$TIMESTAMP.tar.gz" -C /etc/apt sources.list.d || BACKUP_OK=0
            fi
            ;;
        dnf|yum)
            if [ -d /etc/yum.repos.d ]; then
                run_root tar -czf "$SOURCE_BACKUP_DIR/yum.repos.d.$TIMESTAMP.tar.gz" -C /etc yum.repos.d || BACKUP_OK=0
            else
                error "未找到 /etc/yum.repos.d，无法备份 RPM 软件源。"
                return 1
            fi
            ;;
        *)
            error "不支持的包管理器，无法备份软件源。"
            return 1
            ;;
    esac
    if [ "$BACKUP_OK" -eq 1 ]; then
        success "软件源配置已备份：$TIMESTAMP"
        return 0
    fi
    error "软件源备份不完整，已取消后续修改。"
    return 1
}

# ==========================================================
# Ubuntu / Debian
# ==========================================================

apt_preserve_external_sources() {
    PRESERVE_OUTPUT="$1"
    if [ -f /etc/apt/sources.list ]; then
        awk '
            /^[[:space:]]*#/ { print; next }
            $1 == "deb" || $1 == "deb-src" {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^https?:\/\//) {
                        host = $i
                        sub(/^https?:\/\//, "", host)
                        sub(/\/.*/, "", host)
                        if (host == "archive.ubuntu.com" || host == "security.ubuntu.com" ||
                            host == "ports.ubuntu.com" || host == "deb.debian.org" ||
                            host == "security.debian.org" || host ~ /\.debian.org$/ ||
                            host == "mirrors.aliyun.com" || host == "mirrors.tuna.tsinghua.edu.cn" ||
                            host == "mirrors.ustc.edu.cn" || host == "mirrors.cloud.tencent.com" ||
                            host == "mirrors.163.com" || host == "repo.huaweicloud.com") next
                        break
                    }
                }
            }
            { print }
        ' /etc/apt/sources.list > "$PRESERVE_OUTPUT" || return 1
    else
        : > "$PRESERVE_OUTPUT"
    fi
    return 0
}

apt_source_replace() {

    MIRROR="$1"

    if [ -z "$MIRROR" ]; then
        error "镜像源为空。"
        return 1
    fi

    source_backup || return 1

    case "$OS_ID" in

        ubuntu)

            CODENAME=""

            if command -v lsb_release >/dev/null 2>&1; then
                CODENAME="$(lsb_release -sc)"
            fi

            if [ -z "$CODENAME" ]; then
                CODENAME="$(awk -F= '/VERSION_CODENAME/ {print $2}' /etc/os-release)"
            fi

            if [ -z "$CODENAME" ]; then
                error "无法识别 Ubuntu 版本代号。"
                return 1
            fi
            APT_EXTRA_FILE="/tmp/utools-apt-extra-$$"
            if ! apt_preserve_external_sources "$APT_EXTRA_FILE"; then
                error "无法保留现有第三方软件源，已取消换源。"
                return 1
            fi

            run_root tee /etc/apt/sources.list >/dev/null <<EOF
deb $MIRROR/ubuntu $CODENAME main restricted universe multiverse
deb $MIRROR/ubuntu $CODENAME-updates main restricted universe multiverse
deb $MIRROR/ubuntu $CODENAME-security main restricted universe multiverse
deb $MIRROR/ubuntu $CODENAME-backports main restricted universe multiverse
EOF
            if [ -s "$APT_EXTRA_FILE" ]; then
                run_root tee -a /etc/apt/sources.list >/dev/null < "$APT_EXTRA_FILE" || { rm -f "$APT_EXTRA_FILE"; return 1; }
            fi
            rm -f "$APT_EXTRA_FILE"

            ;;

        debian)

            CODENAME=""

            if command -v lsb_release >/dev/null 2>&1; then
                CODENAME="$(lsb_release -sc)"
            fi

            if [ -z "$CODENAME" ]; then
                CODENAME="$(awk -F= '/VERSION_CODENAME/ {print $2}' /etc/os-release)"
            fi

            if [ -z "$CODENAME" ]; then
                error "无法识别 Debian 版本代号。"
                return 1
            fi
            APT_EXTRA_FILE="/tmp/utools-apt-extra-$$"
            if ! apt_preserve_external_sources "$APT_EXTRA_FILE"; then
                error "无法保留现有第三方软件源，已取消换源。"
                return 1
            fi

            run_root tee /etc/apt/sources.list >/dev/null <<EOF
deb $MIRROR/debian $CODENAME main contrib non-free non-free-firmware
deb $MIRROR/debian $CODENAME-updates main contrib non-free non-free-firmware
deb $MIRROR/debian $CODENAME-backports main contrib non-free non-free-firmware
deb $MIRROR/debian-security $CODENAME-security main contrib non-free non-free-firmware
EOF
            if [ -s "$APT_EXTRA_FILE" ]; then
                run_root tee -a /etc/apt/sources.list >/dev/null < "$APT_EXTRA_FILE" || { rm -f "$APT_EXTRA_FILE"; return 1; }
            fi
            rm -f "$APT_EXTRA_FILE"

            ;;

        *)
            error "当前系统不是 Ubuntu/Debian。"
            return 1
            ;;

    esac

    case "$OS_ID" in
        ubuntu) DISTRO_SOURCES="/etc/apt/sources.list.d/ubuntu.sources" ;;
        debian) DISTRO_SOURCES="/etc/apt/sources.list.d/debian.sources" ;;
        *) DISTRO_SOURCES="" ;;
    esac
    if [ -n "$DISTRO_SOURCES" ] && [ -f "$DISTRO_SOURCES" ]; then
        info "检测到发行版 deb822 软件源，仅更新系统自带配置，保留第三方 .sources 文件。"
        ESC_MIRROR="$(printf '%s' "$MIRROR" | sed 's/[&|]/\\&/g')"
        if ! run_root sed -i -E "s|^(URIs:[[:space:]]*)https?://[^/[:space:]]+|\\1$ESC_MIRROR|" "$DISTRO_SOURCES"; then
            error "更新发行版 deb822 软件源失败。"
            return 1
        fi
    fi

    success "软件源修改完成。"

    echo
    info "正在更新软件包索引..."

    run_root apt-get update

    if [ $? -eq 0 ]; then
        success "软件源测试成功。"
    else
        error "软件源测试失败，正在恢复本次修改前的配置。"
        if [ -f "$SOURCE_BACKUP_DIR/sources.list.$TIMESTAMP.bak" ]; then
            run_root cp -a "$SOURCE_BACKUP_DIR/sources.list.$TIMESTAMP.bak" /etc/apt/sources.list || error "恢复 sources.list 失败。"
        elif [ -f "$SOURCE_BACKUP_DIR/sources.list.absent.$TIMESTAMP" ]; then
            run_root rm -f /etc/apt/sources.list
        fi
        if [ -f "$SOURCE_BACKUP_DIR/sources.list.d.$TIMESTAMP.tar.gz" ]; then
            run_root rm -rf /etc/apt/sources.list.d
            run_root tar -xzf "$SOURCE_BACKUP_DIR/sources.list.d.$TIMESTAMP.tar.gz" -C /etc/apt || error "恢复 sources.list.d 失败。"
        fi
        warning "已尝试恢复修改前的软件源配置。"
    fi
}

# ==========================================================
# CentOS / RHEL / Rocky / AlmaLinux
# ==========================================================

rpm_source_replace() {

    MIRROR="$1"

    if [ -z "$MIRROR" ]; then
        error "镜像源为空。"
        return 1
    fi

    source_backup || return 1

    case "$OS_ID" in

        centos)

            if [ -f /etc/centos-release ]; then

                MAJOR_VERSION="$(rpm -E %{rhel} 2>/dev/null)"

                if [ "$MAJOR_VERSION" = "7" ]; then

                    run_root sed -i \
                        's|^mirrorlist=|#mirrorlist=|g' \
                        /etc/yum.repos.d/CentOS-*.repo

                    run_root sed -i \
                        's|^#baseurl=http://mirror.centos.org|baseurl='"$MIRROR"'|g' \
                        /etc/yum.repos.d/CentOS-*.repo

                else

                    warning "CentOS Stream / 新版本 CentOS 建议使用官方 Vault 或对应镜像站。"

                fi

            fi

            ;;

        rocky|almalinux)

            warning "Rocky/AlmaLinux 建议优先使用其官方镜像体系。"
            warning "此处不强制覆盖官方 repo。"

            return 1
            ;;

        rhel)

            warning "RHEL 建议使用 Red Hat 官方订阅源。"
            return 1
            ;;

        *)

            error "当前 RPM 系统暂未实现自动换源。"
            return 1
            ;;

    esac

    if command -v dnf >/dev/null 2>&1; then
        run_root dnf clean all
        run_root dnf makecache
    else
        run_root yum clean all
        run_root yum makecache
    fi
}

# ==========================================================
# Show Current Sources
# ==========================================================

show_sources() {

    show_header

    echo "当前软件源"
    echo "------------------------------------------------------------"

    case "$PKG" in

        apt)

            echo
            echo "/etc/apt/sources.list"
            echo "------------------------------------------------------------"

            if [ -f /etc/apt/sources.list ]; then
                cat /etc/apt/sources.list
            fi

            echo
            echo "/etc/apt/sources.list.d/"
            echo "------------------------------------------------------------"

            if [ -d /etc/apt/sources.list.d ]; then

                grep -Rhs \
                    -E '^[[:space:]]*(deb|deb-src)[[:space:]]' \
                    /etc/apt/sources.list.d \
                    2>/dev/null

            fi

            echo
            echo "/etc/apt/sources.list.d/*.sources"
            echo "------------------------------------------------------------"

            grep -Rhs \
                -E '^[[:space:]]*(URIs|Suites|Components):' \
                /etc/apt/sources.list.d \
                2>/dev/null || true

            ;;

        dnf|yum)

            echo
            echo "/etc/yum.repos.d/"
            echo "------------------------------------------------------------"

            grep -Rhs \
                -E '^[[:space:]]*(baseurl|mirrorlist|metalink)=' \
                /etc/yum.repos.d \
                2>/dev/null

            ;;

    esac

    pause
}

# ==========================================================
# Restore Source Backup
# ==========================================================

restore_source() {

    show_header

    echo "软件源备份"
    echo "------------------------------------------------------------"

    if [ ! -d "$SOURCE_BACKUP_DIR" ]; then

        warning "没有找到软件源备份。"
        pause
        return

    fi

    ls -lh "$SOURCE_BACKUP_DIR"

    echo
    warning "恢复软件源会覆盖当前配置。"

    if ! confirm "确定恢复？"; then
        return
    fi

    case "$PKG" in

        apt)

            LATEST_LIST="$(ls -t \
                "$SOURCE_BACKUP_DIR"/sources.list.*.bak \
                2>/dev/null | head -1)"

            if [ -n "$LATEST_LIST" ]; then

                run_root cp \
                    "$LATEST_LIST" \
                    /etc/apt/sources.list

                success "sources.list 已恢复。"

            fi

            LATEST_SOURCE_D="$(ls -t \
                "$SOURCE_BACKUP_DIR"/sources.list.d.*.tar.gz \
                2>/dev/null | head -1)"

            if [ -n "$LATEST_SOURCE_D" ]; then
                run_root tar -xzf "$LATEST_SOURCE_D" -C /etc/apt || true
                success "sources.list.d 备份已尝试恢复。"
            fi

            ;;

        dnf|yum)

            LATEST_REPO="$(ls -t \
                "$SOURCE_BACKUP_DIR"/yum.repos.d.*.tar.gz \
                2>/dev/null | head -1)"

            if [ -n "$LATEST_REPO" ]; then

                run_root rm -rf /etc/yum.repos.d

                run_root mkdir -p /etc/yum.repos.d

                run_root tar \
                    -xzf "$LATEST_REPO" \
                    -C /etc

                success "RPM 软件源已经恢复。"

            fi

            ;;

    esac

    pause
}

# ==========================================================
# Source Menu
# ==========================================================

source_menu() {

    while true; do

        show_header

        echo "软件源管理"
        echo "------------------------------------------------------------"

        case "$PKG" in

            apt)

                if [ "$OS_ID" = "ubuntu" ]; then
                    echo "当前系统：Ubuntu $OS_VERSION"
                else
                    echo "当前系统：Debian $OS_VERSION"
                fi

                ;;

            dnf|yum)

                echo "当前系统：$OS_NAME $OS_VERSION"

                ;;

        esac

        echo
        echo "  1. 官方软件源"
        echo "  2. 阿里云"
        echo "  3. 清华大学"
        echo "  4. 中国科学技术大学"
        echo "  5. 腾讯云"
        echo "  6. 网易"
        echo "  7. 华为云"
        echo
        echo "  8. 查看当前软件源"
        echo "  9. 恢复软件源备份"
        echo
        echo "  0. 返回"

        echo
        printf "请选择: "
        read SOURCE_MENU

        case "$SOURCE_MENU" in

            1)
                SOURCE_NAME="官方软件源"

                case "$OS_ID" in

                    ubuntu)
                        SOURCE_URL="http://archive.ubuntu.com"
                        ;;

                    debian)
                        SOURCE_URL="http://deb.debian.org"
                        ;;

                    *)
                        SOURCE_URL=""
                        ;;

                esac
                ;;

            2)
                SOURCE_NAME="阿里云"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://mirrors.aliyun.com"
                        ;;
                    debian)
                        SOURCE_URL="https://mirrors.aliyun.com"
                        ;;
                esac
                ;;

            3)
                SOURCE_NAME="清华大学"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://mirrors.tuna.tsinghua.edu.cn"
                        ;;
                    debian)
                        SOURCE_URL="https://mirrors.tuna.tsinghua.edu.cn"
                        ;;
                esac
                ;;

            4)
                SOURCE_NAME="中国科学技术大学"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://mirrors.ustc.edu.cn"
                        ;;
                    debian)
                        SOURCE_URL="https://mirrors.ustc.edu.cn"
                        ;;
                esac
                ;;

            5)
                SOURCE_NAME="腾讯云"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://mirrors.cloud.tencent.com"
                        ;;
                    debian)
                        SOURCE_URL="https://mirrors.cloud.tencent.com"
                        ;;
                esac
                ;;

            6)
                SOURCE_NAME="网易"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://mirrors.163.com"
                        ;;
                    debian)
                        SOURCE_URL="https://mirrors.163.com"
                        ;;
                esac
                ;;

            7)
                SOURCE_NAME="华为云"

                case "$OS_ID" in
                    ubuntu)
                        SOURCE_URL="https://repo.huaweicloud.com"
                        ;;
                    debian)
                        SOURCE_URL="https://repo.huaweicloud.com"
                        ;;
                esac
                ;;

            8)
                show_sources
                continue
                ;;

            9)
                restore_source
                continue
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                sleep 1
                continue
                ;;

        esac

        if [ -z "$SOURCE_URL" ]; then
            warning "当前系统暂不支持该软件源。"
            pause
            continue
        fi

        echo
        echo "------------------------------------------------------------"
        echo "软件源：$SOURCE_NAME"
        echo "地址：$SOURCE_URL"
        echo "------------------------------------------------------------"
        echo

        if ! confirm "确定切换软件源？"; then
            continue
        fi

        case "$PKG" in

            apt)
                apt_source_replace "$SOURCE_URL"
                ;;

            dnf|yum)
                rpm_source_replace "$SOURCE_URL"
                ;;

        esac

        pause

    done
}
# ==========================================================
# Software
# ==========================================================

software_item() {

    NAME="$1"
    COMMAND="$2"

    if command -v "$COMMAND" >/dev/null 2>&1; then
        printf "  ${GREEN}[已安装]${NC} %s\n" "$NAME"
    else
        printf "  ${GRAY}[未安装]${NC} %s\n" "$NAME"
    fi
}

software_menu() {

    while true; do

        show_header

        echo "软件管理"
        echo "------------------------------------------------------------"

        echo "常用软件状态："
        echo

        software_item "nano" nano
        software_item "vim" vim
        software_item "curl" curl
        software_item "wget" wget
        software_item "unzip" unzip
        software_item "zip" zip
        software_item "screen" screen
        software_item "tmux" tmux
        software_item "htop" htop
        software_item "git" git
        software_item "rsync" rsync
        software_item "jq" jq
        software_item "python3" python3
        software_item "gcc" gcc

        echo
        echo "------------------------------------------------------------"

        echo "  1. 常用软件"
        echo "  2. 开发环境"
        echo "  3. Web 环境"
        echo "  4. Docker"
        echo "  5. 其他软件"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)
                show_header
                echo "安装常用软件"
                echo
                echo "nano vim curl wget unzip zip"
                echo "screen tmux htop git rsync jq"
                pause
                ;;

            2)
                show_header
                echo "开发环境"
                echo
                echo "后续可以加入："
                echo "  Python"
                echo "  Node.js"
                echo "  Go"
                echo "  Java"
                echo "  GCC"
                pause
                ;;

            3)
                show_header
                echo "Web 环境"
                echo
                echo "  Nginx"
                echo "  PHP"
                echo "  MariaDB"
                echo "  Redis"
                pause
                ;;

            4)
                docker_menu
                ;;

            5)
                show_header
                echo "其他软件"
                echo "后续扩展。"
                pause
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                ;;

        esac

    done
}

# ==========================================================
# Package installation helper
# ==========================================================

install_packages() {
    if [ "$#" -eq 0 ]; then
        error "没有指定软件包。"
        return 1
    fi
    case "$PKG" in
        apt)
            run_root apt-get update && run_root apt-get install -y "$@"
            ;;
        dnf)
            run_root dnf install -y "$@"
            ;;
        yum)
            run_root yum install -y "$@"
            ;;
        *)
            error "当前系统没有受支持的软件包管理器。"
            return 1
            ;;
    esac
}

backup_config_file() {
    BCF_SOURCE="$1"
    BCF_LABEL="$2"
    BCF_DIR="/var/backups/u-tools-services"
    BCF_STAMP="$(date '+%Y%m%d-%H%M%S' 2>/dev/null)-$$"
    run_root mkdir -p "$BCF_DIR" || return 1
    run_root chmod 700 "$BCF_DIR" || return 1
    if [ -e "$BCF_SOURCE" ]; then
        run_root cp -a "$BCF_SOURCE" "$BCF_DIR/${BCF_LABEL}.${BCF_STAMP}.bak" || return 1
        info "配置备份：$BCF_DIR/${BCF_LABEL}.${BCF_STAMP}.bak"
    fi
    return 0
}

set_config_key() {
    SCK_FILE="$1"
    SCK_KEY="$2"
    SCK_VALUE="$3"
    SCK_TMP="/tmp/utools-config-key.$$"
    if [ -f "$SCK_FILE" ]; then
        awk -v key="$SCK_KEY" -v value="$SCK_VALUE" '
            BEGIN { done=0 }
            /^[[:space:]]*#/ { print; next }
            {
                line=$0
                sub(/^[[:space:]]*/, "", line)
                split(line, parts, "=")
                if (parts[1] == key) {
                    if (!done) print key "=" value
                    done=1
                    next
                }
                print
            }
            END { if (!done) print key "=" value }
        ' "$SCK_FILE" > "$SCK_TMP" || { rm -f "$SCK_TMP"; return 1; }
    else
        printf '%s=%s\n' "$SCK_KEY" "$SCK_VALUE" > "$SCK_TMP" || return 1
    fi
    run_root install -m 644 "$SCK_TMP" "$SCK_FILE" || { rm -f "$SCK_TMP"; return 1; }
    rm -f "$SCK_TMP"
    return 0
}

service_start_enable() {
    SSE_SERVICE="$1"
    if ! command -v systemctl >/dev/null 2>&1; then
        error "当前系统未检测到 systemctl，无法管理服务。"
        return 1
    fi
    run_root systemctl enable --now "$SSE_SERVICE"
}

valid_service_path() {
    VSP_PATH="$1"
    case "$VSP_PATH" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$VSP_PATH" in
        /|*/../*|*/..|/../*) return 1 ;;
    esac
    case "$VSP_PATH" in
        *[!A-Za-z0-9_./-]*) return 1 ;;
    esac
    return 0
}

# ==========================================================
# Docker installation
# ==========================================================

docker_install() {
    show_header
    echo "Docker 安装"
    echo "------------------------------------------------------------"
    if command -v docker >/dev/null 2>&1; then
        docker --version
        if confirm "Docker 已安装。是否尝试启动并启用 Docker 服务？"; then
            if service_start_enable docker; then success "Docker 服务已启动并设为开机启动。"; else error "Docker 服务启动失败。"; fi
        fi
        pause
        return
    fi
    warning "将通过当前发行版的软件仓库安装 Docker。"
    echo "Debian/Ubuntu 使用 docker.io；RPM 系使用 Docker CE 官方仓库。"
    echo "安装会下载并安装系统软件包。"
    if ! confirm "继续安装 Docker？"; then pause; return; fi

    case "$PKG" in
        apt)
            if install_packages ca-certificates curl; then
                if install_packages docker.io; then
                    if command -v docker >/dev/null 2>&1 && service_start_enable docker; then
                        success "Docker 安装并启动成功。"
                        docker --version
                    else
                        error "Docker 软件包已安装，但服务启动失败或命令不可用。"
                    fi
                else
                    error "Docker 安装失败。"
                fi
            else
                error "安装 Docker 前置依赖失败。"
            fi
            ;;
        dnf|yum)
            DOCKER_REPO_DIR="/etc/yum.repos.d"
            DOCKER_REPO_FILE="$DOCKER_REPO_DIR/docker-ce.repo"
            DOCKER_REPO_URL="https://download.docker.com/linux/centos/docker-ce.repo"
            if [ "$OS_ID" = "fedora" ]; then
                DOCKER_REPO_URL="https://download.docker.com/linux/fedora/docker-ce.repo"
            fi
            if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
                install_packages curl || install_packages wget || { error "无法安装 curl/wget。"; pause; return; }
            fi
            run_root mkdir -p "$DOCKER_REPO_DIR" || { error "无法创建软件源目录。"; pause; return; }
            if [ -f "$DOCKER_REPO_FILE" ]; then
                backup_config_file "$DOCKER_REPO_FILE" docker-ce.repo || { error "备份现有 Docker 软件源失败，停止安装。"; pause; return; }
            fi
            DOCKER_REPO_TMP="/tmp/utools-docker-ce.repo.$$"
            if command -v curl >/dev/null 2>&1; then
                run_root curl -fsSL "$DOCKER_REPO_URL" -o "$DOCKER_REPO_TMP" || { run_root rm -f "$DOCKER_REPO_TMP"; error "下载 Docker 软件源失败，未覆盖现有文件。"; pause; return; }
            else
                run_root wget -q "$DOCKER_REPO_URL" -O "$DOCKER_REPO_TMP" || { run_root rm -f "$DOCKER_REPO_TMP"; error "下载 Docker 软件源失败，未覆盖现有文件。"; pause; return; }
            fi
            run_root install -m 644 "$DOCKER_REPO_TMP" "$DOCKER_REPO_FILE" || { run_root rm -f "$DOCKER_REPO_TMP"; error "写入 Docker 软件源失败。"; pause; return; }
            run_root rm -f "$DOCKER_REPO_TMP"
            if [ "$PKG" = "dnf" ]; then
                DOCKER_INSTALL_CMD="dnf"
            else
                DOCKER_INSTALL_CMD="yum"
            fi
            if run_root "$DOCKER_INSTALL_CMD" install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
                if service_start_enable docker; then
                    success "Docker CE 安装并启动成功。"
                    docker --version
                else
                    error "Docker 软件包已安装，但 Docker 服务启动失败。"
                fi
            else
                error "Docker CE 安装失败。请检查系统版本、仓库可用性及软件包兼容性。"
            fi
            ;;
        *)
            error "不支持当前系统的 Docker 自动安装。"
            ;;
    esac
    pause
}

# ==========================================================
# FTP service (vsftpd)
# ==========================================================

ftp_service_status() {
    echo "FTP 服务状态"
    if command -v systemctl >/dev/null 2>&1; then
        run_root systemctl status vsftpd --no-pager 2>&1 | sed -n '1,18p'
    else
        error "systemctl 不可用。"
    fi
}

ftp_install_configure() {
    show_header
    echo "安装并配置 vsftpd"
    echo "默认关闭匿名访问和 FTP 写入，启用本地用户隔离。"
    warning "传统 FTP 不加密用户名和密码；不建议在不可信公网直接使用。优先考虑 SFTP。"
    if ! confirm "继续安装/配置 vsftpd？"; then pause; return; fi
    if ! install_packages vsftpd; then error "vsftpd 安装失败。"; pause; return; fi

    FTP_CONF="/etc/vsftpd.conf"
    if [ -f /etc/vsftpd/vsftpd.conf ]; then FTP_CONF="/etc/vsftpd/vsftpd.conf"; fi
    if ! backup_config_file "$FTP_CONF" vsftpd.conf; then error "备份 FTP 配置失败，未修改配置。"; pause; return; fi
    FTP_OLD="${FTP_CONF}.utools-old.$$"
    FTP_HAD_OLD=0
    if [ -f "$FTP_CONF" ]; then
        if ! run_root cp -a "$FTP_CONF" "$FTP_OLD"; then error "无法创建临时回滚副本，停止修改。"; pause; return; fi
        FTP_HAD_OLD=1
    fi
    if ! run_root mkdir -p "$(dirname "$FTP_CONF")"; then error "无法创建 FTP 配置目录。"; pause; return; fi
    : > /tmp/utools-vsftpd-base.$$
    if [ -f "$FTP_CONF" ]; then run_root cat "$FTP_CONF" > /tmp/utools-vsftpd-base.$$; fi
    run_root install -m 600 /tmp/utools-vsftpd-base.$$ "$FTP_CONF" || { rm -f /tmp/utools-vsftpd-base.$$ "$FTP_OLD"; error "无法准备 FTP 配置。"; pause; return; }
    rm -f /tmp/utools-vsftpd-base.$$
    FTP_CONFIG_OK=1
    for FTP_PAIR in \
        "anonymous_enable NO" \
        "local_enable YES" \
        "write_enable NO" \
        "local_umask 077" \
        "chroot_local_user YES" \
        "allow_writeable_chroot NO" \
        "xferlog_enable YES" \
        "pasv_min_port 30000" \
        "pasv_max_port 30100"; do
        FTP_KEY=${FTP_PAIR%% *}
        FTP_VAL=${FTP_PAIR#* }
        if ! set_config_key "$FTP_CONF" "$FTP_KEY" "$FTP_VAL"; then FTP_CONFIG_OK=0; break; fi
    done
    if [ "$FTP_CONFIG_OK" -ne 1 ]; then
        if [ "$FTP_HAD_OLD" -eq 1 ]; then run_root cp -a "$FTP_OLD" "$FTP_CONF"; else run_root rm -f "$FTP_CONF"; fi
        error "FTP 配置失败，已尝试恢复原配置。"
        rm -f "$FTP_OLD"
        pause
        return
    fi
    if service_start_enable vsftpd; then
        success "vsftpd 已配置、启动并设为开机启动。"
        info "被动端口范围：30000-30100/tcp；请按需在防火墙中开放。"
        info "本地用户默认只读且被 chroot 隔离；需写入时请单独评估目录权限和风险。"
        rm -f "$FTP_OLD"
    else
        if [ "$FTP_HAD_OLD" -eq 1 ]; then run_root cp -a "$FTP_OLD" "$FTP_CONF"; else run_root rm -f "$FTP_CONF"; fi
        run_root systemctl restart vsftpd >/dev/null 2>&1 || :
        error "vsftpd 启动失败，已尝试恢复原配置。请检查 journalctl -u vsftpd。"
        rm -f "$FTP_OLD"
    fi
    pause
}

ftp_menu() {
    while true; do
        show_header
        echo "FTP 服务（vsftpd）"
        echo "------------------------------------------------------------"
        echo "  1. 安装并应用安全默认配置"
        echo "  2. 查看 FTP 服务状态"
        echo "  3. 启动 FTP 服务"
        echo "  4. 停止 FTP 服务"
        echo "  5. 重启 FTP 服务"
        echo "  6. 设置开机启动"
        echo "  7. 查看配置文件"
        echo
        echo "  0. 返回"
        printf "请选择: "
        IFS= read -r FTP_CHOICE || { echo; return; }
        case "$FTP_CHOICE" in
            1) ftp_install_configure ;;
            2) ftp_service_status; pause ;;
            3) if run_root systemctl start vsftpd; then success "FTP 已启动。"; else error "FTP 启动失败。"; fi; pause ;;
            4) if confirm "确定停止 FTP 服务？"; then if run_root systemctl stop vsftpd; then success "FTP 已停止。"; else error "FTP 停止失败。"; fi; fi; pause ;;
            5) if run_root systemctl restart vsftpd; then success "FTP 已重启。"; else error "FTP 重启失败。"; fi; pause ;;
            6) if run_root systemctl enable vsftpd; then success "FTP 已设为开机启动。"; else error "设置失败。"; fi; pause ;;
            7) FTP_CONF="/etc/vsftpd.conf"; [ -f /etc/vsftpd/vsftpd.conf ] && FTP_CONF="/etc/vsftpd/vsftpd.conf"; if [ -f "$FTP_CONF" ]; then sed -n '1,220p' "$FTP_CONF"; else warning "配置文件不存在，请先安装。"; fi; pause ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# Samba service
# ==========================================================

samba_service_name() {
    if systemctl list-unit-files smbd.service >/dev/null 2>&1 && systemctl list-unit-files smbd.service 2>/dev/null | grep -q smbd; then echo smbd
    elif systemctl list-unit-files smb.service >/dev/null 2>&1 && systemctl list-unit-files smb.service 2>/dev/null | grep -q smb; then echo smb
    else echo smbd
    fi
}

samba_install() {
    show_header
    echo "安装 Samba"
    if ! confirm "安装 Samba 服务端软件包？"; then pause; return; fi
    if install_packages samba; then
        success "Samba 软件包安装完成。"
        info "下一步可创建受限共享目录，并为现有 Linux 用户设置 Samba 密码。"
    else
        error "Samba 安装失败。"
    fi
    pause
}

samba_create_share() {
    show_header
    echo "创建 Samba 共享（默认只读、仅指定用户可访问）"
    printf "共享名称（仅字母数字、下划线、短横线）: "
    IFS= read -r SMB_NAME || return
    case "$SMB_NAME" in ''|*[!A-Za-z0-9_-]*) error "共享名称格式无效。"; pause; return ;; esac
    printf "共享目录绝对路径（例如 /srv/samba/public）: "
    IFS= read -r SMB_PATH || return
    if ! valid_service_path "$SMB_PATH"; then error "路径无效：必须是安全的绝对路径，不能是根目录或包含 ..。"; pause; return; fi
    printf "已有 Linux 用户名: "
    IFS= read -r SMB_USER || return
    case "$SMB_USER" in ''|*[!A-Za-z0-9_.-]*) error "用户名格式无效。"; pause; return ;; esac
    if ! id "$SMB_USER" >/dev/null 2>&1; then error "Linux 用户不存在。请先创建系统用户。"; pause; return; fi
    printf "是否允许该用户写入？[y/N]: "
    IFS= read -r SMB_WRITE
    SMB_READONLY="yes"
    case "$SMB_WRITE" in y|Y|yes|YES) SMB_READONLY="no" ;; esac
    if ! command -v testparm >/dev/null 2>&1; then error "请先安装 Samba。"; pause; return; fi
    SMB_CONF="/etc/samba/smb.conf"
    if [ ! -f "$SMB_CONF" ]; then error "Samba 配置文件不存在，请先安装 Samba。"; pause; return; fi
    if grep -Eq "^[[:space:]]*\[$SMB_NAME\][[:space:]]*$" "$SMB_CONF"; then error "共享名称已存在。"; pause; return; fi
    if ! backup_config_file "$SMB_CONF" smb.conf; then error "备份 Samba 配置失败。"; pause; return; fi
    SMB_PATH_WAS_NEW=0
    if [ ! -d "$SMB_PATH" ]; then SMB_PATH_WAS_NEW=1; fi
    if ! run_root mkdir -p "$SMB_PATH"; then error "无法创建共享目录。"; pause; return; fi
    if [ "$SMB_PATH_WAS_NEW" -eq 1 ]; then
        SMB_GROUP="$(id -gn "$SMB_USER" 2>/dev/null)"
        if [ -n "$SMB_GROUP" ]; then
            run_root chown "$SMB_USER:$SMB_GROUP" "$SMB_PATH" && run_root chmod 0750 "$SMB_PATH" || warning "共享目录权限未能自动设置，请手动调整。"
        fi
    fi
    SMB_TMP="${SMB_CONF}.utools.$$"
    run_root cp -a "$SMB_CONF" "$SMB_TMP" || { error "无法备份临时配置。"; pause; return; }
    {
        printf '\n[%s]\n' "$SMB_NAME"
        printf '   path = %s\n' "$SMB_PATH"
        printf '   browseable = yes\n'
        printf '   read only = %s\n' "$SMB_READONLY"
        printf '   guest ok = no\n'
        printf '   valid users = %s\n' "$SMB_USER"
        printf '   create mask = 0640\n'
        printf '   directory mask = 0750\n'
    } | run_root tee -a "$SMB_CONF" >/dev/null || { run_root cp -a "$SMB_TMP" "$SMB_CONF"; run_root rm -f "$SMB_TMP"; error "写入共享配置失败。"; pause; return; }
    if ! run_root testparm -s "$SMB_CONF" >/dev/null 2>&1; then
        run_root cp -a "$SMB_TMP" "$SMB_CONF"
        run_root rm -f "$SMB_TMP"
        error "Samba 配置校验失败，已恢复原配置。"
        pause
        return
    fi
    if ! run_root smbpasswd -a "$SMB_USER"; then
        run_root cp -a "$SMB_TMP" "$SMB_CONF" 2>/dev/null || :
        run_root rm -f "$SMB_TMP"
        warning "Samba 用户密码设置失败，已尝试撤销新增共享配置。"
        pause
        return
    fi
    run_root rm -f "$SMB_TMP"
    SMB_SERVICE="$(samba_service_name)"
    if run_root systemctl enable --now "$SMB_SERVICE" && run_root systemctl restart "$SMB_SERVICE"; then
        success "共享 [$SMB_NAME] 已创建，用户：$SMB_USER，read only=$SMB_READONLY。"
        info "请确认 Linux 文件系统权限允许该用户访问目录：$SMB_PATH"
    else
        error "Samba 服务启动/重启失败，请检查 testparm 和 journalctl。"
    fi
    pause
}

samba_menu() {
    while true; do
        show_header
        echo "Samba 文件共享"
        echo "------------------------------------------------------------"
        echo "  1. 安装 Samba"
        echo "  2. 创建用户受限共享"
        echo "  3. 添加/修改 Samba 用户密码"
        echo "  4. 查看共享配置"
        echo "  5. 检查配置（testparm）"
        echo "  6. 查看服务状态"
        echo "  7. 重启 Samba"
        echo "  8. 启动并设置开机启动"
        echo
        echo "  0. 返回"
        printf "请选择: "
        IFS= read -r SMB_CHOICE || { echo; return; }
        case "$SMB_CHOICE" in
            1) samba_install ;;
            2) samba_create_share ;;
            3) printf "已有 Linux 用户名: "; IFS= read -r SMB_USER; if id "$SMB_USER" >/dev/null 2>&1; then run_root smbpasswd -a "$SMB_USER"; else error "Linux 用户不存在。"; fi; pause ;;
            4) if [ -f /etc/samba/smb.conf ]; then sed -n '1,260p' /etc/samba/smb.conf; else warning "Samba 尚未安装。"; fi; pause ;;
            5) if command -v testparm >/dev/null 2>&1; then run_root testparm -s; else error "testparm 不存在，请先安装 Samba。"; fi; pause ;;
            6) SMB_SERVICE="$(samba_service_name)"; run_root systemctl status "$SMB_SERVICE" --no-pager 2>&1 | sed -n '1,20p'; pause ;;
            7) SMB_SERVICE="$(samba_service_name)"; if run_root systemctl restart "$SMB_SERVICE"; then success "Samba 已重启。"; else error "Samba 重启失败。"; fi; pause ;;
            8) SMB_SERVICE="$(samba_service_name)"; if run_root systemctl enable --now "$SMB_SERVICE"; then success "Samba 已启动并设为开机启动。"; else error "Samba 启动失败。"; fi; pause ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# NFS server
# ==========================================================

is_ipv4_cidr() {
    NFS_CIDR="$1"
    case "$NFS_CIDR" in */*) NFS_IP=${NFS_CIDR%/*}; NFS_PREFIX=${NFS_CIDR#*/} ;; *) NFS_IP="$NFS_CIDR"; NFS_PREFIX="32" ;; esac
    is_ipv4 "$NFS_IP" && valid_integer_range "$NFS_PREFIX" 0 32
}

nfs_service_name() {
    case "$OS_ID" in ubuntu|debian|linuxmint|pop) echo nfs-kernel-server ;; *) echo nfs-server ;; esac
}

nfs_install() {
    show_header
    echo "安装 NFS 服务端"
    if ! confirm "安装 NFS 服务端软件包？"; then pause; return; fi
    case "$PKG" in
        apt) NFS_PACKAGE="nfs-kernel-server" ;;
        *) NFS_PACKAGE="nfs-utils" ;;
    esac
    if install_packages "$NFS_PACKAGE"; then
        success "NFS 服务端安装完成。"
    else
        error "NFS 安装失败。"
    fi
    pause
}

nfs_add_export() {
    show_header
    echo "添加 NFS 共享导出（默认 root_squash）"
    printf "共享目录绝对路径: "
    IFS= read -r NFS_PATH || return
    if ! valid_service_path "$NFS_PATH"; then error "路径无效：必须是安全的绝对路径，不能是根目录或包含 ..。"; pause; return; fi
    printf "允许访问的客户端 IPv4 或 CIDR（例如 192.168.1.0/24）: "
    IFS= read -r NFS_CLIENT || return
    if ! is_ipv4_cidr "$NFS_CLIENT"; then error "客户端 IPv4/CIDR 无效。"; pause; return; fi
    if [ "$NFS_CLIENT" = "0.0.0.0/0" ] && ! confirm "0.0.0.0/0 将允许所有 IPv4 来源尝试访问 NFS，仍要继续？"; then pause; return; fi
    printf "权限 [ro/rw，默认 ro]: "
    IFS= read -r NFS_MODE
    case "$NFS_MODE" in ''|ro) NFS_MODE="ro" ;; rw) NFS_MODE="rw" ;; *) error "权限只能是 ro 或 rw。"; pause; return ;; esac
    NFS_EXPORTS="/etc/exports"
    if ! backup_config_file "$NFS_EXPORTS" exports; then error "备份 /etc/exports 失败。"; pause; return; fi
    if grep -F "$NFS_PATH" "$NFS_EXPORTS" 2>/dev/null | grep -Fq "$NFS_CLIENT"; then error "相同目录和客户端规则可能已存在。"; pause; return; fi
    if ! run_root mkdir -p "$NFS_PATH"; then error "无法创建共享目录。"; pause; return; fi
    NFS_TMP="${NFS_EXPORTS}.utools.$$"
    if [ -f "$NFS_EXPORTS" ]; then
        if ! run_root cp -a "$NFS_EXPORTS" "$NFS_TMP"; then error "无法创建 exports 回滚副本，停止修改。"; pause; return; fi
    else
        if ! run_root install -m 644 /dev/null "$NFS_TMP"; then error "无法创建空的 exports 回滚副本。"; pause; return; fi
    fi
    printf '%s %s(%s,sync,no_subtree_check,root_squash)\n' "$NFS_PATH" "$NFS_CLIENT" "$NFS_MODE" | run_root tee -a "$NFS_EXPORTS" >/dev/null || { run_root cp -a "$NFS_TMP" "$NFS_EXPORTS"; run_root rm -f "$NFS_TMP"; error "写入 exports 失败。"; pause; return; }
    if run_root exportfs -ra; then
        run_root rm -f "$NFS_TMP"
        NFS_SERVICE="$(nfs_service_name)"
        if run_root systemctl enable --now "$NFS_SERVICE"; then success "NFS 导出规则已应用，服务已启动。"; else warning "规则已应用，但 NFS 服务启动失败。"; fi
        info "规则：$NFS_PATH $NFS_CLIENT($NFS_MODE,sync,no_subtree_check,root_squash)"
    else
        run_root cp -a "$NFS_TMP" "$NFS_EXPORTS"
        run_root rm -f "$NFS_TMP"
        run_root exportfs -ra >/dev/null 2>&1
        error "exportfs 校验/应用失败，已尝试恢复原 exports。"
    fi
    pause
}

nfs_menu() {
    while true; do
        show_header
        echo "NFS 文件共享"
        echo "------------------------------------------------------------"
        echo "  1. 安装 NFS 服务端"
        echo "  2. 添加 NFS 导出目录"
        echo "  3. 查看导出规则"
        echo "  4. 应用导出规则（exportfs -ra）"
        echo "  5. 查看 NFS 服务状态"
        echo "  6. 重启 NFS 服务"
        echo
        echo "  0. 返回"
        printf "请选择: "
        IFS= read -r NFS_CHOICE || { echo; return; }
        NFS_SERVICE="$(nfs_service_name)"
        case "$NFS_CHOICE" in
            1) nfs_install ;;
            2) nfs_add_export ;;
            3) if [ -f /etc/exports ]; then cat /etc/exports; else warning "/etc/exports 不存在。"; fi; pause ;;
            4) if run_root exportfs -ra; then success "NFS 导出规则已重新加载。"; else error "NFS 导出规则加载失败。"; fi; pause ;;
            5) run_root systemctl status "$NFS_SERVICE" --no-pager 2>&1 | sed -n '1,20p'; pause ;;
            6) if run_root systemctl restart "$NFS_SERVICE"; then success "NFS 服务已重启。"; else error "NFS 服务重启失败。"; fi; pause ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# SRS streaming server (Docker)
# ==========================================================

srs_install() {
    show_header
    echo "安装 SRS（基于 Docker）"
    if ! command -v docker >/dev/null 2>&1; then
        error "Docker 未安装。请先到 Docker 管理中安装 Docker。"
        pause
        return
    fi
    if docker_cmd container inspect srs >/dev/null 2>&1; then
        warning "已存在名为 srs 的容器。"
        if confirm "是否启动现有 SRS 容器？"; then
            if docker_cmd start srs; then success "SRS 容器已启动。"; else error "SRS 容器启动失败。"; fi
        fi
        pause
        return
    fi
    warning "将拉取 ossrs/srs:6 并发布 1935、1985、8080 端口。"
    warning "RTMP/HTTP 服务绑定所有主机接口；1985 API 仅绑定本机回环地址，降低管理接口公网暴露风险。"
    if ! confirm "继续部署 SRS 容器？"; then pause; return; fi
    if ! docker_cmd pull ossrs/srs:6; then error "拉取 SRS 镜像失败。"; pause; return; fi
    if docker_cmd run -d --name srs --restart unless-stopped -p 1935:1935 -p 127.0.0.1:1985:1985 -p 8080:8080 ossrs/srs:6; then
        success "SRS 容器已创建并启动。"
        info "RTMP：1935/tcp；HTTP：8080/tcp；HTTP API：1985/tcp（仅本机 127.0.0.1 可访问）。"
    else
        error "SRS 容器创建失败。请检查端口冲突和 Docker 日志。"
    fi
    pause
}

srs_menu() {
    while true; do
        show_header
        echo "SRS 推流服务（Docker）"
        echo "------------------------------------------------------------"
        echo "  1. 安装/部署 SRS"
        echo "  2. SRS 容器状态"
        echo "  3. 启动 SRS"
        echo "  4. 停止 SRS"
        echo "  5. 重启 SRS"
        echo "  6. 查看 SRS 日志"
        echo "  7. 删除 SRS 容器（保留镜像）"
        echo
        echo "  0. 返回"
        printf "请选择: "
        IFS= read -r SRS_CHOICE || { echo; return; }
        case "$SRS_CHOICE" in
            1) srs_install ;;
            2) docker_cmd ps -a --filter name='^/srs$'; pause ;;
            3) if docker_cmd start srs; then success "SRS 已启动。"; else error "SRS 启动失败。"; fi; pause ;;
            4) if confirm "确定停止 SRS？"; then if docker_cmd stop srs; then success "SRS 已停止。"; else error "SRS 停止失败。"; fi; fi; pause ;;
            5) if docker_cmd restart srs; then success "SRS 已重启。"; else error "SRS 重启失败。"; fi; pause ;;
            6) docker_cmd logs --tail 100 srs; pause ;;
            7) if confirm "确定删除 SRS 容器？镜像和持久化挂载数据不会由此命令主动删除。"; then if docker_cmd rm -f srs; then success "SRS 容器已删除。"; else error "删除 SRS 容器失败。"; fi; fi; pause ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# Docker
# ==========================================================

docker_menu() {

    while true; do

        show_header

        echo "Docker 管理"
        echo "------------------------------------------------------------"

        if command -v docker >/dev/null 2>&1; then
            docker --version
        else
            warning "Docker 未安装。"
        fi

        echo
        echo "  1. Docker 安装"
        echo "  2. 容器列表"
        echo "  3. 启动容器"
        echo "  4. 停止容器"
        echo "  5. 重启容器"
        echo "  6. 查看日志"
        echo "  7. Docker 磁盘占用"
        echo "  8. 清理 Docker"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)
                docker_install
                ;;

            2)
                show_header
                docker_cmd ps -a
                pause
                ;;

            3)
                show_header
                printf "容器名称: "
                read CONTAINER
                docker_cmd start "$CONTAINER"
                pause
                ;;

            4)
                show_header
                printf "容器名称: "
                read CONTAINER
                docker_cmd stop "$CONTAINER"
                pause
                ;;

            5)
                show_header
                printf "容器名称: "
                read CONTAINER
                docker_cmd restart "$CONTAINER"
                pause
                ;;

            6)
                show_header
                printf "容器名称: "
                read CONTAINER
                docker_cmd logs --tail 100 "$CONTAINER"
                pause
                ;;

            7)
                show_header
                docker_cmd system df
                pause
                ;;

            8)
                show_header
                warning "此操作会清理 Docker 无用资源。"

                if confirm "确定清理 Docker 未使用资源？不会删除数据卷。"; then
                    docker_cmd system prune
                fi

                pause
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                ;;

        esac

    done
}

# ==========================================================
# Service
# ==========================================================

service_menu() {

    while true; do

        show_header

        echo "服务管理"
        echo "------------------------------------------------------------"

        echo "  1. 服务状态"
        echo "  2. 启动服务"
        echo "  3. 停止服务"
        echo "  4. 重启服务"
        echo "  5. 开机启动"
        echo "  6. 禁止启动"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    systemctl status "$SERVICE" --no-pager
                fi
                pause
                ;;

            2)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    if run_root systemctl start "$SERVICE"; then success "服务操作成功：$SERVICE"; else error "服务启动操作失败：$SERVICE"; fi
                fi
                pause
                ;;

            3)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    if run_root systemctl stop "$SERVICE"; then success "服务操作成功：$SERVICE"; else error "服务停止操作失败：$SERVICE"; fi
                fi
                pause
                ;;

            4)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    if run_root systemctl restart "$SERVICE"; then success "服务操作成功：$SERVICE"; else error "服务重启操作失败：$SERVICE"; fi
                fi
                pause
                ;;

            5)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    if run_root systemctl enable "$SERVICE"; then success "服务操作成功：$SERVICE"; else error "服务设置开机启动操作失败：$SERVICE"; fi
                fi
                pause
                ;;

            6)
                show_header
                printf "服务名称: "
                IFS= read -r SERVICE
                if require_value "$SERVICE" "服务名称"; then
                    if run_root systemctl disable "$SERVICE"; then success "服务操作成功：$SERVICE"; else error "服务禁止开机启动操作失败：$SERVICE"; fi
                fi
                pause
                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                ;;

        esac

    done
}

# ==========================================================
# File Service
# ==========================================================

file_service_menu() {
    while true; do
        show_header
        echo "文件服务"
        echo "------------------------------------------------------------"
        echo "  1. FTP（vsftpd）"
        echo "  2. Samba 文件共享"
        echo "  3. NFS 文件共享"
        echo
        echo "  0. 返回"
        printf "请选择: "
        IFS= read -r MENU || { echo; return; }
        case "$MENU" in
            1) ftp_menu ;;
            2) samba_menu ;;
            3) nfs_menu ;;
            0) return ;;
            *) warning "无效选项。"; sleep 1 ;;
        esac
    done
}

# ==========================================================
# Streaming
# ==========================================================

stream_menu() {
    srs_menu
}

# ==========================================================
# System Maintenance
# ==========================================================

maintenance_menu() {

    while true; do

        show_header

        echo "系统维护"
        echo "------------------------------------------------------------"

        echo "  1. 系统更新"
        echo "  2. 清理软件缓存"
        echo "  3. 查看磁盘占用"
        echo "  4. 查看系统日志"
        echo "  5. 重启系统"
        echo "  6. 关闭系统"
        echo
        echo "  0. 返回"

        echo

        printf "请选择: "
        read MENU

        case "$MENU" in

            1)

                if [ "$PKG" = "apt" ]; then

                    if run_root apt-get update && run_root apt-get upgrade -y; then
                        success "系统更新完成。"
                    else
                        error "系统更新失败，请检查软件源和包管理器日志。"
                    fi

                elif [ "$PKG" = "dnf" ]; then

                    if run_root dnf upgrade -y; then success "系统更新完成。"; else error "系统更新失败。"; fi

                elif [ "$PKG" = "yum" ]; then

                    if run_root yum update -y; then success "系统更新完成。"; else error "系统更新失败。"; fi

                fi

                pause
                ;;

            2)

                CLEAN_OK=0
                if [ "$PKG" = "apt" ]; then
                    if run_root apt-get clean && run_root apt-get autoremove -y; then CLEAN_OK=1; fi
                elif [ "$PKG" = "dnf" ]; then
                    run_root dnf clean all && CLEAN_OK=1
                elif [ "$PKG" = "yum" ]; then
                    run_root yum clean all && CLEAN_OK=1
                fi
                if [ "$CLEAN_OK" -eq 1 ]; then success "缓存清理完成。"; else error "缓存清理未能全部完成。"; fi
                pause
                ;;

            3)

                show_header
                du -xh /var 2>/dev/null |
                    sort -h |
                    tail -20

                pause
                ;;

            4)

                show_header
                journalctl -n 100 --no-pager

                pause
                ;;

            5)

                if confirm "确定重启系统？"; then
                    run_root reboot
                fi

                ;;

            6)

                if confirm "确定关闭系统？"; then
                    run_root poweroff
                fi

                ;;

            0)
                return
                ;;

            *)
                warning "无效选项。"
                ;;

        esac

    done
}

# ==========================================================
# Main Menu
# ==========================================================

main_menu() {

    while true; do

        show_header

        echo "主菜单"
        echo "------------------------------------------------------------"

        echo "  1. 系统管理"
        echo "  2. 磁盘管理"
        echo "  3. 网络管理"
        echo "  4. 软件管理"
        echo "  5. Docker 管理"
        echo "  6. 服务管理"
        echo "  7. 文件服务"
        echo "  8. 推流服务"
        echo "  9. 系统维护"
        echo " 10. 安全管理"
        echo
        echo "  0. 退出"

        echo

        printf "请输入选项 [0-10]: "
        IFS= read -r MENU || { echo; return 0; }

        case "$MENU" in

            1)
                while true; do

                    show_header

                    echo "系统管理"
                    echo "------------------------------------------------------------"

                    echo "  1. 系统基本信息"
                    echo "  2. 系统更新"
                    echo "  3. 软件源管理"
                    echo "  4. 主机名设置"
                    echo "  5. 时区设置"
                    echo
                    echo "  0. 返回"

                    echo
                    printf "请选择: "
                    read SUB

                    case "$SUB" in

                        1)
                            system_info
                            ;;

                        2)
                            maintenance_menu
                            ;;
                        3)
                            source_menu
                            ;;

                        4)
                            show_header
                            echo "主机名设置"
                            echo "后续加入 hostnamectl 配置。"
                            pause
                            ;;

                        5)
                            show_header
                            echo "时区设置"
                            timedatectl
                            pause
                            ;;

                        0)
                            break
                            ;;

                    esac

                done
                ;;

            2)
                disk_menu
                ;;

            3)
                network_menu
                ;;

            4)
                software_menu
                ;;

            5)
                docker_menu
                ;;

            6)
                service_menu
                ;;

            7)
                file_service_menu
                ;;

            8)
                stream_menu
                ;;

            9)
                maintenance_menu
                ;;

            10)
                security_menu
                ;;

            0)
                clear
                echo
                echo "U-Tools 已退出。"
                echo
                exit 0
                ;;

            *)
                warning "无效选项。"
                sleep 1
                ;;

        esac

    done
}

# ==========================================================
# Start
# ==========================================================

if [ "${UTOOLS_SELF_TEST:-0}" = "1" ]; then
    TEST_FAILURES=0
    is_ipv4 192.168.1.1 || TEST_FAILURES=$((TEST_FAILURES + 1))
    is_ipv4 255.255.255.255 || TEST_FAILURES=$((TEST_FAILURES + 1))
    if is_ipv4 256.1.1.1; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if is_ipv4 192.168.001.1; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if is_ipv4 1.2.3; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    is_prefix 24 || TEST_FAILURES=$((TEST_FAILURES + 1))
    if is_prefix 33; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    valid_integer_range 5 1 20 || TEST_FAILURES=$((TEST_FAILURES + 1))
    if valid_integer_range 21 1 20; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if valid_integer_range abc 1 20; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    [ "$(normalize_port 443)" = "443/tcp" ] || TEST_FAILURES=$((TEST_FAILURES + 1))
    is_valid_port_spec 22/tcp || TEST_FAILURES=$((TEST_FAILURES + 1))
    is_valid_port_spec 65535/udp || TEST_FAILURES=$((TEST_FAILURES + 1))
    SSH_CONNECTION="192.0.2.10 54321 192.0.2.20 2222"
    [ "$(get_ssh_port)" = "2222" ] || TEST_FAILURES=$((TEST_FAILURES + 1))
    unset SSH_CONNECTION
    if is_valid_port_spec 65536/tcp; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if is_valid_port_spec 0/tcp; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if is_valid_port_spec 80/icmp; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    is_ipv4_cidr 192.168.1.0/24 || TEST_FAILURES=$((TEST_FAILURES + 1))
    is_ipv4_cidr 10.0.0.1 || TEST_FAILURES=$((TEST_FAILURES + 1))
    if is_ipv4_cidr 192.168.1.0/33; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if is_ipv4_cidr 999.1.1.1/24; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    valid_service_path /srv/samba/share || TEST_FAILURES=$((TEST_FAILURES + 1))
    if valid_service_path /; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if valid_service_path /srv/../etc; then TEST_FAILURES=$((TEST_FAILURES + 1)); fi
    if [ "$TEST_FAILURES" -eq 0 ]; then
        echo "自检通过：IPv4、CIDR 前缀、端口及安全配置参数验证测试全部通过。"
        exit 0
    fi
    echo "自检失败：$TEST_FAILURES 项测试未通过。"
    exit 1
fi

detect_os

if [ ! -t 0 ] || [ ! -t 1 ]; then
    error "U-Tools 是交互式管理工具，请在真实终端中运行。"
    exit 1
fi

if [ "$PKG" = "unknown" ]; then
    error "无法识别系统包管理器。"
    exit 1
fi

ensure_root

main_menu
