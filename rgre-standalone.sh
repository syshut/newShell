#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

# Base: rgre 5.6.0 (5.5.0 lineage)
VERSION="5.7.2"
DOWNLOAD_ADDRESS="" EXPECT_IP=""
MIRRORS=ask CHANNEL_SET=0 CHANNEL=beta OFFLINE=0 IPV4=0
CURL_FAMILY=()
PEER_NAME=""
LOCAL_TCP=0
XHTTP_HOST=""
ROLE="" BACKEND="" BACKEND_PORT=2023 PAIR="" PAIR_FILE=""
TEMPLATE_DIR=""

XRAY_ROOT=${RGRE_XRAY_ROOT:-/usr/local/etc/xray}
XRAY_CONFIG_DIR="$XRAY_ROOT/confs"
SECRETS_DIR="$XRAY_ROOT/secrets"
SSL_DIR="$XRAY_ROOT/ssl"
DROPIN_DIR=${RGRE_DROPIN_DIR:-/etc/systemd/system/xray.service.d}
NGINX_CONF=${RGRE_NGINX_CONF:-/etc/nginx/conf.d/reality.conf}
WEB_ROOT=${RGRE_WEB_ROOT:-/usr/share/nginx/html}
XRAY_BIN=${RGRE_XRAY_BIN:-/usr/local/bin/xray}
ACME_HOME=${RGRE_ACME_HOME:-/root/.acme.sh}
BACKUP_ROOT=${RGRE_BACKUP_ROOT:-/var/backups/rgre}

MODE="" DOMAIN="" PUBLIC_PORT="" REALITY_PORT="" XHTTP_PATH="" REMARKS=""
CF_ACCOUNT_ID=${CF_Account_ID:-} CF_TOKEN=${CF_Token:-} ACME_EMAIL="" ADDRESS=""
unset CF_Token CF_Account_ID
DRY_RUN=0 ASSUME_YES=0 SWAP_AUTO=0 SITE=""
STAGE="" BACKUP_DIR="" COMMITTED=0
XRAY_WAS_ACTIVE=0 NGINX_WAS_ACTIVE=0

log()  { printf '[INFO] %s\n' "$*" >&2; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
on_err() { local rc=$?; printf '[ERROR] 第 %s 行执行失败（退出码 %s）。\n' "${BASH_LINENO[0]:-?}" "$rc" >&2; exit "$rc"; }
cleanup() {
  local rc=$?
  trap - ERR EXIT
  trap '' HUP INT TERM
  set +e
  if (( COMMITTED )); then
    rollback
    (( rc != 0 )) || rc=1
  fi
  if [[ -n $STAGE && -d $STAGE ]]; then rm -rf -- "$STAGE"; fi
  exit "$rc"
}
trap on_err ERR
trap cleanup EXIT

usage() {
  printf 'rgre %s\n' "$VERSION"
  cat <<'HELP'
Debian 12/13 · 无参数交互部署
  --mode own --domain 域名                  单机自有域名
  --mode external --domain 目标域名 --address 本机地址
  --mode dual --role A --domain 域名 --backend A直连地址 [--peer-name b1]
  --mode dual --role B --domain 域名 --pair-file 配对文件
  peer list | peer add 名称 [--dry-run | -y] | peer export 名称
  --export-client --pair-file 文件 [--download-address 地址] [--expect-ip IPv4]
                  [--remarks 备注] [--format all|link|json]
  --swap-auto 补足总 Swap 至约两倍内存  --site netdisk 部署静态首页
  --install-site DOMAIN 仅更新已安装站点的首页
  --install-deps | --check-env [--port 443] [--backend-port 2023] | --check-config
  --download-only [下载选项] | --check-network [下载选项]
下载选项  --beta（默认，含正式版）| --stable | --prerelease-only
          --ipv4  --offline（仅复用 GitHub 缓存）
          --no-mirrors | --use-mirrors（官方优先）| --prefer-mirrors（镜像优先）
部署选项  --port 443  --reality-port 8443  --remarks 备注  --address 客户端地址
          A 或单机可设 --path /xhttp，A 或自有域名单机可设 --host 域名
          A 可设 --backend-port 2023，单机使用该参数需加 --local-tcp
          B 继承 Host、路径和后端，可设 --download-address 地址、--expect-ip IPv4
          --acme-email 邮箱  --cf-account-id 账户ID  Token 隐藏输入或用 CF_Token
          --dry-run 预览  -y/--yes 跳过确认  --tmux 放首位  --version 查看版本
HELP
}

need_arg() { [[ -n ${2:-} && ${2:-} != --* && ${2:-} != -y && ${2:-} != -h ]] || die "$1 缺少参数"; }
parse_args() {
  while (($#)); do
    case "$1" in
      --swap-auto) SWAP_AUTO=1; shift ;;
      --site) need_arg "$@"; [[ $2 == netdisk ]] || die "仅支持 netdisk"; SITE=$2; shift 2 ;;
      --mode) need_arg "$@"; MODE=$2; shift 2 ;;
      --local-tcp) LOCAL_TCP=1; shift ;;
      --peer-name) need_arg "$@"; PEER_NAME=${2,,}; shift 2 ;;
      --role) need_arg "$@"; ROLE=$2; shift 2 ;;
      --backend) need_arg "$@"; BACKEND=$2; shift 2 ;;
      --backend-port) need_arg "$@"; BACKEND_PORT=$2; shift 2 ;;
      --pair-file) need_arg "$@"; PAIR_FILE=$2; shift 2 ;;
      --domain) need_arg "$@"; DOMAIN=$2; shift 2 ;;
      --port) need_arg "$@"; PUBLIC_PORT=$2; shift 2 ;;
      --reality-port) need_arg "$@"; REALITY_PORT=$2; shift 2 ;;
      --path) need_arg "$@"; XHTTP_PATH=$2; shift 2 ;;
      --remarks) need_arg "$@"; REMARKS=$2; shift 2 ;;
      --host) need_arg "$@"; [[ -n $2 ]] || die 'Host 不能为空'; XHTTP_HOST=$2; shift 2 ;;
      --address|--download-address)
        need_arg "$@"
        [[ -n $2 && -z $ADDRESS && -z $DOWNLOAD_ADDRESS ]] || die '连接地址不能为空或重复，--address 与 --download-address 二选一'
        if [[ $1 == --address ]]; then ADDRESS=$2; else DOWNLOAD_ADDRESS=$2; fi
        shift 2 ;;
      --expect-ip) need_arg "$@"; [[ -n $2 && -z $EXPECT_IP ]] || die '预期 IP 不能为空或重复'; EXPECT_IP=$2; shift 2 ;;
      --acme-email) need_arg "$@"; ACME_EMAIL=$2; shift 2 ;;
      --cf-account-id) need_arg "$@"; CF_ACCOUNT_ID=$2; shift 2 ;;
      --dry-run) DRY_RUN=1; shift ;;
      --beta|--stable|--prerelease-only)
        (( ! CHANNEL_SET )) || die '版本渠道请只选择一个'
        CHANNEL_SET=1
        case $1 in
          --beta) CHANNEL=beta ;;
          --stable) CHANNEL=stable ;;
          --prerelease-only) CHANNEL=prerelease ;;
        esac
        shift ;;
      --use-mirrors|--prefer-mirrors|--no-mirrors)
        [[ $MIRRORS == ask ]] || die '下载策略请只选择一个'
        case $1 in
          --use-mirrors) MIRRORS=1 ;;
          --prefer-mirrors) MIRRORS=prefer ;;
          --no-mirrors) MIRRORS=0 ;;
        esac
        shift ;;
      --offline) OFFLINE=1; shift ;;
      --ipv4) IPV4=1; CURL_FAMILY=(-4); shift ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      -h|--help) usage; exit 0 ;;
      --version) printf '%s\n' "$VERSION"; exit 0 ;;
      *) die "未知选项：$1" ;;
    esac
  done
}

prompt() { local var=$1 text=$2 default=${3:-} value; [[ -n ${!var:-} ]] && return
  if (( ASSUME_YES )); then
    [[ -n $default ]] || die "缺少参数 $var"
    printf -v "$var" '%s' "$default"
    return
  fi
  read -r -p "$text${default:+ [$default]}: " value; printf -v "$var" '%s' "${value:-$default}"; }
prompt_secret() { local var=$1 text=$2 value; [[ -n ${!var:-} ]] && return; (( ! ASSUME_YES )) || die "缺少参数 $var"; read -r -s -p "$text: " value; printf '\n' >&2; printf -v "$var" '%s' "$value"; }

choose_mode() {
  case $MODE in ""|own|dual|external) ;; *) die "无效的部署模式" ;; esac
  if [[ -z "$MODE" ]]; then
    (( ! ASSUME_YES )) || die "缺少 --mode"
    printf '1) 自有域名（Nginx + DNS-01 证书）\n2) 第三方 REALITY 目标\n' >&2
    printf '3) 双 VPS 自有目标（A 上行 / B 下行）\n' >&2
    local choice; read -r -p '请选择 [1/2/3]: ' choice
    case "$choice" in 1) MODE=own ;; 2) MODE=external ;; 3) MODE=dual ;; *) die '请选择 1、2 或 3' ;; esac
  fi
}

collect_input() {
  if [[ $MODE == dual ]]; then
    (( ! LOCAL_TCP )) || die "双机固定使用回环 TCP，请去掉 --local-tcp"
    prompt ROLE '本机角色（A 上行 / B 下行）'
    ROLE=${ROLE^^}
    case $ROLE in
      A) prompt BACKEND "B 可直连的 A 源站域名或 IPv4（不要填写 CDN）" ;;
      B)
        [[ -z $XHTTP_HOST ]] || die 'B 自动继承 A 的 Host，请删除 --host'
        [[ -z $XHTTP_PATH && $BACKEND_PORT == 2023 && -z $BACKEND ]] || die 'B 从配对文件读取路径和后端，请去掉 --path、--backend、--backend-port'
        ADDRESS=${DOWNLOAD_ADDRESS:-$ADDRESS}
        if [[ -n $PAIR_FILE ]]; then
          if (( DRY_RUN )); then
            [[ -f $PAIR_FILE && ! -L $PAIR_FILE ]] || die '配对文件必须是普通文件'
            cp -- "$PAIR_FILE" "$STAGE/pair.tmp"
          else
            manager read-pair "$PAIR_FILE" >"$STAGE/pair.tmp"
          fi
        else
          prompt_secret PAIR '粘贴 A 的单行配对 JSON'
          printf '%s' "$PAIR" >"$STAGE/pair.tmp"
          unset PAIR
        fi
        manager unpack "$STAGE/pair.tmp" "$DRY_RUN" >"$STAGE/pair.fields"
        local -a fields
        mapfile -t fields <"$STAGE/pair.fields"
        (( ${#fields[@]} == 4 )) || die "配对字段不完整"
        BACKEND=${fields[0]}; BACKEND_PORT=${fields[1]}
        XHTTP_HOST=${fields[2]}; XHTTP_PATH=${fields[3]}
        ;;
      *) die '角色必须为 A 或 B' ;;
    esac
    valid_host "$BACKEND" && valid_port "$BACKEND_PORT" || die 'A 后端地址或端口无效'
    MODE=own
  else
    [[ -z $ROLE && -z $BACKEND ]] || die '--role、--backend 仅供双机使用'
  fi
  if [[ $ROLE != B && ( -n $DOWNLOAD_ADDRESS || -n $EXPECT_IP || -n $PAIR_FILE ) ]]; then
    die '--download-address、--expect-ip 和 --pair-file 仅供双机 B 使用'
  fi
  if [[ "$MODE" == own ]]; then
    prompt DOMAIN "请输入自有域名（不含 www，如 example.com）"
  else
    prompt DOMAIN "请输入第三方 REALITY 目标域名（如 www.uclahealth.org）"
  fi
  valid_domain "$DOMAIN" || die "域名格式无效"
  if [[ $ROLE == A && -z $ADDRESS && -t 0 && $DRY_RUN == 0 && $ASSUME_YES == 0 ]]; then
    prompt ADDRESS "客户端上行地址（可填 CDN IP，回车直连）" "$DOMAIN"
  fi
  if [[ $MODE == own ]]; then
    if [[ $ROLE == A && -z $XHTTP_HOST && -t 0 && $DRY_RUN == 0 && $ASSUME_YES == 0 ]]; then
      prompt XHTTP_HOST "上下行 XHTTP Host（回车接受默认值）" "cdn.$DOMAIN"
    fi
    XHTTP_HOST=${XHTTP_HOST:-cdn.$DOMAIN}
  else
    [[ -z $XHTTP_HOST ]] || die 'external 模式不支持 --host'
    XHTTP_HOST=$DOMAIN
  fi
  prompt PUBLIC_PORT "公网入口端口（如 443）" "443"
  prompt XHTTP_PATH "XHTTP 路径（如 xhttp 或 VLSpdG9k，可带前导 /）" "/xhttp"
  prompt REMARKS "分享链接备注" "rgre"
  if [[ "$MODE" == own ]]; then
    prompt REALITY_PORT "REALITY 本地套接字编号（如 8443）" "8443"
    ADDRESS=${ADDRESS:-$DOMAIN}
  else
    REALITY_PORT=0
    prompt ADDRESS "客户端实际连接的 VPS 地址（如 203.0.113.10 或 vps.example.com）"
  fi
}

valid_domain() { (( ${#1} <= 253 )) && [[ $1 =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }
valid_port() { [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && ((10#$1 <= 65535)); }
valid_host() {
  valid_domain "$1" && return 0
  local a b c d
  [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r a b c d <<<"$1"
  [[ ! $1 =~ (^|\.)0[0-9] ]] || return 1
  ((10#$a<256 && 10#$b<256 && 10#$c<256 && 10#$d<256))
}
validate_input() {
  if [[ $MODE == own && -z $ROLE && $LOCAL_TCP == 0 && $REALITY_PORT == 2023 ]]; then die 'Nginx 和 XHTTP 不能共用 uds2023.sock'; fi
  if [[ $ROLE == A ]]; then
    PEER_NAME=${PEER_NAME:-b1}
    [[ $PEER_NAME =~ ^[a-z][a-z0-9_-]{0,30}$ && $PEER_NAME != legacy ]] || die "无效的节点名称"
  elif [[ -n $PEER_NAME ]]; then die "--peer-name 只能在新装 A 时使用"; fi
  valid_domain "$XHTTP_HOST" && (( ${#XHTTP_HOST} <= 253 )) || die "Host 请填写纯域名，不带协议、端口或路径"
  valid_port "$PUBLIC_PORT" || die "端口无效：$PUBLIC_PORT"
  [[ $PUBLIC_PORT != 2013 ]] || die '2013 已用于本地 REALITY'
  if [[ -z $ROLE && $LOCAL_TCP == 0 && $BACKEND_PORT != 2023 ]]; then
    die '单机自定义 --backend-port 请同时使用 --local-tcp'
  fi
  if [[ -n $ROLE || $LOCAL_TCP == 1 ]]; then
    valid_port "$BACKEND_PORT" || die "后端端口无效"
    [[ $BACKEND_PORT != "$PUBLIC_PORT" && $BACKEND_PORT != 2013 && $BACKEND_PORT != 80 ]] || die '后端端口冲突'
  fi
  [[ "$MODE" != own ]] || valid_port "$REALITY_PORT" || die "Reality 端口无效：$REALITY_PORT"
  [[ "$MODE" != own || "$PUBLIC_PORT" != 80 ]] || die 'own 模式公网端口不能是 80（Nginx HTTP 跳转占用）'
  XHTTP_PATH="/${XHTTP_PATH#/}"
  [[ $XHTTP_PATH =~ ^/[A-Za-z0-9._~/-]+$ && $XHTTP_PATH != *//* && ! $XHTTP_PATH =~ /[.]{1,2}(/|$) ]] || die "XHTTP 路径包含不允许的字符：$XHTTP_PATH"
  valid_host "$ADDRESS" || die '客户端连接地址应为域名或 IPv4'
  if [[ -n $EXPECT_IP ]]; then
    manager dns "$ADDRESS" "$EXPECT_IP"
  elif [[ $ROLE == B ]] && valid_domain "$ADDRESS"; then
    log "下行域名 $ADDRESS 须直连 B，本次未核对解析，可指定 --expect-ip"
  fi
}

require_root_debian() {
  ((EUID == 0)) || die "请用 root 运行，预览可用 --dry-run"
  [[ -r /etc/os-release ]] || die '无法识别操作系统'
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ ${ID:-} == debian ]] || die "当前仅优先支持 Debian，检测到：${ID:-unknown}"
}

# Profiles share command-to-package mappings. Never write to stdout here:
# peer export uses stdout for credentials.
apt_refresh() {
  apt-get -o Acquire::Retries=2 -o APT::Update::Error-Mode=any update >&2 || {
    warn 'APT 更新失败。若出现 403，请先检查 Debian、security 和 updates 镜像。未改写系统源或跳过签名校验。'
    return 1
  }
}

dependencies() {
  local IFS=' '
  local profile=$1 policy=$2 item cmd pkg
  local -a items=() missing=()
  case "$profile" in
    peer) items=(python3 openssl flock:util-linux runuser:util-linux) ;;
    site) items=(python3 flock:util-linux) ;;
    export) items=(python3 openssl flock:util-linux) ;;
    network) items=(flock:util-linux curl tar gzip python3 ca:ca-certificates) ;;
    preview) items=(jq openssl python3) ;;
    full|external)
      items=(runuser:util-linux flock:util-linux ss:iproute2 curl tar gzip python3 ca:ca-certificates jq openssl unzip)
      if [[ $profile == full ]]; then items+=(cmp:diffutils crontab:cron); fi ;;
    *) die "未知依赖组 $profile" ;;
  esac
  for item in "${items[@]}"; do
    cmd=${item%%:*}; pkg=${item##*:}
    if [[ $cmd == ca ]]; then
      [[ ! -s /etc/ssl/certs/ca-certificates.crt ]] || continue
    elif command -v "$cmd" >/dev/null; then
      continue
    fi
    case " ${missing[*]} " in *" $pkg "*) continue ;; esac
    missing+=("$pkg")
  done
  if (( ${#missing[@]} == 0 )); then return 0; fi
  warn "$profile 缺少软件包或文件损坏：${missing[*]}"
  if [[ $policy == report ]]; then return 1; fi
  if [[ $policy == readonly ]]; then
    die "请先执行 bash $0 --install-deps"
  fi
  if [[ ${ASSUME_YES:-0} == 0 && ${MODE:-} != "" ]]; then
    local ok
    read -r -p "缺少基础依赖，先通过 APT 安装？[y/N] " ok
    [[ $ok =~ ^[Yy]$ ]] || die "已取消"
  fi
  command -v apt-get >/dev/null || die '缺少 apt-get'
  apt_refresh
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}" >&2
  dependencies "$profile" readonly
}

platform_check() {
  local bad=0
  if [[ ! -r /etc/os-release ]]; then warn '无法识别系统'; return 1; fi
  . /etc/os-release
  log "系统 ${PRETTY_NAME:-unknown}，架构 $(uname -m)"
  [[ ${ID:-} == debian ]] || { warn '仅支持 Debian'; bad=1; }
  case ${VERSION_ID:-} in 12|13) ;; *) warn '推荐 Debian 12/13，仓库预检仅支持这两个版本' ;; esac
  case $(uname -m) in x86_64|aarch64) ;; *) warn '未验证的处理器架构' ;; esac
  if ! command -v systemctl >/dev/null || [[ ! -d /run/systemd/system ]]; then
    warn '需要以 systemd 启动的主机'; bad=1
  fi
  return "$bad"
}

renewal_status() {
  if ! systemctl is-active --quiet cron; then warn 'cron 未运行，请检查证书续期调度'; fi
  if ! systemctl is-enabled --quiet cron; then warn 'cron 未设置开机启动'; fi
  if [[ -x $ACME_HOME/acme.sh ]]; then
    if ! crontab -l 2>/dev/null | grep -E '^[[:space:]]*[^#[:space:]].*acme[.]sh.*--cron' >/dev/null; then
      warn '当前用户未发现 acme.sh 续期任务，请核对其他调度方式'
    else log '发现 acme.sh 续期任务（未执行续期）'; fi
  else log '尚未检测到 acme.sh'; fi
}

inspect_listener() {
  local proto=$1 port=$2 owner=$3 rows row
  rows=$(ss -H -lnp "-$proto" "sport = :$port") || { warn "读取端口 $port 失败"; return 1; }
  [[ -n $rows ]] || return 0
  while IFS= read -r row; do
    if [[ $row == *"(\"$owner\","* ]]; then
      if [[ $owner == nginx && $port == 80 || -s $SECRETS_DIR/rgre-role ]]; then
        log "$proto/$port 已由 $owner 使用，允许复用，请核对配置"; continue
      fi
    fi
    warn "端口占用 ($proto/$port)：$row"
    return 1
  done <<<"$rows"
}

ports_check() {
  local bad=0
  inspect_listener t "$PUBLIC_PORT" xray || bad=1
  inspect_listener t 2013 xray || bad=1
  if [[ $MODE == own ]]; then
    inspect_listener t 80 nginx || bad=1
    inspect_listener u "$PUBLIC_PORT" nginx || bad=1
  fi
  if [[ -n $ROLE || $LOCAL_TCP == 1 ]]; then
    inspect_listener t "$BACKEND_PORT" xray || bad=1
  fi
  return "$bad"
}

check_env() {
  local bad=0
  platform_check || bad=1
  dependencies full report || bad=1
  if [[ $EUID != 0 ]]; then warn '非 root 可能无法识别监听进程及 root 续期任务'; fi
  renewal_status
  if command -v nginx >/dev/null; then
    if ! nginx -V 2>&1 | grep -- '--with-http_v3_module' >/dev/null; then
      warn '现有 Nginx 未检测到 HTTP/3 模块'; bad=1
    fi
  fi
  if command -v ss >/dev/null; then
    log "按双机配置检查 TCP $PUBLIC_PORT、2013、80、$BACKEND_PORT 及 UDP $PUBLIC_PORT"
    ports_check || bad=1
  fi
  (( bad == 0 )) || die '环境检查有未通过项，请查看上方输出'
  log '环境检查通过，续期警告需单独核对'
}

download() {
  curl -q "${CURL_FAMILY[@]}" --proto '=https' --proto-redir '=https' --fail --silent --show-error --location \
    --retry 5 --retry-all-errors --connect-timeout 15 --max-time 300 --output "$2" "$1"
}

validate_download_options() {
  if (( OFFLINE )) && [[ $MIRRORS == 1 || $MIRRORS == prefer ]]; then
    die '镜像选项不能与 --offline 同用'
  fi
}

choose_mirrors() {
  local answer=''
  if (( OFFLINE )); then
    MIRRORS=0
    return 0
  fi
  if [[ $MIRRORS == ask ]]; then
    MIRRORS=0
    if [[ -t 0 && $ASSUME_YES == 0 ]]; then
      log '镜像仅用于带官方 SHA256 的发行包，会看到来源 IP 和公开链接。版本索引和源码始终走官方渠道。'
      read -r -p '下载策略 [N 仅官方 / y 官方优先、失败用镜像 / p 镜像优先] 默认 N：' answer || die '输入中断'
      case ${answer,,} in
        p|prefer) MIRRORS=prefer ;;
        y|yes) MIRRORS=1 ;;
        n|no|'') MIRRORS=0 ;;
        *) die '未识别的下载策略，请输入 n、y 或 p' ;;
      esac
    fi
  fi
  case $MIRRORS in
    prefer) log '发行包镜像优先，依次尝试 ghfast.top → gh-proxy.com → GitHub → 官方 API' ;;
    1) log '发行包官方优先，依次尝试 GitHub → ghfast.top → gh-proxy.com → 官方 API' ;;
    0) log '仅使用官方 GitHub 渠道' ;;
  esac
}

prepare_artifacts() {
  python3 -I -X utf8 - "$STAGE" "$CHANNEL" "$OFFLINE" "$IPV4" "$1" "$MIRRORS" <<'RGRE_DOWNLOADS'
"""Download verified Xray bundles. Never execute downloaded code in this module."""
import hashlib,json,os,platform,re,shutil,subprocess,sys,tarfile,time,zipfile
from pathlib import Path

def require(ok, msg):
    if not ok: raise ValueError(msg)

def sha(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        for buf in iter(lambda:f.read(1024*1024),b''): h.update(buf)
    return h.hexdigest()

def log(*args): print(*args,file=sys.stderr,flush=True)

def transfer(urls,path,ipv4,verify,resume=False):
    part=path.with_suffix(path.suffix+'.part')
    require(not part.is_symlink(),'invalid partial file')
    unavailable=set()
    prior=None
    for i in range(6):
        url=urls[i%len(urls)]
        host=url.split('/')[2]
        if host in unavailable:
            continue
        if i and prior==host:
            time.sleep(min(2**i,12))
        prior=host
        cmd=['curl','-q','-fsSL','--proto','=https','--proto-redir','=https',
             '--connect-timeout','15','--max-time','600','--speed-limit','512','--speed-time','60']
        if ipv4: cmd+=['-4']
        if resume and part.exists() and part.stat().st_size: cmd+=['-C','-']
        if url.startswith('https://api.github.com/repos/') and '/releases/assets/' in url:
            cmd+=['-H','Accept: application/octet-stream']
        log('下载',path.name,i+1,'/6',host)
        rc=subprocess.run(cmd+['-o',str(part),url]).returncode
        if rc==6 and host in ('ghfast.top','gh-proxy.com'):
            unavailable.add(host)
            log('镜像 DNS 解析失败，本文件剩余尝试跳过',host)
        if rc==0:
            try:
                verify(part)
                part.replace(path)
                log('下载并校验通过',path.name,'请求来源',host)
                return
            except Exception as e:
                log('校验失败',e)
        if not resume or rc in (0,22,33,36): part.unlink(missing_ok=True)
    raise ValueError('下载失败 '+path.name+'，可再次运行以复用缓存')

def extract_systemd(archive_path,output):
    with tarfile.open(archive_path,'r:gz') as t:
        matches=[m for m in t if m.isfile() and m.name.count('/')==1
                 and m.name.partition('/')[0] not in ('','.','..')
                 and m.name.endswith('/install-release.sh')]
        require(len(matches)==1,'无法唯一定位根目录 install-release.sh')
        data=t.extractfile(matches[0]).read()
        require(b'systemctl' in data and b'No OpenRC init-system detected' not in data,'非 systemd 安装器')
        output.write_bytes(data)
        log('已选择 systemd 安装器',matches[0].name)

def archive(p,expected):
    with tarfile.open(p,'r:gz') as t:
        files=set()
        for m in t:
            require(not m.name.startswith('/') and '..' not in m.name.split('/') and
                    (m.isfile() or m.isdir()),'unsafe archive member')
            if m.isfile(): files.add(m.name.partition('/')[2])
        require(set(expected)<=files,'missing source files')

def corezip(p):
    with zipfile.ZipFile(p) as z:
        names = z.namelist()
        require(names.count('xray') == 1 and len(set(names)) == len(names), '内核 ZIP 缺失 xray 或有重名条目')
        require(all(not n.startswith('/') and '..' not in n.split('/') and '\\' not in n for n in names), 'bad path')
        require(0 < z.getinfo('xray').file_size <= 256 * 1024 * 1024, '内核大小异常')
        require(z.testzip() is None, '损坏的 Xray ZIP')
        return set(names)


class NoAsset(ValueError):
    pass


def choose(rows, name, beta):
    """True: prereleases only, False: stable only, None: either."""
    if isinstance(rows, dict):
        rows = [rows]
    for r in sorted(rows, key=lambda r: r.get('published_at') or '', reverse=True):
        pre = r.get('prerelease')
        if r.get('draft') or type(pre) is not bool or (beta is not None and pre is not beta):
            continue
        for a in r['assets']:
            if a['name'] == name:
                require(re.fullmatch(r'sha256:[a-f0-9]{64}', a.get('digest') or ''), '缺少官方 SHA256，拒绝回退旧版本')
                require(re.fullmatch(r'v?[0-9][A-Za-z0-9._-]*', r['tag_name']), '无效版本')
                require(type(a['id']) is int and a['id'] > 0, '资产编号无效')
                return r['tag_name'], a
    raise NoAsset('本页无匹配发行包')


def asset_urls(repo, tag, name, asset_id, mirrors):
    direct = f'https://github.com/{repo}/releases/download/{tag}/{name}'
    api = f'https://api.github.com/repos/{repo}/releases/assets/{asset_id}'
    first = 'https://ghfast.top/' + direct
    second = 'https://gh-proxy.com/' + direct
    if mirrors == 'prefer':
        return [first, second, direct, api, first, second]
    if mirrors in (True, '1'):
        return [direct, first, second, api, direct, api]
    require(mirrors in (False, '0'), '未知下载策略')
    return [direct, api]


def private_directory(d):
    return not d.is_symlink() and d.is_dir() and d.stat().st_uid == 0 and not d.stat().st_mode & 0o077


def cached(path):
    stamp = path.with_name(path.name + '.sha256')
    return (not path.is_symlink() and not stamp.is_symlink() and path.is_file() and
            stamp.is_file() and sha(path) == stamp.read_text().strip())


def publish(path, data):
    new = path.with_name(path.name + '.next')
    require(not new.is_symlink() and not path.is_symlink(), '缓存不允许符号链接')
    new.write_bytes(data)
    new.replace(path)


def find_release(repo, name, beta, stage, cache, ipv4, offline):
    # Keep v5.2-v5.4's strict prerelease index intact for offline use.
    index = repo.split('/')[1] + '.json'
    saved = cache / ('Xray-core-mixed.json' if beta is None else index)
    target = stage / index
    if offline:
        if beta is None and not saved.exists() and not saved.is_symlink() and not saved.with_suffix('.json.sha256').exists():
            log('使用旧版 beta 缓存，仅核对已下载的预发布版。联网预下载后可更新选择。')
            saved, beta = cache / index, True
        require(cached(saved), '离线索引缺失或校验失败 ' + str(saved))
        target = saved
    else:
        for page in range(1, 6):
            suffix = '/latest' if beta is False else '?per_page=20&page=' + str(page)
            transfer(['https://api.github.com/repos/' + repo + '/releases' + suffix],
                     target, ipv4, lambda p: json.loads(p.read_bytes()))
            rows = json.loads(target.read_bytes())
            try:
                choose(rows, name, beta)
            except NoAsset:
                if beta is not False and len(rows) == 20 and page < 5:
                    continue
                raise NoAsset('未找到本渠道和架构的发行包 ' + name)
            break
    rows = json.loads(target.read_bytes())
    tag, asset = choose(rows, name, beta)
    row = next(r for r in (rows if isinstance(rows, list) else [rows]) if r['tag_name'] == tag)
    log(repo, tag, '预发布版' if row['prerelease'] else '正式版', name)
    return target, saved, tag, asset


def main(stage, channel, offline, ipv4, kind, root=Path('/var/cache/rgre'), mirrors=False):
    stage = Path(stage)
    arch = {'x86_64':'64', 'aarch64':'arm64-v8a', 'arm64':'arm64-v8a'}[platform.machine()]
    selector = {'stable': False, 'beta': None, 'prerelease': True}[channel]
    cache = root / ('v52-' + ('stable' if channel == 'stable' else 'beta') + '-' + arch)
    for d in (cache.parent, cache):
        if not offline:
            d.mkdir(mode=0o700, exist_ok=True)
        require(private_directory(d), '缓存缺失或权限错误 ' + str(d))

    def fetch(name, urls, verify, digest='', resume=False):
        p = cache / name
        stamp = cache / (name + '.sha256')
        require(not p.is_symlink() and not stamp.is_symlink(), '缓存不允许符号链接')

        def valid(file):
            if digest:
                require(sha(file) == digest, 'SHA256 mismatch')
            verify(file)
        try:
            require(cached(p), 'cache miss')
            valid(p)
            log('复用', name)
        except Exception:
            require(not offline, '离线文件缺失或校验失败 ' + name)
            transfer(urls, p, ipv4, valid, resume)
            publish(stamp, (sha(p) + '\n').encode())
        return p

    def source(repo, branch, name, expected):
        p = fetch(name, ['https://codeload.github.com/' + repo + '/tar.gz/refs/heads/' + branch,
                         'https://github.com/' + repo + '/archive/refs/heads/' + branch + '.tar.gz'],
                  lambda p: archive(p, expected))
        shutil.copyfile(p, stage / name)

    if kind in ('full', 'external'):
        source('XTLS/Xray-install', 'main', 'xray-install.tar.gz', ['install-release.sh'])
        extract_systemd(stage / 'xray-install.tar.gz', stage / 'install-release.sh')
    if kind in ('full', 'acme'):
        source('acmesh-official/acme.sh', 'master', 'acme.tar.gz', ['acme.sh','dnsapi/dns_cf.sh'])
    if kind == 'acme':
        return
    require(kind in ('full', 'external'), '未知准备任务')

    def release(repo, name, beta=False, core=False):
        target, saved, tag, asset = find_release(repo, name, beta, stage, cache, ipv4, offline)
        digest = asset['digest'][7:]
        if core:
            version_path = stage / 'version'
            version_path.write_text(tag + '\n')
        urls = asset_urls(repo, tag, name, asset['id'], False if offline else mirrors)
        verify = corezip if core else lambda p: require(p.stat().st_size > 0, '空发行包')
        p = fetch(digest + '-' + name, urls, verify, digest, True)
        shutil.copyfile(p, stage / ('core.zip' if core else name))
        if not offline:
            publish(saved, target.read_bytes())
            publish(saved.with_name(saved.name + '.sha256'), (sha(target) + '\n').encode())

    release('XTLS/Xray-core', 'Xray-linux-' + arch + '.zip', selector, True)
    members = corezip(stage / 'core.zip')
    for geo, repo in [('geoip.dat','v2fly/geoip'), ('geosite.dat','v2fly/domain-list-community')]:
        if geo not in members:
            asset = 'dlc.dat' if geo == 'geosite.dat' else geo
            release(repo, asset)
            if asset != geo:
                (stage / asset).replace(stage / geo)
    log('缓存目录', cache)


if __name__ == '__main__':
    try:
        main(sys.argv[1], sys.argv[2], sys.argv[3] == '1', sys.argv[4] == '1', sys.argv[5], mirrors=sys.argv[6])
    except Exception as e:
        sys.exit('依赖准备失败：' + str(e))
RGRE_DOWNLOADS
}

fetch_xray_installer() {
  # prepare_artifacts extracts only the unique top-level systemd script.
  [[ -s "$STAGE/install-release.sh" ]] || die '未找到 Xray 官方安装器'
  bash -n "$STAGE/install-release.sh"
}

fetch_acme_source() {
  local archive="$STAGE/acme.tar.gz"
  mkdir -p "$STAGE/acme-src"
  tar --no-same-owner --no-same-permissions -xzf "$archive" --strip-components=1 -C "$STAGE/acme-src"
  [[ -s "$STAGE/acme-src/acme.sh" && -s "$STAGE/acme-src/dnsapi/dns_cf.sh" ]] || die 'acme.sh 源码或 dns_cf 插件缺失'
  sh -n "$STAGE/acme-src/acme.sh"
}

check_network() {
  STAGE=$(mktemp -d "${TMPDIR:-/tmp}/rgre-check.XXXXXX")
  prepare_artifacts full
  fetch_xray_installer
  fetch_acme_source
  if [[ $1 == --download-only ]]; then
    log 'GitHub 依赖准备完成，未安装'
    return
  fi
  log 'Nginx 签名密钥与 Debian 仓库'
  download 'https://nginx.org/keys/nginx_signing.key' "$STAGE/nginx.key"
  local suite=$VERSION_CODENAME
  [[ $suite == bookworm || $suite == trixie ]] || die '请使用 Debian 12 或 13 进行仓库预检'
  download "https://nginx.org/packages/mainline/debian/dists/$suite/Release" "$STAGE/Release"
  grep -q '^SHA256:' "$STAGE/Release" || die 'Nginx 仓库元数据校验失败'
  log 'ACME 目录和 Cloudflare API（不带凭据）'
  download 'https://acme-v02.api.letsencrypt.org/directory' "$STAGE/acme.json"
  grep -q 'newOrder' "$STAGE/acme.json" || die 'ACME 目录无效'
  download 'https://api.cloudflare.com/client/v4/ips' "$STAGE/cf.json"
  python3 -I -X utf8 -c 'import json,sys;sys.exit(0 if json.load(open(sys.argv[1])).get("success") is True else 1)' "$STAGE/cf.json"
  log '预检通过。未安装软件，未验证 DNS 令牌、签发、APT 依赖和服务启动。'
}

install_xray_if_needed() {
  local kind=full installer="$STAGE/install-release.sh" current expected
  local -a options=()
  if [[ -x $XRAY_BIN ]]; then
    log '复用已有 Xray，下载渠道仅用于首次安装'
    return
  fi
  if [[ $MODE == external || -x $ACME_HOME/acme.sh || ( -s $SSL_DIR/$DOMAIN.fullchain.cer && -s $SSL_DIR/$DOMAIN.key ) ]]; then kind=external; fi
  prepare_artifacts "$kind"
  options+=(--local "$STAGE/core.zip")
  if [[ -s $STAGE/geoip.dat ]]; then options+=(--geoip "$STAGE/geoip.dat"); fi
  if [[ -s $STAGE/geosite.dat ]]; then options+=(--geosite "$STAGE/geosite.dat"); fi
  fetch_xray_installer
  (umask 022; bash "$installer" install "${options[@]}")
  [[ -x "$XRAY_BIN" ]] || die 'Xray 安装失败'
  current=$("$XRAY_BIN" version | awk 'NR==1 {print $2}')
  log "已安装 Xray $current"
  expected=$(<"$STAGE/version")
  [[ ${current#v} == "${expected#v}" ]] || die "Xray 版本与目标 $expected 不一致"
}

read_secret_file() { [[ -s $1 ]] && tr -d '\r\n' <"$1" || true; }
write_secret() {
  printf '%s\n' "$2" >"$1"
  chmod 600 "$1"
}
load_or_create_secrets() {
  local target=$1 key_output id1 id2
  install -d -m 700 "$target"
  if (( ! DRY_RUN )) && [[ -s $SECRETS_DIR/rgre-role ]]; then
    local item
    for item in uuid reality_uuid private_key public_key short_id; do
      [[ -f $SECRETS_DIR/$item && ! -L $SECRETS_DIR/$item ]] || die "凭据不是普通文件"
      install -m 600 "$SECRETS_DIR/$item" "$target/$item"
    done
    return
  fi
  if [[ -x "$XRAY_BIN" ]]; then
    id1=$("$XRAY_BIN" uuid)
    id2=$("$XRAY_BIN" uuid)
    [[ -n $id1 && -n $id2 && $id1 != "$id2" ]] || die '无法生成独立 UUID'
    write_secret "$target/uuid" "$id1"
    write_secret "$target/reality_uuid" "$id2"
    key_output=$("$XRAY_BIN" x25519)
    write_secret "$target/private_key" "$(awk -F ': ' '/PrivateKey/ {print $2}' <<<"$key_output")"
    write_secret "$target/public_key" "$(awk -F ': ' '/(Password|PublicKey)/ {print $2}' <<<"$key_output" | tail -n1)"
  else
    ((DRY_RUN)) || die "实际部署缺少 Xray"
    # 仅供 --dry-run 结构测试，不可用于实际部署。
    write_secret "$target/uuid" '00000000-0000-4000-8000-000000000002'
    write_secret "$target/reality_uuid" '00000000-0000-4000-8000-000000000001'
    write_secret "$target/private_key" 'DRY_RUN_PRIVATE_KEY'
    write_secret "$target/public_key" 'DRY_RUN_PUBLIC_KEY'
  fi
  write_secret "$target/short_id" "$(openssl rand -hex 8)"
  [[ -n $(read_secret_file "$target/private_key") && -n $(read_secret_file "$target/public_key") ]] || die '无法解析 X25519 密钥'
}

render_xray() {
  local out=$1 secrets=$2 target xver short_id field
  short_id=$(read_secret_file "$secrets/short_id")
  if [[ "$MODE" == own ]]; then target="/dev/shm/uds${REALITY_PORT}.sock"; xver=1; else target="${DOMAIN}:443"; xver=0; fi
  mkdir -p "$out"
  MSYS2_ARG_CONV_EXCL="$XHTTP_PATH;$target" jq -e --arg domain "$DOMAIN" --arg path "$XHTTP_PATH" --rawfile uuid "$secrets/uuid" --rawfile reality_uuid "$secrets/reality_uuid" \
    --rawfile keyfile "$secrets/private_key" --arg short_id "$short_id" --arg target "$target" \
    --argjson port "$PUBLIC_PORT" --argjson xver "$xver" '
      (.routing.rules[] | select(.inboundTag? | index("tunnel-in")) | select(.domain? != null) | .domain) = ["domain:" + $domain] |
      (.inbounds[] | select(.tag == "tunnel-in") | .port) = $port |
      (.inbounds[] | select(.tag == "reality-in") | .settings.clients[0].id) = ($reality_uuid|rtrimstr("\n")) |
      (.inbounds[] | select(.tag == "reality-in") | .streamSettings.realitySettings) |=
        (.target=$target | .xver=$xver | .serverNames=[$domain] | .privateKey=($keyfile|rtrimstr("\n")) | .shortIds=[$short_id]) |
      (.inbounds[] | select(.tag == "xhttp-in") | .settings.clients[0].id) = ($uuid|rtrimstr("\n")) |
      (.inbounds[] | select(.tag == "xhttp-in") | .streamSettings.xhttpSettings.path) = $path
    ' "$TEMPLATE_DIR/config_server.json" >"$STAGE/combined.json"
  if [[ -n $ROLE || $LOCAL_TCP == 1 ]]; then
    local bridge=""
    if [[ $ROLE == A ]]; then bridge=$(< /proc/sys/kernel/random/uuid); fi
    if [[ $ROLE != B ]]; then printf 'null' >"$STAGE/pair.tmp"; fi
    printf '%s' "$bridge" >"$STAGE/bridge.tmp"
    jq -e --arg name "$PEER_NAME" --arg role "${ROLE:-single}" --rawfile bridge "$STAGE/bridge.tmp" --argjson port "$BACKEND_PORT" --slurpfile pairing "$STAGE/pair.tmp" -f "$TEMPLATE_DIR/dual.jq" "$STAGE/combined.json" >"$STAGE/role.json"
    rm -f "$STAGE/bridge.tmp"

    mv "$STAGE/role.json" "$STAGE/combined.json"
  fi
  for field in log routing inbounds outbounds policy; do jq -e --arg f "$field" '{($f): .[$f]}' "$STAGE/combined.json" >"$out/$field.json"; done
}

replace_literal() { local file=$1 token=$2 value=$3 data; data=$(<"$file"); data=${data//"$token"/"$value"}; printf '%s' "$data" >"$file"; }
render_nginx() {
  local out=$1
  cp "$TEMPLATE_DIR/server.conf" "$out"
  if [[ ! -e /proc/net/if_inet6 ]]; then sed -i '/listen \[::\]/d' "$out"; fi
  if [[ -n $ROLE || $LOCAL_TCP == 1 ]]; then
    replace_literal "$out" 'unix:/dev/shm/uds2023.sock' "127.0.0.1:$BACKEND_PORT"
  fi
  replace_literal "$out" '__DOMAIN__' "$DOMAIN"
  if [[ $ROLE != B && ${XHTTP_HOST,,} != "${DOMAIN,,}" && ${XHTTP_HOST,,} != "www.${DOMAIN,,}" && ${XHTTP_HOST,,} != "cdn.${DOMAIN,,}" ]]; then
    local names="server_name $DOMAIN www.$DOMAIN cdn.$DOMAIN;"
    replace_literal "$out" "$names" "server_name $DOMAIN www.$DOMAIN cdn.$DOMAIN $XHTTP_HOST;"
  fi
  replace_literal "$out" '__PUBLIC_PORT__' "$PUBLIC_PORT"
  replace_literal "$out" '__REALITY_PORT__' "$REALITY_PORT"
  replace_literal "$out" '__XHTTP_PATH__' "$XHTTP_PATH"
  replace_literal "$out" '__SSL_DIR__' "$SSL_DIR"
  replace_literal "$out" '__WEB_ROOT__' "$WEB_ROOT"
  ! grep -q '__[A-Z_]*__' "$out" || die 'Nginx 模板仍有未替换占位符'
}

render_share() {
  manager render "$STAGE" "$MODE" "$ROLE" "$ADDRESS" "$XHTTP_HOST" "$BACKEND" "$PEER_NAME" "$REMARKS" "$DRY_RUN" >"$STAGE/share"
}

backup_path() { local src=$1 name=$2; if [[ -e "$src" ]]; then cp -a "$src" "$BACKUP_DIR/$name"; fi; }
prepare_backup() {
  BACKUP_DIR="$BACKUP_ROOT/$(date -u +%Y%m%dT%H%M%SZ)"
  [[ ! -e "$BACKUP_DIR" ]] || die "备份目录已存在"
  install -d -m 700 "$BACKUP_DIR"
  backup_path "$XRAY_CONFIG_DIR" xray-confs
  backup_path "$SECRETS_DIR" secrets
  backup_path "$DROPIN_DIR/zz-rgre-multi-conf.conf" xray-dropin.conf
  if [[ "$MODE" == own ]]; then backup_path "$NGINX_CONF" nginx-reality.conf; fi
}
rollback() {
  ((COMMITTED == 1)) || return 0
  warn "验证或启动失败，正在从 $BACKUP_DIR 回滚"
  local f
  for f in log routing inbounds outbounds policy; do rm -f -- "$XRAY_CONFIG_DIR/$f.json" "$XRAY_CONFIG_DIR/.$f.next"; done
  for f in uuid reality_uuid private_key public_key short_id rgre-role uplink.json; do rm -f -- "$SECRETS_DIR/$f"; done
  [[ -d "$BACKUP_DIR/xray-confs" ]] && cp -a "$BACKUP_DIR/xray-confs/." "$XRAY_CONFIG_DIR/"
  [[ -d "$BACKUP_DIR/secrets" ]] && cp -a "$BACKUP_DIR/secrets/." "$SECRETS_DIR/"
  if [[ -f "$BACKUP_DIR/xray-dropin.conf" ]]; then cp -a "$BACKUP_DIR/xray-dropin.conf" "$DROPIN_DIR/zz-rgre-multi-conf.conf"; else rm -f -- "$DROPIN_DIR/zz-rgre-multi-conf.conf"; fi
  if [[ "$MODE" == own ]]; then
    if [[ -f "$BACKUP_DIR/nginx-reality.conf" ]]; then cp -a "$BACKUP_DIR/nginx-reality.conf" "$NGINX_CONF"; else rm -f -- "$NGINX_CONF"; fi
  fi
  systemctl daemon-reload || warn '回滚后刷新 systemd 失败'
  restore_service xray "$XRAY_WAS_ACTIVE"
  if [[ $MODE == own ]]; then restore_service nginx "$NGINX_WAS_ACTIVE"; fi
}
restore_service() {
  local action=stop
  if (( $2 )); then action=restart; fi
  systemctl "$action" "$1" || warn "回滚后请核对 $1 服务和备份目录 $BACKUP_DIR"
}

install_nginx() {
  if command -v nginx >/dev/null; then
    nginx -V 2>&1 | grep -q -- '--with-http_v3_module' || die '现有 Nginx 未启用 HTTP/3 模块；请先升级为支持 QUIC 的构建'
    return
  fi
  apt_refresh
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gnupg debian-archive-keyring
  local key_tmp="$STAGE/nginx_signing.key" keyring=/usr/share/keyrings/nginx-archive-keyring.gpg fingerprint
  download 'https://nginx.org/keys/nginx_signing.key' "$key_tmp"
  fingerprint=$(gpg --show-keys --with-colons "$key_tmp" | awk -F: '$1=="pub" {want=1} $1=="fpr" && want {print $10; want=0}')
  [[ -n $fingerprint ]] || die '缺少 Nginx 密钥指纹'
  local fp
  while IFS= read -r fp; do
    case "$fp" in
      8540A6F18833A80E9C1653A42FD21310B49F6B46|573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62|9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3) ;;
      *) die "Nginx 签名密钥指纹不匹配 $fp" ;;
    esac
  done <<<"$fingerprint"
  gpg --dearmor --yes --output "$keyring" "$key_tmp"
  chmod 644 "$keyring"
  printf 'deb [signed-by=%s] https://nginx.org/packages/mainline/debian %s nginx\n' "$keyring" "$VERSION_CODENAME" >/etc/apt/sources.list.d/nginx.list
  printf 'Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900\n' >/etc/apt/preferences.d/99nginx
  chmod 644 /etc/apt/sources.list.d/nginx.list /etc/apt/preferences.d/99nginx
  apt_refresh
  DEBIAN_FRONTEND=noninteractive apt-get install -y nginx
  nginx -V 2>&1 | grep -q -- '--with-http_v3_module' || die '安装的 Nginx 未启用 HTTP/3 模块'
}
verify_certificate() {
  local chain="$SSL_DIR/$DOMAIN.fullchain.cer" key="$SSL_DIR/$DOMAIN.key"
  openssl x509 -in "$chain" -noout -checkend 0 >/dev/null || die '证书过期或无法读取，请先续期'
  openssl verify -purpose sslserver -verify_hostname "$DOMAIN" -untrusted "$chain" "$chain" >/dev/null || die '域名或证书链校验失败，请先核对本机时间、CA 和 fullchain'
  openssl x509 -in "$chain" -pubkey -noout >"$STAGE/cert.pub"
  openssl pkey -in "$key" -passin pass: -pubout >"$STAGE/key.pub"
  cmp -s "$STAGE/cert.pub" "$STAGE/key.pub" || die '证书与私钥不匹配'
}

issue_certificate() {
  install -d -m 700 "$SSL_DIR"
  if [[ -s "$SSL_DIR/$DOMAIN.fullchain.cer" && -s "$SSL_DIR/$DOMAIN.key" ]]; then
    verify_certificate
    log '复用已核对的证书'
    return
  fi
  prompt ACME_EMAIL "ACME 邮箱"
  prompt CF_ACCOUNT_ID "Cloudflare Account ID"
  prompt_secret CF_TOKEN "Cloudflare DNS API Token"
  [[ -n "$ACME_EMAIL" && -n "$CF_ACCOUNT_ID" && -n "$CF_TOKEN" ]] || die '申请证书需要 ACME 邮箱和 Cloudflare 凭据'
  if [[ ! -x "$ACME_HOME/acme.sh" ]]; then
    if [[ ! -s $STAGE/acme.tar.gz ]]; then prepare_artifacts acme; fi
    fetch_acme_source
    (cd "$STAGE/acme-src" && sh ./acme.sh --install --home "$ACME_HOME" --accountemail "$ACME_EMAIL")
    [[ -x "$ACME_HOME/acme.sh" ]] || die 'acme.sh 安装失败'
  fi
  chmod 700 "$ACME_HOME"; export CF_Account_ID="$CF_ACCOUNT_ID" CF_Token="$CF_TOKEN"
  "$ACME_HOME/acme.sh" --set-default-ca --server letsencrypt
  local rc=0
  "$ACME_HOME/acme.sh" --issue --dns dns_cf -d "$DOMAIN" -d "*.$DOMAIN" --keylength ec-384 || rc=$?
  case $rc in
    0) ;;
    2) log 'acme.sh 跳过签发，将尝试安装并校验已有证书' ;;
    *) die "证书申请失败（$rc）" ;;
  esac
  "$ACME_HOME/acme.sh" --install-cert -d "$DOMAIN" --ecc --cert-file "$SSL_DIR/$DOMAIN.cer" --key-file "$SSL_DIR/$DOMAIN.key" --fullchain-file "$SSL_DIR/$DOMAIN.fullchain.cer" --reloadcmd 'if systemctl is-active --quiet nginx; then nginx -t && systemctl reload nginx; fi'
  chmod 600 "$SSL_DIR/$DOMAIN.key"; unset CF_Account_ID CF_Token CF_TOKEN
  verify_certificate
}

commit_and_validate() {
  systemctl daemon-reload
  service_identity
  prepare_backup
  if systemctl is-active --quiet xray; then XRAY_WAS_ACTIVE=1; fi
  if [[ $MODE == own ]] && systemctl is-active --quiet nginx; then NGINX_WAS_ACTIVE=1; fi
  COMMITTED=1
  trap '' HUP
  trap 'exit 130' INT TERM
  install -d -o root -g "$svc_group" -m 750 "$XRAY_ROOT" "$XRAY_CONFIG_DIR"
  install -d -m 755 "$DROPIN_DIR"
  local f
  for f in log routing inbounds outbounds policy; do
    install -o root -g "$svc_group" -m 640 "$STAGE/confs/$f.json" "$XRAY_CONFIG_DIR/.$f.next"
    mv -f "$XRAY_CONFIG_DIR/.$f.next" "$XRAY_CONFIG_DIR/$f.json"
  done
  if [[ $ROLE == A ]]; then
    jq -cn --arg backend "$BACKEND" --arg address "$ADDRESS" --arg host "$XHTTP_HOST" '{backend:$backend,address:$address,host:$host}' >"$STAGE/secrets/uplink.json"
  fi
  write_secret "$STAGE/secrets/rgre-role" "${ROLE:-$MODE}"
  install -d -m 700 "$SECRETS_DIR"; cp -a "$STAGE/secrets/." "$SECRETS_DIR/"
  cat >"$DROPIN_DIR/zz-rgre-multi-conf.conf" <<EOF
[Service]
ExecStart=
ExecStart=$XRAY_BIN run -confdir $XRAY_CONFIG_DIR
EOF
  if [[ "$MODE" == own ]]; then
    install -d -m 755 "$(dirname "$NGINX_CONF")"
    if [[ ! -d $WEB_ROOT ]]; then install -d -m 755 "$WEB_ROOT"; fi
    install -m 644 "$STAGE/reality.conf" "$NGINX_CONF"
  fi
  runuser -u "$svc_user" -g "$svc_group" -- "$XRAY_BIN" run -test -confdir "$XRAY_CONFIG_DIR"
  if [[ "$MODE" == own ]]; then nginx -t; fi
  systemctl daemon-reload
  systemctl enable xray >/dev/null
  systemctl restart xray
  if [[ $MODE == own ]]; then
    systemctl enable nginx >/dev/null
    if systemctl is-active --quiet nginx; then systemctl reload nginx; else systemctl start nginx; fi
  fi
  sleep 1
  manager running
  if [[ "$MODE" == own ]]; then systemctl is-active --quiet nginx; fi
  COMMITTED=0
  trap - INT TERM HUP
}

service_identity() {
  svc_user=$(systemctl show xray.service -p User --value)
  svc_group=$(systemctl show xray.service -p Group --value)
  svc_user=${svc_user:-root}
  svc_group=${svc_group:-$(id -gn "$svc_user")}
  case "$svc_user:$svc_group" in
    xray:xray|root:root) ;;
    *) die "请核对 Xray 服务身份 $svc_user:$svc_group" ;;
  esac
}

check_config() {
  require_root_debian
  dependencies peer readonly
  lock_config
  service_identity
  runuser -u "$svc_user" -g "$svc_group" -- "$XRAY_BIN" run -test -confdir "$XRAY_CONFIG_DIR"
  manager audit
  if [[ -s $SECRETS_DIR/rgre-role && $(<"$SECRETS_DIR/rgre-role") != external && ! -s $NGINX_CONF ]]; then
    die "缺少 Nginx 站点配置 $NGINX_CONF"
  fi
  if [[ -f $NGINX_CONF ]]; then
    nginx -t
    systemctl is-active --quiet nginx || die 'Nginx 未运行'
  fi
  log '本机配置和服务状态检查通过'
}

prepare_download() {
  local task=$1 arg
  shift
  for arg in "$@"; do
    case $arg in
      --ipv4|--beta|--stable|--prerelease-only|--offline|--use-mirrors|--prefer-mirrors|--no-mirrors) ;;
      *) die "$task 不支持参数 $arg" ;;
    esac
  done
  parse_args "$@"
  validate_download_options
  require_root_debian
  dependencies network readonly
  lock_config
  choose_mirrors
  check_network "$task"
}

configure_swap() (
  local mem current target gap free_mb answer file=/rgre.swap
  read -r mem current < <(awk '/^MemTotal:/{m=$2} /^SwapTotal:/{s=$2} END{if(m>0)printf "%d\t%d\n",m,s}' /proc/meminfo)
  target=$(( (2*mem+1023)/1024 ))
  gap=$((target-(current+1023)/1024))
  log "物理内存 $((mem/1024)) MiB，已有 Swap $((current/1024)) MiB，建议总 Swap ${target} MiB"
  (( gap > 0 )) || return 0
  if (( DRY_RUN )); then log "预览：补足目标需增加 $gap MiB"; return 0; fi
  if (( ! SWAP_AUTO )); then
    [[ -t 0 ]] && (( ! ASSUME_YES )) || return 0
    read -r -p "是否新增 $gap MiB Swap 并设置开机启用？[y/N] " answer
    [[ $answer =~ ^[Yy]$ ]] || return 0
  fi
  command -v swapon >/dev/null && command -v mkswap >/dev/null || die "请先安装 util-linux"
  [[ ! -e $file && ! -L $file ]] || die "$file 已存在，请核对现有配置"
  if awk -v f="$file" '$1==f{found=1} END{exit !found}' /etc/fstab; then die "$file 已在 fstab 中登记"; fi
  free_mb=$(df -Pm / | awk 'END{print $4}')
  (( free_mb >= gap+512 )) || die '磁盘空间不足（预留 512 MiB）'
  (set -o noclobber; : > "$file") || die '无法创建专用 Swap 文件'
  trap 'rm -f -- "$file"' EXIT
  chmod 600 "$file"
  dd if=/dev/zero of="$file" bs=1M count="$gap" conv=notrunc status=none
  mkswap "$file" >/dev/null
  swapon "$file"
  trap - EXIT
  printf '\n%s none swap sw 0 0\n' "$file" >> /etc/fstab || die "Swap 已启用，写入 fstab 失败"
)

install_site() {
  python3 -I -X utf8 - "$1" "$NGINX_CONF" "$BACKUP_ROOT" <<'RGRE_WEBSITE'
PAGE='<!DOCTYPE html>\n<html lang="zh-CN">\n<head>\n    <meta charset="UTF-8">\n    <meta name="viewport" content="width=device-width, initial-scale=1.0">\n    <meta http-equiv="X-UA-Compatible" content="ie=edge">\n    <title>云盘登录</title>\n    <style>\n        body, h1, label, input, button {\n            margin: 0;\n            padding: 0;\n            font-family: Arial, sans-serif;\n        }\n        body {\n            background-color: #f4f4f9;\n            display: flex;\n            justify-content: center;\n            align-items: center;\n            height: 100vh;\n        }\n        .login-container {\n            background-color: #fff;\n            padding: 30px;\n            border-radius: 10px;\n            box-shadow: 0 4px 8px rgba(0, 0, 0, 0.1);\n            width: 100%;\n            max-width: 400px;\n            text-align: center;\n        }\n        h1 {\n            font-size: 24px;\n            margin-bottom: 20px;\n        }\n        .input-group {\n            margin-bottom: 15px;\n            text-align: left;\n        }\n        .input-group label {\n            display: block;\n            font-size: 14px;\n            margin-bottom: 5px;\n        }\n        input {\n            width: 100%;\n            padding: 10px;\n            font-size: 14px;\n            border: 1px solid #ccc;\n            border-radius: 5px;\n            box-sizing: border-box;\n        }\n        input:focus {\n            border-color: #007bff;\n            outline: none;\n        }\n        button {\n            width: 100%;\n            padding: 12px;\n            background-color: #007bff;\n            color: white;\n            font-size: 16px;\n            border: none;\n            border-radius: 5px;\n            cursor: default;\n        }\n        input:disabled, button:disabled { opacity: 1; }\n        input:disabled { background: white; }\n        button:hover {\n            background-color: #0056b3;\n        }\n        @media (max-width: 600px) {\n            .login-container {\n                width: 90%;\n                padding: 20px;\n            }\n        }\n    </style>\n</head>\n<body>\n    <div class="login-container">\n        <h1>云盘登录</h1>\n        <form autocomplete="off" aria-label="静态展示，登录未开放">\n            <div class="input-group">\n                <label for="username">用户名</label>\n                <input disabled type="text" id="username" name="username" pattern="[A-Za-z0-9]{3,}" placeholder="请输入用户名" required>\n            </div>\n            <div class="input-group">\n                <label for="password">密码</label>\n                <input disabled type="password" id="password" name="password" pattern=".{6,}" placeholder="请输入密码" required>\n            </div>\n            <button type="button" disabled>登录</button>\n        </form>\n        <p style="font-size: 12px; color: #888; margin-top: 20px;">© 2024 云盘</p>\n    </div>\n</body>\n</html>'
"""Publish a static page by changing only the website root in the managed vhost."""
import hashlib,os,re,shutil,subprocess,sys,tempfile
from pathlib import Path

def change(text,domain,root):
    if not re.fullmatch(r'[a-z0-9][a-z0-9.-]*[.][a-z]{2,63}',domain) or '..' in domain: raise ValueError('域名无效')
    names=re.findall(r'(?m)^\s*server_name\s+([^;]+);',text)
    if len(names)!=1 or not {domain,'www.'+domain}.issubset(names[0].split()): raise ValueError('站点域名不匹配')
    roots=list(re.finditer(r'(?m)^[ \t]*root[ \t]+([^;\s]+)[ \t]*;',text))
    if len(roots)!=1: raise ValueError('需要唯一的站点 root 指令')
    m=roots[0]
    if not (m[1]=='/usr/share/nginx/html' or re.fullmatch('/usr/share/nginx/rgre-'+re.escape(domain)+'-[0-9a-f]{16}',m[1])):
        raise ValueError('检测到自定义网站目录，未修改')
    return text[:m.start(1)]+str(root)+text[m.end(1):]

def write(path,data,mode):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        tmp=Path(f.name)
        f.write(data);f.flush();os.fchmod(f.fileno(),mode);os.fsync(f.fileno())
    try: os.replace(tmp,path)
    finally: tmp.unlink(missing_ok=True)

def run(*cmd):subprocess.run(cmd,check=True)

def publish(domain,conf,base,backups,html):
    if conf.is_symlink() or not conf.is_file() or conf.stat().st_uid!=0:raise ValueError('请先确认 Nginx 配置')
    original=conf.read_bytes()
    root=base/('rgre-'+domain+'-'+hashlib.sha256(html).hexdigest()[:16])
    modified=change(original.decode(),domain,root).encode()
    run('nginx','-t')
    run('systemctl','is-active','--quiet','nginx')
    if not root.exists():
        root.mkdir(mode=0o700)
        write(root/'index.html',html,0o644)
        root.chmod(0o755)
    elif root.is_symlink() or (root/'index.html').is_symlink() or (root/'index.html').read_bytes()!=html:
        raise ValueError('目标目录已有其他内容，停止覆盖')
    if original==modified:
        print('首页已安装',root);return
    backups.mkdir(mode=0o700,parents=True,exist_ok=True)
    backup=Path(tempfile.mkdtemp(prefix='site-',dir=backups))/conf.name
    shutil.copy2(conf,backup)
    print('原配置备份',backup,flush=True)
    mode=conf.stat().st_mode&0o777
    if conf.read_bytes()!=original:raise ValueError('配置已发生变化，请重新检查')
    try:
        write(conf,modified,mode)
        run('nginx','-t')
        run('systemctl','reload','nginx')
    except BaseException:
        write(conf,original,mode)
        run('nginx','-t')
        run('systemctl','reload','nginx')
        raise
    print('已更新静态首页',root)
if __name__=='__main__':
    html=PAGE.encode()
    publish(sys.argv[1],Path(sys.argv[2]),Path('/usr/share/nginx'),Path(sys.argv[3]),html)
RGRE_WEBSITE
}

main() {
  parse_args "$@"
  [[ $WEB_ROOT =~ ^/[A-Za-z0-9_./-]+$ && $WEB_ROOT != *"/../"* ]] || die "无效的静态网站目录"
  validate_download_options
  choose_mode
  [[ -z $SITE || $MODE != external ]] || die "external 模式不部署网站"
  if ((DRY_RUN)); then
    dependencies preview readonly
  else
    require_root_debian
    platform_check || die '系统不符合要求'
    local deps=full
    if [[ $MODE == external ]]; then deps=external; fi
    dependencies "$deps" install
    lock_config
  fi
  STAGE=$(mktemp -d "${TMPDIR:-/tmp}/rgre.XXXXXX")
  mkdir -p "$STAGE/confs" "$STAGE/secrets"
  collect_input
  validate_input
  prepare_templates
  if (( ! DRY_RUN )); then
    [[ $XRAY_ROOT =~ ^/[A-Za-z0-9_./-]+$ && $XRAY_ROOT != / && $XRAY_ROOT != *..* ]] || die "拒绝不安全的目录"
    check_existing
    if [[ $MODE == own && -f $NGINX_CONF ]]; then preserve_web_root; fi
    ports_check || die '检测到端口冲突，未停止任何服务'
    if ((ASSUME_YES == 0)); then
      local confirm
      read -r -p '即将准备部署所需的软件，继续？[y/N] ' confirm
      [[ $confirm =~ ^[Yy]$ ]] || die '已取消'
    fi
  fi
  configure_swap
  if (( ! DRY_RUN )); then
    if [[ ! -x $XRAY_BIN ]]; then choose_mirrors; fi
    install_xray_if_needed
  fi
  if [[ -x $XRAY_BIN ]]; then manager probe; fi
  load_or_create_secrets "$STAGE/secrets"
  render_xray "$STAGE/confs" "$STAGE/secrets"
  if [[ "$MODE" == own ]]; then render_nginx "$STAGE/reality.conf"; fi
  if [[ -x $XRAY_BIN ]]; then
    "$XRAY_BIN" run -test -confdir "$STAGE/confs" >&2
  else
    log '未安装 Xray，预览仅验证生成结果'
  fi
  render_share
  if (( DRY_RUN )); then
    cat "$STAGE/share"
    if [[ -n $SITE ]]; then log "将为 $DOMAIN 发布静态云盘首页"; fi
    log '预览完成，临时凭据不可用于部署'
    return 0
  fi
  if [[ $MODE == own ]]; then
    install_nginx
    issue_certificate
    renewal_status
  fi
  if ((ASSUME_YES == 0)); then
    local answer
    read -r -p '将备份并应用配置，继续？[y/N] ' answer
    [[ $answer =~ ^[Yy]$ ]] || die '已取消'
  fi
  commit_and_validate
  if [[ -n $SITE ]]; then install_site "$DOMAIN" || warn "服务已部署，首页安装失败，请检查后执行 --install-site $DOMAIN"; fi
  printf '部署完成。备份：%s\n' "$BACKUP_DIR"
  cat "$STAGE/share"
}

preserve_web_root() {
  local current
  current=$(awk '$1=="root" { sub(/;.*/,"",$2); print $2 }' "$NGINX_CONF")
  [[ $current =~ ^/[A-Za-z0-9_./-]+$ && -d $current && ! -L $current ]] || die '无法识别已有站点目录，未覆盖 Nginx'
  [[ $current == "$WEB_ROOT" ]] && return 0
  if [[ $current == "/usr/share/nginx/rgre-$DOMAIN-"* && ${current##*-} =~ ^[a-f0-9]{16}$ && -z ${RGRE_WEB_ROOT:-} ]]; then
    WEB_ROOT=$current
    log "保留原站点目录 $WEB_ROOT"
  else
    die '检测到自定义站点目录，请核对后显式设置相同的 RGRE_WEB_ROOT'
  fi
}

check_existing() {
  local file
  for file in "$XRAY_ROOT" "$XRAY_CONFIG_DIR" "$SECRETS_DIR" "$SSL_DIR" "$DROPIN_DIR" "$NGINX_CONF" "$DROPIN_DIR/zz-rgre-multi-conf.conf"; do
    [[ ! -L $file ]] || die "拒绝向符号链接写入 $file"
  done
  [[ ! -e $SECRETS_DIR/uplink.json ]] || die "已登记 A，请使用 peer 子命令"
  if [[ -d $SECRETS_DIR ]]; then
    for file in "$SECRETS_DIR"/*; do [[ ! -L $file ]] || die "凭据目录包含符号链接"; done
  fi
  if [[ -d $XRAY_CONFIG_DIR && -n $(find "$XRAY_CONFIG_DIR" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    [[ $ROLE != A ]] || die "A 已有配置，请改用 peer 子命令。不会重建 A。"
    [[ -s "$SECRETS_DIR/rgre-role" ]] || die "发现旧版或手工部署的配置，未覆盖。请使用新主机测试。"
    [[ $(<"$SECRETS_DIR/rgre-role") == "${ROLE:-$MODE}" ]] || die "已有配置角色不同，停止覆盖"
    local item
    for item in uuid reality_uuid private_key public_key short_id; do
      [[ -s $SECRETS_DIR/$item && -f $SECRETS_DIR/$item ]] || die "凭据不完整，停止覆盖"
    done
    manager check-files "$XRAY_CONFIG_DIR"
  elif [[ -d $SECRETS_DIR && -n $(find "$SECRETS_DIR" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    die '存在凭据但配置目录为空，请先核对备份'
  fi
}

prepare_templates() {
  TEMPLATE_DIR="$STAGE/templates"
  mkdir -p "$TEMPLATE_DIR"
  cat >"$TEMPLATE_DIR/config_server.json" <<'RGRE_TEMPLATE'
{
  "log": {
    "loglevel": "warning"
  },
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "inboundTag": [
          "tunnel-in"
        ],
        "domain": [
          "example.com"
        ],
        "outboundTag": "direct"
      },
      {
        "inboundTag": [
          "tunnel-in"
        ],
        "outboundTag": "block"
      },
      {
        "port": "80",
        "network": "udp",
        "outboundTag": "block"
      },
      {
        "ip": [
          "geoip:private"
        ],
        "outboundTag": "block"
      }
    ]
  },
  "inbounds": [
    {
      "tag": "tunnel-in",
      "listen": "0.0.0.0",
      "port": 80,
      "protocol": "tunnel",
      "settings": {
        "address": "127.0.0.1",
        "port": 2013,
        "network": "tcp"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "tls"
        ],
        "routeOnly": true
      }
    },
    {
      "listen": "127.0.0.1",
      "port": 2013,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "00000000-0000-4000-8000-000000000001",
            "flow": "",
            "email": "443@gmail.com"
          }
        ],
        "decryption": "none",
        "fallbacks": [
          {
            "dest": "/dev/shm/uds2023.sock"
          }
        ]
      },
      "streamSettings": {
        "network": "raw",
        "security": "reality",
        "realitySettings": {
          "target": "/dev/shm/uds8443.sock",
          "xver": 1,
          "serverNames": [
            "h3a.example.com"
          ],
          "privateKey": "REPLACE_ME",
          "shortIds": [
            "0000000000000000"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      },
      "tag": "reality-in"
    },
    {
      "listen": "/dev/shm/uds2023.sock,0666",
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "00000000-0000-4000-8000-000000000002",
            "email": "2023@gmail.com"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": {
          "path": ""
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      },
      "tag": "xhttp-in"
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "freedom",
      "tag": "block",
      "settings": {
        "firewall": [
          {"action": "block"}
        ]
      }
    }
  ],
  "policy": {
    "levels": {
      "0": {
        "handshake": 2,
        "connIdle": 120
      }
    }
  }
}
RGRE_TEMPLATE
  cat >"$TEMPLATE_DIR/server.conf" <<'RGRE_TEMPLATE'
    server {
        listen 80;
        listen [::]:80;
        return 301 https://$host:__PUBLIC_PORT__$request_uri;
    }

    server {
        listen unix:/dev/shm/uds__REALITY_PORT__.sock ssl proxy_protocol default_server;
        http2 on;
        set_real_ip_from unix:;
        real_ip_header proxy_protocol;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_reject_handshake on;
    }

    server {
        listen __PUBLIC_PORT__ quic reuseport;
        listen [::]:__PUBLIC_PORT__ quic reuseport;
        listen unix:/dev/shm/uds__REALITY_PORT__.sock ssl proxy_protocol;
        http2 on;
        set_real_ip_from unix:;
        real_ip_header proxy_protocol;
        server_name __DOMAIN__ www.__DOMAIN__ cdn.__DOMAIN__;

        ssl_certificate __SSL_DIR__/__DOMAIN__.fullchain.cer;
        ssl_certificate_key __SSL_DIR__/__DOMAIN__.key;

        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_ciphers HIGH:!PSK:!CBC:!DHE:!ADH:!kRSA:@STRENGTH;
        ssl_prefer_server_ciphers on;

        location __XHTTP_PATH__ {
            grpc_pass grpc://unix:/dev/shm/uds2023.sock;
            grpc_set_header Host $host;
            grpc_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        }

        location / {
            add_header Alt-Svc 'h3=":__PUBLIC_PORT__"; ma=86400';
            add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;
            root __WEB_ROOT__;
            index index.html index.htm;
        }
    }
RGRE_TEMPLATE
  cat >"$TEMPLATE_DIR/dual.jq" <<'RGRE_TEMPLATE'
$pairing[0] as $pair |
(.inbounds[] | select(.tag=="reality-in") | .settings.fallbacks[0].dest) = $port |
if $role=="single" then
  (.inbounds[] | select(.tag=="xhttp-in")) |= (.listen="127.0.0.1" | .port=$port)
elif $role=="A" then
  ("peer-"+$name+"@relay.invalid") as $email |
  {network:"tcp",ip:["127.0.0.1/32"],port:($port|tostring)} as $dest |
  (.inbounds[] | select(.tag=="xhttp-in")) |= (.listen="127.0.0.1" | .port=$port) |
  (.inbounds[] | select(.tag=="reality-in") | .settings.clients) +=
    [{id:$bridge,email:$email,flow:""}] |
  .routing.rules = ([$dest+{user:[$email],outboundTag:"bridge-local"},
                     {user:[$email],outboundTag:"block"}]+.routing.rules) |
  .outbounds += [{tag:"bridge-local",protocol:"freedom",settings:{
    redirect:("127.0.0.1:"+($port|tostring)),firewall:[$dest+{action:"allow"},{action:"block"}]}}]
elif $role=="B" and $pair.version==4 and $pair.backendPort==$port then
  .inbounds |= map(if .tag=="xhttp-in" then
    {tag:"bridge-in",listen:"127.0.0.1",port:$port,protocol:"tunnel",
     settings:{address:"127.0.0.1",port:$port,network:"tcp"}} else . end) |
  .routing.rules = ([{inboundTag:["bridge-in"],outboundTag:"bridge-to-a"}]+
    .routing.rules+[{network:"tcp,udp",outboundTag:"direct"}]) |
  .outbounds += [{tag:"bridge-to-a",protocol:"vless",
    settings:{address:$pair.backend,port:$pair.port,id:$pair.bridge,encryption:"none"},
    streamSettings:{network:"raw",security:"reality",realitySettings:{
      serverName:$pair.domain,password:$pair.publicKey,shortId:$pair.sid,fingerprint:"chrome"}}}]
else error("invalid role or pair") end
RGRE_TEMPLATE
}

manager() {
  python3 -I -X utf8 /dev/fd/3 "$@" 3<<'RGRE_MANAGER'
"""Shared, offline Freedom policy checks. Unknown JSON fields may be silently ignored."""
import json
import subprocess


def supports_rule(binary, key="firewall"):
    def test(action):
        payload = {"outbounds": [{"protocol": "freedom", "settings": {key: [{"action": action}]}}]}
        return subprocess.run([str(binary), "run", "-test", "-config", "stdin:"],
                              input=json.dumps(payload).encode(), stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=15)
    if test("block").returncode:
        raise ValueError("无法验证内核的 " + key + " 阻断规则，已停止")
    invalid = test("rgre-invalid-action")
    if invalid.returncode == 0:
        return False
    if b"rgre-invalid-action" not in invalid.stdout.lower():
        raise ValueError("无法确认内核是否解析 " + key + "，已停止")
    return True


def require_rules(outbounds, binary):
    for key in ("firewall", "finalRules"):
        used = any(o.get("protocol") == "freedom" and key in (o.get("settings") or {}) for o in outbounds)
        if used and not supports_rule(binary, key):
            raise ValueError("该内核忽略 " + key + " 规则，拒绝使用，以免阻断策略失效")


def block_outbound():
    return dict(tag="block", protocol="freedom", settings={"firewall": [{"action":"block"}]})


def legacy_block(out):
    return (out.get("protocol") == "blackhole" and out.get("tag") == "block"
            and set(out) <= {"tag","protocol","settings"}
            and out.get("settings", {}) in ({}, {"response":{"type":"none"}}))


def local_settings(port, modern=True):
    rule = dict(action="allow", network="tcp", ip=["127.0.0.1/32"], port=str(port))
    settings = {"redirect": "127.0.0.1:" + str(port)}
    if modern:
        settings["firewall"] = [rule, {"action":"block"}]
    else:
        settings["finalRules"] = [rule]
    return settings

"""Manage the live bridge ACL. No separate database of UUIDs."""
import argparse, base64, ipaddress, json, os, re, signal, stat, subprocess
import sys, tempfile, time, uuid
from pathlib import Path


OLD = "bridge-b@relay.invalid"
EMPTY = "disabled@relay.invalid"
NAME = r"[a-z][a-z0-9_-]{0,30}"
ROOT = Path(os.environ.get("RGRE_XRAY_ROOT", "/usr/local/etc/xray"))
CONF = ROOT/"confs"
PROFILE = ROOT/"secrets"/"uplink.json"
XRAY = os.environ.get("RGRE_XRAY_BIN", "/usr/local/bin/xray")
BACKUPS = Path(os.environ.get("RGRE_BACKUP_ROOT", "/var/backups/rgre"))

def require(ok, msg):
    if not ok:
        raise ValueError(msg)

def dump(data):
    return (json.dumps(data, indent=2)+"\n").encode()

def unique(seq):
    a = list(seq)
    require(len(a)==1, "配置结构不唯一，停止修改")
    return a[0]

def endpoint(x, dns=False):
    if not isinstance(x, str) or not x.isascii():
        return False
    try:
        ipaddress.IPv4Address(x)
        return not dns
    except ValueError:
        return len(x)<=253 and re.fullmatch(r"(?i)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}",x)

def public(key):
    require(re.fullmatch(r"[A-Za-z0-9_-]{43}",key),"X25519 私钥格式错误")
    raw=base64.urlsafe_b64decode(key+"=")
    require(len(raw)==32,"X25519 私钥格式错误")
    der=bytes.fromhex("302e020100300506032b656e04220420")+raw
    result=subprocess.check_output(["openssl","pkey","-inform","DER","-pubout","-outform","DER"],input=der)
    require(result.startswith(bytes.fromhex("302a300506032b656e032100")) and len(result)==44,"公钥派生失败")
    return base64.urlsafe_b64encode(result[-32:]).decode().rstrip("=")

def label(email):
    if email==OLD:
        return "legacy"
    m=re.fullmatch(r"peer-("+NAME+r")@relay\.invalid",email)
    return m[1] if m else None

class Uplink:
    def __init__(self, data):
        self.data=data
        ins=data["inbounds"]
        self.entry=unique(i for i in ins if i.get("tag")=="tunnel-in")
        self.xr=unique(i for i in ins if i.get("streamSettings",{}).get("network")=="xhttp")
        raw=unique(i for i in ins if i.get("streamSettings",{}).get("security")=="reality")
        self.real=raw["streamSettings"]["realitySettings"]
        self.clients=raw["settings"]["clients"]
        self.rules=data["routing"]["rules"]
        self.port=self.xr["port"]
        require(self.xr["listen"]=="127.0.0.1" and raw["settings"]["fallbacks"][0]["dest"]==self.port,"后端并非回环配置")
        ids=[c['id'] for c in self.clients]
        require(len(set(ids))==len(ids),"存在重复 UUID")
        tagged=[c for c in self.clients if label(c.get('email',''))]
        self.users={label(c['email']):c for c in tagged}
        require(len(self.users)==len(tagged) and all(c.get('email')!=EMPTY for c in self.clients),"桥接账号冲突")
        names=[c['email'] for c in tagged] or [EMPTY]
        match=dict(network='tcp',ip=['127.0.0.1/32'],port=str(self.port))
        require(self.rules[:2]==[dict(match,user=names,outboundTag='bridge-local'),dict(user=names,outboundTag='block')],"专用路由与授权名单不符，拒绝自动覆盖")

    def verify_live_acl(self):
        # Only inspect the actual server ACL before granting access.
        data=self.data
        out=unique(o for o in data['outbounds'] if o.get('tag')=='bridge-local')
        require(set(out)=={"tag","protocol","settings"} and out['protocol']=='freedom' and out['settings'] in (local_settings(self.port),local_settings(self.port,False)),
                "缺少回环精确放行规则")
        block=unique(o for o in data['outbounds'] if o.get('tag')=='block')
        require(legacy_block(block) or block==block_outbound(),'block 出站未按预期阻断，请核对')

    def add(self, name):
        require(re.fullmatch(NAME,name),"名称请使用字母开头的 1–31 位字母、数字、下划线或短横线")
        require(name not in self.users and name!='legacy',"名称保留或节点已存在，请用 peer list 和 peer export 核对")
        client=dict(id=str(uuid.uuid4()),email='peer-'+name+'@relay.invalid',flow='')
        self.clients.append(client)
        self.users[name]=client
        for rule in self.rules[:2]:
            rule['user']=[c['email'] for c in self.users.values()]

    def pair(self,name,profile,preview=False):
        require(name in self.users,"未找到节点")
        domain=unique(self.real["serverNames"])
        require(endpoint(domain,True) and endpoint(profile["address"]) and endpoint(profile["backend"]) and endpoint(profile["host"],True),"上行地址或 Host 无效")
        return dict(version=4,preview=int(preview),peer=name,bridge=self.users[name]['id'],
                    publicKey=("DRY_RUN_PUBLIC_KEY" if preview and self.real['privateKey']=="DRY_RUN_PRIVATE_KEY"
                               else public(self.real['privateKey'])),sid=unique(self.real["shortIds"]),
                    domain=domain,port=self.entry["port"],backendPort=self.port,
                    uuid=unique(self.xr["settings"]["clients"])["id"],
                    path=self.xr["streamSettings"]["xhttpSettings"]["path"],**profile)

def atomic(path, payload):
    path.parent.mkdir(exist_ok=True,parents=True,mode=0o700)
    require(not path.is_symlink(),"拒绝写入符号链接")
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        tmp=Path(f.name)
        try:
            f.write(payload)
            f.flush()
            if path.exists() and hasattr(os,'fchown'):
                st=path.stat()
                os.fchown(f.fileno(),st.st_uid,st.st_gid)
                os.fchmod(f.fileno(),st.st_mode & 0o777)
            os.fsync(f.fileno())
        except BaseException:
            tmp.unlink(missing_ok=True)
            raise
    try:
        os.replace(tmp,path)
    finally:
        tmp.unlink(missing_ok=True)

def run(*cmd):
    subprocess.run(cmd,check=True,stdout=sys.stderr)

def check(path):
    run(XRAY,"run","-test","-confdir",str(path))

def restart():
    run("systemctl","restart","xray")
    time.sleep(1)
    run("systemctl","is-active","--quiet","xray")

def commit(files,activate=restart):
    BACKUPS.mkdir(parents=True,exist_ok=True,mode=0o700)
    folder=Path(tempfile.mkdtemp(dir=BACKUPS,prefix=time.strftime('peer-%Y%m%d-%H%M%S-')))
    old={p:p.read_bytes() if p.exists() else None for p in files}
    for p,v in old.items():
        if v is not None:
            (folder/p.name).write_bytes(v)
    print("变更文件备份",folder,file=sys.stderr)
    try:
        for p,v in files.items():
            atomic(p,v)
        activate()
    except BaseException:
        print("应用失败，正在恢复原配置",file=sys.stderr)
        for p,v in old.items():
            if v is None:
                p.unlink(missing_ok=True)
            else:
                atomic(p,v)
        activate()
        raise

def running_xray():
    # Verify the actual process and systemd configuration before changing access.
    raw=subprocess.check_output(['systemctl','show','xray.service','--no-pager',
        '-p','ActiveState','-p','MainPID','-p','ExecStart','-p','User','-p','Group'],text=True)
    info=dict(line.split('=',1) for line in raw.splitlines() if '=' in line)
    require(info.get('ActiveState')=='active','Xray 未运行，请检查 journalctl -u xray -n 30 --no-pager')
    pid=int(info['MainPID'])
    require(pid>1 and os.path.samefile(XRAY,f'/proc/{pid}/exe'),'当前进程与磁盘内核不一致')
    argv=re.findall(r'argv\[\]=([^;]+);',info['ExecStart'])
    pattern=re.escape(XRAY)+r'\s+run\s+--?confdir(?:=|\s+)'+re.escape(str(CONF))+'/?'
    require(len(argv)==1 and re.fullmatch(pattern,argv[0].strip()),'Xray 服务启动路径不匹配')
    actual=Path(f"/proc/{pid}/cmdline").read_bytes().rstrip(b"\0").replace(b"\0",b" ").decode()
    require(re.fullmatch(pattern,actual),"正在运行的 Xray 未加载指定配置目录")
    user=info['User'] or 'root'
    group=info['Group'] or subprocess.check_output(['id','-gn',user],text=True).strip()
    require((user,group) in {('xray','xray'),('root','root')},'请核对 Xray 运行身份')
    return pid,user,group


def audit():
    data,_=load_config(CONF)
    require_rules(data["outbounds"], XRAY)
    if any(o.get("tag")=="bridge-local" for o in data["outbounds"]):
        Uplink(data).verify_live_acl()
    running_xray()


def apply_changes(args, paths, files, snapshot):
    active=running_xray()
    with tempfile.TemporaryDirectory() as tmp:
        stage=Path(tmp)
        for path in paths:
            (stage/path.name).write_bytes(files.get(path,snapshot[path]))
        check(stage)
    print(args.name, "预检通过", file=sys.stderr)
    if args.dry_run:
        return
    if not args.yes:
        print("将重启 A 的 Xray，现有连接会重连。继续 [y/N] ",end="",file=sys.stderr,flush=True)
        require(input().lower()=="y","已取消")
    _,current=load_config(CONF)
    require(active==running_xray() and snapshot=={p:p.read_bytes() for p in [*current,PROFILE]},
            "服务或配置已变化，请重新预检")
    if hasattr(signal,"SIGHUP"):
        signal.signal(signal.SIGHUP,signal.SIG_IGN)

    def activate():
        _,user,group=active
        run("runuser","-u",user,"-g",group,"--",XRAY,"run","-test","-confdir",str(CONF))
        restart()
        require(running_xray()[1:]==active[1:],"服务身份发生变化")
    commit(files,activate)


def bridge_user(data,pair):
    incoming=unique(i for i in data['inbounds'] if i.get('tag')=='bridge-in')
    require(incoming['listen']=='127.0.0.1' and incoming['port']==pair['backendPort']==incoming['settings']['port'],"后端端口不同")
    out=unique(o for o in data['outbounds'] if o.get('tag')=='bridge-to-a')
    require(out['protocol']=='vless' and out['streamSettings']['security']=='reality',"非预期协议")
    dest=out['settings']
    r=out['streamSettings']['realitySettings']
    require((dest['address'],dest['port'],r['serverName'],r.get('password',r.get('publicKey')),r['shortId'])==
            (pair['backend'],pair['port'],pair['domain'],pair['publicKey'],pair['sid']),"A 的目标或密钥与 B 的桥接配置不一致，请核对配对文件")
    return dest


def load_config(folder, snapshot=None):
    require(folder.is_dir() and not folder.is_symlink(),'配置目录不存在或是符号链接')
    paths=list(folder.iterdir())
    extras=[p.name for p in paths if not p.is_file() or p.is_symlink() or p.name not in {'routing.json','outbounds.json','inbounds.json','policy.json','log.json'}]
    require(not extras,'配置目录有额外条目，请核对 '+repr(extras))
    require(len(paths)==5,"需要完整的五个配置文件")
    data={}
    for p in paths:
        raw=p.read_bytes()
        if snapshot is not None:
            snapshot[p]=raw
        part=json.loads(raw)
        require(list(part)==[p.stem],"仅支持每个文件一个同名配置段")
        data.update(part)
    return data,paths


def read_pair(path):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        st = os.fstat(f.fileno())
        require(stat.S_ISREG(st.st_mode) and st.st_uid == 0 and
                stat.S_IMODE(st.st_mode) in (0o400, 0o600) and 0 < st.st_size <= 65536,
                "配对文件须由 root 持有，权限为 400 或 600，最大 64 KiB")
        return json.loads(f.read(65537))


def main():
    ap=argparse.ArgumentParser(prog="rgre.sh peer",allow_abbrev=False)
    commands=ap.add_subparsers(dest="op",required=True)
    commands.add_parser("list")
    commands.add_parser("export").add_argument("name",type=str.lower)
    add=commands.add_parser("add",allow_abbrev=False)
    add.add_argument("name",type=str.lower)
    flags=add.add_mutually_exclusive_group()
    flags.add_argument("--dry-run",action="store_true")
    flags.add_argument("-y","--yes",action="store_true")
    args=ap.parse_args()
    snapshot={}
    data,paths=load_config(CONF,snapshot)
    up=Uplink(data)
    if args.op=="list":
        print("当前授权数",len(up.users))
        for name,user in up.users.items():
            print(name,user["email"])
        return
    require(PROFILE.is_file() and not PROFILE.is_symlink(),"未找到 A 的有效登记文件 uplink.json")
    profile=PROFILE.read_bytes()
    if args.op=="add":
        up.verify_live_acl()
        require_rules(data["outbounds"],XRAY)
        up.add(args.name)
    pair=up.pair(args.name,json.loads(profile),getattr(args,"dry_run",False))
    if args.op=="add":
        files={CONF/(k+".json"):dump({k:data[k]}) for k in ("inbounds","routing")}
        snapshot[PROFILE]=profile
        apply_changes(args,paths,files,snapshot)
    print(json.dumps(pair,separators=(",",":")))

"""Create client links from the rendered configuration or an existing B installation."""
import argparse
import ipaddress
import json
import re
import socket
import sys
from pathlib import Path
from urllib.parse import quote, urlencode




def compact(data):
    return json.dumps(data, separators=(",", ":"))


def port(value):
    require(type(value) is int and 0 < value <= 65535, "无效的端口")
    return value


def checked_pair(pair, preview):
    require(isinstance(pair, dict), "配对文件应为单个 JSON 对象")
    require(type(pair["version"]) is int and pair["version"] == 4 and
            type(pair["preview"]) is int and pair["preview"] == int(preview),
            "请区分正式配对与预览配对，均需 version 4")
    for key in ("uuid", "bridge"):
        require(re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", pair[key]),
                "配对 UUID 格式错误")
    require(pair["uuid"].lower() != pair["bridge"].lower(), "桥接和客户端不能共用 UUID")
    require(re.fullmatch(r"[0-9a-fA-F]{16}", pair["sid"]) and
            (re.fullmatch(r"[a-zA-Z0-9_-]{43}", pair["publicKey"]) or
             (preview and pair["publicKey"] == "DRY_RUN_PUBLIC_KEY")), "配对密钥或 Short ID 无效")
    port(pair["port"])
    port(pair["backendPort"])
    pair = dict(pair)
    pair.setdefault("host", "cdn." + pair["domain"])
    for key in ("domain", "host", "backend", "address"):
        require(endpoint(pair[key], key in ("domain", "host")), "无效的配对字段 " + key)
    path = pair["path"]
    require(re.fullmatch(r"/[A-Za-z0-9._~/\-]+", path) and
            not {".", "..", ""}.intersection(path.rstrip("/").split("/")[1:]) and path.strip("/"),
            "配对路径不规范")
    return pair


def download_address(domain, override, expected=None, *, notify=True):
    address = domain if override is None else override
    require(endpoint(address), "下行地址请使用域名或 IPv4，不含协议、端口和路径")
    if expected is not None:
        require(endpoint(address, True), "--expect-ip 仅用于核对域名")
        ip = str(ipaddress.IPv4Address(expected))
        # Both managed public TCP listeners bind to 0.0.0.0. Do not ignore AAAA.
        try:
            answers = {row[4][0] for row in socket.getaddrinfo(
                address, None, family=socket.AF_UNSPEC, type=socket.SOCK_STREAM)}
        except socket.gaierror as e:
            raise OSError(f"{address} 本机解析失败，请检查 DNS 或改用明确的直连 IP") from e
        require(answers == {ip}, f"{address} 本机解析为 {sorted(answers)}，预期只有 {ip}。请核对 A、AAAA 和代理状态")
        print(f"本机解析符合预期 {address} → {ip}，请在客户端网络复核", file=sys.stderr)
    elif notify and endpoint(address, True):
        print("下行域名须直连 B。本次未查 DNS，可用 --expect-ip 核对。", file=sys.stderr)
    return address


def tag(data, name):
    return unique(i for i in data["inbounds"] if i.get("tag") == name)


def make_client(data, address, remarks, *, pair=None, mode="own", host=None,
                preview=False, expected=None, notify=True):
    entry = tag(data, "tunnel-in")
    inbound = tag(data, "reality-in")
    real = inbound["streamSettings"]["realitySettings"]
    domain = unique(real["serverNames"])
    require(endpoint(domain, True), "REALITY serverName 无效")
    down_port = port(entry["port"])
    sid = unique(real["shortIds"])
    require(re.fullmatch(r"[0-9a-fA-F]{16}", sid), "下行 Short ID 无效")
    if pair is not None:
        pair = checked_pair(pair, preview)
        user = bridge_user(data, pair)
        require(user["id"] == pair["bridge"], "该配对文件与 B 当前桥接身份不一致")
        require(inbound["settings"]["fallbacks"][0]["dest"] == pair["backendPort"],
                "B 回落端口与配对不一致")
        address = download_address(domain, address, expected, notify=notify)
        up, up_port, sni = pair["address"], pair["port"], pair["domain"]
        client_id, path, host = pair["uuid"], pair["path"], pair["host"]
    else:
        up, up_port, sni = address, down_port, domain
        xhttp = tag(data, "xhttp-in")
        client_id = unique(xhttp["settings"]["clients"])["id"]
        path = xhttp["streamSettings"]["xhttpSettings"]["path"]
    key = real["privateKey"]
    pub = "DRY_RUN_PUBLIC_KEY" if preview and key == "DRY_RUN_PRIVATE_KEY" else public(key)
    extra = {"downloadSettings": {
        "address": address, "port": down_port, "network": "xhttp", "security": "reality",
        "realitySettings": dict(serverName=domain, publicKey=pub, shortId=sid,
                                spiderX="", fingerprint="chrome"),
        "xhttpSettings": dict(path=path, host=host, mode="stream-up")}}
    security = "tls" if mode == "own" else "reality"
    args = dict(encryption="none", security=security, sni=sni, fp="firefox",
                type="xhttp", host=host, path=path, mode="packet-up", extra=compact(extra))
    if security == "tls":
        args["alpn"] = "h3,h2"
    else:
        args.update(pbk=pub, sid=sid)
    query = urlencode(args, quote_via=quote)
    return extra, f"vless://{client_id}@{up}:{up_port}?{query}#{quote(remarks, safe='')}"


def output(extra, link, fmt):
    if fmt == "all":
        print("B 下载配置：\n" + compact(extra))
    if fmt == "json":
        print(compact(extra))
    elif fmt == "link":
        print(link)
    else:
        print("分享链接：" + link)


def export_client():
    ap = argparse.ArgumentParser(prog="rgre.sh --export-client", allow_abbrev=False)
    ap.add_argument("--pair-file", type=Path, required=True)
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--download-address")
    group.add_argument("--address")
    ap.add_argument("--expect-ip")
    ap.add_argument("--remarks", default="rgre")
    ap.add_argument("--format", choices=["all", "json", "link"], default="all")
    a = ap.parse_args()
    role = ROOT / "secrets" / "rgre-role"
    require(not role.is_symlink() and role.read_text().strip() == "B", "仅适用于脚本已部署的 B")
    data, _ = load_config(CONF)
    pair = read_pair(a.pair_file)
    address = a.download_address if a.download_address is not None else a.address
    extra, link = make_client(data, address, a.remarks, pair=pair, expected=a.expect_ip)
    output(extra, link, a.format)


def render(stage, mode, role, address, host, backend, name, remarks, dry):
    stage = Path(stage)
    data, _ = load_config(stage / "confs")
    preview = dry == "1"
    if role == "A":
        up = Uplink(data)
        profile = dict(backend=backend, address=address, host=host)
        pair = up.pair(name, profile, preview)
        print("A 配对信息（复制 JSON 到 B）：")
        print(compact(checked_pair(pair, preview)))
        return
    pair = json.loads((stage / "pair.tmp").read_bytes()) if role == "B" else None
    extra, link = make_client(data, address, remarks, pair=pair, mode=mode, host=host, preview=preview, notify=False)
    output(extra, link, "all" if role == "B" else "single")


def unpack_pair(filename, dry):
    pair = checked_pair(json.loads(Path(filename).read_bytes()), dry == "1")
    for key in ("backend", "backendPort", "host", "path"):
        print(pair[key])

"""Private entry points called by the Bash wrapper."""
import json
import os
import signal
import subprocess
import sys

from pathlib import Path





def dispatch():
    command = sys.argv.pop(1)
    if command == "peer":
        main()
    elif command == "export":
        export_client()
    elif command == "probe":
        if not supports_rule(XRAY):
            raise ValueError("当前 Xray 不识别 firewall，已停止，请先安装支持该规则的内核")
    elif command == "running":
        running_xray()
    elif command == "audit":
        audit()
    elif command == "render":
        render(*sys.argv[1:])
    elif command == "unpack":
        unpack_pair(*sys.argv[1:])
    elif command == "dns":
        download_address(None, sys.argv[1], sys.argv[2])
    elif command == "check-files":
        load_config(Path(sys.argv[1]))
    elif command == "read-pair":
        print(compact(read_pair(sys.argv[1])))
    else:
        raise ValueError("未知内部命令")


if __name__ == "__main__":
    os.umask(0o077)

    def stop(*_):
        raise KeyboardInterrupt()

    signal.signal(signal.SIGTERM, stop)
    try:
        dispatch()
    except (KeyError, TypeError, IndexError, AttributeError, RecursionError):
        sys.exit("操作停止：配置或配对字段缺失、重复或类型错误")
    except (ValueError, OSError, subprocess.SubprocessError, EOFError, KeyboardInterrupt) as e:
        sys.exit("操作停止：" + str(e))
RGRE_MANAGER
}

lock_config() {
  [[ ! -L /run/lock/rgre.lock ]] || die "拒绝使用符号链接锁文件"
  exec 9>>/run/lock/rgre.lock
  flock -n 9 || die "已有 rgre 操作，请稍后重试"
}

case ${1:-} in
  --download-only|--check-network) prepare_download "$@" ;;
  --install-site)
    (( $# == 2 )) || die '用法 --install-site DOMAIN'
    require_root_debian
    dependencies site readonly
    lock_config
    install_site "$2"
    ;;
  --export-client)
    shift
    require_root_debian
    dependencies export readonly
    lock_config
    manager export "$@"
    ;;
  --tmux)
    shift
    (( $# )) || die '请指定需要执行的参数'
    [[ -z ${TMUX:-} ]] || die '已处于 tmux 内，请去掉 --tmux'
    command -v tmux >/dev/null || die '请先 apt-get install -y tmux'
    exec tmux new-session -s rgre bash -c 'bash "$@"; rc=$?; echo "退出码 $rc，按回车关闭会话"; read -r; exit "$rc"' rgre "$(realpath "$0")" "$@"
    ;;
  --install-deps)
    (( $# == 1 )) || die '--install-deps 不接受其他选项'
    require_root_debian
    dependencies full install
    log '基础依赖就绪'
    ;;
  --check-config)
    (( $# == 1 )) || die '--check-config 不接受其他选项'
    check_config
    ;;
  --check-env)
    shift
    MODE=own ROLE=B PUBLIC_PORT=443
    while (( $# )); do
      case "$1" in
        --port) need_arg "$@"; PUBLIC_PORT=$2 ;;
        --backend-port) need_arg "$@"; BACKEND_PORT=$2 ;;
        *) die "不支持的检查参数 $1" ;;
      esac
      shift 2
    done
    valid_port "$PUBLIC_PORT" && valid_port "$BACKEND_PORT" || die '无效端口'
    [[ $PUBLIC_PORT != "$BACKEND_PORT" && $PUBLIC_PORT != 2013 && $BACKEND_PORT != 2013 && $PUBLIC_PORT != 80 && $BACKEND_PORT != 80 ]] || die '端口冲突'
    check_env
    ;;
  peer)
    shift
    require_root_debian
    dependencies peer readonly
    lock_config
    manager peer "$@"
    ;;
  *) main "$@" ;;
esac
