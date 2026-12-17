# beeatlas-vscode

Web IDE для BeeAtlas: [code-server](https://github.com/cdr/code-server) (VS Code в браузере) + расширение C4
(`vimpelcom.c4-varp`) для работы с Architecture As A Code и диаграммами Structurizr.

Расширение **вендорится в репозиторий** (`vscode-extensions/`, актуальная версия 2.1.5) и запекается в образ:
сборка и запуск не обращаются к маркетплейсу, поэтому IDE работает в закрытых сетях без доступа в интернет.
Автообновление расширений и проверка обновлений отключены (см. «Работа без доступа в интернет»).

Образ собирается на GitHub Actions и публикуется в GHCR:
`ghcr.io/tech-beeline/beeatlas-vscode:latest`.

## Состав

| Файл | Назначение |
|------|------------|
| `Dockerfile` | Ubuntu 24.04 + Node 20 + code-server + C4-расширение из `vscode-extensions/` (запекается в `/opt/beeatlas`) |
| `entrypoint.sh` | Запуск без root: офлайн-настройки, восстановление расширений из `/opt/beeatlas`, сертификаты `/certs` (если есть root) |
| `docker-compose.yml` | Локальный запуск (сборка из исходников или готовый образ) |
| `charts/beeatlas-vscode/` | Helm-чарт: Deployment/Service/Ingress/PVC/Secret с non-root и read-only корнем |
| `deploy/kubernetes.example.yaml` | Пример Deployment/Service/PVC для Kubernetes (non-root, PVC на `/home/vscode`) |
| `vscode-extensions/` | Вендоренное расширение `vimpelcom.c4-varp` 2.1.5 (ставится в образ и монтируется в контейнер) |

## Переменные окружения

| Переменная | Обязательна | По умолчанию | Описание |
|------------|-------------|--------------|----------|
| `PASSWORD` | **да** | — | Пароль для входа в web IDE. Без неё контейнер завершится с ошибкой |
| `WORKSPACE` | нет | `workspace` | Рабочая директория внутри `/home/vscode` |
| `CODE_SERVER_DATA_DIR` | нет | `$HOME/.local/share/code-server` | Каталог данных code-server (настройки, расширения, логи). Удобно вынести на отдельный том |
| `EXTENSIONS_DIR` | нет | `$CODE_SERVER_DATA_DIR/extensions` | Каталог расширений (монтируется `docker-compose.yml`) |

Порт контейнера — `8080`. Пробрасывается на хост как `8088`.

## Локальный запуск

```bash
PASSWORD=my_secure_password docker compose up -d --build
```

Открыть <http://localhost:8088>, войти с паролем из `PASSWORD`.

Логи и остановка:

```bash
docker compose logs -f
docker compose down
```

Монтирования из `docker-compose.yml`:

- `./workspace` → `/home/vscode/workspace` — проекты;
- `./vscode-extensions` → `/home/vscode/.local/share/code-server/extensions` — предустановленное C4-расширение
  (если папка пуста, `entrypoint.sh` восстанавливает расширения из `/opt/beeatlas/extensions-save` внутри образа);
- `./certs` → `/certs:ro` — дополнительные `.crt`, которые добавляются в системное хранилище
  (нужно для самоподписанных сертификатов внутренних сервисов).

## Сборка образа

```bash
docker build -t ghcr.io/tech-beeline/beeatlas-vscode:latest .
```

## Работа без доступа в интернет

Расширение C4 поставляется в репозитории (`vscode-extensions/`) и копируется в образ — при сборке и запуске
маркетплейс не используется. Чтобы VS Code Server не пытался проверять обновления (в закрытой сети такие
запросы висят в таймаутах и блокируют работу в UI):

- в образе лежит `/opt/beeatlas/User/settings.json` с
  `extensions.autoCheckUpdates: false`, `extensions.autoUpdate: false`, `extensions.ignoreRecommendations: true`,
  `update.mode: none` и `telemetry.telemetryLevel: off`; `entrypoint.sh` переносит эти ключи в
  `<data-dir>/User/settings.json` при каждом старте (остальные настройки пользователя сохраняются);
- code-server запускается с `--disable-update-check --disable-telemetry`;
- в `vscode-extensions/extensions.json` расширение помечено как `pinned`.

Если папка `vscode-extensions` не смонтирована (или пустая), `entrypoint.sh` восстановит расширение
из `/opt/beeatlas/extensions-save` внутри образа — тоже без сети.

Папка `vscode-extensions` монтируется в контейнер **read-write**: версия расширения, обновлённая вручную
(например, через UI при наличии доступа в интернет), сохраняется на хосте и используется после перезапуска
контейнера. Автоматические проверки и установка обновлений при этом выключены.

### Запуск без root (Kubernetes)

Образ рассчитан на non-root и не требует `sudo`:

- `entrypoint.sh` лежит в `/usr/local/bin/entrypoint.sh`, запечённое расширение и дефолтные настройки — в
  `/opt/beeatlas`. Поэтому PVC можно монтировать **прямо в `/home/vscode`** — служебные файлы не скрываются;
- пароль берётся из `$PASSWORD`, конфиг code-server пишется в каталог данных, а не в `~/.config`;
- XDG-каталоги code-server (`coder-logs`, конфиг) уводятся в каталог данных, чтобы он не падал с `EACCES`
  на недоступной домашней директории;
- если домашняя директория недоступна на запись (том от root, чужой uid), IDE всё равно стартует: данные и
  расширения переносятся в `/tmp/beeatlas-code-server-<uid>` с предупреждением `WARN`. Это аварийный режим —
  данные не переживут перезапуск, но расширение C4 будет на месте;
- сертификаты из `/certs` устанавливаются только при наличии root; без root — `WARN` и пропуск.

Чтобы данные и расширения сохранялись, том должен быть записываем для uid 1000. Проще всего — `fsGroup`:

```yaml
securityContext:
  runAsUser: 1000
  runAsGroup: 1000
  fsGroup: 1000               # kubelet даст группе права rw на том
  fsGroupChangePolicy: OnRootMismatch
```

Готовый манифест: [`deploy/kubernetes.example.yaml`](deploy/kubernetes.example.yaml).

## Helm чарт

Чарт лежит в [`charts/beeatlas-vscode/`](charts/beeatlas-vscode) и повторяет ту же модель безопасности:
`runAsNonRoot`, `runAsUser/Group: 1000`, `fsGroup: 1000`, `readOnlyRootFilesystem: true`,
`capabilities.drop: [ALL]`, PVC на `/home/vscode`, `/tmp` — `emptyDir`.
Один PVC на `/home/vscode` содержит и состояние IDE (`~/.local/share/code-server`, включая расширения),
и рабочую директорию `workspace`.

```bash
# из реестра (версии публикует CI)
helm install web-ide oci://ghcr.io/tech-beeline/charts/beeatlas-vscode \
  --version 0.1.0-<sha> \
  --set password='my_secure_password'

# локально из репозитория
helm install web-ide ./charts/beeatlas-vscode \
  --set image.tag=feat-bump-varp-c4-2.1.5 \
  --set password='my_secure_password' \
  --set ingress.enabled=true \
  --set 'ingress.hosts[0].host=web-ide.local'

# проверка без установки
helm template web-ide ./charts/beeatlas-vscode --set password=x | less
```

Ключевые values:

| Параметр | По умолчанию | Описание |
|----------|--------------|----------|
| `image.repository` | `ghcr.io/tech-beeline/beeatlas-vscode` | Образ |
| `image.tag` | `latest` | Тег (`feat-*`, `sha-*`, semver) |
| `password` / `existingSecret` | `""` | Пароль IDE; без одного из них чарт не рендерится |
| `workspace` | `workspace` | Каталог проектов внутри `/home/vscode` (и внутри PVC) |
| `persistence.enabled` / `existingClaim` | `true` / `""` | PVC для `/home/vscode` или готовый PVC |
| `persistence.size` | `5Gi` | Размер создаваемого PVC |
| `resources` | requests `100m`/`200Mi`, limits `500m`/`1000Mi` | Лимиты пода: по умолчанию 5× от requests, переопределяются целиком |
| `service.type` / `nodePort` | `ClusterIP` / — | Доступ к IDE |
| `ingress.enabled` | `false` | Ingress (class `nginx`, WebSocket-таймауты 3600 с) |

### Публикация чарта

Workflow [`.github/workflows/helm.yml`](.github/workflows/helm.yml) на каждый push в `main`/`feat/**`,
git-тег и вручную: `helm lint`, рендер всех вариантов values, `helm package` и `helm push` в
`oci://ghcr.io/<owner>/charts` (`GITHUB_TOKEN`, права `packages: write`).

Версия чарта: `<version из Chart.yaml>-<short sha>` (например `0.1.0-3f1fecb`) — уникальна на каждый коммит,
поэтому прежние версии не перезаписываются; при push git-тега версия — ровно имя тега.
Пакет чарта в GHCR по умолчанию приватный: чтобы `helm pull`/`helm install` работали анонимно,
в настройках пакета `charts/beeatlas-vscode` нужно выставить видимость **Public** (как для образа).

Что учесть:

- `fsGroup` работает для `emptyDir` и блочных CSI (local-path, EBS/Ceph RBD и т.п.). Для NFS обычно нет —
  там владельца задаёт сервер;
- если том нельзя отдать uid 1000, без root остаётся только аварийный `/tmp`-режим (данные не сохраняются)
  либо подготовка каталогов отдельным Job под нужным SCC;
- `readOnlyRootFilesystem: true` допустим, если каталог данных, `workspace` и `/tmp` вынесены на writable-тома.

### Обновление расширения

1. Скачать новый `.vsix` с Open VSX и установить его в чистую папку:
   ```bash
   mkdir -p /tmp/ext
   docker run --rm -u root -v /tmp/ext:/home/vscode/.local/share/code-server/extensions \
     --entrypoint code-server ghcr.io/tech-beeline/beeatlas-vscode:latest \
     --extensions-dir /home/vscode/.local/share/code-server/extensions \
     --install-extension vimpelcom.c4-varp@<версия>
   ```
2. Заменить содержимое `vscode-extensions/` на `/tmp/ext` (должны остаться `extensions.json` и папка
   `vimpelcom.c4-varp-<версия>-universal`).
3. Пересобрать образ.

## CI

- **Smoke test** (`.github/workflows/compose-smoke.yml`) — на PR: сборка, запуск через `docker compose`,
  HTTP-проверки и UI-проверка в настоящем браузере, логи и скриншоты в artifact.
- **Build and Publish Docker Image** (`.github/workflows/image.yml`) — на push в `main`, semver-теги и вручную:
  сборка `linux/amd64` + `linux/arm64` и пуш в `ghcr.io/<owner>/<repo>` с тегами `<git describe>` и `latest`.

## Смоук-тесты

```bash
PASSWORD=my_secure_password ./scripts/smoke.sh
```

Скрипт собирает образ, поднимает `docker compose` и проверяет:

| Слой | Проверки (`scripts/smoke-http.sh`) |
|------|-------------------------------------|
| HTTP | `/healthz` = 200; `/` без сессии редиректит на `/login`; неверный пароль отвергается; верный выдаёт `code-server-session`; с сессией отдаётся workbench |
| Расширение | `vimpelcom.c4-varp@<версия из extensions.json>` установлено, файлы на месте, нет `.obsolete`, `extensions.autoCheckUpdates=false`, в логах нет обращений к маркетплейсу |

| Слой | Проверки (`scripts/ui-smoke.mjs`, Chrome + puppeteer-core) |
|------|-------------------------------------------------------------|
| UI | логин через форму, загрузка workbench, расширение видно в панели Extensions, `smoke.dsl` открывается с языком **C4**, команды расширения доступны в палитре команд |

| Слой | Проверки (`scripts/smoke-persistence.sh`) |
|------|--------------------------------------------|
| Персистентность | каталог расширений — rw-монтаж с хоста; «обновлённая» версия (9.9.9) появилась на хосте; после перезапуска контейнера активна именно она, а не запечённая в образе; `entrypoint.sh` не перезаписал смонтированные расширения; исходная папка восстановлена (сверка md5) |

Опции: `KEEP=1` — оставить контейнеры запущенными, `SKIP_BUILD=1` — без пересборки,
`SKIP_UI=1` — только HTTP-часть, `SKIP_PERSISTENCE=1` — без проверки персистентности расширений,
`CHROME_PATH=/path/to/chrome` или `CDP_URL=http://127.0.0.1:9222`.
Логи и скриншоты складываются в `logs/`.

## Использование в инфраструктуре

В `beeatlas-fdm-infrastructure` сервис `web-ide` подключается готовым образом:

```yaml
  web-ide:
    image: ghcr.io/tech-beeline/beeatlas-vscode:latest
    container_name: web-ide
    ports:
      - "8088:8080"
    environment:
      - PASSWORD=my_secure_password
      - WORKSPACE=workspace
    volumes:
      - ./workspace:/home/vscode/workspace
      - ./web-ide/vscode-extensions:/home/vscode/.local/share/code-server/extensions
      - ./certs:/certs:ro
```
