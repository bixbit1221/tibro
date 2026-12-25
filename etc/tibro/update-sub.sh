#!/bin/sh
# /etc/tibro/update-sub.sh

CONF="/etc/tibro/tibro.conf"
NODES_DIR="/etc/tibro/nodes"
LOG="/var/log/tibro.log"
TMP="/tmp/tibro_sub"

log() { echo "[$(date '+%H:%M:%S')] $1" >> "$LOG"; }

. "$CONF"

mkdir -p "$NODES_DIR"
mkdir -p "$TMP"

# --- base64 декодер на чистом awk (без python3) ---
b64decode() {
    echo "$1" | tr -d '\n\r' | \
    awk 'BEGIN{
        c="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        for(i=0;i<64;i++) v[substr(c,i+1,1)]=i
    }{
        n=split($0,a,"")
        for(i=1;i<=n;i++){
            if(a[i]=="=") break
            b=b*64+v[a[i]]
            bits+=6
            if(bits>=8){
                bits-=8
                printf "%c",int(b/2^bits)
                b=b%(2^bits)
            }
        }
    }'
}

# --- Скачать подписку ---
fetch_sub_orig() {
    local url="$1"
    local ip="$2"
    local out="$3"
    if [ -n "$ip" ]; then
        local host=$(echo "$url" | sed 's|https://||;s|/.*||')
        curl -s --connect-timeout 8 --max-time 20 \
            --resolve "${host}:443:${ip}" \
            -A "xray" "$url" -o "$out"
        if [ ! -s "$out" ]; then
            log "  IP $ip не ответил для $host, пробуем DNS..."
            curl -s --connect-timeout 10 --max-time 30 \
                -A "xray" "$url" -o "$out"
        fi
    else
        curl -s --connect-timeout 10 --max-time 30 \
            -A "xray" "$url" -o "$out"
    fi
}

# --- Общий декодер эмодзи-флагов в имени ноды ---
decode_name() {
    echo "$1" | \
    sed 's/%20/ /g;s/%2B/+/g;\
         s/%F0%9F%87%A9%F0%9F%87%AA/DE/g;\
         s/%F0%9F%87%B7%F0%9F%87%BA/RU/g;\
         s/%F0%9F%87%FA%F0%9F%87%B8/US/g;\
         s/%F0%9F%87%AB%F0%9F%87%AE/FI/g;\
         s/%F0%9F%87%B3%F0%9F%87%B1/NL/g;\
         s/%F0%9F%87%B0%F0%9F%87%BF/KZ/g;\
         s/%F0%9F%87%AA%F0%9F%87%B8/ES/g;\
         s/%F0%9F%87%B8%F0%9F%87%AA/SE/g;\
         s/%F0%9F%87%BA%F0%9F%87%BF/UZ/g;\
         s/%[0-9A-Fa-f][0-9A-Fa-f]//g'
}

is_known_protocol() {
    echo "$1" | grep -qE "^(vless|vmess|trojan|ss|hysteria2)://"
}

# --- Конвертация vless:// и hysteria2:// строк в единый JSON ---
parse_nodes_to_json() {
    local infile="$1" outfile="$2"
    local base="${outfile%.json}"
    parse_nodes_to_json_raw "$infile" "${base}.new.json"
    local n
    n=$(grep -c '"name"' "${base}.new.json" 2>/dev/null)
    if [ "${n:-0}" -gt 0 ]; then
        mv "${base}.new.json" "$outfile"
        mv "${base}.new.raw" "${base}.raw"
    else
        log "ВНИМАНИЕ: подписка вернула 0 нод - старый список $(basename "$outfile") сохранён"
        rm -f "${base}.new.json" "${base}.new.raw"
    fi
}
parse_nodes_to_json_raw() {
    local infile="$1"
    local outfile="$2"
    local first=1
    : > "${outfile%.json}.raw"

    echo '[' > "$outfile"

    while IFS= read -r line || [ -n "$line" ]; do
        line=$(echo "$line" | tr -d '\r\n ')
        [ -z "$line" ] && continue
        case "$line" in vless://*|hysteria2://*) echo "$line" | sed "s#^\([a-z0-9]*://\)[^@]*@#\1#" >> "${outfile%.json}.raw" ;; esac
        case "$line" in hy2://*)
            line="hysteria2://${line#hy2://}"
            echo "$line" | sed "s#^\([a-z0-9]*://\)[^@]*@#\1#" >> "${outfile%.json}.raw" ;;
        esac
        case "$line" in tuic://*|hysteria://*|anytls://*|ssr://*|wg://*|wireguard://*|mieru://*|naive*://*|juicity://*|brook://*)
            log "протокол ${line%%://*} не поддерживается ядром xray: строка пропущена"; continue ;;
        esac
        case "$line" in vmess://*)
            vm_j=$(b64u "${line#vmess://}")
            vm_id=$(json_str "$vm_j" id); vm_h=$(json_str "$vm_j" add); vm_p=$(json_str "$vm_j" port)
            vm_n=$(json_str "$vm_j" net); vm_t=$(json_str "$vm_j" tls); vm_s=$(json_str "$vm_j" sni)
            vm_hh=$(json_str "$vm_j" host); vm_pa=$(json_str "$vm_j" path); vm_ty=$(json_str "$vm_j" type)
            vm_aid=$(json_str "$vm_j" aid); vm_scy=$(json_str "$vm_j" scy)
            vm_al=$(json_str "$vm_j" alpn | sed 's/,/%2C/g'); vm_fp=$(json_str "$vm_j" fp)
            vm_nm=$(json_str "$vm_j" ps | tr -cd 'A-Za-z0-9 ._-')
            [ -z "$vm_n" ] && vm_n="tcp"
            case "$vm_n" in
                tcp|raw) vm_tr="tcp" ;;
                ws|grpc|kcp|httpupgrade|xhttp) vm_tr="$vm_n" ;;
                splithttp) vm_tr="xhttp" ;;
                *) log "vmess: транспорт $vm_n не поддерживается: строка пропущена"; continue ;;
            esac
            case "$vm_t" in tls) vm_sec="tls" ;; reality) vm_sec="reality" ;; *) vm_sec="none" ;; esac
            vm_svc=""; [ "$vm_tr" = "grpc" ] && vm_svc="$vm_pa"
            [ -z "$vm_s" ] && vm_s="$vm_h"
            [ -z "$vm_hh" ] && vm_hh="$vm_h"
            [ -z "$vm_pa" ] && vm_pa="/"
            [ -z "$vm_aid" ] && vm_aid=0
            [ -z "$vm_scy" ] && vm_scy="auto"
            case "$vm_p" in ''|*[!0-9]*) log "vmess: не удалось разобрать порт"; continue ;; esac
            if [ -z "$vm_id" ] || [ -z "$vm_h" ]; then log "vmess: не удалось разобрать ссылку"; continue; fi
            [ -z "$vm_nm" ] && vm_nm="VMess $vm_h"
            echo "vmess://${vm_h}:${vm_p}?aid=${vm_aid}&scy=${vm_scy}&headerType=${vm_ty}&alpn=${vm_al}&fp=${vm_fp}" >> "${outfile%.json}.raw"
            emit_node "$vm_nm" vmess "$vm_id" "" "$vm_h" "$vm_p" "$vm_tr" "$vm_sec" "$vm_s" "$vm_pa" "$vm_hh" "$vm_svc" "" "" ""
            continue ;;
        esac
        case "$line" in trojan://*)
            tj_pw=$(echo "$line" | sed 's|^trojan://||;s|@.*||;s/%3[Aa]/:/g;s/%2[Bb]/+/g;s/%2[Ff]/\//g;s/%3[Dd]/=/g;s/%40/@/g')
            tj_h=$(echo "$line" | sed 's|^trojan://[^@]*@||;s|:.*||')
            tj_o=$(echo "$line" | sed 's|^trojan://[^@]*@[^:]*:||;s|[?#/].*||')
            tj_q=$(echo "$line" | sed 's|[^?]*?||;s|#.*||')
            tj_nm=$(decode_name "$(echo "$line" | sed 's|.*#||')")
            tj_tr=$(echo "$tj_q" | grep -o 'type=[^&]*' | cut -d= -f2)
            tj_sec=$(echo "$tj_q" | grep -o 'security=[^&]*' | cut -d= -f2)
            tj_s=$(echo "$tj_q" | grep -o 'sni=[^&]*' | cut -d= -f2)
            tj_pa=$(echo "$tj_q" | grep -o 'path=[^&]*' | cut -d= -f2 | sed 's|%2F|/|g')
            tj_hh=$(echo "$tj_q" | grep -o 'host=[^&]*' | cut -d= -f2)
            tj_sv=$(echo "$tj_q" | grep -o 'serviceName=[^&]*' | cut -d= -f2)
            tj_au=$(echo "$tj_q" | grep -o 'authority=[^&]*' | cut -d= -f2)
            [ -z "$tj_tr" ] && tj_tr="tcp"; [ -z "$tj_sec" ] && tj_sec="tls"
            [ -z "$tj_s" ] && tj_s="$tj_h"; [ -z "$tj_pa" ] && tj_pa="/"; [ -z "$tj_hh" ] && tj_hh="$tj_h"
            case "$tj_pw" in ''|*'"'*|*'\'*|*,*|*'}'*|*'{'*|*:*) log "trojan-нода пропущена: пустой или недопустимый пароль"; continue ;; esac
            case "$tj_o" in ''|*[!0-9]*) log "trojan: не удалось разобрать порт"; continue ;; esac
            echo "$line" | sed "s#^\([a-z0-9]*://\)[^@]*@#\1#" >> "${outfile%.json}.raw"
            emit_node "$tj_nm" trojan "" "$tj_pw" "$tj_h" "$tj_o" "$tj_tr" "$tj_sec" "$tj_s" "$tj_pa" "$tj_hh" "$tj_sv" "$tj_au" "" ""
            continue ;;
        esac
        case "$line" in socks://*|socks5://*|socks5h://*)
            sk_b=$(echo "$line" | sed 's|^[a-z0-9]*://||;s|#.*||')
            sk_nm=$(decode_name "$(echo "$line" | sed -n 's|.*#||p')")
            case "$sk_b" in
                *@*) sk_ui="${sk_b%%@*}"; sk_hp="${sk_b#*@}" ;;
                *)   sk_ui=""; sk_hp="$sk_b" ;;
            esac
            case "$sk_ui" in ''|*:*) ;; *) sk_ui=$(b64u "$sk_ui") ;; esac
            sk_hp=$(echo "$sk_hp" | sed 's|[/?].*||')
            sk_h="${sk_hp%:*}"; sk_o="${sk_hp##*:}"
            sk_u="${sk_ui%%:*}"; sk_pw="${sk_ui#*:}"; [ "$sk_u" = "$sk_ui" ] && sk_pw=""
            case "$sk_u$sk_pw" in *'"'*|*'\'*|*,*|*'}'*|*'{'*|*:*|*'|'*) log "socks-нода пропущена: недопустимые символы"; continue ;; esac
            case "$sk_o" in ''|*[!0-9]*) log "socks: не удалось разобрать порт"; continue ;; esac
            [ -z "$sk_h" ] && { log "socks: пустой адрес"; continue; }
            [ -z "$sk_nm" ] && sk_nm="SOCKS $sk_h"
            echo "socks://-" >> "${outfile%.json}.raw"
            emit_node "$sk_nm" socks "" "${sk_u}|${sk_pw}" "$sk_h" "$sk_o" "tcp" "none" "$sk_h" "/" "$sk_h" "" "" "" ""
            continue ;;
        esac
        case "$line" in ss://*)
            echo "ss://-" >> "${outfile%.json}.raw"
            ss_b=$(echo "$line" | sed 's|^ss://||;s|#.*||')
            ss_nm=$(decode_name "$(echo "$line" | sed -n 's|.*#||p')")
            case "$ss_b" in
                *@*) ss_ui="${ss_b%%@*}"; ss_hp="${ss_b#*@}" ;;
                *)   ss_dec=$(b64u "$ss_b"); ss_ui="${ss_dec%%@*}"; ss_hp="${ss_dec#*@}" ;;
            esac
            ss_ui=$(echo "$ss_ui" | sed 's/%3[Aa]/:/g;s/%2[Bb]/+/g;s/%2[Ff]/\//g;s/%3[Dd]/=/g')
            case "$ss_ui" in *:*) ;; *) ss_ui=$(b64u "$ss_ui") ;; esac
            ss_hp=$(echo "$ss_hp" | sed 's|[/?].*||')
            ss_m="${ss_ui%%:*}"; ss_p="${ss_ui#*:}"
            ss_h="${ss_hp%:*}"; ss_o="${ss_hp##*:}"
            if [ -z "$ss_m" ] || [ -z "$ss_p" ] || [ -z "$ss_h" ] || [ -z "$ss_o" ] || [ "$ss_m" = "$ss_ui" ]; then
                log "SS-нода пропущена: не удалось разобрать ссылку"; continue
            fi
            case "$ss_p$ss_m" in *'"'*|*'\'*|*,*|*'}'*|*'{'*|*:*|*'|'*)
                log "SS-нода $ss_h пропущена: недопустимые символы в method/password"; continue ;;
            esac
            [ -z "$ss_nm" ] && ss_nm="SS $ss_h"
            [ "$first" = "1" ] && first=0 || echo ',' >> "$outfile"
            cat >> "$outfile" << EOF
{
  "name": "${ss_nm}",
  "protocol": "shadowsocks",
  "uuid": "",
  "password": "${ss_m}|${ss_p}",
  "host": "${ss_h}",
  "port": ${ss_o},
  "transport": "ss",
  "security": "none",
  "sni": "${ss_h}",
  "path": "/",
  "wsHost": "${ss_h}",
  "serviceName": "",
  "authority": "",
  "up": "",
  "down": ""
}
EOF
            continue ;;
        esac

        if echo "$line" | grep -q "^vless://"; then
            local uuid host port params name transport security sni path_v ws_host service authority

            uuid=$(echo "$line"      | sed 's|vless://||;s|@.*||')
            host=$(echo "$line"      | sed 's|vless://[^@]*@||;s|:.*||')
            port=$(echo "$line"      | sed 's|vless://[^@]*@[^:]*:||;s|[/?#].*||')
            params=$(echo "$line"    | sed 's|[^?]*?||;s|#.*||')
            name=$(decode_name "$(echo "$line" | sed 's|.*#||')")

            transport=$(echo "$params" | grep -o 'type=[^&]*' | cut -d= -f2)
            security=$(echo "$params"  | grep -o 'security=[^&]*' | cut -d= -f2)
            sni=$(echo "$params"       | grep -o 'sni=[^&]*' | cut -d= -f2)
            path_v=$(echo "$params"    | grep -o 'path=[^&]*' | cut -d= -f2 | sed 's|%2F|/|g')
            ws_host=$(echo "$params"   | grep -o 'host=[^&]*' | cut -d= -f2)
            service=$(echo "$params"   | grep -o 'serviceName=[^&]*' | cut -d= -f2)
            authority=$(echo "$params" | grep -o 'authority=[^&]*' | cut -d= -f2)

            [ -z "$transport" ] && transport="tcp"
            [ -z "$security" ]  && security="tls"
            [ -z "$sni" ]       && sni="$host"
            [ -z "$path_v" ]    && path_v="/"
            [ -z "$ws_host" ]   && ws_host="$host"

            [ "$first" = "1" ] && first=0 || echo ',' >> "$outfile"

            cat >> "$outfile" << EOF
{
  "name": "${name}",
  "protocol": "vless",
  "uuid": "${uuid}",
  "password": "",
  "host": "${host}",
  "port": ${port},
  "transport": "${transport}",
  "security": "${security}",
  "sni": "${sni}",
  "path": "${path_v}",
  "wsHost": "${ws_host}",
  "serviceName": "${service}",
  "authority": "${authority}",
  "up": "",
  "down": ""
}
EOF

        elif echo "$line" | grep -q "^hysteria2://"; then
            local password host port params name sni up down

            password=$(echo "$line" | sed 's|hysteria2://||;s|@.*||' | sed 's/%2B/+/g;s/%2F/\//g;s/%3D/=/g')
            host=$(echo "$line"     | sed 's|hysteria2://[^@]*@||;s|:.*||')
            port=$(echo "$line"     | sed 's|hysteria2://[^@]*@[^:]*:||;s|[/?#].*||')
            params=$(echo "$line"   | sed 's|[^?]*?||;s|#.*||')
            name=$(decode_name "$(echo "$line" | sed 's|.*#||')")

            sni=$(echo "$params"  | grep -o 'sni=[^&]*' | cut -d= -f2)
            up=$(echo "$params"   | grep -o 'up=[^&]*' | cut -d= -f2)
            down=$(echo "$params" | grep -o 'down=[^&]*' | cut -d= -f2)

            [ -z "$sni" ] && sni="$host"
            [ -n "$up" ]   && up="${up}mbps"
            [ -n "$down" ] && down="${down}mbps"

            [ "$first" = "1" ] && first=0 || echo ',' >> "$outfile"

            cat >> "$outfile" << EOF
{
  "name": "${name}",
  "protocol": "hysteria2",
  "uuid": "",
  "password": "${password}",
  "host": "${host}",
  "port": ${port},
  "transport": "hysteria",
  "security": "tls",
  "sni": "${sni}",
  "path": "",
  "wsHost": "",
  "serviceName": "",
  "authority": "",
  "up": "${up}",
  "down": "${down}"
}
EOF
        fi
    done < "$infile"

    echo ']' >> "$outfile"
}
# ============================================================
# REMNAWAVE
# ============================================================
. /etc/tibro/fetchwrap.sh
log "Обновляем Remnawave..."
fetch_sub "$SUB_REMNAWAVE" "$IP_REMNAWAVE" "$TMP/remnawave_raw"

if [ -s "$TMP/remnawave_raw" ]; then
    first_line=$(head -1 "$TMP/remnawave_raw")
    if is_known_protocol "$first_line"; then
        cp "$TMP/remnawave_raw" "$TMP/remnawave_lines"
    else
        b64decode "$(cat $TMP/remnawave_raw)" > "$TMP/remnawave_lines"
    fi
    parse_nodes_to_json "$TMP/remnawave_lines" "$NODES_DIR/remnawave.json"
    count=$(grep -c '"name"' "$NODES_DIR/remnawave.json" 2>/dev/null || echo 0)
    log "Remnawave: загружено $count нод"
else
    log "ОШИБКА: Remnawave недоступен"
fi

# ============================================================
# HAPP
# ============================================================
log "Обновляем Happ..."
fetch_sub "$SUB_HAPP" "$IP_HAPP" "$TMP/happ_raw"

if [ -s "$TMP/happ_raw" ]; then
    first_line=$(head -1 "$TMP/happ_raw")
    if is_known_protocol "$first_line"; then
        cp "$TMP/happ_raw" "$TMP/happ_lines"
    else
        b64decode "$(cat $TMP/happ_raw)" > "$TMP/happ_lines"
    fi
    parse_nodes_to_json "$TMP/happ_lines" "$NODES_DIR/happ.json"
    count=$(grep -c '"name"' "$NODES_DIR/happ.json" 2>/dev/null || echo 0)
    log "Happ: загружено $count нод"
else
    log "ОШИБКА: Happ недоступен"
fi


# ============================================================
# PROVIDER3
# ============================================================
if [ -n "$SUB_PROVIDER3" ]; then
    log "Обновляем Provider3..."
    fetch_sub "$SUB_PROVIDER3" "$IP_PROVIDER3" "$TMP/provider3_raw"
    if [ -s "$TMP/provider3_raw" ]; then
        first_line=$(head -1 "$TMP/provider3_raw")
        if is_known_protocol "$first_line"; then
            cp "$TMP/provider3_raw" "$TMP/provider3_lines"
        else
            b64decode "$(cat $TMP/provider3_raw)" > "$TMP/provider3_lines"
        fi
        parse_nodes_to_json "$TMP/provider3_lines" "$NODES_DIR/provider3.json"
        count=$(grep -c '"name"' "$NODES_DIR/provider3.json" 2>/dev/null || echo 0)
        log "Provider3: загружено $count нод"
    else
        log "ОШИБКА: Provider3 недоступен"
    fi
fi
rm -rf "$TMP"
log "Обновление подписок завершено"

# Очистка markdown артефактов из JSON
fix_json() {
    local file="$1"
    # Убираем [text](url) -> text
    sed -i 's|\[www\.google\.com\](https://www\.google\.com)|www.google.com|g' "$file"
    sed -i 's|\[gemini\.google\.com\](https://gemini\.google\.com)|gemini.google.com|g' "$file"
    # Универсальная очистка [text](url) -> text
    sed -i 's/\[\([^]]*\)\]([^)]*)/\1/g' "$file"
}

fix_json "$NODES_DIR/happ.json"
fix_json "$NODES_DIR/remnawave.json"
log "JSON очищен от артефактов"
sh /etc/tibro/prune.sh
sh /etc/tibro/resync.sh
