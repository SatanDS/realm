
# 子脚本按需更新：比对远端 SCRIPT_VERSION，本地已是最新则跳过下载。
# 取不到远端版本(网络不通)时沿用本地文件，不阻断功能
_update_sub_script() {
    local script_url="$1"
    local target_path="$2"
    local display_name="$3"

    mkdir -p "$(dirname "$target_path")"

    if [ ! -f "$target_path" ]; then
        echo -e "${GREEN}正在下载${display_name}...${NC}"
        if download_from_sources "$script_url" "$target_path"; then
            chmod +x "$target_path"
            return 0
        else
            echo -e "${RED}请检查网络连接${NC}"
            return 1
        fi
    fi

    local remote_ver=$(curl -sL --connect-timeout $SHORT_CONNECT_TIMEOUT --max-time $SHORT_MAX_TIMEOUT \
        "$script_url" 2>/dev/null | \
        grep -E '^SCRIPT_VERSION=' | head -1 | cut -d'"' -f2)
    local local_ver=$(grep -E '^SCRIPT_VERSION=' "$target_path" 2>/dev/null | head -1 | cut -d'"' -f2)

    if version_is_newer "$remote_ver" "$local_ver"; then
        echo -e "${GREEN}发现${display_name}新版本: ${local_ver:-无} → ${remote_ver}，正在更新...${NC}"
        if download_from_sources "$script_url" "$target_path"; then
            chmod +x "$target_path"
        else
            echo -e "${RED}更新失败，使用现有版本${NC}"
        fi
    fi
    return 0
}

download_realm_ocr_script() {
    local script_url="${REPO_RAW_URL}/xw_realm_OCR.sh"
    local target_path="/etc/realm/xw_realm_OCR.sh"

    _update_sub_script "$script_url" "$target_path" "realm配置识别脚本"
}

import_realm_config() {
    local ocr_script="/etc/realm/xw_realm_OCR.sh"

    if ! download_realm_ocr_script; then
        echo -e "${RED}无法下载配置识别脚本，功能暂时不可用${NC}"
        read -p "按回车键返回..."
        return 1
    fi

    local import_status=0
    bash "$ocr_script" "$RULES_DIR" || import_status=$?
    echo ""
    read -r -p "按回车键返回..."
    return "$import_status"
}

rules_management_menu() {
    local choice sub_choice rule_input rule_id
    while true; do
        [ -t 1 ] && clear
        echo -e "${GREEN}=== 转发配置管理 ===${NC}"
        echo ""

        local enabled_count=0
        local disabled_count=0
        if [ -d "$RULES_DIR" ]; then
            for rule_file in "${RULES_DIR}"/rule-*.conf; do
                if [ -f "$rule_file" ]; then
                    if read_rule_file "$rule_file"; then
                        if [ "$ENABLED" = "true" ]; then
                            enabled_count=$((enabled_count + 1))
                        else
                            disabled_count=$((disabled_count + 1))
                        fi
                    fi
                fi
            done
        fi

        local status=$(svc_status_text)
        local total_count=$((enabled_count + disabled_count))
        if [ "$status" = "active" ]; then
            echo -e "服务状态: ${GREEN}●${NC} 运行中"
        elif [ "$total_count" -eq 0 ]; then
            echo -e "服务状态: ${RED}●${NC} 已停止（添加规则后启动）"
        else
            echo -e "服务状态: ${RED}●${NC} 已停止"
        fi

        if [ "$enabled_count" -gt 0 ] || [ "$disabled_count" -gt 0 ]; then
            local total_count=$((enabled_count + disabled_count))
            echo -e "配置模式: ${GREEN}多规则模式${NC} (${GREEN}$enabled_count${NC} 启用 / ${YELLOW}$disabled_count${NC} 禁用 / 共 $total_count 个)"

            if [ "$enabled_count" -gt 0 ]; then
                local has_relay_rules=false
                local relay_count=0
                for rule_file in $(get_sorted_rule_files); do
                    if [ -f "$rule_file" ]; then
                        if read_rule_file "$rule_file" && [ "$ENABLED" = "true" ] && [ "$RULE_ROLE" = "1" ]; then
                            if [ "$has_relay_rules" = false ]; then
                                echo -e "${GREEN}中转服务器:${NC}"
                                has_relay_rules=true
                            fi
                            relay_count=$((relay_count + 1))
                            local security_display=$(get_security_display "$SECURITY_LEVEL" "$WS_PATH" "$TLS_SERVER_NAME")
                            local display_target=$(smart_display_target "$REMOTE_HOST")
                            local rule_display_name="$RULE_NAME"
                            local display_ip="${NAT_LISTEN_IP:-::}"
                            local through_display="${THROUGH_IP:-::}"
                            echo -e "  • ${GREEN}$rule_display_name${NC}: ${LISTEN_IP:-$display_ip}:$LISTEN_PORT → $through_display → $display_target:$REMOTE_PORT"
                            local note_display=""
                            if [ -n "$RULE_NOTE" ]; then
                                note_display=" | 备注: ${GREEN}$RULE_NOTE${NC}"
                            fi
                            get_rule_status_display "$security_display" "$note_display"

                        fi
                    fi
                done

                local has_exit_rules=false
                local exit_count=0
                for rule_file in $(get_sorted_rule_files); do
                    if [ -f "$rule_file" ]; then
                        if read_rule_file "$rule_file" && [ "$ENABLED" = "true" ] && [ "$RULE_ROLE" = "2" ]; then
                            if [ "$has_exit_rules" = false ]; then
                                if [ "$has_relay_rules" = true ]; then
                                    echo ""
                                fi
                                echo -e "${GREEN}服务端服务器 (双端Realm架构):${NC}"
                                has_exit_rules=true
                            fi
                            exit_count=$((exit_count + 1))
                            local security_display=$(get_security_display "$SECURITY_LEVEL" "$WS_PATH" "$TLS_SERVER_NAME")
                            local target_host="${FORWARD_TARGET%:*}"
                            local target_port="${FORWARD_TARGET##*:}"
                            local display_target=$(smart_display_target "$target_host")
                            local rule_display_name="$RULE_NAME"
                            local display_ip="::"
                            echo -e "  • ${GREEN}$rule_display_name${NC}: ${LISTEN_IP:-$display_ip}:$LISTEN_PORT → $display_target:$target_port"
                            local note_display=""
                            if [ -n "$RULE_NOTE" ]; then
                                note_display=" | 备注: ${GREEN}$RULE_NOTE${NC}"
                            fi
                            get_rule_status_display "$security_display" "$note_display"

                        fi
                    fi
                done
            fi

            if [ "$disabled_count" -gt 0 ]; then
                echo -e "${YELLOW}禁用的规则:${NC}"
                for rule_file in $(get_sorted_rule_files); do
                    if [ -f "$rule_file" ]; then
                        if read_rule_file "$rule_file" && [ "$ENABLED" = "false" ]; then
                            if [ "$RULE_ROLE" = "2" ]; then
                                local target_host="${FORWARD_TARGET%:*}"
                                local target_port="${FORWARD_TARGET##*:}"
                                local display_target=$(smart_display_target "$target_host")
                                echo -e "  • ${GRAY}$RULE_NAME${NC}: $LISTEN_PORT → $display_target:$target_port (已禁用)"
                            else
                                local display_target=$(smart_display_target "$REMOTE_HOST")
                                local through_display="${THROUGH_IP:-::}"
                                echo -e "  • ${GRAY}$RULE_NAME${NC}: $LISTEN_PORT → $through_display → $display_target:$REMOTE_PORT (已禁用)"
                            fi
                        fi
                    fi
                done
            fi
        else
            echo -e "配置模式: ${BLUE}暂无配置${NC}"
        fi
        echo ""

        echo "请选择操作:"
        echo -e "${GREEN}1.${NC} 一键导出/导入配置"
        echo -e "${GREEN}2.${NC} 添加新配置"
        echo -e "${GREEN}3.${NC} 编辑现有规则"
        echo -e "${GREEN}4.${NC} 删除配置"
        echo -e "${GREEN}5.${NC} 启用/禁用规则"
        echo -e "${BLUE}6.${NC} 负载均衡管理"
        echo -e "${YELLOW}7.${NC} 开启/关闭 MPTCP"
        echo -e "${CYAN}8.${NC} 开启/关闭 Proxy Protocol"
        echo -e "${GREEN}0.${NC} 返回主菜单"
        echo ""

        read -r -p "请输入选择 [0-8]（回车返回）: " choice || return 0
        echo ""

        case $choice in
            1)
                while true; do
                    [ -t 1 ] && clear
                    echo -e "${GREEN}=== 配置文件管理 ===${NC}"
                    echo ""
                    echo "请选择操作:"
                    echo -e "${GREEN}1.${NC} 导出配置包(包含查看配置)"
                    echo -e "${GREEN}2.${NC} 导入配置包"
                    echo -e "${GREEN}3.${NC} 识别realm配置文件并导入"
                    echo -e "${GREEN}0.${NC} 返回上级菜单"
                    echo ""
                    read -r -p "请输入选择 [0-3]（回车返回）: " sub_choice || return 0
                    echo ""

                    case $sub_choice in
                        1)
                            export_config_with_view
                            ;;
                        2)
                            import_config_package
                            ;;
                        3)
                            import_realm_config
                            ;;
                        0|"")
                            break
                            ;;
                        *)
                            echo -e "${RED}无效选择，请重新输入${NC}"
                            read -p "按回车键继续..."
                            ;;
                    esac
                done
                ;;
            2)
                if interactive_add_rule; then
                    echo -e "${YELLOW}正在重启服务以应用新配置...${NC}"
                    service_restart
                fi
                read -p "按回车键继续..."
                ;;
            3)
                edit_rule_interactive
                ;;
            4)
                echo -e "${YELLOW}=== 删除配置 ===${NC}"
                echo ""
                if list_rules_with_info "management"; then
                    echo ""
                    read -r -p "要删除的规则ID（多个用逗号分隔，回车取消）: " rule_input || return 0
                    if [[ -z "$rule_input" ]]; then
                        continue
                    elif [[ "$rule_input" == *,* ]]; then
                        batch_delete_rules "$rule_input" && service_restart
                    elif [[ "$rule_input" =~ ^[0-9]+$ ]]; then
                        delete_rule "$rule_input" && service_restart
                    else
                        echo -e "${RED}无效的规则ID${NC}"
                    fi
                fi
                read -p "按回车键继续..."
                ;;
            5)
                echo -e "${YELLOW}=== 启用/禁用规则 ===${NC}"
                echo ""
                if list_rules_with_info "management"; then
                    echo ""
                    read -r -p "要切换状态的规则ID（回车取消）: " rule_id || return 0
                    if [ -z "$rule_id" ]; then
                        continue
                    elif [[ "$rule_id" =~ ^[0-9]+$ ]]; then
                        if toggle_rule "$rule_id"; then
                            echo -e "${YELLOW}正在重启服务以应用状态更改...${NC}"
                            service_restart
                        fi
                    else
                        echo -e "${RED}无效的规则ID${NC}"
                    fi
                fi
                read -p "按回车键继续..."
                ;;
            6)
                load_balance_management_menu
                ;;
            7)
                mptcp_management_menu
                ;;
            8)
                proxy_management_menu
                ;;
            0|"")
                break
                ;;
            *)
                echo -e "${RED}无效选择，请输入 0-8${NC}"
                read -p "按回车键继续..."
                ;;
        esac
    done
}

uninstall_realm() {
    local confirm_realm confirm_script
    echo -e "${YELLOW}卸载将停止 Realm，并删除转发程序及 $CONFIG_DIR 中的全部配置。${NC}"
    read -r -p "确认卸载服务并删除配置？[y/N]: " confirm_realm
    if [[ ! "$confirm_realm" =~ ^[Yy]$ ]]; then
        echo "已取消卸载"
        return 0
    fi
    if ! uninstall_realm_stage_one; then
        echo -e "${RED}卸载未完成，请检查上方错误后重试。${NC}"
        return 1
    fi
    echo -e "${GREEN}已卸载转发服务和配置。${NC}"

    read -r -p "同时删除 realm 管理菜单？[y/N]: " confirm_script
    if [[ "$confirm_script" =~ ^[Yy]$ ]]; then
        uninstall_script_files || { echo -e "${RED}菜单文件删除失败。${NC}"; return 1; }
        echo -e "${GREEN}已删除管理菜单。${NC}"
        exit 0
    fi
    echo -e "${BLUE}已保留管理菜单，输入 realm 可重新安装。${NC}"
}

uninstall_realm_stage_one() {
    if [ "$INIT_SYSTEM" = systemd ] && [ -f "$CONFIG_DIR/xwFailover.sh" ]; then
        bash "$CONFIG_DIR/xwFailover.sh" stop || return 1
    fi
    if svc_is_active; then
        svc_stop || return 1
    fi
    if [ "$(svc_enabled_text)" = enabled ]; then
        svc_disable || return 1
    fi
    rm -f -- "$REALM_PATH" "$SYSTEMD_PATH" /etc/init.d/realm || return 1
    rm -rf -- "$CONFIG_DIR" || return 1
    rm -f -- /tmp/realm_path_cache || return 1
    if [ "$INIT_SYSTEM" = systemd ]; then
        svc_daemon_reload || return 1
    fi
}

uninstall_script_files() {
    local module
    if [ -L "$SHORTCUT_PATH" ] && [ "$SHORTCUT_PATH" -ef "$INSTALL_DIR/xwPF.sh" ]; then
        rm -f -- "$SHORTCUT_PATH" || return 1
    fi
    for module in "${LIB_FILES[@]}"; do
        rm -f -- "$LIB_DIR/$module" || return 1
    done
    rmdir -- "$LIB_DIR" 2>/dev/null || :
    rm -f -- "$INSTALL_DIR/xwPF.sh"
}

# 展示配置里实际使用的目标地址，包括回环地址。
smart_display_target() {
    printf '%s\n' "$1"
}

show_brief_status() {
    if [ ! -x "$REALM_PATH" ]; then
        echo -e "转发程序: ${YELLOW}未安装${NC}（选择 1 安装）"
        return
    fi

    local service_status enabled_count=0 disabled_count=0 rule_file
    service_status=$(svc_status_text)
    case "$service_status" in
        active)  echo -e "服务状态: ${GREEN}运行中${NC}" ;;
        failed)  echo -e "服务状态: ${RED}启动失败${NC}（选择 5 查看日志）" ;;
        inactive|"") echo "服务状态: 已停止" ;;
        *) echo "服务状态: $service_status" ;;
    esac

    for rule_file in "$RULES_DIR"/rule-*.conf; do
        [ -f "$rule_file" ] && read_rule_file "$rule_file" || continue
        if [ "$ENABLED" = true ]; then
            enabled_count=$((enabled_count + 1))
        else
            disabled_count=$((disabled_count + 1))
        fi
    done
    if [ "$((enabled_count + disabled_count))" -eq 0 ]; then
        echo "转发规则: 暂无（选择 2 添加规则）"
    else
        echo "转发规则: $enabled_count 条启用，$disabled_count 条禁用（选择 2 查看详情）"
    fi
    if [ ! -f "$CONFIG_PATH" ]; then
        echo -e "${YELLOW}缺少 $CONFIG_PATH，添加规则或选择 3 重新生成配置。${NC}"
    fi
}

get_security_display() {
    local security_level="$1"
    local ws_path="$2"
    local tls_server_name="$3"

    case "$security_level" in
        "standard")
            echo "默认传输"
            ;;
        "ws")
            echo "ws (host: $tls_server_name) (路径: $ws_path)"
            ;;
        "tls_self")
            local display_sni="${tls_server_name:-$DEFAULT_SNI_DOMAIN}"
            echo "TLS自签证书 (SNI: $display_sni)"
            ;;
        "tls_ca")
            echo "TLS CA证书 (域名: $tls_server_name)"
            ;;
        "ws_tls_self")
            local display_sni="${tls_server_name:-$DEFAULT_SNI_DOMAIN}"
            echo "wss 自签证书 (host: $tls_server_name) (路径: $ws_path) (SNI: $display_sni)"
            ;;
        "ws_tls_ca")
            local display_sni="${tls_server_name:-$DEFAULT_SNI_DOMAIN}"
            echo "wss CA证书 (host: $tls_server_name) (路径: $ws_path) (SNI: $display_sni)"
            ;;
        "ws_"*)
            echo "$security_level (路径: $ws_path)"
            ;;
        *)
            echo "$security_level"
            ;;
    esac
}

get_gmt8_time() {
    TZ='GMT-8' date "$@"
}

download_failover_script() {
    local script_url="${REPO_RAW_URL}/xwFailover.sh"
    local target_path="/etc/realm/xwFailover.sh"

    _update_sub_script "$script_url" "$target_path" "故障转移脚本"
}

download_speedtest_script() {
    local script_url="https://raw.githubusercontent.com/zywe03/realm-xwPF/main/speedtest.sh"
    local target_path="/etc/realm/speedtest.sh"

    _update_sub_script "$script_url" "$target_path" "测速脚本"
}
speedtest_menu() {
    local speedtest_script="/etc/realm/speedtest.sh"

    if ! download_speedtest_script; then
        echo -e "${RED}无法下载测速脚本，功能暂时不可用${NC}"
        read -p "按回车键返回主菜单..."
        return 1
    fi

    echo -e "${BLUE}启动测速工具...${NC}"
    echo ""
    bash "$speedtest_script"

    echo ""
    read -p "按回车键返回主菜单..."
}

failover_management_menu() {
    local failover_script="/etc/realm/xwFailover.sh"

    if ! download_failover_script; then
        echo -e "${RED}无法下载故障转移脚本，功能暂时不可用${NC}"
        read -p "按回车键返回主菜单..."
        return 1
    fi

    bash "$failover_script" toggle
}

port_traffic_dog_menu() {
    local script_url="https://raw.githubusercontent.com/zywe03/realm-xwPF/main/port-traffic-dog.sh"
    local dog_script="/usr/local/bin/port-traffic-dog.sh"

    if [[ ! -f "$dog_script" || ! -x "$dog_script" ]]; then
        echo -e "${GREEN}正在下载端口流量狗脚本...${NC}"
        mkdir -p "$(dirname "$dog_script")"
        if ! download_from_sources "$script_url" "$dog_script"; then
            echo -e "${RED}无法下载端口流量狗脚本，请检查网络连接${NC}"
            read -p "按回车键返回主菜单..."
            return 1
        fi
        chmod +x "$dog_script"
    fi

    echo -e "${BLUE}启动端口流量狗...${NC}"
    echo ""
    bash "$dog_script"
    echo ""
    read -p "按回车键返回主菜单..."
}

show_menu() {
    local choice log_status
    while true; do
        [ -t 1 ] && clear
        echo -e "${GREEN}=== Realm 转发管理 $SCRIPT_VERSION ===${NC}"

        show_brief_status

        echo ""
        echo -e "${GREEN}1.${NC} 安装或更新"
        echo -e "${BLUE}2.${NC} 转发配置管理"
        echo -e "${GREEN}3.${NC} 重启服务"
        echo -e "${GREEN}4.${NC} 停止服务"
        echo -e "${GREEN}5.${NC} 查看日志"
        echo -e "${BLUE}6.${NC} 端口流量狗（统计端口流量）"
        echo -e "${BLUE}7.${NC} 中转网络链路测试"
        echo -e "${RED}8.${NC} 卸载服务和配置"
        echo -e "${YELLOW}0.${NC} 退出"
        echo ""

        read -r -p "请输入选择 [0-8]: " choice || return 0
        echo ""

        case $choice in
            2|3|7)
                if ! check_dependencies; then
                    read -r -p "按回车键返回主菜单..." || return 0
                    continue
                fi
                ;;
        esac

        case $choice in
            1)
                smart_install
                read -r -p "按回车键返回主菜单..." || return 0
                ;;
            2)
                rules_management_menu
                ;;
            3)
                service_restart
                read -p "按回车键继续..."
                ;;
            4)
                service_stop
                read -p "按回车键继续..."
                ;;
            5)
                echo -e "${YELLOW}实时查看 Realm 日志 (按 Ctrl+C 返回菜单):${NC}"
                echo ""
                trap ':' INT
                log_status=0
                svc_logs || log_status=$?
                trap - INT
                if [ "$log_status" -ne 0 ] && [ "$log_status" -ne 130 ]; then
                    read -r -p "读取日志失败，按回车键返回主菜单..." || return 0
                fi
                ;;
            6)
                port_traffic_dog_menu
                ;;
            7)
                speedtest_menu
                ;;
            8)
                uninstall_realm
                read -p "按回车键继续..."
                ;;
            0)
                return 0
                ;;
            *)
                echo -e "${RED}无效选择，请输入 0-8${NC}"
                read -p "按回车键继续..."
                ;;
        esac
    done
}

main() {
    detect_system

    if [ "$1" = "--generate-config-only" ]; then
        generate_realm_config
        return $?
    elif [ "$1" = "--restart-service" ]; then
        service_restart
        return $?
    fi

    check_root

    show_menu
}
