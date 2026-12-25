#!/bin/sh
NODE_FILE="$1"
NODE_IDX="$2"
TPROXY_PORT="7895"

get_field() {
    local field="$1"
    grep -o "\"${field}\"[[:space:]]*:[[:space:]]*[^,}]*" "$NODE_FILE" | \
    sed -n "$((NODE_IDX + 1))p" | \
    sed 's/.*:[[:space:]]*"\(.*\)"/\1/;s/.*:[[:space:]]*\([0-9]*\)/\1/' | \
    tr -d '"'
}

NAME=$(get_field "name")
UUID=$(get_field "uuid")
HOST=$(get_field "host")
PORT=$(get_field "port")
TRANSPORT=$(get_field "transport")
SECURITY=$(get_field "security")
SNI=$(get_field "sni")
PATH_V=$(get_field "path")
WS_HOST=$(get_field "wsHost")
SERVICE=$(get_field "serviceName")
AUTHORITY=$(get_field "authority")
PROTOCOL=$(get_field "protocol")
PASSWORD=$(get_field "password")
UP=$(get_field "up")
DOWN=$(get_field "down")
[ -z "$PROTOCOL" ] && PROTOCOL="vless"

urldec() { echo "$1" | awk '{ s=$0; out=""; hex="0123456789ABCDEF"; while (match(s, /%[0-9A-Fa-f][0-9A-Fa-f]/)) { out = out substr(s,1,RSTART-1); h=toupper(substr(s,RSTART+1,2)); v=(index(hex,substr(h,1,1))-1)*16+(index(hex,substr(h,2,1))-1); out = out sprintf("%c", v); s=substr(s,RSTART+RLENGTH) } print out s }'; }

# Параметры ссылки (без секретов) лежат рядом: <провайдер>.raw, строка по номеру ноды
RAW_FILE="${NODE_FILE%.json}.raw"
RAW_QS=""
[ -f "$RAW_FILE" ] && RAW_QS=$(sed -n "$((NODE_IDX + 1))p" "$RAW_FILE" | sed 's|[^?]*?||;s|#.*||' | tr '&' '\n')
q() { echo "$RAW_QS" | grep "^$1=" | head -1 | cut -d= -f2-; }

XMODE=$(q mode); XEXTRA=$(q extra); XFM=$(q fm)
[ -n "$XEXTRA" ] && XEXTRA=$(urldec "$XEXTRA")
[ -n "$XFM" ] && XFM=$(urldec "$XFM")
[ -z "$XMODE" ] && XMODE="auto"
FP=$(q fp); [ -z "$FP" ] && FP="chrome"
ALPN_RAW=$(urldec "$(q alpn)")
FLOW=$(q flow)
PIN=$(q pinSHA256); case "$PIN" in *[!0-9a-fA-F]*) PIN="" ;; esac; [ "${#PIN}" -eq 64 ] || PIN=""
PINFRAG=""; [ -n "$PIN" ] && PINFRAG=", \"pinnedPeerCertSha256\": [\"$PIN\"]"
ENC=$(urldec "$(q encryption)"); [ -z "$ENC" ] && ENC="none"
PBK=$(q pbk); SID=$(q sid); SPX=$(urldec "$(q spx)"); PQV=$(urldec "$(q pqv)")
HDR=$(q headerType); KSEED=$(q seed)
INSEC=$(q allowInsecure); [ -z "$INSEC" ] && INSEC=$(q insecure)
case "$INSEC" in 1|true) INSEC=true ;; *) INSEC=false ;; esac
AID=$(q aid); [ -z "$AID" ] && AID=0
SCY=$(q scy); [ -z "$SCY" ] && SCY="auto"
KSEED_FRAG=""; [ -n "$KSEED" ] && KSEED_FRAG=", \"seed\": \"$KSEED\""

SS_METHOD=""; SS_PASS=""
if [ "$PROTOCOL" = "shadowsocks" ]; then
    SS_METHOD="${PASSWORD%%|*}"; SS_PASS="${PASSWORD#*|}"
    if [ -z "$SS_METHOD" ] || [ -z "$SS_PASS" ] || [ "$SS_METHOD" = "$PASSWORD" ]; then
        echo "ОШИБКА: shadowsocks без method/password" >&2; exit 1
    fi
fi
SK_USER="${PASSWORD%%|*}"; SK_PASS="${PASSWORD#*|}"

[ -z "$SNI" ]       && SNI="$HOST"
[ -z "$PATH_V" ]    && PATH_V="/"
[ -z "$WS_HOST" ]   && WS_HOST="$HOST"
[ -z "$SECURITY" ]  && SECURITY="none"
[ -z "$TRANSPORT" ] && TRANSPORT="tcp"

if [ -z "$HOST" ] || [ -z "$PORT" ]; then
    echo "ОШИБКА: пустые поля host/port" >&2
    exit 1
fi
if { [ "$PROTOCOL" = "vless" ] || [ "$PROTOCOL" = "vmess" ]; } && [ -z "$UUID" ]; then
    echo "ОШИБКА: пустой uuid для $PROTOCOL" >&2
    exit 1
fi
if { [ "$PROTOCOL" = "hysteria2" ] || [ "$PROTOCOL" = "trojan" ]; } && [ -z "$PASSWORD" ]; then
    echo "ОШИБКА: пустой password для $PROTOCOL" >&2
    exit 1
fi

ss_outbound() {
    printf '      "protocol": "shadowsocks",\n'
    printf '      "settings": {"address": "%s", "port": %s, "method": "%s", "password": "%s"},\n' "$HOST" "$PORT" "$SS_METHOD" "$SS_PASS"
    printf '      "streamSettings": {"network": "tcp"}\n'
}

socks_outbound() {
    printf '      "protocol": "socks",\n'
    if [ -n "$SK_USER" ]; then
        printf '      "settings": {"servers": [{"address": "%s", "port": %s, "users": [{"user": "%s", "pass": "%s"}]}]},\n' "$HOST" "$PORT" "$SK_USER" "$SK_PASS"
    else
        printf '      "settings": {"servers": [{"address": "%s", "port": %s}]},\n' "$HOST" "$PORT"
    fi
    printf '      "streamSettings": {"network": "tcp"}\n'
}

# $1 - alpn по умолчанию, $2 = force: не брать alpn из ссылки
alpn_frag() {
    a="$ALPN_RAW"; [ "$2" = "force" ] && a=""; [ -z "$a" ] && a="$1"
    [ -z "$a" ] && return 0
    printf ', "alpn": '
    echo "$a" | awk -F, '{printf "["; for(i=1;i<=NF;i++) printf "%s\"%s\"", (i>1?",":""), $i; printf "]"}'
}

# безопасность: tls / reality / none (без запятой в конце)
sec_block() {
    case "$SECURITY" in
        reality)
            printf '        "security": "reality",\n'
            printf '        "realitySettings": {"serverName": "%s", "fingerprint": "%s", "publicKey": "%s", "shortId": "%s", "spiderX": "%s"' "$SNI" "$FP" "$PBK" "$SID" "$SPX"
            [ -n "$PQV" ] && printf ', "mldsa65Verify": "%s"' "$PQV"
            printf '}\n'
            ;;
        tls)
            printf '        "security": "tls",\n'
            printf '        "tlsSettings": {"serverName": "%s", "allowInsecure": %s, "fingerprint": "%s"%s}\n' "$SNI" "$INSEC" "$FP" "$(alpn_frag "$1" "$2")"
            ;;
        *)
            printf '        "security": "none"\n'
            ;;
    esac
}

fm_line() { [ -n "$XFM" ] && printf '        "finalmask": %s,\n' "$XFM"; }
kcp_mask() {
    if [ -n "$XFM" ]; then
        printf '        "finalmask": %s,\n' "$XFM"; return 0
    fi
    case "$KSEED" in *[!A-Za-z0-9._-]*) KSEED="" ;; esac
    m=""
    case "$HDR" in
        srtp|utp|dtls|wireguard) m="{\"type\": \"header-$HDR\", \"settings\": {}}" ;;
        wechat-video|wechat) m="{\"type\": \"header-wechat\", \"settings\": {}}" ;;
    esac
    if [ -n "$KSEED" ]; then
        s="{\"type\": \"mkcp-aes128gcm\", \"settings\": {\"password\": \"$KSEED\"}}"
        if [ -n "$m" ]; then m="$m, $s"; else m="$s"; fi
    fi
    [ -n "$m" ] && printf '        "finalmask": {"udp": [%s]},\n' "$m"
}

build_stream() {
    printf '      "streamSettings": {\n'
    case "$TRANSPORT" in
        ws)
            printf '        "network": "ws",\n'; fm_line
            sec_block "http/1.1" force; printf '        ,\n'
            printf '        "wsSettings": {"path": "%s", "headers": {"Host": "%s"}}\n' "$PATH_V" "$WS_HOST"
            ;;
        xhttp)
            printf '        "network": "xhttp",\n'; fm_line
            sec_block "h2" force; printf '        ,\n'
            printf '        "xhttpSettings": {\n'
            printf '          "path": "%s",\n' "$PATH_V"
            printf '          "host": "%s",\n' "$WS_HOST"
            [ -n "$XEXTRA" ] && printf '          "extra": %s,\n' "$XEXTRA"
            printf '          "mode": "%s"\n' "$XMODE"
            printf '        }\n'
            ;;
        grpc)
            printf '        "network": "grpc",\n'; fm_line
            sec_block "h2" force; printf '        ,\n'
            printf '        "grpcSettings": {"serviceName": "%s", "authority": "%s"' "$SERVICE" "$AUTHORITY"
            [ "$XMODE" = "multi" ] && printf ', "multiMode": true'
            printf '}\n'
            ;;
        httpupgrade)
            printf '        "network": "httpupgrade",\n'; fm_line
            sec_block ""; printf '        ,\n'
            printf '        "httpupgradeSettings": {"path": "%s", "host": "%s"}\n' "$PATH_V" "$WS_HOST"
            ;;
        kcp|mkcp)
            printf '        "network": "mkcp",\n'; kcp_mask
            sec_block ""; printf '        ,\n'
            printf '        "kcpSettings": {"mtu": 1350, "tti": 20}\n'
            ;;
        *)
            printf '        "network": "tcp",\n'; fm_line
            sec_block ""
            if [ "$HDR" = "http" ]; then
                printf '        ,\n'
                printf '        "tcpSettings": {"header": {"type": "http", "request": {"path": ["%s"], "headers": {"Host": ["%s"]}}}}\n' "$PATH_V" "$WS_HOST"
            fi
            ;;
    esac
    printf '      }\n'
}

printf '{\n'
printf '  "log": {\n'
printf '    "loglevel": "warning",\n'
printf '    "access": "none",\n'
printf '    "error": "/var/log/tibro-xray-error.log"\n'
printf '  },\n'
printf '  "fakedns": {"ipPool": "198.18.0.0/15", "poolSize": 65535},\n'
printf '  "inbounds": [\n'
printf '    {\n'
printf '      "tag": "dns-in",\n'
printf '      "port": 5353,\n'
printf '      "listen": "127.0.0.1",\n'
printf '      "protocol": "dokodemo-door",\n'
printf '      "settings": {"address": "77.88.8.8", "port": 53, "network": "udp", "followRedirect": false}\n'
printf '    },\n'
printf '    {\n'
printf '      "tag": "tproxy-in",\n'
printf '      "port": %s,\n' "$TPROXY_PORT"
printf '      "protocol": "dokodemo-door",\n'
printf '      "settings": {"network": "tcp,udp", "followRedirect": true},\n'
printf '      "sniffing": {"enabled": true, "destOverride": ["fakedns", "http", "tls"], "metadataOnly": false},\n'
printf '      "streamSettings": {"sockopt": {"tproxy": "tproxy"}}\n'
printf '    }\n'
printf '  ],\n'
printf '  "outbounds": [\n'
printf '    {\n'
printf '      "tag": "proxy",\n'
case "$PROTOCOL" in
    shadowsocks) ss_outbound ;;
    socks) socks_outbound ;;
    hysteria2)
        printf '      "protocol": "hysteria",\n'
        printf '      "settings": {"version": 2, "address": "%s", "port": %s},\n' "$HOST" "$PORT"
        printf '      "streamSettings": {\n'
        printf '        "network": "hysteria",\n'
        printf '        "security": "tls",\n'
        printf '        "tlsSettings": {"serverName": "%s", "allowInsecure": %s, "alpn": ["h3"]%s},\n' "$SNI" "$INSEC" "$PINFRAG"
        printf '        "hysteriaSettings": {"version": 2, "auth": "%s", "up": "%s", "down": "%s", "udpIdleTimeout": 120}\n' "$PASSWORD" "${UP:-100mbps}" "${DOWN:-100mbps}"
        printf '      }\n'
        ;;
    vmess)
        printf '      "protocol": "vmess",\n'
        printf '      "settings": {"vnext": [{"address": "%s", "port": %s, "users": [{"id": "%s", "alterId": %s, "security": "%s"}]}]},\n' "$HOST" "$PORT" "$UUID" "$AID" "$SCY"
        build_stream
        ;;
    trojan)
        printf '      "protocol": "trojan",\n'
        printf '      "settings": {"servers": [{"address": "%s", "port": %s, "password": "%s"}]},\n' "$HOST" "$PORT" "$PASSWORD"
        build_stream
        ;;
    *)
        printf '      "protocol": "vless",\n'
        printf '      "settings": {"vnext": [{"address": "%s", "port": %s, "users": [{"id": "%s", "encryption": "%s", "flow": "%s"}]}]},\n' "$HOST" "$PORT" "$UUID" "$ENC" "$FLOW"
        build_stream
        ;;
esac
printf '    },\n'
printf '    {"tag": "direct", "protocol": "freedom"},\n'
printf '    {"tag": "block", "protocol": "blackhole"}\n'
printf '  ],\n'
printf '  "routing": {\n'
printf '    "domainStrategy": "IPIfNonMatch",\n'
printf '    "rules": [\n'
printf '      {"type": "field", "ip": ["198.18.0.0/15"], "outboundTag": "proxy"},\n'
printf '      {"type": "field", "ip": ["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","127.0.0.0/8","169.254.0.0/16","::1/128","fc00::/7","fe80::/10"], "outboundTag": "direct"},\n'
printf '      {"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}\n'
printf '    ]\n'
printf '  }\n'
printf '}\n'
