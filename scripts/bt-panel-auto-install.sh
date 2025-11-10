#!/bin/bash
# ============================================================
# 磁盘自动挂载助手（SafeStorage）
# Copyright (C) 2025
# Author : 萌新 | https://www.blogcloud.cn
# License: Apache License 2.0
# Repo: https://github.com/zunfox/yun-tools/
# ============================================================

set -euo pipefail

VERSION="1.1.1"
LOG_FILE="/var/log/mount-script.log"
FSTAB_BACKUP=""
REQUIRED_CMDS=(lsblk fdisk mkfs.ext4 findmnt blkid mount umount awk grep sed df partprobe curl)
INSTALL_URL="https://download.bt.cn/install/install_panel.sh"
INSTALLER="install_panel.sh"
BT_INSTALL_CODE="${BT_INSTALL_CODE:-256b5394}"
umask 077

ACCENT_COLOR=$'\033[38;5;45m'
DIM_COLOR=$'\033[2m'
RESET_COLOR=$'\033[0m'

green() { printf '\033[1;32m%s\033[0m\n' "$1"; }
yellow() { printf '\033[1;33m%s\033[0m\n' "$1"; }
red()   { printf '\033[1;31m%s\033[0m\n' "$1" >&2; }
blue()  { printf '\033[1;34m%s\033[0m\n' "$1"; }

print_heading() {
  printf "\n${ACCENT_COLOR}▌ %s${RESET_COLOR}\n" "$1"
}

print_divider() {
  printf "${DIM_COLOR}------------------------------------------------------------${RESET_COLOR}\n"
}

hide_cursor() { printf '\033[?25l' >&2 || true; }
show_cursor() { printf '\033[?25h' >&2 || true; }

menu_select() {
  local prompt="$1"
  shift
  local options=("$@")
  local count=${#options[@]}
  local selected=0
  local key lines

  ((count > 0)) || error_exit "菜单缺少可选项。"

  local prompt_line="${ACCENT_COLOR}${prompt}${RESET_COLOR}"
  local hint_line="${DIM_COLOR}↑↓ 选择 · Enter 确认 · Q 取消${RESET_COLOR}"

  lines=$((count + 2))
  hide_cursor

  while true; do
    printf "\r\033[K%s\n" "$prompt_line" >&2
    printf "\r\033[K%s\n" "$hint_line" >&2
    for i in "${!options[@]}"; do
      if [[ $i -eq $selected ]]; then
        printf "\r\033[K${ACCENT_COLOR}➤ %s${RESET_COLOR}\n" "${options[$i]}" >&2
      else
        printf "\r\033[K  %s\n" "${options[$i]}" >&2
      fi
    done

    IFS= read -rsn1 key
    case "$key" in
      ""|$'\n'|$'\r')
        show_cursor
        printf "\n" >&2
        echo "$selected"
        return
        ;;
      $'\x1b')
        IFS= read -rsn1 -t 0.1 key
        if [[ $key == "[" ]]; then
          IFS= read -rsn1 -t 0.1 key
          case "$key" in
            A) selected=$(( (selected - 1 + count) % count )) ;;
            B) selected=$(( (selected + 1) % count )) ;;
          esac
        fi
        ;;
      w|k) selected=$(( (selected - 1 + count) % count )) ;;
      s|j) selected=$(( (selected + 1) % count )) ;;
      q|Q)
        show_cursor
        printf "\n" >&2
        error_exit "已取消操作。"
        ;;
    esac

    printf "\033[%dA" "$lines" >&2
  done
}

append_log() {
  local message="$1"
  printf "[%s] %s\n" "$(date '+%F %T')" "$message" >> "$LOG_FILE" 2>/dev/null || true
}

info()    { blue "$1";   append_log "$1"; }
success() { green "$1";  append_log "$1"; }
warn()    { yellow "$1"; append_log "$1"; }

error_exit() {
  red "$1"
  append_log "$1"
  exit 1
}

cleanup() {
  local exit_code=$?
  show_cursor
  if [[ $exit_code -ne 0 ]]; then
    append_log "脚本异常退出 (code $exit_code)。"
  else
    append_log "脚本执行完成。"
  fi
}
trap cleanup EXIT

require_root() {
  if [[ $EUID -ne 0 ]]; then
    error_exit "请以 root 身份运行此脚本。"
  fi
}

init_log() {
  touch "$LOG_FILE"
  chmod 600 "$LOG_FILE"
  append_log "==== 磁盘自动挂载助手启动 (v${VERSION}) ===="
}

print_banner() {
  green "=============================================="
  green "  🛠  磁盘自动挂载助手 · SafeStorage v${VERSION}"
  green "----------------------------------------------"
  blue  "  作者：萌新 | https://www.blogcloud.cn"
  blue  "  日志保存：$LOG_FILE"
  blue  "  模式：自动挂载 · 卸载 · 纯格式化"
  green "=============================================="
}

require_commands() {
  local missing=()
  local cmd
  for cmd in "${REQUIRED_CMDS[@]}"; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if ((${#missing[@]} > 0)); then
    warn "检测到缺少命令：${missing[*]}，尝试自动安装依赖..."
    if attempt_auto_install "${missing[@]}"; then
      missing=()
      for cmd in "${REQUIRED_CMDS[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
      done
    fi
  fi
  if ((${#missing[@]} > 0)); then
    error_exit "缺少必要命令：${missing[*]}，请手动安装后再运行脚本。"
  fi
}

is_protected_path() {
  local path="$1"
  case "$path" in
    "/"|/boot|/etc|/usr|/bin|/sbin|/lib|/lib64|/var|/opt|/root)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

validate_mountpoint_path() {
  local path="$1"
  if [[ "$path" != /* ]]; then
    warn "挂载路径必须以 / 开头。"
    return 1
  fi
  if [[ "$path" =~ [[:space:]] ]]; then
    warn "挂载路径不能包含空格。"
    return 1
  fi
  if [[ "$path" == *".."* ]]; then
    warn "挂载路径不能包含 .. 上级目录。"
    return 1
  fi
  if is_protected_path "$path"; then
    warn "为避免破坏系统，禁止将磁盘挂载到核心目录：$path"
    return 1
  fi
  return 0
}

ensure_safe_mountpoint() {
  local path="$1"
  if ! validate_mountpoint_path "$path"; then
    error_exit "挂载路径 $path 不符合安全策略，请重新运行脚本重新选择。"
  fi
}

confirm_action() {
  local prompt="$1"
  local idx
  idx=$(menu_select "$prompt" "确认执行" "取消返回")
  [[ $idx -eq 0 ]]
}

install_packages_with_manager() {
  local manager="$1"
  shift
  local packages=("$@")
  info "使用 ${manager} 安装依赖：${packages[*]}"
  case "$manager" in
    apt-get)
      DEBIAN_FRONTEND=noninteractive apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
      ;;
    yum)
      yum makecache -y >/dev/null 2>&1 || true
      yum install -y "${packages[@]}"
      ;;
    dnf)
      dnf makecache -y >/dev/null 2>&1 || true
      dnf install -y "${packages[@]}"
      ;;
    pacman)
      pacman -Sy --noconfirm "${packages[@]}"
      ;;
    *)
      warn "包管理器 ${manager} 暂不支持自动安装。"
      return 1
      ;;
  esac
  info "依赖安装完成（${manager}）。"
}

detect_package_manager() {
  local os_id=""
  if [[ -r /etc/os-release ]]; then
    os_id=$(awk -F= '$1=="ID"{print tolower($2)}' /etc/os-release | tr -d '"')
  fi
  case "$os_id" in
    debian|ubuntu|linuxmint|deepin|kali|raspbian)
      command -v apt-get >/dev/null 2>&1 && { echo apt-get; return 0; }
      ;;
    centos|rhel|rocky|almalinux|amzn|fedora|ol|oracle)
      command -v dnf >/dev/null 2>&1 && { echo dnf; return 0; }
      command -v yum >/dev/null 2>&1 && { echo yum; return 0; }
      ;;
    arch|manjaro|endeavouros)
      command -v pacman >/dev/null 2>&1 && { echo pacman; return 0; }
      ;;
  esac
  if command -v apt-get >/dev/null 2>&1; then
    echo apt-get
    return 0
  fi
  if command -v dnf >/dev/null 2>&1; then
    echo dnf
    return 0
  fi
  if command -v yum >/dev/null 2>&1; then
    echo yum
    return 0
  fi
  if command -v pacman >/dev/null 2>&1; then
    echo pacman
    return 0
  fi
  return 1
}

attempt_auto_install() {
  local missing_cmds=("$@")
  local manager
  if ! manager=$(detect_package_manager); then
    warn "无法识别包管理器，自动安装终止。"
    return 1
  fi
  declare -A package_set=()
  local cmd pkg
  for cmd in "${missing_cmds[@]}"; do
    pkg=$(map_cmd_to_package "$manager" "$cmd")
    if [[ -n "$pkg" ]]; then
      package_set["$pkg"]=1
    else
      warn "缺少命令 $cmd，暂不支持自动安装，请手动处理。"
    fi
  done
  local packages=("${!package_set[@]}")
  (( ${#packages[@]} )) || {
    warn "当前缺失命令无法自动安装，请手动处理。"
    return 1
  }
  install_packages_with_manager "$manager" "${packages[@]}"
}

map_cmd_to_package() {
  local manager="$1"
  local cmd="$2"
  case "$cmd" in
    partprobe) echo "parted"; return 0 ;;
    mkfs.ext4) echo "e2fsprogs"; return 0 ;;
  esac
  case "$manager" in
    apt-get|yum|dnf|pacman)
      case "$cmd" in
        lsblk|fdisk|findmnt|blkid|mount|umount|df)
          echo "util-linux"
          return 0
          ;;
        awk)
          echo "gawk"
          return 0
          ;;
        grep)
          echo "grep"
          return 0
          ;;
        sed)
          echo "sed"
          return 0
          ;;
        curl)
          echo "curl"
          return 0
          ;;
      esac
      ;;
  esac
  return 1
}

select_operation() {
  local options=(
    "自动挂载并安装宝塔面板"
    "仅执行自动挂载（分区 + 格式化 + 写入 /etc/fstab）"
    "卸载已挂载目录并清理 /etc/fstab"
    "仅格式化分区（不执行挂载）"
    "退出"
  )
  local prompt=$'请选择需要执行的操作（↑/↓ 移动，Enter 确认）：'
  menu_select "$prompt" "${options[@]}"
}

select_disk() {
  local root_source root_parent
  root_source=$(findmnt -no SOURCE / 2>/dev/null || true)
  root_parent=""
  if [[ -n "$root_source" ]]; then
    root_parent=$(lsblk -no PKNAME "$root_source" 2>/dev/null || true)
  fi

  mapfile -t raw_disks < <(lsblk -dpno NAME,SIZE,TYPE | awk '$3=="disk"{print $1"|"$2}')

  local filtered=()
  local entry device size base
  for entry in "${raw_disks[@]}"; do
    IFS="|" read -r device size <<< "$entry"
    [[ -z "$device" ]] && continue
    [[ "$device" == *"loop"* ]] && continue
    base=${device#/dev/}
    if [[ -n "$root_parent" && "$base" == "$root_parent" ]]; then
      continue
    fi
    if [[ -n "$root_source" && "$device" == "$root_source" ]]; then
      continue
    fi
    filtered+=("$device|$size")
  done

  if ((${#filtered[@]} == 0)); then
    error_exit "没有检测到可用于挂载的数据盘。"
  fi

  if ((${#filtered[@]} == 1)); then
    IFS="|" read -r device size <<< "${filtered[0]}"
    info "仅检测到 1 块磁盘：$device ($size)，自动选择。" >&2
    echo "$device"
    return
  fi

  local devices=()
  local descriptions=()
  for entry in "${filtered[@]}"; do
    IFS="|" read -r device size <<< "$entry"
    devices+=("$device")
    descriptions+=("$device ($size)")
  done

  local prompt=$'请选择需要挂载的磁盘（↑/↓ 移动，Enter 确认）：'
  local index
  index=$(menu_select "$prompt" "${descriptions[@]}")
  echo "${devices[$index]}"
}

select_partition_for_disk() {
  local disk="$1"
  mapfile -t parts < <(lsblk -prno NAME,TYPE,SIZE "$disk" | awk '$2=="part"{print $1"|"$3}')

  if ((${#parts[@]} == 0)); then
    warn "磁盘 $disk 当前没有分区，将创建默认分区。" >&2
    local default_part
    default_part=$(get_partition_name "$disk")
    ensure_partition_exists "$disk" "$default_part"
    echo "$default_part"
    return
  fi

  if ((${#parts[@]} == 1)); then
    IFS="|" read -r part size <<< "${parts[0]}"
    info "仅检测到 1 个分区：$part ($size)，自动选择。" >&2
    echo "$part"
    return
  fi

  local descriptions=()
  for entry in "${parts[@]}"; do
    IFS="|" read -r part size <<< "$entry"
    descriptions+=("$part ($size)")
  done

  local prompt=$'请选择需要操作的分区（↑/↓ 移动，Enter 确认）：'
  local idx
  idx=$(menu_select "$prompt" "${descriptions[@]}")
  IFS="|" read -r part _ <<< "${parts[$idx]}"
  echo "$part"
}

read_custom_mountpoint() {
  local input=""
  while true; do
    printf "请输入自定义挂载路径（必须以 / 开头）: " >&2
    IFS= read -r input
    if [[ -z "$input" ]]; then
      warn "挂载路径不能为空，请重新输入。" >&2
      continue
    fi
    if validate_mountpoint_path "$input"; then
      break
    fi
  done
  echo "$input"
}

select_mountpoint() {
  local options=(
    "/www  · 宝塔推荐"
    "/home · Kangle 默认"
    "自定义路径"
    "退出"
  )
  local prompt=$'请选择挂载目录（↑/↓ 移动，Enter 确认）：'
  local idx
  idx=$(menu_select "$prompt" "${options[@]}")

  case "$idx" in
    0) echo "/www" ;;
    1) echo "/home" ;;
    2) read_custom_mountpoint ;;
    3) error_exit "已取消操作。" ;;
    *) error_exit "无效的选择。" ;;
  esac
}

ensure_mountpoint_available() {
  local mount_point="$1"
  ensure_safe_mountpoint "$mount_point"
  if findmnt -rn "$mount_point" >/dev/null 2>&1; then
    warn "$mount_point 已经挂载，本次操作无需重复执行。"
    exit 0
  fi
  mkdir -p "$mount_point"
  info "挂载目录：$mount_point"
}

get_partition_name() {
  local disk="$1"
  if [[ "$disk" =~ (nvme|mmcblk) ]]; then
    echo "${disk}p1"
  else
    echo "${disk}1"
  fi
}

ensure_partition_exists() {
  local disk="$1"
  local partition="$2"

  if [[ -b "$partition" ]]; then
    info "$partition 已存在，跳过分区步骤。"
    return
  fi

  warn "未检测到分区，将为 $disk 创建新的分区。"
  (
    echo g
    echo n
    echo 1
    echo
    echo
    echo w
  ) | fdisk "$disk" >/dev/null

  sleep 2
  partprobe "$disk" >/dev/null 2>&1 || true

  if [[ ! -b "$partition" ]]; then
    error_exit "分区创建失败，请手动检查 $disk。"
  fi

  success "分区已创建：$partition"
}

ensure_partition_unmounted() {
  local partition="$1"
  if findmnt -rn "$partition" >/dev/null 2>&1; then
    error_exit "$partition 当前已挂载，请先执行 umount 后再继续。"
  fi
}

prompt_format_decision() {
  local partition="$1"
  local fs="$2"

  if [[ -z "$fs" ]]; then
    return 0
  fi

  local prompt="检测到 ${partition} 已存在文件系统（${fs}），请选择操作："
  local idx
  idx=$(menu_select "$prompt" \
        "格式化 ${partition}（当前：${fs}，将清空数据）" \
        "保留 ${fs}，直接写入挂载信息" \
        "取消操作")

  case "$idx" in
    0) return 0 ;;
    1) return 1 ;;
    2) error_exit "已取消操作。" ;;
    *) error_exit "无效的选择。" ;;
  esac
}

format_partition() {
  local partition="$1"
  warn "正在格式化 $partition (ext4)，请稍候..."
  mkfs.ext4 -F "$partition"
  sync
  success "格式化完成。"
}

backup_fstab_once() {
  if [[ -z "$FSTAB_BACKUP" ]]; then
    FSTAB_BACKUP="/etc/fstab.backup.$(date '+%Y%m%d%H%M%S')"
    cp /etc/fstab "$FSTAB_BACKUP"
    info "已备份 /etc/fstab 到 $FSTAB_BACKUP"
  fi
}

clean_fstab() {
  local mount_point="$1"
  local partition="$2"
  local uuid="$3"
  local tmp

  tmp=$(mktemp)
  local patterns=()
  [[ -n "$mount_point" ]] && patterns+=("$mount_point")
  [[ -n "$partition" ]] && patterns+=("$partition")
  [[ -n "$uuid" ]] && patterns+=("UUID=$uuid")

  if ((${#patterns[@]} == 0)); then
    cat /etc/fstab > "$tmp"
  else
    local grep_cmd=(grep -F -v)
    for pat in "${patterns[@]}"; do
      grep_cmd+=(-e "$pat")
    done
    "${grep_cmd[@]}" /etc/fstab > "$tmp"
  fi

  cat "$tmp" > /etc/fstab
  rm -f "$tmp"
}

update_fstab_entry() {
  local partition="$1"
  local mount_point="$2"
  local fstype="$3"

  backup_fstab_once

  local uuid
  uuid=$(blkid -s UUID -o value "$partition")
  if [[ -z "$uuid" ]]; then
    error_exit "无法获取 $partition 的 UUID。"
  fi

  clean_fstab "$mount_point" "$partition" "$uuid"
  printf "UUID=%s\t%s\t%s\tdefaults\t0 0\n" "$uuid" "$mount_point" "$fstype" >> /etc/fstab
  success "已将 UUID=${uuid} 写入 /etc/fstab"
}

mount_and_verify() {
  local mount_point="$1"
  mount "$mount_point"
  success "挂载成功，当前磁盘使用情况："
  df -h "$mount_point"
}

auto_mount_flow() {
  local disk mount_point partition existing_fs format_required fs_type

  print_heading "自动挂载流程"
  print_divider

  disk=$(select_disk)
  [[ -b "$disk" ]] || error_exit "磁盘 $disk 不存在。"
  info "已选择磁盘：$disk"

  mount_point=$(select_mountpoint)
  ensure_mountpoint_available "$mount_point"

  partition=$(select_partition_for_disk "$disk")
  info "目标分区：$partition"

  ensure_partition_exists "$disk" "$partition"
  ensure_partition_unmounted "$partition"

  print_heading "操作确认"
  info "即将执行以下自动挂载操作："
  printf '  - 数据盘：%s\n' "$disk"
  printf '  - 目标分区：%s\n' "$partition"
  printf '  - 挂载目录：%s\n' "$mount_point"
  print_divider
  if ! confirm_action "请确认是否继续执行自动挂载流程"; then
    warn "用户已取消，自动挂载流程终止。"
    return 1
  fi

  existing_fs=$(lsblk -no FSTYPE "$partition" 2>/dev/null | head -n 1)

  format_required=1
  if prompt_format_decision "$partition" "$existing_fs"; then
    format_required=1
  else
    format_required=0
  fi

  if [[ $format_required -eq 1 ]]; then
    format_partition "$partition"
    fs_type="ext4"
  else
    fs_type="${existing_fs:-ext4}"
    info "保留原有文件系统：$fs_type"
  fi

  update_fstab_entry "$partition" "$mount_point" "$fs_type"
  mount_and_verify "$mount_point"

  success "磁盘已成功挂载到 $mount_point，可继续部署业务。"
  return 0
}

unmount_flow() {
  local root_src root_parent

  print_heading "卸载与清理"
  print_divider

  root_src=$(findmnt -no SOURCE / 2>/dev/null || true)
  root_parent=""
  if [[ -n "$root_src" ]]; then
    root_parent=$(lsblk -no PKNAME "$root_src" 2>/dev/null || true)
  fi

  mapfile -t mounted_raw < <(findmnt -rn -o SOURCE,TARGET,FSTYPE | awk '$1 ~ "^/dev/" {print $1"|"$2"|"$3}')
  local mounted=()
  local entry src tgt fstype parent

  for entry in "${mounted_raw[@]}"; do
    IFS="|" read -r src tgt fstype <<< "$entry"
    parent=$(lsblk -no PKNAME "$src" 2>/dev/null || true)
    if is_protected_path "$tgt"; then
      continue
    fi
    if [[ -n "$root_src" && "$src" == "$root_src" ]]; then
      continue
    fi
    if [[ -n "$root_parent" && -n "$parent" && "$parent" == "$root_parent" ]]; then
      continue
    fi
    mounted+=("$entry")
  done

  if ((${#mounted[@]} == 0)); then
    warn "未检测到可安全卸载的数据盘挂载点（系统盘挂载点已自动跳过）。"
    return
  fi

  local descriptions=()
  for entry in "${mounted[@]}"; do
    IFS="|" read -r src tgt fstype <<< "$entry"
    descriptions+=("$src -> $tgt ($fstype)")
  done

  local prompt=$'请选择需要卸载的挂载点（↑/↓ 移动，Enter 确认）：'
  local idx
  idx=$(menu_select "$prompt" "${descriptions[@]}")
  IFS="|" read -r src tgt fstype <<< "${mounted[$idx]}"

  local confirm_prompt="确认卸载：$src -> $tgt"
  local confirm_idx
  confirm_idx=$(menu_select "$confirm_prompt" "确认卸载" "取消")
  if [[ $confirm_idx -ne 0 ]]; then
    info "已取消卸载操作。"
    return
  fi

  info "正在卸载 $tgt ..."
  if ! umount "$tgt"; then
    error_exit "卸载 $tgt 失败，请手动检查。"
  fi

  backup_fstab_once
  local uuid
  uuid=$(blkid -s UUID -o value "$src" 2>/dev/null || true)
  clean_fstab "$tgt" "$src" "$uuid"
  success "$src 已卸载并清理 /etc/fstab 中的相关条目。"
}

format_only_flow() {
  local disk partition existing_fs confirm_idx

  print_heading "分区格式化"
  print_divider

  disk=$(select_disk)
  [[ -b "$disk" ]] || error_exit "磁盘 $disk 不存在。"
  info "已选择磁盘：$disk"

  partition=$(select_partition_for_disk "$disk")
  info "已选择分区：$partition"

  ensure_partition_unmounted "$partition"
  existing_fs=$(lsblk -no FSTYPE "$partition" 2>/dev/null | head -n 1)

  local confirm_prompt="确认格式化：$partition ${existing_fs:+(当前：$existing_fs)}"
  confirm_idx=$(menu_select "$confirm_prompt" "确认格式化 (ext4)" "取消")
  if [[ $confirm_idx -ne 0 ]]; then
    info "已取消格式化操作。"
    return
  fi

  format_partition "$partition"
  success "分区 $partition 已重新格式化，可按需手动挂载。"
}

download_bt_installer() {
  local url="$INSTALL_URL"
  rm -f "$INSTALLER"
  if command -v curl >/dev/null 2>&1; then
    info "使用 curl 下载宝塔安装脚本..."
    if ! curl -fsSLo "$INSTALLER" "$url"; then
      error_exit "通过 curl 下载宝塔安装脚本失败，请检查网络。"
    fi
  elif command -v wget >/dev/null 2>&1; then
    info "未检测到 curl，改用 wget 下载宝塔安装脚本..."
    if ! wget -qO "$INSTALLER" "$url"; then
      error_exit "通过 wget 下载宝塔安装脚本失败，请检查网络。"
    fi
  else
    error_exit "系统缺少 curl 与 wget，无法下载安装脚本。"
  fi
}

install_bt_panel() {
  print_heading "宝塔面板安装"
  print_divider

  download_bt_installer
  chmod +x "$INSTALLER"
  info "开始执行宝塔安装脚本..."
  if bash "$INSTALLER" "$BT_INSTALL_CODE"; then
    success "宝塔面板安装完毕，请按提示登录并初始化。"
  else
    error_exit "宝塔安装脚本执行失败，请查看日志输出。"
  fi
}

main() {
  require_root
  require_commands
  init_log
  print_banner

  local op
  op=$(select_operation)

  case "$op" in
    0)
      if auto_mount_flow; then
        install_bt_panel
      else
        warn "自动挂载未完成，已跳过宝塔面板安装。"
      fi
      ;;
    1)
      if ! auto_mount_flow; then
        warn "自动挂载未完成，请稍后重试。"
      fi
      ;;
    2) unmount_flow ;;
    3) format_only_flow ;;
    4)
      success "已退出，未执行任何操作。"
      exit 0
      ;;
    *)
      error_exit "无效的操作选择。"
      ;;
  esac
}

main
