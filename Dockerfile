FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Etc/UTC

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    wget \
    git \
    sudo \
    dumb-init \
    build-essential \
    ca-certificates \
    python3 \
    python3-pip \
    python3-venv \
    && curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y nodejs \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# use raw.githubusercontent instead of unstable https://code-server.dev/install.sh
RUN curl -fsSL https://raw.githubusercontent.com/cdr/code-server/main/install.sh | sh

ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=1000

RUN userdel -r ubuntu 2>/dev/null || true && \
    groupdel ubuntu 2>/dev/null || true

RUN groupadd --gid $USER_GID $USERNAME \
    && useradd --uid $USER_UID --gid $USER_GID -m -s /bin/bash $USERNAME \
    && echo "$USERNAME ALL=(root) NOPASSWD:ALL" > /etc/sudoers.d/$USERNAME \
    && chmod 0440 /etc/sudoers.d/$USERNAME

# Всё служебное — вне /home/vscode, чтобы PVC, смонтированный поверх домашней
# директории, ничего не скрывал: ни entrypoint, ни запечённое расширение,
# ни дефолтные настройки.
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh

# Запекаем расширение C4 из репозитория (vscode-extensions/), чтобы оно ставилось
# без обращения к маркетплейсу.
COPY --chown=$USERNAME:$USERNAME vscode-extensions /opt/beeatlas/extensions-save

# Настройки офлайн-режима: code-server не ходит в маркетплейс и не проверяет обновления.
RUN mkdir -p /opt/beeatlas/User && cat > /opt/beeatlas/User/settings.json <<'EOF'
{
    "extensions.autoCheckUpdates": false,
    "extensions.autoUpdate": false,
    "extensions.ignoreRecommendations": true,
    "update.mode": "none",
    "telemetry.telemetryLevel": "off"
}
EOF
RUN chown -R $USERNAME:$USERNAME /opt/beeatlas

USER $USERNAME
WORKDIR /home/$USERNAME

EXPOSE 8080

ENTRYPOINT ["/usr/bin/dumb-init", "--"]
CMD ["/usr/local/bin/entrypoint.sh"]
