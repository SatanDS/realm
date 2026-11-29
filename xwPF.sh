#!/bin/bash

# xwPF - Realm 端口转发管理工具
# Bootstrap 引导器 + 入口

INSTALL_DIR="/usr/local/bin"
LIB_DIR="$INSTALL_DIR/lib"
SHORTCUT_PATH="$INSTALL_DIR/realm"
REALM_PATH="$LIB_DIR/realm"

REPO_RAW_URL="https://raw.githubusercontent.com/SatanDS/realm/main"

# 模块列表（加载顺序）
LIB_FILES=("core.sh" "rules.sh" "server.sh" "realm.sh" "ui.sh")

_RED='\033[0;31m'
_GREEN='\033[0;32m'
_YELLOW='\033[1;33m'
_BLUE='\033[0;34m'
_NC='\033[0m'

_fetch_file() {
    local source="$1" target="$2"
    if [[ "$source" == /* ]]; then
        cp -p -- "$source" "$target"
    else
        { curl -fsSL --connect-timeout 10 --max-time 60 "$source" -o "$target" 2>/dev/null && [ -s "$target" ]; } ||
            wget -q -T 10 -t 1 -O "$target" "$source" 2>/dev/null
    fi
}

# 先写临时文件再原子替换，下载或复制中断时保留已安装的文件。
_install_file() {
    local source="$1" target="$2"
    local tmp_dir tmp
    tmp_dir=$(mktemp -d "${target}.download.XXXXXX") || return 1
    tmp="$tmp_dir/file"

    if _fetch_file "$source" "$tmp" && [ -s "$tmp" ] && mv -fT -- "$tmp" "$target"; then
        rmdir "$tmp_dir"
        return 0
    fi
    rm -f -- "$tmp"
    rmdir "$tmp_dir"
    return 1
}

_setup_shortcut() {
    local entry="$INSTALL_DIR/xwPF.sh" helper
    chmod +x "$entry" || return 1
    # 旧服务仍可能通过 /usr/local/bin/realm -c 启动，先保留其可执行文件。
    if [ -e "$SHORTCUT_PATH" ] && ! [ "$SHORTCUT_PATH" -ef "$entry" ]; then
        if [ ! -f "$SHORTCUT_PATH" ] || [ ! -x "$SHORTCUT_PATH" ]; then
            echo "无法迁移 $SHORTCUT_PATH，请检查已有文件" >&2
            return 1
        elif [ -e "$REALM_PATH" ]; then
            cmp -s "$SHORTCUT_PATH" "$REALM_PATH" || { echo "$REALM_PATH 已存在且内容不同" >&2; return 1; }
        else
            _install_file "$SHORTCUT_PATH" "$REALM_PATH" || return 1
        fi
    fi
    ln -sfn "$entry" "$SHORTCUT_PATH" || return 1

    if [ -L "$INSTALL_DIR/pf" ] && [ "$INSTALL_DIR/pf" -ef "$entry" ]; then
        for helper in /etc/realm/{health/health_check,xwFailover,xw_realm_OCR}.sh; do
            if [ -f "$helper" ] && grep -q '^[[:space:]]*pf --restart-service' "$helper"; then
                sed -i 's/^\([[:space:]]*\)pf --restart-service/\1realm --restart-service/' "$helper" || return 1
            fi
        done
        rm -f "$INSTALL_DIR/pf" || return 1
    fi
    echo -e "${_GREEN}✓ 快捷命令已创建: realm${_NC}"
}

# 安装/更新脚本文件到系统（幂等）
_bootstrap() {
    echo -e "${_YELLOW}正在安装/更新脚本文件...${_NC}"

    mkdir -p "$LIB_DIR" || return 1
    local source="$REPO_RAW_URL"
    if [ -f "$1" ] && ! [ "$1" -ef "$INSTALL_DIR/xwPF.sh" ] && [ -f "$(dirname -- "$1")/lib/core.sh" ]; then
        source=$(cd -- "$(dirname -- "$1")" && pwd) || return 1
    fi

    if _install_file "$source/xwPF.sh" "$INSTALL_DIR/xwPF.sh"; then
        chmod +x "$INSTALL_DIR/xwPF.sh"
        echo -e "  ${_GREEN}✓${_NC} xwPF.sh"
    else
        echo -e "  ${_RED}✗${_NC} xwPF.sh 下载失败"
        return 1
    fi

    local failed=0
    for f in "${LIB_FILES[@]}"; do
        if _install_file "$source/lib/$f" "$LIB_DIR/$f"; then
            echo -e "  ${_GREEN}✓${_NC} lib/$f"
        else
            echo -e "  ${_RED}✗${_NC} lib/$f 下载失败"
            failed=1
        fi
    done

    [ "$failed" -eq 1 ] && return 1

    if [[ "$source" == /* ]]; then
        for f in xwFailover.sh xw_realm_OCR.sh; do
            [ -f "$source/$f" ] || continue
            mkdir -p /etc/realm && _install_file "$source/$f" "/etc/realm/$f" || return 1
        done
    fi
    _setup_shortcut || return 1

    echo -e "${_GREEN}=== 脚本安装完成${_NC}"
    echo ""
}

_load_libs() {
    if [ ! -d "$LIB_DIR" ] || [ ! -f "$LIB_DIR/core.sh" ]; then
        echo -e "${_RED}错误: 未找到模块目录，请先安装${_NC}"
        echo -e "${_BLUE}wget -qO- ${REPO_RAW_URL}/xwPF.sh | sudo bash -s install${_NC}"
        return 1
    fi

    for f in "${LIB_FILES[@]}"; do
        if [ -f "$LIB_DIR/$f" ]; then
            source "$LIB_DIR/$f" || return 1
        else
            echo -e "${_RED}错误: 缺少模块 $f${_NC}"
            return 1
        fi
    done
}

case "${1:-}" in
    setup-shortcut)
        _setup_shortcut || exit 1
        ;;
    install)
        [ "$(id -u)" -ne 0 ] && { echo -e "${_RED}错误: 需要 root 权限${_NC}"; exit 1; }
        _bootstrap "${BASH_SOURCE[0]}" || exit 1
        _load_libs || exit 1
        _SKIP_SCRIPT_UPDATE=1 smart_install
        ;;
    *)
        if [ "${0##*/}" = realm ] && [ "$#" -gt 0 ]; then
            case "$1" in
                --restart-service|--generate-config-only) ;;
                *) exec "$REALM_PATH" "$@" ;;
            esac
        fi
        _load_libs || exit 1
        main "$@"
        ;;
esac
