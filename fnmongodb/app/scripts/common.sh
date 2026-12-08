#!/usr/bin/env bash
# MongoDB 应用公共函数库
#
# 功能：为 cmd/ 下的安装、配置、升级、启停脚本提供统一的路径、日志、配置生成
#       与账号同步函数。
# 用法：由 cmd/* 脚本 source，不单独执行。uninstall_* 脚本不 source 本文件，
#       因为卸载后期 target 目录可能已被移除。
# 约定：所有路径优先取飞牛 fnOS 注入的 TRIM_* 环境变量，未注入时回退到
#       /var/apps/<appname> 约定路径，便于在没有框架环境下调试。
#
# 说明：本文件被 source 时设置严格模式，调用方同样受约束。

set -euo pipefail

APP_NAME="${TRIM_APPNAME:-asia.xiaoxaio.mongodb}"
APP_BASE="/var/apps/${APP_NAME}"

APPDEST="${TRIM_APPDEST:-${APP_BASE}/target}"
PKGETC="${TRIM_PKGETC:-${APP_BASE}/etc}"
PKGVAR="${TRIM_PKGVAR:-${APP_BASE}/var}"
PKGTMP="${TRIM_PKGTMP:-${APP_BASE}/tmp}"

# MongoDB 官方 tarball 随包分发，安装/升级后解压到各自目录
MONGODB_HOME="${APPDEST}/mongodb"
MONGOSH_HOME="${APPDEST}/mongosh"
TOOLS_HOME="${APPDEST}/tools"
MONGOD="${MONGODB_HOME}/bin/mongod"
MONGOSH_BIN="${MONGOSH_HOME}/bin/mongosh"

CNF="${PKGETC}/mongod.conf"
DATA_DIR="${PKGVAR}/data"
RUN_DIR="${PKGVAR}/run"
LOG_DIR="${PKGVAR}/log"
LOG_FILE="${LOG_DIR}/app.log"
MONGO_LOG="${LOG_DIR}/mongod.log"
INIT_LOG="${LOG_DIR}/mongod-init.log"
PID_FILE="${RUN_DIR}/mongod.pid"
INIT_PID_FILE="${RUN_DIR}/mongod-init.pid"
INIT_CNF="${RUN_DIR}/mongod-init.conf"
INIT_JS="${RUN_DIR}/sync-users.js"
ADMIN_USER_FILE="${PKGVAR}/.admin-user"
VERSION_FILE="${PKGVAR}/.mongodb-version"

# 仅当包内自带依赖库（app/lib）时才注入，避免覆盖系统库
if [[ -d "${APPDEST}/lib" ]]; then
    LD_LIBRARY_PATH="${APPDEST}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
    export LD_LIBRARY_PATH
fi

umask 027

# 是否以 root 身份执行
is_root() {
    [[ "$(id -u 2>/dev/null)" == "0" ]]
}

# 以应用用户执行命令。
# run-as=package 时脚本通常已以应用用户运行；若以 root 执行（安装准备等），
# 通过 runuser 降权，避免 mongod 以 root 启动。
run_as_app() {
    if is_root && [[ -n "${TRIM_USERNAME:-}" ]]; then
        runuser -u "${TRIM_USERNAME}" -- "$@"
    else
        "$@"
    fi
}

# 创建运行所需目录，并在以 root 执行时修正属主
ensure_dirs() {
    mkdir -p "$PKGETC" "$PKGVAR" "$PKGTMP" "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
    if is_root && [[ -n "${TRIM_USERNAME:-}" ]]; then
        chown -R "${TRIM_USERNAME}:${TRIM_GROUPNAME:-${TRIM_USERNAME}}" \
            "$PKGETC" "$PKGVAR" "$PKGTMP" 2>/dev/null || true
    fi
}

# 写应用日志（不写入敏感信息）
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    printf '%s - %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE" 2>/dev/null || true
}

# 记录错误并写入用户可见日志，然后退出
fail() {
    log_msg "ERROR: $1"
    printf '%s\n' "$1" > "${TRIM_TEMP_LOGFILE:-/dev/null}" 2>/dev/null || true
    printf '%s\n' "$1" >&2
    exit 1
}

# 是否为非负整数
is_uint() {
    [[ "${1:-}" =~ ^[0-9]+$ ]]
}

# 规范化向导布尔值（不同控件可能给出 true/false、1/0、on/off）
normalize_bool() {
    case "$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')" in
        true|1|yes|on) printf 'true' ;;
        *) printf 'false' ;;
    esac
}

# 读取向导数值并做范围校验，非法值回退到默认值。
# 参数：$1 原始值 $2 默认值 $3 最小值 $4 最大值
read_uint() {
    local value="$1" default="$2" min="$3" max="$4"
    if is_uint "$value" && (( value >= min && value <= max )); then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

# 应用包内的 MongoDB 二进制以官方 tarball 的 xz 重压缩版（内容与官方 tgz 一致，
# 仅替换压缩层）随包分发。首次安装、升级后（传入 force）或二进制缺失时解压。
# 三个归档：mongodb.tar.xz（服务端）、mongosh.tar.xz（Shell）、tools.tar.xz（数据库工具）。
ensure_mongodb_tree() {
    local force="${1:-}"
    if [[ "$force" != "force" ]] && [[ -x "$MONGOD" ]] && [[ -x "$MONGOSH_BIN" ]]; then
        return 0
    fi

    local archive dest
    for pair in \
        "mongodb.tar.xz ${MONGODB_HOME} bin/mongod" \
        "mongosh.tar.xz ${MONGOSH_HOME} bin/mongosh" \
        "tools.tar.xz ${TOOLS_HOME} bin/mongodump"; do
        set -- $pair
        archive="${APPDEST}/$1"
        dest="$2"
        [[ -f "$archive" ]] || fail "应用包内缺少 MongoDB 归档：${archive}"
        command -v xz >/dev/null 2>&1 || fail "系统缺少 xz 解压工具（xz-utils），无法释放 MongoDB 二进制"
        rm -rf "${dest}.extract.$$"
        mkdir -p "${dest}.extract.$$" || fail "无法创建临时目录 ${dest}.extract.$$"
        log_msg "解压 $1 到 ${dest}（xz 解压，约 1-3 分钟）"
        if ! tar -xJf "$archive" -C "${dest}.extract.$$" --strip-components=1; then
            rm -rf "${dest}.extract.$$"
            fail "解压 $1 失败：${archive}"
        fi
        if [[ ! -e "${dest}.extract.$$/$3" ]]; then
            rm -rf "${dest}.extract.$$"
            fail "$1 内容不完整：缺少 $3"
        fi
        rm -rf "$dest"
        if ! mv "${dest}.extract.$$" "$dest"; then
            rm -rf "${dest}.extract.$$"
            fail "无法安装 $1 内容到 ${dest}"
        fi
        rm -rf "${dest}.extract.$$"
        chmod +x "${dest}"/bin/* 2>/dev/null || true
    done
    log_msg "MongoDB 二进制已就绪：${MONGODB_HOME} ${MONGOSH_HOME} ${TOOLS_HOME}"
}

# 读取 mongod.conf 中某个顶层/嵌套键的标量值。
# 参数：$1 键名（按行匹配，取冒号后内容，去引号）
conf_value() {
    local key="$1" value=""
    if [[ -f "$CNF" ]]; then
        value="$(awk -F: -v k="$key" '
            $1 ~ "^[[:space:]]*" k "[[:space:]]*$" {
                v = $2
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                gsub(/^"|"$/, "", v)
                print v
                exit
            }' "$CNF" 2>/dev/null || true)"
    fi
    printf '%s' "$value"
}

# 读取现有 mongod.conf 里的 bindIp，没有则输出空
current_bind_ip() {
    conf_value "bindIp"
}

# 当前配置的端口，无配置时回退 27017
current_port() {
    local port
    port="$(conf_value "port")"
    if is_uint "$port"; then
        printf '%s' "$port"
    else
        printf '%s' "27017"
    fi
}

# 当前配置的 WiredTiger 缓存（MB），无配置时回退 512
current_cache_mb() {
    local gb mb
    gb="$(conf_value "cacheSizeGB")"
    if [[ -n "$gb" ]]; then
        mb="$(awk -v g="$gb" 'BEGIN{printf "%d", g * 1024}' 2>/dev/null || true)"
        if is_uint "$mb" && (( mb > 0 )); then
            printf '%s' "$mb"
            return
        fi
    fi
    printf '%s' "512"
}

# 把向导里的监听范围映射为 mongod bindIp。
# localhost -> 仅 IPv4 回环；lan -> 所有 IPv4 + IPv6 网卡；
# ipv4 -> 所有 IPv4 网卡；ipv6 -> 所有 IPv6 网卡（需 net.ipv6: true，write_conf 已开启）。
# MongoDB 账号不区分来源主机，能否远程连接由 bindIp 决定。
bind_ip_for_scope() {
    case "${1:-localhost}" in
        localhost) printf '127.0.0.1' ;;
        lan)       printf '0.0.0.0,::' ;;
        ipv4)      printf '0.0.0.0' ;;
        ipv6)      printf '::' ;;
        keep)      current_bind_ip ;;
        *)         printf '127.0.0.1' ;;
    esac
}

# 生成 mongod.conf。该文件由应用完全托管，配置变更时整份重写。
# 参数：$1 端口 $2 bindIp $3 WiredTiger 缓存 MB
write_conf() {
    local port="$1" bind_ip="$2" cache_mb="$3"
    local cache_gb tmp_cnf
    cache_gb="$(awk -v m="$cache_mb" 'BEGIN{printf "%.2f", m / 1024}')"

    mkdir -p "$PKGETC" "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
    tmp_cnf="$(mktemp "${PKGETC}/mongod.conf.XXXXXX")" || fail "无法在 ${PKGETC} 创建临时配置文件"

    cat > "$tmp_cnf" <<EOF
# 本文件由飞牛 fnOS 应用 ${APP_NAME} 自动生成，配置变更时会被整份重写。
storage:
  dbPath: "${DATA_DIR}"
  wiredTiger:
    engineConfig:
      cacheSizeGB: ${cache_gb}
net:
  port: ${port}
  bindIp: "${bind_ip}"
  # net.ipv6 默认 false 时 mongod 忽略 bindIp 中的 :: 地址，必须显式开启
  ipv6: true
  unixDomainSocket:
    enabled: true
    pathPrefix: "${RUN_DIR}"
processManagement:
  pidFilePath: "${PID_FILE}"
systemLog:
  destination: file
  path: "${MONGO_LOG}"
  logAppend: true
security:
  authorization: enabled
EOF

    chmod 600 "$tmp_cnf" 2>/dev/null || true
    mv -f "$tmp_cnf" "$CNF"
    chmod 600 "$CNF" 2>/dev/null || true

    if is_root && [[ -n "${TRIM_USERNAME:-}" ]]; then
        chown "${TRIM_USERNAME}:${TRIM_GROUPNAME:-${TRIM_USERNAME}}" "$CNF" 2>/dev/null || true
    fi
}

# 从向导值生成配置，非法值回退到当前配置或默认值。
# 端口/缓存缺省沿用现有配置（避免配置表单少传字段时被重置）；
# bindIp 显式传入时用传入值，否则按向导监听范围计算。
write_conf_from_wizard() {
    local bind_override="${1:-}"
    local port cache bind_ip
    port="$(read_uint "${wizard_port:-}" "$(current_port)" 1024 65535)"
    cache="$(read_uint "${wizard_cache_mb:-}" "$(current_cache_mb)" 256 65536)"

    if [[ -n "$bind_override" ]]; then
        bind_ip="$bind_override"
    else
        bind_ip="$(bind_ip_for_scope "${wizard_bind_scope:-keep}")"
        # keep 且无现有配置时回退 localhost
        [[ -n "$bind_ip" ]] || bind_ip="127.0.0.1"
    fi

    write_conf "$port" "$bind_ip" "$cache"
}

# 生成无鉴权的临时实例配置（仅 127.0.0.1 监听，独立日志与 pid），
# 用于初始化账号。调用前必须保证主实例已停止。
write_init_conf() {
    local port cache_gb tmp_cnf
    port="$(current_port)"
    cache_gb="$(awk -v m="$(current_cache_mb)" 'BEGIN{printf "%.2f", m / 1024}')"

    tmp_cnf="$(mktemp "${RUN_DIR}/mongod-init.conf.XXXXXX")" || fail "无法创建临时配置文件"
    cat > "$tmp_cnf" <<EOF
# 由 ${APP_NAME} 生成的临时实例配置（无鉴权，仅本机回环），账号同步后删除。
storage:
  dbPath: "${DATA_DIR}"
  wiredTiger:
    engineConfig:
      cacheSizeGB: ${cache_gb}
net:
  port: ${port}
  bindIp: "127.0.0.1"
  unixDomainSocket:
    enabled: true
    pathPrefix: "${RUN_DIR}"
processManagement:
  pidFilePath: "${INIT_PID_FILE}"
systemLog:
  destination: file
  path: "${INIT_LOG}"
  logAppend: true
EOF

    mv -f "$tmp_cnf" "$INIT_CNF"
    chmod 600 "$INIT_CNF" 2>/dev/null || true
}

# 读取 pid 文件，输出 pid；失败返回 1
read_pid() {
    local pid_file="$1"
    [[ -f "$pid_file" ]] || return 1
    local pid
    pid="$(head -n 1 "$pid_file" 2>/dev/null | tr -cd '0-9')"
    [[ -n "$pid" ]] || return 1
    printf '%s' "$pid"
}

# 校验 pid 对应的进程确实是 mongod（防止 pid 复用误判/误杀）
proc_is_mongod() {
    local pid="${1:-}"
    [[ -n "$pid" ]] || return 1
    [[ -r "/proc/${pid}/comm" ]] || return 1
    [[ "$(cat "/proc/${pid}/comm" 2>/dev/null)" == "mongod" ]]
}

# 应用是否正在运行
is_running() {
    local pid
    pid="$(read_pid "$PID_FILE")" || return 1
    proc_is_mongod "$pid" || return 1
    kill -0 "$pid" 2>/dev/null
}

# 等待 mongod 就绪：对 127.0.0.1:<port> 执行 ping，成功即认为可用。
# ping 命令在开启鉴权时也允许匿名调用，因此主实例与临时实例都能用。
# 参数：$1 端口 $2 超时秒数
wait_for_mongod() {
    local port="$1" timeout="${2:-120}" i=0
    while (( i < timeout )); do
        if run_as_app "$MONGOSH_BIN" --quiet --host 127.0.0.1 --port "$port" \
                --eval 'db.adminCommand("ping")' >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

# 等待进程退出。参数：$1 pid $2 超时秒数
wait_pid_exit() {
    local pid="$1" timeout="${2:-60}" i=0
    while (( i < timeout )); do
        if ! kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        return 1
    fi
    return 0
}

# 按 pid 文件优雅停止 mongod：SIGTERM，超时后 SIGKILL。
# 参数：$1 pid 文件路径 $2 超时秒数 $3 附带清理的 socket 文件（可省略）
stop_by_pidfile() {
    local pid_file="$1" timeout="${2:-120}" sock="${3:-}" pid
    pid="$(read_pid "$pid_file" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && proc_is_mongod "$pid"; then
        kill -TERM "$pid" 2>/dev/null || true
        if ! wait_pid_exit "$pid" "$timeout"; then
            log_msg "mongod (pid ${pid}) 未在 ${timeout} 秒内退出，发送 SIGKILL"
            kill -KILL "$pid" 2>/dev/null || true
            wait_pid_exit "$pid" 10 || true
        fi
    fi
    rm -f "$pid_file" 2>/dev/null || true
    [[ -n "$sock" ]] && rm -f "$sock" 2>/dev/null || true
    return 0
}

# 读取 mongod 版本号（不启动服务）
mongodb_version() {
    "$MONGOD" --version 2>/dev/null | head -n 1 | sed -E 's/^db version v?//' | head -n 1
}

# 记录当前二进制版本，供升级/降级判断使用
record_mongodb_version() {
    local version
    version="$(mongodb_version || true)"
    if [[ -n "$version" ]]; then
        printf '%s\n' "$version" > "$VERSION_FILE" 2>/dev/null || true
    fi
}

# 记录管理员账号名，供后续配置变更时定位要更新的用户
record_admin_user() {
    printf '%s\n' "$1" > "$ADMIN_USER_FILE" 2>/dev/null || true
}

# 读取已记录的管理员账号名，缺省 admin
stored_admin_user() {
    local name
    if [[ -f "$ADMIN_USER_FILE" ]]; then
        name="$(head -n 1 "$ADMIN_USER_FILE" 2>/dev/null | tr -d '[:space:]')"
        [[ -n "$name" ]] && { printf '%s' "$name"; return; }
    fi
    printf '%s' "admin"
}

# JS 双引号字符串字面量转义：反斜杠与双引号。
js_escape() {
    local value="$1"
    value="${value//\\/\\\\}"
    printf '%s' "${value//\"/\\\"}"
}

# 通过无鉴权临时实例执行账号同步。
# 调用前必须保证主实例已停止（WiredTiger 独占数据目录）。
# 参数：$1 admin_user $2 admin_password（空=不改密码，仅当账号已存在时允许为空）
#       $3 old_admin_user（改名时删除旧账号；与 $1 相同则忽略）
#       $4 db_name $5 db_user $6 db_password（三者齐全才同步业务账号）
# 返回：0 成功；1 失败
sync_users() {
    local admin_user="$1" admin_password="$2" old_admin="$3"
    local db_name="$4" db_user="$5" db_password="$6"

    local port
    port="$(current_port)"

    local esc_admin_user esc_admin_pwd esc_old_admin esc_db_name esc_db_user esc_db_pwd
    esc_admin_user="$(js_escape "$admin_user")"
    esc_admin_pwd="$(js_escape "$admin_password")"
    esc_old_admin="$(js_escape "$old_admin")"
    esc_db_name="$(js_escape "$db_name")"
    esc_db_user="$(js_escape "$db_user")"
    esc_db_pwd="$(js_escape "$db_password")"

    rm -f "$INIT_JS"
    {
        printf "var adm = db.getSiblingDB('admin');\n"
        if [[ -n "$admin_password" ]]; then
            printf 'if (adm.getUser("%s")) {\n' "$esc_admin_user"
            printf '  adm.updateUser("%s", {pwd: "%s"});\n' "$esc_admin_user" "$esc_admin_pwd"
            printf '} else {\n'
            printf '  adm.createUser({user: "%s", pwd: "%s", roles: [{role: "root", db: "admin"}]});\n' \
                "$esc_admin_user" "$esc_admin_pwd"
            printf '}\n'
        else
            # 无密码时只允许补建缺失的账号（无密码无法创建），否则不动
            printf 'if (!adm.getUser("%s")) {\n' "$esc_admin_user"
            printf '  throw new Error("管理员账号 %s 不存在且未提供密码，无法创建");\n' "$esc_admin_user"
            printf '}\n'
        fi
        if [[ -n "$old_admin" && "$old_admin" != "$admin_user" ]]; then
            printf 'if (adm.getUser("%s")) { adm.dropUser("%s"); }\n' "$esc_old_admin" "$esc_old_admin"
        fi
        if [[ -n "$db_name" && -n "$db_user" && -n "$db_password" ]]; then
            printf "var app = db.getSiblingDB('%s');\n" "$esc_db_name"
            printf 'if (app.getUser("%s")) {\n' "$esc_db_user"
            printf '  app.updateUser("%s", {pwd: "%s", roles: [{role: "readWrite", db: "%s"}]});\n' \
                "$esc_db_user" "$esc_db_pwd" "$esc_db_name"
            printf '} else {\n'
            printf '  app.createUser({user: "%s", pwd: "%s", roles: [{role: "readWrite", db: "%s"}]});\n' \
                "$esc_db_user" "$esc_db_pwd" "$esc_db_name"
            printf '}\n'
        fi
        printf 'print("SYNC_OK");\n'
    } > "$INIT_JS"
    chmod 600 "$INIT_JS" 2>/dev/null || true

    write_init_conf

    local pid ok="false"
    rm -f "$INIT_PID_FILE"
    log_msg "启动无鉴权临时实例（端口 ${port}，仅 127.0.0.1）同步账号"
    run_as_app "$MONGOD" --config "$INIT_CNF" >> /dev/null 2>&1 &

    if ! wait_for_mongod "$port" 120; then
        log_msg "ERROR: 临时实例启动超时，账号未同步，请查看 ${INIT_LOG}"
        rm -f "$INIT_JS" "$INIT_CNF"
        return 1
    fi

    if run_as_app "$MONGOSH_BIN" --quiet --host 127.0.0.1 --port "$port" \
            --file "$INIT_JS" >> "$INIT_LOG" 2>&1; then
        ok="true"
    fi

    stop_by_pidfile "$INIT_PID_FILE" 60
    rm -f "$INIT_JS" "$INIT_CNF"

    if [[ "$ok" != "true" ]]; then
        log_msg "ERROR: 账号同步执行失败，请查看 ${INIT_LOG}"
        return 1
    fi

    record_admin_user "$admin_user"
    log_msg "账号已同步：管理员 ${admin_user}，业务账号 ${db_user:-无}@${db_name:-无}"
    return 0
}

# 数据目录是否已完成初始化（WiredTiger 元数据文件存在）
datadir_initialized() {
    [[ -f "${DATA_DIR}/WiredTiger.wt" ]]
}

# 兼容修补：沿用旧配置时，bindIp 含 :: 但缺 ipv6: true 的旧配置会导致
# mongod（net.ipv6 默认 false）静默忽略 IPv6 地址。检测到缺失时自动补写。
# 升级（upgrade_callback）与重装沿用旧配置（install_callback）都会调用。
ensure_ipv6_conf_line() {
    [[ -f "$CNF" ]] || return 0
    if printf '%s\n' "$(conf_value "bindIp" | tr ',' '\n')" | grep -q "^::$" \
        && ! grep -Eq "^[[:space:]]*ipv6:[[:space:]]*true" "$CNF"; then
        log_msg "旧配置缺少 ipv6: true，自动补写"
        sed -i '/^[[:space:]]*bindIp:/a\  ipv6: true' "$CNF"
    fi
}
