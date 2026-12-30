# Сборка патча Modrinth App 0.25.1 из исходников

В комплект входит только патч и инструкция; полный upstream-репозиторий Modrinth App (~355 МБ) не поставляется. Ниже — проверенный на машине сборки путь, которым получен exe из `payload\Modrinth App.exe`.

## Что лежит в `source\`

- `modrinth-app-0.25.1-custom.patch` — единый git-патч против тега `v0.25.1` (52 файла: модификации, удаления и новые файлы, включая бинарные: изображение кота, шрифт Bad Script, `authlib-injector-1.2.8.jar`).
- `modified-files.txt` — список изменённых/добавленных/удалённых файлов (`git diff --name-status`).
- `authlib-injector\` — исходный код стороннего компонента authlib-injector 1.2.8 (тег `v1.2.8`, коммит `5437f5b`), включён для соблюдения AGPLv3; это отдельный проект, патч его не изменяет, в сборке используется официальный jar.

## База

- Репозиторий: <https://github.com/modrinth/code>
- Тег: `v0.25.1`
- Коммит: `40db6f53103793ff08b8b725e09094a7091bba91`
- ОС сборки: Windows x64 (Windows 10/11).
- `patch.json` этой сборки: версия патча `1.0.0`, версия приложения `0.25.1`, SHA-256 exe `02E08630D4A86AD13E5BFEC851956E4E52CB6D0905243B9678C3152071DC39B0`, размер 56 672 256 байт, оригинал 0.25.1 — `8989432EB1DC0794C373ED15302EDDA581C3DA99E9AA24CA7563D9E78B2633D4` (57 628 256 байт).

## Инструменты, с которыми собиралась эта версия

Сборка проверялась в окружении:

- Node.js 26.13.0, pnpm 12.31.0 (см. `packageManager` в `package.json`; использованная версия новее указанной там);
- Rust 1.95.0 (`x86_64-pc-windows-msvc`), Cargo 1.95.0; линковка через `rust-lld` по конфигурации репозитория;
- JDK 17 (Eclipse Adoptium 17.0.19.10) — `JAVA_HOME` указывал на него во время сборки Rust;
- Visual Studio Build Tools / MSVC и Windows SDK, необходимые Rust на Windows;
- WebView2 Runtime (входит в Windows 10/11) для запуска Tauri-приложения;
- Git для применения патча.

Другие версии Node/Rust/JDK могут собрать рабочий exe, но **хеш может отличаться**. Для установки через этот комплект `patch.json` и `payload\Modrinth App.exe` должны соответствовать друг другу; при пересборке обновите `patch.json`, `SHA256SUMS.txt` и отчёт.

## Шаги

### 1. Получить исходники и применить патч

```powershell
cd C:\dev
git clone https://github.com/modrinth/code.git modrinth-code
cd modrinth-code
git checkout v0.25.1
git rev-parse HEAD
# должно быть: 40db6f53103793ff08b8b725e09094a7091bba91
git apply --binary "C:\путь\к\комплекту\source\modrinth-app-0.25.1-custom.patch"
git status --short
```

Патч должен примениться без ошибок и без интерактивных запросов. Проверить применимость без изменений: `git apply --check --binary <патч>`.

### 2. Проверить картинку кота (необязательно)

Патч уже добавляет `apps/app-frontend/src/assets/images/cat-card.jpg` — оригинальную заглушку CC0-1.0, которую импортирует `promotion.vue`. Дополнительных действий не требуется. Если хотите свою картинку 270×151, замените этот файл до сборки; при публикации изменений укажите её происхождение и лицензию.

### 3. Установить зависимости

```powershell
pnpm install --frozen-lockfile
```

Нужен доступ к npm-реестру (или заранее заполненный pnpm-store). На машине сборки использовался уже подготовленный кэш пакетов и `node_modules`.

### 4. Собрать фронтенд (отдельным запуском)

```powershell
$env:NODE_OPTIONS = "--max-old-space-size=6144"   # при необходимости; сборка на 16 ГБ RAM шла с запасом
pnpm turbo run build --filter=@modrinth/app-frontend
```

Скрипт `build` у `@modrinth/app-frontend` — это `vue-tsc --noEmit && vite build`. В логе успешной сборки: `built in 9.40s`, `Tasks: 3 successful, 3 total` (также собирается зависимость `@modrinth/api-client`).

**Важно:** первый комбинированный запуск фронтенда и Rust в одном процессе завершился нехваткой памяти Vite (`out-of-memory`). Фронтенд и Rust собирались по отдельности; не запускайте их одновременно на машине с 16 ГБ RAM.

### 5. Собрать exe (Tauri / Rust)

```powershell
$env:JAVA_HOME = "C:\Program Files\Eclipse Adoptium\jdk-17.0.19.10-hotspot"
$env:CARGO_BUILD_JOBS = "1"       # на машине сборки было мало свободной RAM; увеличьте при запасе памяти
$env:RUSTUP_TOOLCHAIN = "1.95.0"
$env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16"
$env:CARGO_PROFILE_RELEASE_LTO = "thin"

# RUSTFLAGS перекрывает target.*.rustflags из .cargo/config.toml, поэтому /STACK указан явно.
# --remap-path-prefix убирает абсолютные пути сборочной машины из артефактов; путь подставьте свой.
$src = (Get-Location).Path
$env:RUSTFLAGS = "-C link-args=/STACK:16777220 --remap-path-prefix=$src=/src --remap-path-prefix=$env:USERPROFILE=build"

# Необязательно: собственный OAuth client id Ely.by вместо публичного fallback.
# $env:ELYBY_CLIENT_ID = "<ваш client id>"

cargo build --release -p theseus_gui --locked
```

На машине сборки команда выполнялась с `--offline` (все крейты уже были в cargo-кэше), с `CARGO_BUILD_JOBS=1`, LTO `thin` и указанными `RUSTFLAGS`. На чистой машине `--offline` нужно убрать — Cargo скачает зависимости по `Cargo.lock`. Предупреждения `theseus` о неиспользуемых полях/функциях в логе — ожидаемые dead-code предупреждения, не ошибка сборки.

Ожидаемый результат: `target\release\theseus_gui.exe`; успешный лог заканчивается строкой `Finished release profile`. В этой сборке размер exe — 56 672 256 байт, SHA-256 `02E08630D4A86AD13E5BFEC851956E4E52CB6D0905243B9678C3152071DC39B0`.

Проверьте, что в собранном exe нет абсолютных путей сборочной машины (в строках `rustc`/Cargo и путях cargo-кэша). `--remap-path-prefix=$env:USERPROFILE=build` заменяет их префиксом `build`; если ваш `CARGO_HOME` или `RUSTUP_HOME` расположены вне профиля пользователя, добавьте для них отдельные `--remap-path-prefix`.

### 6. Упаковать exe в комплект

```powershell
$out = "C:\путь\к\комплекту\payload\Modrinth App.exe"
Copy-Item -LiteralPath "target\release\theseus_gui.exe" -Destination $out -Force
Get-FileHash -LiteralPath $out -Algorithm SHA256
Get-Item -LiteralPath $out | Select-Object Length
```

Проверьте SHA-256 и размер по `patch.json` (`sha256`, `size`). Компаньоны рядом с exe не нужны: фронтенд, шрифт, изображение кота и authlib-injector встроены в exe; приложению нужен только установленный WebView2 Runtime.

## Как это соотносится с установщиком

`install.cmd` заменяет **только** `Modrinth App.exe` в папке установленного официального приложения 0.25.1. При сборке нового exe с другим хешем:

1. замените `payload\Modrinth App.exe` и при необходимости `patch.json` (`sha256`, `size`, `built_at`, версию патча);
2. проверьте `original_sha256`/`original_size` для новой базовой версии;
3. заново создайте `SHA256SUMS.txt`;
4. выполните чистый прогон `install --dry-run`, `install --yes --no-launch`, `verify`, `restore --original` на тестовой копии.

## Изменённые файлы

Полный список — `modified-files.txt`. Кратко: 52 файла, включая фронтенд (`apps/app-frontend`), Rust-бэкенд (`packages/app-lib`), Tauri-обвязку (`apps/app`), `packages/api-client`, новые файлы учётных записей/модального окна, шрифт, изображение и jar. Удалены рекламные/аналитические модули (`ads.js`, `SurveyPopup.vue`, GeoIP и т. п.). Подробности по каждому требованию — в отчёте сборки.

## Примечания по лицензиям

Сборка основана на GPLv3-only коде Modrinth App; при передаче exe третьим лицам необходимо соблюдать GPL и уведомления из `licenses\`. authlib-injector распространяется под AGPLv3 + исключение; его исходники включены в `source\authlib-injector\`. Брендинг Modrinth не лицензирован; сборка не является официальным продуктом Modrinth. См. `licenses\README.md`.
