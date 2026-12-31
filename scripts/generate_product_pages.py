"""Generate both public Pages locales offline, including the two setup guides."""

import json
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / 'docs'
BASE = '/Selective-Remote/'
ORIGIN = 'https://pastfly.github.io'
REPO = 'https://github.com/PastFly/Selective-Remote'
CLOUD = 'https://cloud.pastfly.ru/'
# GitHub Latest can move independently of the Stable channel.
VERSION = '0.32.20'
BUILD = '267'
DOWNLOAD = f'{REPO}/releases/tag/v{VERSION}'
PUBLISHED = '2026-12-31'
STABLE_VERSION = '0.32.17'
STABLE_BUILD = '213'
STABLE = f'{REPO}/releases/tag/v{STABLE_VERSION}'
STABLE_PUBLISHED = '2026-12-21'
PRERELEASE_VERSION = '0.32.20'
PRERELEASE_BUILD = '265'
PRERELEASE_PUBLISHED = '2026-12-31'
GUIDES = {
    'rdp': 'guides/multi-monitor-rdp-macos.html',
    'sftp': 'guides/server-to-server-sftp-macos.html',
}


def home(lang):
    return BASE + ('ru/' if lang == 'ru' else '')


def shell(lang, title, description, content, path=''):
    def t(en, ru):
        return ru if lang == 'ru' else en

    other = t('ru', 'en')
    switch = t('Русский', 'English')
    download_section = (home(lang) if path else '') + '#download'
    download_label = t('Download for Mac', 'Скачать для Mac')
    url = ORIGIN + home(lang) + path
    links = [
        ('displays', t('Displays', 'Мониторы')),
        ('tools', 'SSH &amp; SFTP'),
        ('cloud', 'Cloud'),
        ('guides', t('Guides', 'Руководства')),
    ]
    nav = ''.join(f'<a href="{home(lang) if path else ""}#{key}">{text}</a>' for key, text in links)
    structured = {
        '@context': 'https://schema.org',
        '@type': 'TechArticle' if path else 'SoftwareApplication',
        'name': title if path else 'Selective Remote',
        'inLanguage': lang, 'url': url, 'description': description,
    }
    if not path:
        structured.update(applicationCategory='UtilitiesApplication', operatingSystem='macOS 15+ (Apple silicon)',
                          softwareVersion=VERSION, datePublished=PUBLISHED, downloadUrl=DOWNLOAD,
                          license=f'{REPO}/blob/main/LICENSE')
    return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{escape(title)}</title>
<meta name="description" content="{escape(description)}">
<link rel="canonical" href="{url}">
<link rel="alternate" hreflang="en" href="{ORIGIN}{home('en')}{path}">
<link rel="alternate" hreflang="ru" href="{ORIGIN}{home('ru')}{path}">
<meta property="og:type" content="{'article' if path else 'website'}">
<meta property="og:url" content="{url}">
<meta property="og:title" content="{escape(title)}">
<meta property="og:description" content="{escape(description)}">
<script type="application/ld+json">{json.dumps(structured, ensure_ascii=False)}</script>
<link rel="icon" href="{BASE}favicon.svg" type="image/svg+xml">
<link rel="stylesheet" href="{BASE}site.css">
<script src="{BASE}site.js" defer></script>
</head>
<body>
<a class="skip" href="#main">{t('Skip to content', 'К содержанию')}</a>
<header class="site-header">
  <div class="wrap header-inner">
    <a class="brand" href="{home(lang)}">Selective Remote</a>
    <nav class="site-nav" aria-label="{t('Main navigation', 'Главное меню')}">{nav}</nav>
    <a class="lang" href="{home(other)}{path}" hreflang="{other}" lang="{other}" aria-label="{switch} ({other.upper()})"><span>{switch}</span><b>{other.upper()}</b></a>
    <a class="button primary download header-download" href="{download_section}">{download_label}</a>
    <button class="menu-button" type="button" aria-controls="site-menu" aria-expanded="false" aria-label="{t('Menu', 'Меню')}">☰</button>
  </div>
  <nav class="menu-panel" id="site-menu" data-open="false" aria-label="{t('Navigation', 'Навигация')}">{nav}<a href="{REPO}">GitHub</a></nav>
</header>
<main id="main" tabindex="-1">
{content}
</main>
<footer class="wrap site-footer">
  <a class="brand" href="{home(lang)}">Selective Remote</a>
  <a href="{REPO}">GitHub</a>
  <a href="{REPO}/blob/main/LICENSE">MIT</a>
  <a href="{REPO}/blob/main/SUPPORT.md">{t('Support the project', 'Поддержать проект')}</a>
  <a href="https://t.me/SelectiveRemoteApp">Telegram</a>
  <a class="download" href="{download_section}">{download_label}</a>
</footer>
</body>
</html>
"""


def page(lang):
    def t(en, ru):
        return ru if lang == 'ru' else en

    title = t('Selective Remote — multi-monitor RDP, SSH and SFTP for Mac',
              'Selective Remote — RDP на нескольких мониторах, SSH и SFTP для Mac')
    description = t('Use two external displays for one Windows session over RDP. Keep SSH, SFTP and your Mac apps on the MacBook screen.',
                    'Выберите два внешних монитора для одного сеанса Windows по RDP. Оставьте SSH, SFTP и приложения Mac на экране MacBook.')
    features = f'{REPO}/blob/main/docs/FEATURES-{lang.upper()}.md'
    changes = f'{REPO}/blob/main/CHANGELOG{t("_EN", "")}.md'
    prerelease = f'{REPO}/releases/tag/v{PRERELEASE_VERSION}-preview.{PRERELEASE_BUILD}'
    body = f"""<section id="product" class="hero" aria-labelledby="product-title">
  <div class="wrap">
    <p class="eyebrow">Selective Remote Community · macOS</p>
    <h1 id="product-title">{t('Windows on two displays.', 'Windows на двух мониторах.')} <span>{t('macOS on your MacBook.', 'macOS на экране MacBook.')}</span></h1>
    <p class="lead">{t('Choose two of three physical displays for one RDP session. Keep SSH, SFTP and your calls on the MacBook screen.', 'Выберите два из трёх физических экранов для одного сеанса RDP. На MacBook оставьте SSH, SFTP и видеозвонки.')}</p>
    <div class="actions">
      <a class="button primary" href="#download">{t('Download for Mac', 'Скачать для Mac')} <span aria-hidden="true">↓</span></a>
      <a class="button secondary" href="#displays">{t('Choose displays', 'Как выбрать мониторы')}</a>
    </div>
    <p class="compat">Apple silicon · macOS 15+<span>{t('No account needed for local use', 'Для локальной работы аккаунт не нужен')}</span></p>
    <figure class="topology">
      <div class="devices" aria-hidden="true">
        <div class="monitor"><div class="screen"><span>01</span><b>Windows</b><small>RDP</small></div></div>
        <div class="monitor"><div class="screen"><span>02</span><b>Windows</b><small>RDP</small></div></div>
        <div class="laptop"><div class="screen"><span>03</span><b>macOS</b><small>MacBook</small></div></div>
      </div>
      <figcaption>{t('Example layout · Two external displays for RDP, built-in display for the Mac', 'Пример конфигурации · Два внешних монитора для RDP, встроенный экран для Mac')}</figcaption>
    </figure>
  </div>
</section>
<section id="displays" class="wrap split">
  <div>
    <p class="eyebrow">{t('Physical displays', 'Физические мониторы')}</p>
    <h2>{t('Choose which displays Windows uses.', 'Выберите экраны для Windows.')}</h2>
    <a class="link" href="{home(lang)}{GUIDES['rdp']}">{t('Multi-monitor RDP guide', 'Настройка RDP на нескольких мониторах')} →</a>
  </div>
  <ol class="steps">
    <li>{t('Connect both monitors. Check that macOS sees three separate displays in extended desktop mode.', 'Подключите оба монитора. Убедитесь, что macOS видит три отдельных экрана в режиме расширенного рабочего стола.')}</li>
    <li>{t('In your RDP profile, open Displays and quality. Use Show Numbers to identify the monitors and select only the two external ones.', 'В профиле RDP откройте «Мониторы и качество». Нажмите «Показать номера» и отметьте только два внешних монитора.')}</li>
    <li>{t('Choose the primary display, check the Windows layout and connect in full screen.', 'Назначьте основной монитор, проверьте расположение экранов в Windows и подключитесь в полноэкранном режиме.')}</li>
  </ol>
</section>
<section class="paper" id="workspace">
  <div class="wrap band">
    <p class="eyebrow">{t('Local workspace', 'Локальное рабочее пространство')}</p>
    <h2>{t('Work on your Mac while Windows stays in view.', 'Работайте на Mac, пока Windows остаётся перед глазами.')}</h2>
    <div class="tools" id="tools">
      <article><h3>SSH</h3>
        <p>{t('Watch logs in one pane and run a command in another. Save commands you use often as snippets.', 'Смотрите журнал в одной панели терминала и выполняйте команды в другой. Частые команды сохраните как сниппеты.')}</p>
        <a class="link" href="{features}">{t('Explore the Mac app', 'Возможности приложения')} →</a>
      </article>
      <article><h3>SFTP</h3>
        <p>{t('Open a server in each pane and drag a folder between them. Files pass through a temporary copy on your Mac.', 'Откройте два сервера в соседних панелях и перетащите папку из одной в другую. Файлы передаются через временную копию на Mac.')}</p>
        <a class="link" href="{home(lang)}{GUIDES['sftp']}">{t('Transfer files between servers', 'Передача файлов между серверами')} →</a>
      </article>
      <article><h3>{t('SSH tunnels', 'SSH-туннели')}</h3>
        <p>{t('Open an internal web dashboard in your Mac browser through a local port forward. Check active sessions in Connection Center.', 'Откройте внутреннюю панель управления в браузере Mac через проброс локального порта. Активные сеансы видны в Центре подключений.')}</p>
        <a class="link" href="{features}#forwarding-manager">{t('Port forwarding', 'Проброс портов')} →</a>
      </article>
    </div>
  </div>
</section>
<section class="wrap split" id="download">
  <div>
    <p class="eyebrow">Selective Remote Community · GitHub Latest</p>
    <h2>{t('Download for Mac', 'Скачать для Mac')}</h2>
    <p class="version">{VERSION} ({BUILD}) · <time datetime="{PUBLISHED}">{t('December 31, 2026', '31 декабря 2026')}</time></p>
    <p>Apple silicon · {t('macOS 15 or later', 'macOS 15 или новее')}</p>
    <p><strong>{t('Gatekeeper blocked the first launch of build 267.', 'Gatekeeper заблокировал первый запуск сборки 267.')}</strong> {t('In our macOS 26.6.2 test, Safari downloaded the DMG from a local server (127.0.0.1) and macOS applied quarantine automatically. This build has an ad hoc signature and no Apple notarization. Keep your working copy and leave macOS security protections in place.', 'В тесте на macOS 26.6.2 мы скачали DMG через Safari с локального сервера (127.0.0.1). Система автоматически пометила файл как загруженный из сети. Подпись ad hoc, без нотарификации Apple. Сохраните рабочую копию и не обходите защиту macOS.')}</p>
    <div class="actions">
      <a class="button primary download" href="{DOWNLOAD}">{t('Download', 'Скачать')} {VERSION} ({BUILD}) ↗</a>
      <a class="link" href="{changes}">{t('Changelog', 'История изменений')} →</a>
    </div>
    <aside class="prerelease" aria-labelledby="prerelease-title">
      <p class="eyebrow">{t('Previous preview', 'Предыдущий предрелиз')} · <time datetime="{PRERELEASE_PUBLISHED}">{t('Dec 31, 2026', '31 декабря 2026')}</time></p>
      <h3 id="prerelease-title"><a href="{prerelease}">{t('SFTP and SSH', 'SFTP и SSH')} <span>· {PRERELEASE_VERSION} ({PRERELEASE_BUILD}) ↗</span></a></h3>
      <p>{t('<strong>Live RDP was not tested on 265.</strong> The DMG and SHA-256 are on GitHub.', '<strong>Подключение по RDP на 265 не проверяли.</strong> DMG и SHA-256 доступны на GitHub.')}</p>
      <p>{t('SFTP keeps the original file until its replacement finishes downloading. Retry starts over. Quitting closes SFTP connections through Jump while independent SSH sessions stay open.', 'При замене файла по SFTP оригинал сохраняется до конца скачивания. Повтор начинается заново. При выходе соединения SFTP через Jump закрываются, независимые сеансы SSH продолжают работать.')}</p>
      <details>
        <summary>{t('SFTP transfers and Worksets', 'Передачи SFTP и Рабочие наборы')}</summary>
        <p>{t('After a download the list refreshes without changing the folder, filter, sort order and selection. Press ⌘K to preview a workset and choose a connection.', 'После скачивания список обновляется. Папка, фильтр, сортировка и выделение сохраняются. Нажмите ⌘K, чтобы открыть рабочий набор и выбрать подключение.')}</p>
        <p>{t('<strong>Keep both</strong> saves a separate copy. <strong>Skip</strong> leaves a matching file out of the queue. Both check transfers in other tabs and files hidden by the filter. If another transfer used that path, choose a new name before retrying.', 'При совпадении имён выберите «<strong>Сохранить оба</strong>» для отдельной копии или «<strong>Пропускать</strong>», чтобы не добавлять файл в очередь. Оба варианта учитывают передачи в других вкладках и файлы, скрытые фильтром. Если путь уже занят другой передачей, перед повтором выберите новое имя.')}</p>
      </details>
      <details>
        <summary>{t('Local RDP in 0.32.19 (243)', 'Локальный RDP в 0.32.19 (243)')}</summary>
        <p>{t('In one macOS 26.6.2 test, RDP failed from /Applications even with Local Network access enabled. From ~/Applications it worked after permission and retry. The cause remains unknown.', 'В одном тесте на macOS 26.6.2 подключение из /Applications не удалось даже при включённом доступе к локальной сети. Из ~/Applications подключение удалось после разрешения доступа и повторной попытки. Причина пока неизвестна.')}</p>
      </details>
    </aside>
  </div>
  <div class="install">
    <h3>{t('Manual installation (ARM64)', 'Установка вручную (ARM64)')}</h3>
    <p>{t('Download the DMG and its SHA-256 file from the same release. Verify the checksum, quit Selective Remote, then drag the app into Applications in Finder.', 'Скачайте DMG и файл SHA-256 из одного релиза. Сверьте контрольную сумму, закройте Selective Remote и перетащите приложение из образа в «Программы» через Finder.')}</p>
    <p>{t('In a separate test, we installed build 267 directly from the DMG into /Applications. With Local Network access enabled, we verified a local RDP connection on one virtual display, keyboard input, reconnection and session exit.', 'В отдельном тесте мы установили сборку 267 напрямую из DMG в /Applications. С разрешением «Локальная сеть» на одном виртуальном экране проверили подключение по RDP в локальной сети, ввод с клавиатуры, переподключение и выход из сеанса.')}</p>
    <p class="version">{t('The signed Stable feed still points to', 'В подписанном канале Stable остаётся версия')} <a href="{STABLE}">{STABLE_VERSION} ({STABLE_BUILD})</a> · <time datetime="{STABLE_PUBLISHED}">{t('December 21, 2026', '21 декабря 2026')}</time></p>
    <p>{t('The app may also offer a manual download from GitHub.', 'Приложение также может предложить скачать версию с GitHub для ручной установки.')}</p>
  </div>
</section>
<section class="optional" id="cloud"><div class="wrap split">
  <div>
    <p class="eyebrow">{t('Optional service', 'По желанию')}</p>
    <h2>Selective Remote Cloud</h2>
    <p>{t('Use the app locally without a Cloud account. Sign in when you need sync between trusted devices.', 'Для работы на Mac аккаунт Cloud не нужен. Войдите, если хотите синхронизировать данные между доверенными устройствами.')}</p>
    <a class="button secondary" href="{CLOUD}">{t('Open Cloud', 'Открыть Cloud')} ↗</a>
  </div>
  <div class="vaults">
    <h3>Personal Vault</h3>
    <p>{t('Keep your hosts, credentials and snippets in sync. Opening your personal records may require a separate confirmation after sign-in.', 'Синхронизируйте хосты, учётные данные и сниппеты. После входа для открытия личных записей может потребоваться отдельное подтверждение.')}</p>
    <h3 id="teams">Team Vault</h3>
    <p>{t('Share connections with invited teammates. Each member’s role determines what they can change.', 'Делитесь подключениями с приглашёнными участниками команды. Права на изменения зависят от роли.')}</p>
    <p id="security">{t('Vault contents are encrypted on your device.', 'Содержимое Vault шифруется на устройстве.')} <a href="{REPO}/blob/main/SECURITY.md">{t('Security policy', 'Политика безопасности')}</a></p>
  </div>
</div></section>
<section class="wrap split" id="guides">
  <div><p class="eyebrow">{t('Documentation', 'Документация')}</p><h2>{t('Step-by-step guides', 'Руководства')}</h2></div>
  <div class="guide-links">
    <a href="{home(lang)}{GUIDES['rdp']}">{t('Set up multi-monitor RDP', 'Настроить RDP на нескольких мониторах')} →</a>
    <a href="{home(lang)}{GUIDES['sftp']}">{t('Copy files between SFTP servers', 'Передать файлы между серверами по SFTP')} →</a>
    <a href="{features}">{t('All features and quick start', 'Все возможности и быстрый старт')} ↗</a>
    <a id="about" href="{REPO}">{t('Source code on GitHub', 'Исходный код на GitHub')} ↗</a>
  </div>
</section>"""
    return shell(lang, title, description, body)


def guide_page(lang, topic):
    def t(en, ru):
        return ru if lang == 'ru' else en

    if topic == 'rdp':
        title = t('Multi-monitor RDP on macOS', 'RDP на нескольких мониторах Mac')
        description = t('Use two external displays for Windows and keep the MacBook display local.',
                        'Подключите два внешних монитора к сеансу Windows и оставьте экран MacBook для macOS.')
        steps = [
            t('Connect two external monitors. Your Mac and its adapters must support both while the built-in display is active. Set up an extended desktop in macOS so each screen can be selected separately.',
              'Подключите два внешних монитора. Mac и адаптеры должны поддерживать оба монитора при включённом экране ноутбука. Настройте расширенный рабочий стол в macOS, чтобы выбирать каждый экран отдельно.'),
            t('Open or create an RDP profile. In Displays and quality, find Physical Displays and click Show Numbers. Match each number to the screen on your desk.',
              'Откройте или создайте профиль RDP. В разделе «Мониторы и качество» найдите «Физические мониторы» и нажмите «Показать номера». Сопоставьте номера с экранами на столе.'),
            t('Select the two external displays and leave the MacBook screen unselected. Open the context menu on the display where you want the Windows taskbar and choose Make Primary.',
              'Отметьте только два внешних монитора. Откройте контекстное меню монитора, на котором нужна панель задач Windows, и нажмите «Сделать основным».'),
            t('Check Virtual Windows Layout. If you arrange displays manually, keep their edges touching without overlapping. In Scale and Window, choose Full Screen. Save the profile and connect.',
              'Проверьте раздел «Виртуальная схема для Windows». При ручной расстановке совместите края мониторов без перекрытия. В разделе «Масштаб и окно» выберите полноэкранный режим. Сохраните профиль и подключитесь.'),
        ]
        tip = t('Move a window between the two external screens. The built-in display should still show your Mac desktop. If a monitor is missing, check macOS Displays, refresh the list in the profile and reconnect. The Windows host must also allow multiple monitors.',
                'Переместите окно между внешними мониторами. На встроенном экране должен остаться рабочий стол Mac. Если монитор отсутствует, проверьте дисплеи в macOS, обновите список в профиле и подключитесь заново. На стороне Windows также должна быть разрешена работа с несколькими мониторами.')
    else:
        title = t('Server-to-server SFTP on Mac', 'Передача файлов между серверами по SFTP')
        description = t('Copy files between two servers using a temporary copy on your Mac.',
                        'Перенесите файлы между серверами через временную копию на Mac.')
        steps = [
            t('Make sure your Mac has enough space for the temporary copy. Use a source account with read access and a destination account with write access.',
              'Убедитесь, что на Mac достаточно места для временной копии. На исходном сервере нужны права на чтение, на целевом — на запись.'),
            t('Open SFTP. In the first pane, choose a saved SSH profile or connect to a temporary server. Open the source folder.',
              'Откройте SFTP. В первой панели выберите сохранённый профиль SSH или подключитесь к временному серверу. Откройте папку с исходными файлами.'),
            t('Connect the other pane to the destination server. Check the server and folder names on both sides, then drag the selected files to the destination pane.',
              'Во второй панели подключитесь к целевому серверу. Проверьте названия серверов и пути к папкам с обеих сторон, затем перетащите выбранные файлы в целевую панель.'),
            t('Keep the Mac connected while the transfer queue downloads from the source and uploads to the destination. The servers do not need each other’s credentials.',
              'Оставьте Mac подключённым к сети. В очереди передач дождитесь загрузки с первого сервера на Mac, а затем отправки со своего Mac на второй сервер. Серверам не нужны учётные данные друг друга.'),
        ]
        tip = t('Check the transfer queue for errors and compare the file names and sizes in the destination folder before removing any originals.',
                'Убедитесь, что в очереди передач нет ошибок. Сверьте имена и размеры файлов в целевой папке, прежде чем удалять исходные файлы.')
    items = '\n'.join(f'    <li>{step}</li>' for step in steps)
    body = f"""<article class="wrap guide">
  <a class="back" href="{home(lang)}#guides">← {t('All guides', 'Все руководства')}</a>
  <h1>{title}</h1>
  <p class="lead">{description}</p>
  <ol class="steps">
{items}
  </ol>
  <h2>{t('Check your setup', 'Проверка результата')}</h2>
  <p>{tip}</p>
  <a class="link" href="{home(lang)}#download">{t('Install Selective Remote', 'Установить Selective Remote')} →</a>
</article>"""
    return shell(lang, f'{title} — Selective Remote', description, body, GUIDES[topic])


def generate(root=ROOT):
    urls = []
    for lang in ('en', 'ru'):
        target = root / ('ru' if lang == 'ru' else '')
        (target / 'guides').mkdir(parents=True, exist_ok=True)
        (target / 'index.html').write_text(page(lang), encoding='utf-8')
        urls.append(ORIGIN + home(lang))
        for topic, path in GUIDES.items():
            (target / path).write_text(guide_page(lang, topic), encoding='utf-8')
            urls.append(ORIGIN + home(lang) + path)
    entries = ''.join(f'  <url><loc>{url}</loc></url>\n' for url in urls)
    (root / 'sitemap.xml').write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        + entries + '</urlset>\n', encoding='utf-8')


if __name__ == '__main__':
    generate()
