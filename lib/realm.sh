svc_start()        { if [ "$INIT_SYSTEM" = "openrc" ]; then rc-service realm start;   else systemctl start realm;   fi; }
svc_stop()         { if [ "$INIT_SYSTEM" = "openrc" ]; then rc-service realm stop;    else systemctl stop realm;    fi; }
svc_restart()      { if [ "$INIT_SYSTEM" = "openrc" ]; then rc-service realm restart; else systemctl restart realm; fi; }
svc_enable()       { if [ "$INIT_SYSTEM" = "openrc" ]; then rc-update add realm default; else systemctl enable realm; fi; }
svc_disable()      { if [ "$INIT_SYSTEM" = "openrc" ]; then rc-update del realm default >/dev/null 2>&1; else systemctl disable realm >/dev/null 2>&1; fi; }
svc_daemon_reload() { [ "$INIT_SYSTEM" = "systemd" ] && systemctl daemon-reload; }
svc_is_active() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then rc-service realm status >/dev/null 2>&1; return $?
    else local s=$(systemctl is-active realm 2>/dev/null); [ "$s" = "active" ]; fi
}
svc_status_text() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then
        if rc-service realm status >/dev/null 2>&1; then echo "active"; else echo "inactive"; fi
    else systemctl is-active realm 2>/dev/null; fi
}
svc_enabled_text() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then
        if rc-update show default 2>/dev/null | grep -q realm; then echo "enabled"; else echo "disabled"; fi
    else systemctl is-enabled realm 2>/dev/null; fi
}
svc_status_detail() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then rc-service realm status
    else systemctl status realm --no-pager -l; fi
}
svc_logs() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then
        echo -e "${YELLOW}OpenRC 环境，使用系统日志:${NC}"
        tail -f /var/log/messages 2>/dev/null || echo -e "${RED}日志文件不可用${NC}"
    else journalctl -u realm -f --no-pager; fi
}

detect_virtualization() {
    local virt_type="物理机"

    if [ -f /proc/vz/version ]; then
        virt_type="OpenVZ"
    elif [ -d /proc/vz ]; then
        virt_type="OpenVZ容器"
    elif grep -q "lxc" /proc/1/cgroup 2>/dev/null; then
        virt_type="LXC容器"
    elif [ -f /.dockerenv ]; then
        virt_type="Docker容器"
    elif command -v systemd-detect-virt >/dev/null 2>&1; then
        local detected=$(systemd-detect-virt 2>/dev/null)
        case "$detected" in
            "kvm") virt_type="KVM虚拟机" ;;
            "qemu") virt_type="QEMU虚拟机" ;;
            "vmware") virt_type="VMware虚拟机" ;;
            "xen") virt_type="Xen虚拟机" ;;
            "lxc") virt_type="LXC容器" ;;
            "docker") virt_type="Docker容器" ;;
            "openvz") virt_type="OpenVZ容器" ;;
            "none") virt_type="物理机" ;;
            *) virt_type="未知虚拟化($detected)" ;;
        esac
    elif [ -e /proc/user_beancounters ]; then
        virt_type="OpenVZ容器"
    elif dmesg 2>/dev/null | grep -i "hypervisor detected" >/dev/null; then
        virt_type="虚拟机"
    fi

    echo "$virt_type"
}


# 先写临时文件再原子替换：curl -o 会直接截断目标，下载中断时半截文件会覆盖原文件
download_from_sources() {
    local url="$1" target="$2"
    local tmp_dir tmp
    tmp_dir=$(mktemp -d "${target}.download.XXXXXX") || return 1
    tmp="$tmp_dir/file"

    if curl -fsSL --connect-timeout $SHORT_CONNECT_TIMEOUT --max-time $SHORT_MAX_TIMEOUT "$url" -o "$tmp" 2>/dev/null && [ -s "$tmp" ] &&
       mv -fT -- "$tmp" "$target"; then
        rmdir "$tmp_dir"
        echo -e "${GREEN}✓ 下载成功${NC}" >&2
        return 0
    fi
    rm -f -- "$tmp"
    rmdir "$tmp_dir"
    echo -e "${RED}✗ 下载失败${NC}" >&2
    return 1
}


get_latest_realm_version() {
    echo -e "${YELLOW}获取最新版本信息...${NC}" >&2

    local latest_version=$(curl -sL --connect-timeout $SHORT_CONNECT_TIMEOUT --max-time $SHORT_MAX_TIMEOUT "https://github.com/zhboner/realm/releases" 2>/dev/null | \
        head -2100 | \
        sed -n 's|.*releases/tag/v\([0-9.]*\).*|v\1|p' | head -1)

    if [ -z "$latest_version" ]; then
        echo -e "${YELLOW}使用当前最新版本 ${REALM_VERSION}${NC}" >&2
        latest_version="$REALM_VERSION"
    fi

    echo -e "${GREEN}✓ 检测到最新版本: ${latest_version}${NC}" >&2
    echo "$latest_version"
}

realm_service_installed() {
    if [ "$INIT_SYSTEM" = openrc ]; then
        [ -f /etc/init.d/realm ]
    else
        [ -f "$SYSTEMD_PATH" ] || systemctl cat realm.service >/dev/null 2>&1
    fi
}

config_has_no_endpoints() {
    [ -f "$CONFIG_PATH" ] && jq -e '.endpoints == []' "$CONFIG_PATH" >/dev/null
}

managed_systemd_service() {
    [ "$INIT_SYSTEM" = systemd ] && [ -f "$SYSTEMD_PATH" ] && [ ! -L "$SYSTEMD_PATH" ] &&
        grep -Fxq 'Description=realm-xwpf' "$SYSTEMD_PATH" &&
        grep -Fxq "ExecStart=$REALM_PATH -c $CONFIG_PATH" "$SYSTEMD_PATH"
}

wait_for_rules() {
    local state
    state=$(svc_status_text) || :
    case "$state" in
        active|activating|reloading|deactivating|failed)
            svc_stop || return 1
            ;;
        inactive) ;;
        *) svc_status_detail >&2; return 1 ;;
    esac
    if [ "$INIT_SYSTEM" = systemd ] && [[ "$state" == failed || "$state" == activating ]]; then
        systemctl reset-failed realm || return 1
    fi
    echo "Realm 已安装，等待添加转发规则。输入 realm，选择 2 添加规则。"
}

check_installed_service() {
    if ! realm_service_installed; then
        initialize_realm_service
    elif managed_systemd_service; then
        local state
        if grep -Fxq 'Restart=always' "$SYSTEMD_PATH"; then
            if config_has_no_endpoints && [ "$(svc_enabled_text)" = disabled ]; then
                svc_enable || return 1
            fi
            sed -i 's/^Restart=always$/Restart=on-failure/' "$SYSTEMD_PATH" &&
                systemctl daemon-reload || return 1
        fi
        if config_has_no_endpoints; then
            wait_for_rules
        else
            state=$(svc_status_text) || :
            if [ "$state" = failed ]; then
                svc_status_detail >&2
                return 1
            fi
        fi
    fi
}

compare_and_ask_update() {
    local current_version="$1"
    local latest_version="$2"

    local current_ver=$(echo "$current_version" | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    if [ -z "$current_ver" ]; then
        current_ver="v0.0.0"
    fi

    if [[ ! "$current_ver" =~ ^v ]]; then
        current_ver="v$current_ver"
    fi
    if [[ ! "$latest_version" =~ ^v ]]; then
        latest_version="v$latest_version"
    fi

    if ! version_is_newer "$latest_version" "$current_ver"; then
        echo -e "${GREEN}✓ 当前版本 $current_ver 无需更新${NC}"
        return 1
    else
        echo -e "${YELLOW}发现新版本: ${current_ver} → ${latest_version}${NC}"
        local update_choice
        read -r -p "是否更新到最新版本？(y/n) [默认: n]: " update_choice
        if [[ ! "$update_choice" =~ ^[Yy]$ ]]; then
            echo -e "${BLUE}使用现有的 realm 安装${NC}"
            return 1
        fi
        echo -e "${YELLOW}将更新到最新版本...${NC}"
        return 0
    fi
}

install_realm() (
    echo -e "${GREEN}正在检查 realm 安装状态...${NC}"

    local virt_env=$(detect_virtualization)
    echo -e "${BLUE}检测到虚拟化环境: ${GREEN}${virt_env}${NC}"

    local latest_version=""
    if [ -f "$REALM_PATH" ] && [ -x "$REALM_PATH" ]; then
        if ! "$REALM_PATH" --help >/dev/null 2>&1; then
            echo -e "${YELLOW}检测到 realm 文件存在但可能已损坏，将重新安装...${NC}"
        else
            local current_version=""
            local version_output=""
            if version_output=$("$REALM_PATH" --version 2>&1); then
                current_version="$version_output"
            elif version_output=$("$REALM_PATH" -v 2>&1); then
                current_version="$version_output"
            else
                current_version="realm (版本检查失败，可能架构不匹配)"
                echo -e "${YELLOW}警告: 版本检查失败，错误信息: ${version_output}${NC}"
            fi

            echo -e "${GREEN}✓ 检测到已安装的 realm: ${current_version}${NC}"
            echo ""

            latest_version=$(get_latest_realm_version)

            if ! compare_and_ask_update "$current_version" "$latest_version"; then
                check_installed_service
                return $?
            fi
        fi
    else
        echo -e "${YELLOW}未检测到 realm 安装，开始下载安装...${NC}"

    fi

    local download_file local_package_path
    IFS= read -r -p "输入本地安装包路径，回车在线下载，q 取消: " local_package_path || local_package_path=""
    while [ -n "$local_package_path" ] && [ ! -f "$local_package_path" ]; do
        [[ "$local_package_path" = [Qq] ]] && return 2
        echo -e "${YELLOW}找不到安装包: $local_package_path${NC}"
        IFS= read -r -p "重新输入路径，回车在线下载，q 取消: " local_package_path || return 2
    done

    local work_dir
    work_dir=$(mktemp -d "${REALM_PATH%/*}/.realm-install.XXXXXX") || return 1
    trap 'rm -rf -- "$work_dir"' EXIT
    if [ -n "$local_package_path" ]; then
        echo -e "${GREEN}✓ 使用本地文件: $local_package_path${NC}"
        download_file="$local_package_path"
    else
        local ARCH DOWNLOAD_URL
        ARCH=$(uname -m)
        # 使用 musl 静态二进制：避免构建环境 glibc 不兼容
        case $ARCH in
            x86_64)
                ARCH="x86_64-unknown-linux-musl"
                ;;
            aarch64)
                ARCH="aarch64-unknown-linux-musl"
                ;;
            armv7l|arm)
                ARCH="armv7-unknown-linux-musleabihf"
                ;;
            armv6l)
                ARCH="arm-unknown-linux-musleabihf"
                ;;
            *)
                echo -e "${RED}不支持的CPU架构: ${ARCH}${NC}"
                echo -e "${YELLOW}支持的架构: x86_64, aarch64, armv7l${NC}"
                return 1
                ;;
        esac

        [ -n "$latest_version" ] || latest_version=$(get_latest_realm_version)
        DOWNLOAD_URL="https://github.com/zhboner/realm/releases/download/${latest_version}/realm-${ARCH}.tar.gz"
        echo -e "${BLUE}目标文件: realm-${ARCH}.tar.gz${NC}"

        download_file="$work_dir/download.tar.gz"
        if ! download_from_sources "$DOWNLOAD_URL" "$download_file"; then
            echo -e "${RED}✗ 下载失败${NC}"
            return 1
        fi
    fi

    echo -e "${YELLOW}正在校验安装包...${NC}"
    local candidate="$work_dir/realm" previous="$work_dir/previous"
    if ! { tar -xzOf "$download_file" realm > "$candidate" 2>/dev/null ||
           tar -xzOf "$download_file" ./realm > "$candidate" 2>/dev/null; } ||
       [ ! -s "$candidate" ] || ! chmod 755 "$candidate" || ! "$candidate" --help >/dev/null 2>&1; then
        echo -e "${RED}安装包损坏、缺少 realm 或与当前系统不兼容，请检查文件和 CPU 架构。${NC}"
        return 1
    fi

    if [ -f "$REALM_PATH" ]; then
        cp -p -- "$REALM_PATH" "$previous" || return 1
    fi
    local service_was_running=false replace_started=false
    finish_realm_install() {
        local status=$?
        trap '' INT TERM HUP
        if [ "$status" -ne 0 ]; then
            if [ "$replace_started" = true ] && [ -f "$previous" ]; then
                if ! mv -fT -- "$previous" "$REALM_PATH"; then
                    echo -e "${RED}恢复旧程序失败，备份保存在 $previous${NC}" >&2
                    return 1
                fi
                echo -e "${YELLOW}更新未完成，已恢复旧版程序。${NC}" >&2
            fi
            if [ "$service_was_running" = true ]; then
                if ! svc_is_active; then
                    svc_start && svc_is_active || echo -e "${RED}恢复服务失败，请查看 Realm 服务日志。${NC}" >&2
                elif [ "$replace_started" = true ]; then
                    svc_restart && svc_is_active || echo -e "${RED}重启旧版程序失败，请查看 Realm 服务日志。${NC}" >&2
                fi
            fi
        fi
        rm -rf -- "$work_dir"
    }
    trap finish_realm_install EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if svc_is_active; then
        service_was_running=true
        echo -e "${BLUE}安装包校验通过，正在停止服务以更新程序...${NC}"
        svc_stop || { echo -e "${RED}停止服务失败，已中止更新。${NC}"; return 1; }
    fi
    replace_started=true
    mv -fT -- "$candidate" "$REALM_PATH" || return 1
    if managed_systemd_service && config_has_no_endpoints; then
        check_installed_service || return 1
    elif [ "$service_was_running" = true ]; then
        svc_start && svc_is_active || return 1
    elif realm_service_installed; then
        echo -e "${BLUE}已更新程序，服务保持停止。${NC}"
    else
        initialize_realm_service || return 1
    fi
)

# 从规则生成endpoints配置（支持负载均衡合并和故障转移）
generate_endpoints_from_rules() {
    local endpoints=""

    if [ ! -d "$RULES_DIR" ]; then
        return 0
    fi

    declare -A health_status
    local health_status_file="$HEALTH_STATUS_FILE"

    if [ -f "$health_status_file" ]; then
        while read -r line; do
            [[ "$line" =~ ^#.*$ ]] && continue
            [[ -z "$line" ]] && continue

            # 解析格式: RULE_ID|TARGET|STATUS|...
            if [[ "$line" =~ ^[0-9]+\|([^|]+)\|([^|]+)\| ]]; then
                local host="${BASH_REMATCH[1]}"
                local status="${BASH_REMATCH[2]}"
                health_status["$host"]="$status"
            fi
        done < "$health_status_file"
    fi

    declare -A port_groups
    declare -A port_weights
    declare -A port_roles
    declare -A port_protocols

    declare -A port_rule_files
    for rule_file in "${RULES_DIR}"/rule-*.conf; do
        if [ -f "$rule_file" ]; then
            read_rule_file "$rule_file" || { echo "无法读取规则 $rule_file" >&2; return 1; }
            if [ "$ENABLED" = "true" ]; then
                local port_key="$LISTEN_PORT"
                local rule_protocol="${PROTOCOL:-both}"
                if ! validate_port "$port_key"; then
                    echo "$rule_file 的监听端口无效：$port_key" >&2
                    return 1
                fi

                if [ -z "${port_rule_files[$port_key]}" ]; then
                    port_protocols[$port_key]="$rule_protocol"
                    port_rule_files[$port_key]="$rule_file"
                    port_weights[$port_key]="$WEIGHTS"
                    port_roles[$port_key]="$RULE_ROLE"
                elif [ "${port_roles[$port_key]}" != "$RULE_ROLE" ]; then
                    echo "端口 $port_key 的规则角色冲突，请检查 $rule_file" >&2
                    return 1
                elif [ "${port_protocols[$port_key]}" != "$rule_protocol" ]; then
                    echo "端口 $port_key 的规则协议冲突，请检查 $rule_file" >&2
                    return 1
                fi

                local targets_to_add=""

                if [ "$RULE_ROLE" = "2" ]; then
                    targets_to_add="$FORWARD_TARGET"
                else
                    if [ "$BALANCE_MODE" != "off" ] && [ -n "$TARGET_STATES" ]; then
                        targets_to_add="$TARGET_STATES"
                    else
                        if [[ "$REMOTE_HOST" == *","* ]]; then
                            IFS=',' read -ra host_list <<< "$REMOTE_HOST"
                            for host in "${host_list[@]}"; do
                                host=$(echo "$host" | xargs)  # 去除空格
                                if [ -n "$targets_to_add" ]; then
                                    targets_to_add="$targets_to_add,$host:$REMOTE_PORT"
                                else
                                    targets_to_add="$host:$REMOTE_PORT"
                                fi
                            done
                        else
                            targets_to_add="$REMOTE_HOST:$REMOTE_PORT"
                        fi
                    fi
                fi

                if [ -z "$targets_to_add" ]; then
                    echo "$rule_file 缺少转发目标" >&2
                    return 1
                fi
                IFS=',' read -ra target_list <<< "$targets_to_add"
                for target in "${target_list[@]}"; do
                    target="${target#"${target%%[![:space:]]*}"}"
                    target="${target%"${target##*[![:space:]]}"}"
                    if [[ "$target" != *:* || -z "${target%:*}" ]] || ! validate_port "${target##*:}"; then
                        echo "$rule_file 的目标地址或端口无效：$target" >&2
                        return 1
                    fi
                    if ! list_contains "${port_groups[$port_key]}" "$target"; then
                        port_groups[$port_key]="${port_groups[$port_key]:+${port_groups[$port_key]},}$target"
                    fi
                done
            fi
        fi
    done

    for port_key in "${!port_groups[@]}"; do
        # 检查该端口的所有规则，只要有一个启用故障转移就应用过滤
        local failover_enabled="false"

        for rule_file in "${RULES_DIR}"/rule-*.conf; do
            if [ -f "$rule_file" ] && read_rule_file "$rule_file" && [ "$ENABLED" = "true" ] && [ "$LISTEN_PORT" = "$port_key" ]; then
                if [ "${FAILOVER_ENABLED:-false}" = "true" ]; then
                    failover_enabled="true"
                    break
                fi
            fi
        done

        if [ "$failover_enabled" = "true" ]; then
            IFS=',' read -ra all_targets <<< "${port_groups[$port_key]}"
            local filtered_targets=""
            local filtered_indices=()

            for i in "${!all_targets[@]}"; do
                local target="${all_targets[i]}"
                local host="${target%:*}"
                local node_status="${health_status[$host]:-healthy}"

                if [ "$node_status" != "failed" ]; then
                    if [ -n "$filtered_targets" ]; then
                        filtered_targets="$filtered_targets,$target"
                    else
                        filtered_targets="$target"
                    fi
                    filtered_indices+=($i)
                fi
            done

            # 如果所有节点都故障，保留第一个节点避免服务完全中断
            if [ -z "$filtered_targets" ]; then
                filtered_targets="${all_targets[0]}"
                filtered_indices=(0)
            fi

            port_groups[$port_key]="$filtered_targets"

            local original_weights="${port_weights[$port_key]}"

            if [ -n "$original_weights" ]; then
                IFS=',' read -ra weight_array <<< "$original_weights"
                local adjusted_weights=""

                for index in "${filtered_indices[@]}"; do
                    if [ $index -lt ${#weight_array[@]} ]; then
                        local weight="${weight_array[index]}"
                        weight=$(echo "$weight" | tr -d ' ')
                        if [ -n "$adjusted_weights" ]; then
                            adjusted_weights="$adjusted_weights,$weight"
                        else
                            adjusted_weights="$weight"
                        fi
                    else
                        if [ -n "$adjusted_weights" ]; then
                            adjusted_weights="$adjusted_weights,1"
                        else
                            adjusted_weights="1"
                        fi
                    fi
                done

                port_weights[$port_key]="$adjusted_weights"
            fi
        fi
    done

    for port_key in "${!port_groups[@]}"; do
        read_rule_file "${port_rule_files[$port_key]}" || return 1
        local listen_ip="${LISTEN_IP:-::}" listen_interface="" through_key="" transport
        [ "$RULE_ROLE" = 1 ] && listen_ip="${LISTEN_IP:-${NAT_LISTEN_IP:-::}}"
        if [[ "$listen_ip" == \[*:*\] ]]; then listen_ip="${listen_ip:1:-1}"; fi
        if ! validate_ip "$listen_ip"; then
            listen_interface="$listen_ip"
            listen_ip="0.0.0.0"
        elif [[ "$listen_ip" == *:* ]]; then
            listen_ip="[$listen_ip]"
        fi
        if [ "$RULE_ROLE" = 1 ] && [ -n "$THROUGH_IP" ] && [ "$THROUGH_IP" != "::" ]; then
            if validate_ip "$THROUGH_IP"; then through_key="through"; else through_key="interface"; fi
        fi
        transport=$(get_transport_config "$SECURITY_LEVEL" "$TLS_SERVER_NAME" "$TLS_CERT_PATH" "$TLS_KEY_PATH" "$RULE_ROLE" "$WS_PATH" "$WS_HOST") || return 1

        local -a targets
        IFS=',' read -ra targets <<< "${port_groups[$port_key]}"
        local i host weights="${port_weights[$port_key]}" balance=""
        for i in "${!targets[@]}"; do
            host="${targets[i]%:*}"
            if [[ "$host" == *:* && "$host" != \[*\] ]]; then
                targets[i]="[$host]:${targets[i]##*:}"
            fi
        done
        if [ "${#targets[@]}" -gt 1 ] && [ "${BALANCE_MODE:-off}" != off ]; then
            if [ -z "$weights" ]; then
                for i in "${!targets[@]}"; do weights="${weights:+$weights,}1"; done
            fi
            weights=${weights// /}
            balance="$BALANCE_MODE: ${weights//,/, }"
        fi

        local endpoint
        endpoint=$(jq -cn --arg listen "$listen_ip:$port_key" --arg iface "$listen_interface" \
            --arg through_key "$through_key" --arg through "$THROUGH_IP" --arg balance "$balance" \
            --arg transport "$transport" --arg role "$RULE_ROLE" --arg protocol "${PROTOCOL:-both}" \
            --arg mptcp "${MPTCP_MODE:-off}" --arg proxy "${PROXY_MODE:-off}" --args '
            def network:
                (if $protocol == "tcp" then {no_tcp:false, use_udp:false}
                 elif $protocol == "udp" then {no_tcp:true, use_udp:true} else {} end)
                + (if ($mptcp == "send" or $mptcp == "both") then {send_mptcp:true} else {} end)
                + (if ($mptcp == "accept" or $mptcp == "both") then {accept_mptcp:true} else {} end)
                + (if ($proxy | test("^v[12]_(send|both)$"))
                   then {send_proxy:true, send_proxy_version:($proxy[1:2] | tonumber)} else {} end)
                + (if ($proxy | test("^v[12]_(accept|both)$"))
                   then {accept_proxy:true, accept_proxy_timeout:5} else {} end);
            $ARGS.positional as $targets |
            {listen:$listen, remote:$targets[0]}
            + (if $iface != "" then {listen_interface:$iface} else {} end)
            + (if ($targets|length) > 1 then {extra_remotes:$targets[1:]} else {} end)
            + (if $balance != "" then {balance:$balance} else {} end)
            + (if $through_key != "" then {($through_key):$through} else {} end)
            + (if $transport == "" then {} elif $role == "1" then {remote_transport:$transport}
               else {listen_transport:$transport} end)
            + (network | if . == {} then {} else {network:.} end)
        ' -- "${targets[@]}") || return 1
        endpoints="${endpoints:+$endpoints,}$endpoint"
    done

    echo "$endpoints"
}

generate_realm_config() {
    echo -e "${YELLOW}正在生成 Realm 配置文件...${NC}"

    mkdir -p "$CONFIG_DIR" || return 1
    init_rules_dir || return 1

    local has_rules=false
    local enabled_count=0

    if [ -d "$RULES_DIR" ]; then
        for rule_file in "${RULES_DIR}"/rule-*.conf; do
            if [ -f "$rule_file" ]; then
                read_rule_file "$rule_file" || { echo "无法读取规则 $rule_file" >&2; return 1; }
                if [ "$ENABLED" = "true" ]; then
                    has_rules=true
                    enabled_count=$((enabled_count + 1))
                fi
            fi
        done
    fi

    if [ "$has_rules" = false ]; then
        echo -e "${BLUE}未找到启用的规则，生成空配置${NC}"
        generate_complete_config "" || return 1
        echo -e "${GREEN}✓ 空配置文件已生成${NC}"
        return 0
    fi

    echo -e "${BLUE}找到 $enabled_count 个启用的规则，生成多规则配置${NC}"

    local endpoints
    endpoints=$(generate_endpoints_from_rules) || return 1
    [ -n "$endpoints" ] || { echo "启用的规则未生成任何端点" >&2; return 1; }

    generate_complete_config "$endpoints" || return 1

    echo -e "${GREEN}✓ 多规则配置文件已生成${NC}"
    echo -e "${BLUE}配置详情: $enabled_count 个启用的转发规则${NC}"

    for rule_file in "${RULES_DIR}"/rule-*.conf; do
        if [ -f "$rule_file" ]; then
            if read_rule_file "$rule_file" && [ "$ENABLED" = "true" ]; then
                if [ "$RULE_ROLE" = "2" ]; then
                    local target_host="${FORWARD_TARGET%:*}"
                    local target_port="${FORWARD_TARGET##*:}"
                    local display_target=$(smart_display_target "$target_host")
                    local display_ip="::"
                    echo -e "  ${GREEN}$RULE_NAME${NC}: ${LISTEN_IP:-$display_ip}:$LISTEN_PORT → $display_target:$target_port"
                else
                    local display_target=$(smart_display_target "$REMOTE_HOST")
                    local display_ip="${NAT_LISTEN_IP:-::}"
                    local through_display="${THROUGH_IP:-::}"
                    echo -e "  ${GREEN}$RULE_NAME${NC}: ${LISTEN_IP:-$display_ip}:$LISTEN_PORT → $through_display → $display_target:$REMOTE_PORT"
                fi
            fi
        fi
    done
}

generate_service_file() {
    if [ "$INIT_SYSTEM" = "openrc" ]; then
        echo -e "${YELLOW}正在生成 OpenRC 服务文件...${NC}"
        # supervise-daemon 提供崩溃自愈 + respawn 熔断；老版本 OpenRC 无此命令则降级为裸后台进程（无自愈）
        if command -v supervise-daemon >/dev/null 2>&1; then
            # supervise-daemon 只监控前台进程，realm 不作后台化，不能再设 command_background
            # 防无限重启：delay×max 必须小于 period，否则熔断永远达不到（3s×5=15s < 60s）
            cat > /etc/init.d/realm <<'SVCEOF' || return 1
#!/sbin/openrc-run
name="realm-xwpf"
description="realm-xwpf forwarding"
command="/usr/local/bin/lib/realm"
command_args="-c /etc/realm/config.json"
pidfile="/run/${RC_SVCNAME}.pid"
supervisor="supervise-daemon"
respawn_delay=3
respawn_max=5
respawn_period=60
depend() { need net; }
SVCEOF
            echo -e "${GREEN}✓ OpenRC 服务文件已生成${NC}"
        else
            cat > /etc/init.d/realm <<'SVCEOF' || return 1
#!/sbin/openrc-run
name="realm-xwpf"
command="/usr/local/bin/lib/realm"
command_args="-c /etc/realm/config.json"
command_background=true
pidfile="/run/${RC_SVCNAME}.pid"
depend() { need net; }
SVCEOF
            echo -e "${BLUE}ℹ 当前 OpenRC 版本无 supervise-daemon，服务可正常启停，仅无崩溃自动重启(建议升级 openrc 至 0.21+)${NC}"
        fi
        chmod +x /etc/init.d/realm || return 1
    else
        echo -e "${YELLOW}正在生成 systemd 服务文件...${NC}"
        # 没有端点时 realm 正常退出，只在异常退出时重启。
        # StartLimitBurst/Interval 为 [Unit] 段熔断：60s 内 5 次启动超限即进 failed 停止，防配置错误无限刷屏
        cat > "$SYSTEMD_PATH" <<EOF || return 1
[Unit]
Description=realm-xwpf
After=network.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
Type=simple
ExecStart=${REALM_PATH} -c ${CONFIG_PATH}
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF

        echo -e "${GREEN}✓ systemd 服务文件已生成${NC}"
        systemctl daemon-reload || return 1
        echo -e "${GREEN}✓ systemd 服务已重新加载${NC}"
    fi
}

initialize_realm_service() {
    echo -e "${YELLOW}正在初始化配置以完成安装...${NC}"

    mkdir -p "$CONFIG_DIR" || return 1
    if [ ! -e "$CONFIG_PATH" ] && [ ! -L "$CONFIG_PATH" ]; then
        (set -C; printf '{\n    "endpoints": []\n}\n' > "$CONFIG_PATH") || return 1
    fi
    generate_service_file || return 1
    svc_enable || { echo "设置 Realm 开机启动失败。" >&2; return 1; }
    if config_has_no_endpoints; then
        wait_for_rules
    elif ! svc_start || ! svc_is_active; then
        echo "Realm 启动失败，请检查下列服务状态。" >&2
        svc_status_detail >&2
        return 1
    fi
}

smart_install() {
    echo -e "${GREEN}=== xwPF Realm 一键脚本智能安装 $SCRIPT_VERSION ===${NC}"
    echo ""

    detect_system
    echo -e "${BLUE}检测到系统: ${GREEN}$OS $VER${NC}"
    echo ""

    manage_dependencies "install" || return 1

    if [ "${_SKIP_SCRIPT_UPDATE:-}" != "1" ]; then
        echo -e "${YELLOW}正在检查脚本更新...${NC}"
        local remote_ver=$(curl -sL --connect-timeout $SHORT_CONNECT_TIMEOUT --max-time $SHORT_MAX_TIMEOUT \
            "${REPO_RAW_URL}/lib/core.sh" 2>/dev/null | \
            grep -E '^SCRIPT_VERSION=' | head -1 | cut -d'"' -f2)

        if version_is_newer "$remote_ver" "$SCRIPT_VERSION"; then
            echo -e "${YELLOW}发现脚本新版本: ${SCRIPT_VERSION} → ${remote_ver}${NC}"
            local update_script
            read -r -p "是否更新脚本？[y/N]: " update_script
            if [[ "$update_script" =~ ^[Yy]$ ]]; then
                if _bootstrap && _load_libs; then
                    echo -e "${GREEN}✓ 脚本已更新并重新加载${NC}"
                else
                    echo -e "${RED}脚本更新失败，请检查网络或重新运行安装命令。${NC}"
                    return 1
                fi
            fi
        elif [ -n "$remote_ver" ]; then
            echo -e "${GREEN}✓ 当前脚本 $SCRIPT_VERSION 无需更新${NC}"
        else
            echo -e "${YELLOW}无法获取脚本版本，继续使用当前版本 $SCRIPT_VERSION。${NC}"
        fi
        echo ""
    fi

    local result=0
    install_realm || result=$?
    case "$result" in
        0) echo -e "${GREEN}安装检查完成。${NC}" ;;
        2) echo -e "${BLUE}已取消安装。${NC}" ;;
        *) echo -e "${RED}Realm 安装失败，请查看上方提示。${NC}"; return 1 ;;
    esac
    echo -e "${YELLOW}输入 ${GREEN}realm${YELLOW} 进入管理菜单。${NC}"
}

service_stop() {
    echo -e "${YELLOW}正在停止 Realm 服务...${NC}"

    if svc_stop; then
        echo -e "${GREEN}✓ Realm 服务已停止${NC}"
    else
        echo -e "${RED}✗ Realm 服务停止失败${NC}"
        return 1
    fi
}

service_restart() {
    echo -e "${YELLOW}正在重启 Realm 服务...${NC}"

    if ! generate_realm_config; then
        echo -e "${RED}配置生成失败，已取消重启。请修正规则后重试。${NC}" >&2
        return 1
    fi

    if config_has_no_endpoints; then
        wait_for_rules
        return $?
    fi
    if svc_restart && svc_is_active; then
        echo -e "${GREEN}✓ Realm 服务重启成功${NC}"
    else
        echo -e "${RED}✗ Realm 服务重启失败${NC}"
        svc_status_detail
        return 1
    fi
}
