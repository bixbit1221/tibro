#!/bin/sh
# Удалённая подписка (пустой SUB_*): чистим список нод и баны; если она была активной - уходим на другую
CONF="/etc/tibro/tibro.conf"; ND="/etc/tibro/nodes"; LOG="/var/log/tibro.log"
log() { echo "[$(date '+%H:%M:%S')] [prune] $1" >> "$LOG"; }
. "$CONF"
for P in remnawave happ provider3; do
    U=$(echo "$P" | tr a-z A-Z)
    eval "u=\$SUB_$U"
    if [ -z "$u" ]; then
        if [ "$(grep -c '"name"' "$ND/$P.json" 2>/dev/null)" != "0" ] || [ -s "$ND/$P.raw" ]; then
            printf '[\n]\n' > "$ND/$P.json"; : > "$ND/$P.raw"
            rm -f /tmp/tibro-wd/ban.$P.*
            grep -q "^IP_$U=" "$CONF" && sed -i "s/^IP_$U=.*/IP_$U=\"\"/" "$CONF"
            log "подписка $P удалена: список нод и баны очищены"
        fi
    fi
done
. "$CONF"
cnt=$(grep -c '"name"' "$ND/$ACTIVE_PROVIDER.json" 2>/dev/null)
if [ "${cnt:-0}" -eq 0 ]; then
    log "активная подписка $ACTIVE_PROVIDER пуста - ищу ноду у другого провайдера"
    sed -i 's/^ACTIVE_NAME=.*/ACTIVE_NAME=""/' "$CONF"
    NOREFRESH=1 sh /etc/tibro/watchdog.sh --force
fi
