#!/bin/sh
# Podkop Subscription Updater (порт на POSIX sh / ash)
# Оригинал: https://github.com/procudin/podkop-subscriptions
# MIT License, Copyright (c) 2026 Artem Prokudin
#
# Зависимости: curl, coreutils-base64 (уже нужны самому podkop) и busybox.

USER_AGENT="Podkop-Subscription-Updater/1.0"
PROTOCOLS='^(vless|vmess|trojan|ss|ssr|hy2|hysteria2)://'

CONFIG=/etc/config/podkop
SUBS=/etc/config/podkop-subs
FORCE=0

log() {
    prio=info
    case $1 in ERROR|WARN) prio=warning ;; esac
    printf '[%s] %s\n' "$1" "$2"
    logger -t "podkop-updater[$$]" -p "user.$prio" "[$1] $2" 2>/dev/null
}

die() { log ERROR "$1"; exit 1; }

usage() {
    cat <<EOF
Обновление подписок для Podkop
Использование: $0 [--config ФАЙЛ] [--subs ФАЙЛ] [--force]
  --config  путь к UCI конфигу podkop (по умолчанию $CONFIG)
  --subs    путь к файлу подписок (по умолчанию $SUBS)
  --force   принудительно перезаписать конфиг и перезапустить сервис
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --config|--subs)
            [ $# -ge 2 ] || { echo "Для $1 нужен аргумент" >&2; exit 2; }
            if [ "$1" = --config ]; then CONFIG=$2; else SUBS=$2; fi
            shift ;;
        --config=*) CONFIG=${1#*=} ;;
        --subs=*) SUBS=${1#*=} ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Неизвестный аргумент: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

WORK=$(mktemp -d /tmp/podkop-subs.XXXXXX) || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$WORK/jobs" "$WORK/cache"

md5() { printf '%s' "$1" | md5sum | cut -c1-32; }

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

get_mac_address() {
    for iface in br-lan eth0 eth1 lan; do
        mac=$(cat "/sys/class/net/$iface/address" 2>/dev/null)
        if [ -n "$mac" ] && [ "$mac" != "00:00:00:00:00:00" ]; then
            printf '%s' "$mac" | tr -d ':' | tr 'A-F' 'a-f'
            return
        fi
    done
    printf '000000000000'
}

get_device_model() {
    for path in /tmp/sysinfo/model /proc/device-tree/model; do
        [ -f "$path" ] || continue
        model=$(tr -d '\000' < "$path" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        if [ -n "$model" ]; then
            printf '%s' "$model"
            return
        fi
    done
    printf 'Generic OpenWrt Device'
}

# Разбирает файл подписок в $WORK/jobs/<секция>/{url,regex,mode,ptype,on_empty}
load_jobs() {
    [ -f "$SUBS" ] || die "Файл подписок $SUBS не найден"
    : > "$WORK/order"
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        printf '%s\n' "$line" | awk '
            function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
            {
                s = trim($0)
                if (s == "" || substr(s, 1, 1) == "#") exit
                c = split(s, p, "::")
                print c
                for (i = 1; i <= 7; i++) print trim(p[i])
            }' > "$WORK/line"
        [ -s "$WORK/line" ] || continue

        {
            IFS= read -r count
            IFS= read -r sec
            IFS= read -r url
            IFS= read -r regex
            IFS= read -r mode
            IFS= read -r ptype
            IFS= read -r on_empty
            IFS= read -r extra
        } < "$WORK/line"

        if [ "$count" -ne 6 ] && [ "$count" -ne 7 ]; then
            log WARN "Строка $n: неверный формат. Ожидается 6 или 7 колонок через '::'. Пропуск."
            continue
        fi

        sec=$(lower "$sec"); mode=$(lower "$mode")
        ptype=$(lower "$ptype"); on_empty=$(lower "$on_empty")

        if [ -z "$sec" ] || [ -z "$url" ]; then
            log WARN "Строка $n: отсутствует имя секции или URL. Пропуск."
            continue
        fi
        case $sec in *[!a-z0-9_-]*)
            log WARN "Строка $n: недопустимое имя секции '$sec'. Пропуск."
            continue ;;
        esac
        case $mode in ifmatch|ifnotmatch) ;; *)
            log WARN "Строка $n: недопустимый режим '$mode'. Разрешены: ifmatch, ifnotmatch. Пропуск."
            continue ;;
        esac
        case $ptype in urltest|selector) ;; *)
            log WARN "Строка $n: недопустимый тип '$ptype'. Разрешены: urltest, selector. Пропуск."
            continue ;;
        esac
        case $on_empty in all|skip) ;; *)
            log WARN "Строка $n: недопустимое действие '$on_empty'. Разрешены: all, skip. Пропуск."
            continue ;;
        esac
        # колонка mode относится к третьей колонке, седьмая всегда исключает
        include=""; exclude=$extra
        if [ "$mode" = ifmatch ]; then
            include=$regex
        elif [ -n "$regex" ]; then
            exclude="$regex${extra:+|$extra}"
        fi
        bad=0
        for re in "$include" "$exclude"; do
            [ -n "$re" ] || continue
            printf '\n' | grep -qiE -e "$re" 2>/dev/null
            if [ $? -gt 1 ]; then
                log WARN "Строка $n: некорректное регулярное выражение '$re'. Пропуск."
                bad=1
                break
            fi
        done
        [ $bad -eq 0 ] || continue

        # повторная секция заменяет настройки, но сохраняет порядок
        if [ ! -d "$WORK/jobs/$sec" ]; then
            mkdir "$WORK/jobs/$sec"
            echo "$sec" >> "$WORK/order"
        fi
        printf '%s\n' "$url"      > "$WORK/jobs/$sec/url"
        printf '%s\n' "$include"  > "$WORK/jobs/$sec/include"
        printf '%s\n' "$exclude"  > "$WORK/jobs/$sec/exclude"
        printf '%s\n' "$ptype"    > "$WORK/jobs/$sec/ptype"
        printf '%s\n' "$on_empty" > "$WORK/jobs/$sec/on_empty"
    done < "$SUBS"
}

# download <секция> <url> <файл для списка ссылок>
download() {
    curl -fsSL --max-time 15 -A "$USER_AGENT" \
        -H "X-HWID: $HWID" \
        -H "X-Device-OS: OpenWrt Linux" \
        -H "X-Device-Model: $MODEL" \
        -H "X-Ver-OS: $KERNEL" \
        -o "$WORK/raw" -- "$2" 2> "$WORK/err"
    rc=$?
    if [ $rc -eq 28 ]; then
        log ERROR "[$1]: Превышено время ожидания ответа сервера (15с)."
        return 1
    fi
    if [ $rc -ne 0 ] || [ ! -s "$WORK/raw" ]; then
        err=$(cat "$WORK/err")
        log ERROR "[$1]: Ошибка скачивания -> ${err:-Пустой ответ}"
        return 1
    fi
    rm -f "$WORK/raw.ok"

    payload=$(tr -d ' \t\r\n' < "$WORK/raw")
    while [ $((${#payload} % 4)) -ne 0 ]; do payload="$payload="; done
    if ! printf '%s' "$payload" | base64 -d > "$WORK/decoded" 2>/dev/null; then
        log ERROR "[$1]: Ответ не является валидным Base64"
        return 1
    fi

    tr '\r' '\n' < "$WORK/decoded" | tr -d '\000' |
        sed 's/^[[:space:]]*//; s/[[:space:]]*$//' |
        grep -E "$PROTOCOLS" > "$3.tmp"
    if [ ! -s "$3.tmp" ]; then
        log WARN "[$1]: Не найдено ссылок с поддерживаемыми протоколами."
        return 1
    fi
    mv "$3.tmp" "$3"
}

# Для каждой ссылки печатает URL-декодированный тег (часть после #), строка в строку
decode_tags() {
    sed 's/^[^#]*#//; s/\\/\\\\/g' "$1" | awk '
        BEGIN { hex = "0123456789abcdef" }
        {
            s = $0; out = ""
            while (match(s, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
                h = tolower(substr(s, RSTART + 1, 2))
                n = (index(hex, substr(h, 1, 1)) - 1) * 16 + index(hex, substr(h, 2, 1)) - 1
                # переводы строк внутри тега сломали бы соответствие строк
                if (n == 0 || n == 10 || n == 13) n = 32
                out = out substr(s, 1, RSTART - 1) sprintf("\\0%03o", n)
                s = substr(s, RSTART + 3)
            }
            print out s
        }' | while IFS= read -r tag; do printf '%b\n' "$tag"; done
}

fetch_links() {
    : > "$WORK/active"
    for sec in $(cat "$WORK/order"); do
        job="$WORK/jobs/$sec"
        log DEBUG "--- Обработка секции: [$sec] ---"
        IFS= read -r url < "$job/url"
        IFS= read -r include < "$job/include"
        IFS= read -r exclude < "$job/exclude"
        IFS= read -r on_empty < "$job/on_empty"

        cache="$WORK/cache/$(md5 "$url")"
        [ -f "$cache" ] || download "$sec" "$url" "$cache" || continue

        if [ -n "$include$exclude" ]; then
            decode_tags "$cache" > "$WORK/tags"
            : > "$WORK/kept"; : > "$WORK/dropped"
            [ -z "$include" ] || grep -niE -e "$include" "$WORK/tags" | cut -d: -f1 > "$WORK/kept"
            [ -z "$exclude" ] || grep -niE -e "$exclude" "$WORK/tags" | cut -d: -f1 > "$WORK/dropped"
            awk -v kept="$WORK/kept" -v dropped="$WORK/dropped" -v noinc="$([ -n "$include" ]; echo $?)" '
                BEGIN {
                    while ((getline n < kept) > 0) keep[n] = 1
                    while ((getline n < dropped) > 0) drop[n] = 1
                }
                (noinc == 1 || (FNR in keep)) && !(FNR in drop)
            ' "$cache" > "$WORK/filtered"
        else
            cp "$cache" "$WORK/filtered"
        fi

        if [ ! -s "$WORK/filtered" ]; then
            if [ "$on_empty" = all ]; then
                log INFO "[$sec]: По фильтру пусто, используются все ссылки (on_empty=all)."
                cp "$cache" "$WORK/filtered"
            else
                log INFO "[$sec]: По фильтру пусто, секция пропущена (on_empty=skip)."
                continue
            fi
        fi

        LC_ALL=C sort -u "$WORK/filtered" > "$job/links"
        log INFO "[$sec]: Успешно загружено ссылок: $(($(wc -l < "$job/links")))"
        # экранирование кавычки для UCI: ' -> '\''
        sed "s/'/'\\\\''/g" "$job/links" > "$job/links.uci"
        echo "$sec" >> "$WORK/active"
    done
}

# Общие awk-функции для разбора UCI
AWK_COMMON='
function section_name(line,    s) {
    if (line !~ /^[[:space:]]*config[[:space:]]+[^[:space:]]+[[:space:]]+[\042\047]?[a-zA-Z0-9_-]/) return ""
    s = line
    sub(/^[[:space:]]*config[[:space:]]+[^[:space:]]+[[:space:]]+[\042\047]?/, "", s)
    match(s, /^[a-zA-Z0-9_-]+/)
    return tolower(substr(s, 1, RLENGTH))
}
function is_link_option(s) {
    return index(s, "list urltest_proxy_links") == 1 ||
           index(s, "list selector_proxy_links") == 1 ||
           index(s, "option connection_type") == 1 ||
           index(s, "option proxy_config_type") == 1
}
function load_active(    s) { while ((getline s < (work "/active")) > 0) active[s] = 1 }
'

build_config() {
    : > "$WORK/found"
    awk -v work="$WORK" "$AWK_COMMON"'
    function flush(sec,    f, ptype, link) {
        if (!(sec in active)) return
        f = work "/jobs/" sec "/ptype"; getline ptype < f; close(f)
        print "\toption connection_type \047proxy\047"
        print "\toption proxy_config_type \047" ptype "\047"
        f = work "/jobs/" sec "/links.uci"
        while ((getline link < f) > 0) print "\tlist " ptype "_proxy_links \047" link "\047"
        close(f)
    }
    BEGIN { load_active() }
    {
        name = section_name($0)
        if (name != "") {
            flush(cur)
            cur = name
            if (cur in active) print cur > (work "/found")
            print
            skip = 0
            next
        }
        if (cur in active) {
            s = $0
            sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s)
            t = s
            gsub(/\\\047/, "", t)            # без учета экранированных кавычек
            quotes = gsub(/\047/, "", t)
            if (skip) { if (quotes % 2) skip = 0; next }
            if (is_link_option(s) || index(s, "option proxy_string") == 1) {
                if (quotes % 2) skip = 1
                next
            }
        }
        print
    }
    END { flush(cur) }
    ' "$CONFIG" > "$WORK/new"
}

# Набор ссылок и настроек управляемых секций без учета порядка, sid и комментариев
links_state() {
    awk -v work="$WORK" "$AWK_COMMON"'
    BEGIN { load_active() }
    {
        name = section_name($0)
        if (name != "") { cur = name; next }
        s = $0
        sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s)
        if ((cur in active) && is_link_option(s)) {
            gsub(/sid=[a-zA-Z0-9]+/, "", s)
            gsub(/#[^\047]*/, "", s)
            print cur "|" s
        }
    }' "$1" | LC_ALL=C sort -u
}

# Атомарная запись: сначала во временный файл, затем подмена оригинала
write_config() {
    tmp="$(dirname "$CONFIG")/.$(basename "$CONFIG").tmp"
    # cp -p переносит права доступа оригинала
    if cp -p "$CONFIG" "$tmp" && cat "$WORK/new" > "$tmp" && sync && mv -f "$tmp" "$CONFIG"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

log INFO "=== ЗАПУСК ОБНОВЛЕНИЯ ПОДПИСОК ==="

for cmd in curl base64 md5sum awk; do
    command -v "$cmd" >/dev/null 2>&1 || die "Не найдена команда: $cmd"
done

MODEL=$(get_device_model)
KERNEL=$(uname -r)
HWID=$(md5 "$(get_mac_address)$MODEL" | cut -c1-16)
log INFO "Устройство: $MODEL (Ядро: $KERNEL)"
log INFO "Сгенерирован X-HWID: $HWID"

load_jobs
[ -s "$WORK/order" ] || die "Не найдено ни одной валидной подписки. Выход."

fetch_links

[ -f "$CONFIG" ] || die "Конфиг $CONFIG не найден. Настройте Podkop в интерфейсе."
build_config || die "Ошибка при формировании конфига"

for sec in $(cat "$WORK/active"); do
    grep -qxF -e "$sec" "$WORK/found" ||
        log WARN "Секция '$sec' успешно скачана, но отсутствует в $CONFIG (ожидается config proxy '$sec')"
done

changed=0
[ "$(links_state "$CONFIG")" = "$(links_state "$WORK/new")" ] || changed=1

if [ $changed -eq 0 ] && [ $FORCE -eq 0 ]; then
    log INFO "Изменений не обнаружено. Перезапуск не требуется."
    exit 0
fi
if [ $changed -eq 0 ]; then
    log INFO "Изменений не обнаружено, но указан флаг --force. Принудительная перезапись и перезапуск..."
else
    log INFO "Применение обновлений и перезапуск Podkop..."
fi

write_config || die "Ошибка при сохранении конфига"
/etc/init.d/podkop restart
log INFO "Успешно завершено."
