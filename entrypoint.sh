#!/bin/bash
# Точка входа контейнера Web IDE.
#
# Рассчитана на запуск БЕЗ root: ничего не требует sudo, всё, что требует
# привилегий, выполняется только если root/sudo доступны, и никогда не валит
# старт. Служебные данные (запечённое расширение, дефолтные настройки) лежат
# в /opt/beeatlas — вне /home/vscode, поэтому PVC, смонтированный поверх
# домашней директории, ничего не скрывает.
set -e

log() { echo "$*"; }
warn() { echo "WARN: $*" >&2; }

IS_ROOT=0
[ "$(id -u)" -eq 0 ] && IS_ROOT=1

have_root() {
    [ "$IS_ROOT" = "1" ] || sudo -n true 2>/dev/null
}

as_root() {
    if [ "$IS_ROOT" = "1" ]; then
        "$@"
    else
        sudo -n "$@"
    fi
}

UID_NUM="$(id -u)"
GID_NUM="$(id -g)"

# ------------------------------------------------------------
# Проверка обязательных переменных
# ------------------------------------------------------------
if [ -z "${PASSWORD:-}" ]; then
    echo "ERROR: переменная окружения PASSWORD обязательна (пароль для входа в code-server)." >&2
    exit 1
fi

# ------------------------------------------------------------
# Хелпер: каталог должен существовать и быть доступным на запись.
# Если это не так и есть root/sudo — пытаемся исправить владельца.
# Возвращает 1, если каталог так и остался недоступным.
# ------------------------------------------------------------
ensure_dir() { # ensure_dir <путь> [recursive]
    local path="$1" recursive="${2:-0}"

    if mkdir -p "$path" 2>/dev/null && [ -w "$path" ]; then
        return 0
    fi

    if have_root; then
        as_root mkdir -p "$path" 2>/dev/null || true
        if [ "$recursive" = "1" ]; then
            as_root chown -R "$UID_NUM:$GID_NUM" "$path" 2>/dev/null || true
        else
            as_root chown "$UID_NUM:$GID_NUM" "$path" 2>/dev/null || true
        fi
        [ -w "$path" ] && return 0
    fi

    return 1
}

# ------------------------------------------------------------
# Установка сертификатов (если есть и есть root)
# ------------------------------------------------------------
CERT_DIR="/certs"
if [ -d "$CERT_DIR" ] && compgen -G "$CERT_DIR/*.crt" > /dev/null; then
    if have_root; then
        log "Обнаружены сертификаты в $CERT_DIR, устанавливаем в системное хранилище..."
        if as_root cp "$CERT_DIR"/*.crt /usr/local/share/ca-certificates/ \
            && as_root update-ca-certificates --fresh; then
            export CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
            export REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
            export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
            log "Сертификаты установлены, переменные окружения настроены."
        else
            warn "не удалось установить сертификаты из $CERT_DIR, продолжаем без них."
        fi
    else
        warn "в $CERT_DIR есть .crt, но нет прав root — установка сертификатов пропущена."
    fi
else
    log "Папка /certs не содержит .crt файлов или отсутствует, пропускаем."
fi

# ------------------------------------------------------------
# Каталог данных code-server (настройки, расширения, логи).
# По умолчанию — внутри домашней директории; если она недоступна
# на запись (PVC от root, чужой uid) — падаем в /tmp, но стартуем.
# ------------------------------------------------------------
HOME_DIR="/home/vscode"
[ -d "$HOME_DIR" ] || HOME_DIR="${HOME:-/tmp}"

DATA_DIR="${CODE_SERVER_DATA_DIR:-$HOME_DIR/.local/share/code-server}"
FALLBACK_DATA_DIR="/tmp/beeatlas-code-server-$UID_NUM"

if ! ensure_dir "$DATA_DIR" 1; then
    warn "каталог $DATA_DIR недоступен на запись — использую $FALLBACK_DATA_DIR (данные не переживут перезапуск контейнера)."
    DATA_DIR="$FALLBACK_DATA_DIR"
    ensure_dir "$DATA_DIR" 1 || { echo "ERROR: не удалось подготовить $DATA_DIR." >&2; exit 1; }
fi

# code-server пишет логи в $XDG_DATA_HOME/code-server/coder-logs, а конфиг —
# в $XDG_CONFIG_HOME/code-server/, независимо от --user-data-dir. Уводим XDG
# в каталог данных: иначе на недоступной домашней директории (или при чужом
# uid, когда HOME=/) code-server падает с EACCES на mkdir.
export XDG_DATA_HOME="$DATA_DIR/xdg-data"
export XDG_CONFIG_HOME="$DATA_DIR/xdg-config"
export XDG_STATE_HOME="$DATA_DIR/xdg-state"
ensure_dir "$XDG_DATA_HOME" 1 || true
ensure_dir "$XDG_CONFIG_HOME" 1 || true
ensure_dir "$XDG_STATE_HOME" 1 || true

EXT_DIR="${EXTENSIONS_DIR:-$DATA_DIR/extensions}"
ensure_dir "$EXT_DIR" 1 || warn "каталог расширений $EXT_DIR недоступен на запись — IDE запустится без расширений."

# ------------------------------------------------------------
# Расширение C4 из образа (запечено в /opt/beeatlas, а не в ~/),
# чтобы монтаж PVC в /home/vscode его не скрывал.
# ------------------------------------------------------------
SEED_EXT="/opt/beeatlas/extensions-save"
if [ -d "$SEED_EXT" ]; then
    if [ -z "$(ls -A "$EXT_DIR" 2>/dev/null)" ]; then
        log "Копируем сохранённые расширения из $SEED_EXT в $EXT_DIR"
        if cp -R "$SEED_EXT/." "$EXT_DIR/" 2>/dev/null; then
            log "Расширения установлены."
        else
            warn "не удалось скопировать расширения в $EXT_DIR — IDE запустится без них."
        fi
    else
        log "Папка $EXT_DIR уже содержит расширения, пропускаем копирование."
    fi
else
    warn "не найдена папка $SEED_EXT — расширения не установлены."
fi

# ------------------------------------------------------------
# Настройки code-server: офлайн-режим. Ключи из образа всегда
# выставляются, остальные настройки пользователя сохраняются.
# ------------------------------------------------------------
SETTINGS_SRC="/opt/beeatlas/User/settings.json"
USER_DIR="$DATA_DIR/User"
SETTINGS_DST="$USER_DIR/settings.json"

if ensure_dir "$USER_DIR"; then
    if command -v python3 >/dev/null 2>&1 && [ -f "$SETTINGS_SRC" ]; then
        python3 - "$SETTINGS_SRC" "$SETTINGS_DST" <<'PY' 2>/dev/null || warn "не удалось обновить $SETTINGS_DST."
import json, os, sys

src, dst = sys.argv[1], sys.argv[2]
defaults = json.load(open(src))
current = {}
if os.path.exists(dst):
    try:
        current = json.load(open(dst))
    except Exception:
        current = {}
current.update(defaults)
tmp = dst + ".tmp"
with open(tmp, "w") as fh:
    json.dump(current, fh, indent=4)
    fh.write("\n")
os.replace(tmp, dst)
PY
    elif [ ! -f "$SETTINGS_DST" ] && [ -f "$SETTINGS_SRC" ]; then
        cp "$SETTINGS_SRC" "$SETTINGS_DST" 2>/dev/null || warn "не удалось записать $SETTINGS_DST."
    fi
else
    warn "каталог $USER_DIR недоступен на запись — настройки офлайн-режима не применены."
fi

# ------------------------------------------------------------
# Рабочая директория
# ------------------------------------------------------------
WORK_DIR="$HOME_DIR/${WORKSPACE:-workspace}"
if ! ensure_dir "$WORK_DIR"; then
    warn "каталог $WORK_DIR недоступен на запись — рабочая директория перенесена в $DATA_DIR/workspace."
    WORK_DIR="$DATA_DIR/workspace"
    ensure_dir "$WORK_DIR" || warn "не удалось создать $WORK_DIR."
fi

# ------------------------------------------------------------
# Запуск code-server: конфиг лежит в каталоге данных, а не в ~/.config
# (иначе code-server сам создаёт ~/.config и падает EACCES, если домашняя
# директория только для чтения). Пароль берётся из $PASSWORD.
# ------------------------------------------------------------
CONFIG_FILE="$DATA_DIR/config.yaml"
cat > "$CONFIG_FILE" <<'EOF'
bind-addr: 0.0.0.0:8080
auth: password
cert: false
EOF

exec code-server \
    --config "$CONFIG_FILE" \
    --user-data-dir "$DATA_DIR" \
    --extensions-dir "$EXT_DIR" \
    --disable-workspace-trust \
    --disable-telemetry \
    --disable-update-check \
    "$WORK_DIR"
