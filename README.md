<p align="center"><img src="docs/favicon.svg" width="56" height="56" alt=""></p>

<h1 align="center">Selective Remote</h1>

<p align="center">SSH, RDP, SFTP и туннели в одном приложении для Mac.</p>

<p align="center">
  <strong><a href="#установка">Скачать для Mac</a></strong> ·
  <a href="https://pastfly.github.io/Selective-Remote/ru/">Сайт</a> ·
  <a href="https://cloud.pastfly.ru/">Cloud</a> ·
  <a href="README_EN.md">English</a>
</p>

<p align="center"><sub>Community · Apple silicon · macOS 15+ · Лицензия MIT</sub></p>

![Список демонстрационных хостов и настройки подключения SSH в Selective Remote](docs/images/demo-032-ru-hosts-hero.webp)

*Снимок приложения версии 0.32.0 (163) с демонстрационными данными.*

## Подключения и инструменты

- **Подключения.** SSH, RDP, Telnet и Serial. Профили, группы, теги и избранное помогают найти нужный хост.
- **Терминал и команды.** Вкладки, разделение на панели, Snippets для SSH и локального терминала.
- **Файлы и туннели.** Двухпанельный SFTP для передачи файлов между Mac и сервером или между двумя серверами. Управление SSH-туннелями и диагностика подключений.
- **RDP на нескольких дисплеях.** Выберите мониторы Mac и задайте их порядок для каждого профиля.

<details>
<summary>Терминал, SFTP и настройка дисплеев RDP</summary>

![Вкладки терминала и библиотека Snippets](docs/images/demo-032-ru-terminal.webp)

![Двухпанельное рабочее пространство SFTP с демонстрационными файлами](docs/images/demo-032-ru-sftp.webp)

![Выбор двух мониторов в профиле RDP](docs/images/demo-032-ru-rdp-displays.webp)

</details>

[Все возможности](docs/FEATURES-RU.md) · [RDP на нескольких мониторах](https://pastfly.github.io/Selective-Remote/ru/guides/multi-monitor-rdp-macos.html) · [SFTP между серверами](https://pastfly.github.io/Selective-Remote/ru/guides/server-to-server-sftp-macos.html)

## Синхронизация через Cloud

**Personal Vault** синхронизирует хосты, учётные данные и Snippets между доверенными Mac и браузерами. **Team Vaults** поддерживают общие данные, приглашения и роли. Центр синхронизации показывает состояние Vault и помогает проверить конфликты и доступ устройств. Доступность синхронизации зависит от настроек Cloud и прав аккаунта.

Данные Vault шифруются на устройстве. Selective Remote использует Связку ключей macOS, проверяет ключи SSH-хостов и шифрует полные локальные резервные копии. Для локальной работы аккаунт Cloud не требуется.

[Открыть Cloud](https://cloud.pastfly.ru/) · [Архитектура Cloud](docs/cloud-v0.32-architecture.md) · [Политика безопасности](SECURITY.md)

## Установка

**GitHub Latest · Community 0.32.20 (267) · 31 декабря 2026**

**Gatekeeper заблокировал первый запуск сборки 267.** В тесте на macOS 26.6.2 мы скачали DMG через Safari с локального сервера (127.0.0.1). Система автоматически пометила файл как загруженный из сети. Подпись ad hoc, без нотарификации Apple. Сохраните рабочую копию и не обходите защиту macOS.

1. Скачайте DMG для Apple silicon со страницы [0.32.20 (267)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.20). Требуется macOS 15 или новее.
2. Сверьте SHA-256 с файлом контрольной суммы рядом с DMG.
3. Закройте Selective Remote, откройте DMG и перетащите **Selective Remote** в папку «Программы».

В отдельном тесте мы установили сборку 267 напрямую из DMG в /Applications. С разрешением «Локальная сеть» на одном виртуальном экране проверили подключение по RDP в локальной сети, ввод с клавиатуры, переподключение и выход из сеанса.

В подписанном канале Stable остаётся версия [0.32.17 (213)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.17). Приложение также может предложить скачать версию с GitHub для ручной установки.

Предыдущий предрелиз [0.32.20 (265)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.20-preview.265). Подключение по RDP на 265 не проверяли.

[История изменений](CHANGELOG.md) · [Сборка из исходников](BUILD-RU.md) · [Telegram](https://t.me/SelectiveRemoteApp) · [Поддержать проект](SUPPORT.md)
