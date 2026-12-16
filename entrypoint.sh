#!/bin/bash
set -e

# ------------------------------------------------------------
# Хелперы: контейнер может быть запущен не от root и без
# CAP_SETUID/CAP_SETGID (например, в Kubernetes с runAsNonRoot,
# cap-drop ALL или no-new-privileges). Тогда sudo не работает —
# это не повод падать: всё, что требует root, делаем best-effort.
# ------------------------------------------------------------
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

warn() {
    echo "WARN: $*" >&2
}

# ------------------------------------------------------------
# Проверка обязательных переменных
# ------------------------------------------------------------
if [ -z "${PASSWORD:-}" ]; then
    echo "ERROR: переменная окружения PASSWORD обязательна (пароль для входа в code-server)." >&2
    exit 1
fi

# ------------------------------------------------------------
# Установка сертификатов (если есть)
# ------------------------------------------------------------
CERT_DIR="/certs"
if [ -d "$CERT_DIR" ] && compgen -G "$CERT_DIR/*.crt" > /dev/null; then
    if have_root; then
        echo "Обнаружены сертификаты в $CERT_DIR, устанавливаем в системное хранилище..."
        if as_root cp "$CERT_DIR"/*.crt /usr/local/share/ca-certificates/ \
            && as_root update-ca-certificates --fresh; then
            export CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
            export REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
            export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
            echo "Сертификаты установлены, переменные окружения настроены."
        else
            warn "не удалось установить сертификаты из $CERT_DIR, продолжаем без них."
        fi
    else
        warn "в $CERT_DIR есть .crt, но нет прав root (sudo недоступен) — установка сертификатов пропущена."
    fi
else
    echo "Папка /certs не содержит .crt файлов или отсутствует, пропускаем."
fi

# ------------------------------------------------------------
# Права для ~/.local
# ------------------------------------------------------------
LOCAL_DIR="/home/vscode/.local"
SHARE_DIR="$LOCAL_DIR/share/code-server"

if ! mkdir -p "$SHARE_DIR" 2>/dev/null; then
    if have_root; then
        as_root mkdir -p "$SHARE_DIR" || warn "не удалось создать $SHARE_DIR."
    else
        warn "не удалось создать $SHARE_DIR (нет прав, sudo недоступен)."
    fi
fi

if [ ! -w "$LOCAL_DIR" ] || [ ! -w "$SHARE_DIR" ]; then
    if have_root; then
        echo "Настраиваем права на $LOCAL_DIR для пользователя vscode..."
        as_root chown -R vscode:vscode "$LOCAL_DIR" \
            || warn "chown $LOCAL_DIR не удался, продолжаем."
    else
        warn "$LOCAL_DIR недоступен для записи, но sudo недоступен — продолжаем без chown."
    fi
else
    echo "Права на $LOCAL_DIR в порядке, chown не требуется."
fi

# ------------------------------------------------------------
# Копирование запасных расширений, если папка extensions пуста или отсутствует
# ------------------------------------------------------------
EXTENSIONS_DIR="/home/vscode/.local/share/code-server/extensions"
SAVE_DIR="/home/vscode/.local/share/code-server/extensions-save"

if [ -d "$SAVE_DIR" ]; then
    if [ ! -d "$EXTENSIONS_DIR" ] || [ -z "$(ls -A "$EXTENSIONS_DIR" 2>/dev/null)" ]; then
        echo "Копируем сохранённые расширения из $SAVE_DIR в $EXTENSIONS_DIR"
        if mkdir -p "$EXTENSIONS_DIR" 2>/dev/null && cp -r "$SAVE_DIR"/* "$EXTENSIONS_DIR/" 2>/dev/null; then
            echo "Расширения скопированы."
        elif have_root && as_root mkdir -p "$EXTENSIONS_DIR" \
            && as_root cp -r "$SAVE_DIR"/* "$EXTENSIONS_DIR/"; then
            as_root chown -R vscode:vscode "$EXTENSIONS_DIR" \
                || warn "chown $EXTENSIONS_DIR не удался, продолжаем."
            echo "Расширения скопированы (через sudo)."
        else
            warn "не удалось скопировать расширения в $EXTENSIONS_DIR — IDE запустится без них."
        fi
    else
        echo "Папка $EXTENSIONS_DIR уже содержит расширения, пропускаем копирование."
    fi
else
    echo "Запасная папка $SAVE_DIR не найдена, пропускаем."
fi

# ------------------------------------------------------------
# Настройка пароля (если задан)
# ------------------------------------------------------------
if [ ! -z "$PASSWORD" ]; then
    echo "Устанавливаем пароль из переменной окружения..."
    if sed -i "s/password:.*/password: $PASSWORD/g" /home/vscode/.config/code-server/config.yaml 2>/dev/null; then
        echo "Пароль записан в config.yaml."
    else
        warn "не удалось обновить config.yaml (файл недоступен для записи), используем \$PASSWORD."
    fi
fi

# ------------------------------------------------------------
# Переход в рабочую директорию (если задана)
# ------------------------------------------------------------
if [ ! -z "$WORKSPACE" ]; then
    mkdir -p "/home/vscode/$WORKSPACE" 2>/dev/null \
        || warn "не удалось создать /home/vscode/$WORKSPACE."
    cd "/home/vscode/$WORKSPACE" 2>/dev/null \
        || warn "не удалось перейти в /home/vscode/$WORKSPACE, стартуем из $(pwd)."
fi

# ------------------------------------------------------------
# Запуск code-server с отключённой проверкой доверия,
# телеметрией и проверкой обновлений (для работы без доступа в интернет)
# ------------------------------------------------------------
exec code-server --bind-addr 0.0.0.0:8080 --disable-workspace-trust --disable-telemetry --disable-update-check "/home/vscode/$WORKSPACE"
