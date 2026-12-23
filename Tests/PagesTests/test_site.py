"""Release-safe and link-integrity checks for the static product site."""
import hashlib
import unittest
from html.parser import HTMLParser
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree

from scripts import generate_product_pages

ROOT = Path(__file__).resolve().parents[2] / 'docs'
PAGES = [ROOT / 'index.html', ROOT / 'ru' / 'index.html']
GUIDES = ['multi-monitor-rdp-macos.html', 'server-to-server-sftp-macos.html']
ALL_PAGES = PAGES + [page.parent / 'guides' / guide for page in PAGES for guide in GUIDES]
SECTIONS = ['product', 'displays', 'workspace', 'tools', 'download', 'cloud', 'teams', 'security', 'guides', 'about']
RELEASE = 'https://github.com/PastFly/Selective-Remote/releases/latest'

class Tags(HTMLParser):
    def __init__(self):
        super().__init__()
        self.tags = []
        self.links = []
        self.link = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        self.tags.append((tag, attrs))
        if tag == 'a':
            self.link = attrs
            self.text = []

    def handle_data(self, data):
        if self.link is not None:
            self.text.append(data.strip())

    def handle_endtag(self, tag):
        if tag == 'a':
            self.links.append((self.link, ' '.join(self.text)))
            self.link = None

class SiteTests(unittest.TestCase):
    def parsed(self, path):
        p=Tags(); p.feed(path.read_text()); return p

    def test_both_locales_have_full_story_and_local_switch(self):
        for page, lang, other in [(PAGES[0], 'en', '/Selective-Remote/ru/'), (PAGES[1], 'ru', '/Selective-Remote/')]:
            with self.subTest(page=page):
                tags=self.parsed(page).tags
                html=next(a for t,a in tags if t=='html')
                self.assertEqual(html.get('lang'),lang)
                ids=[a.get('id') for t,a in tags if a.get('id')]
                self.assertEqual([i for i in ids if i in SECTIONS],SECTIONS)
                self.assertGreaterEqual(sum(t == 'a' and a.get('href') == '#displays' for t, a in tags), 2)
                self.assertTrue(any(t=='a' and a.get('href')==other and a.get('hreflang') for t,a in tags))
                self.assertTrue(any(t=='a' and 'brand' in a.get('class','').split() and a.get('href')==('/Selective-Remote/ru/' if lang=='ru' else '/Selective-Remote/') for t,a in tags))
                self.assertTrue(any(t=='a' and a.get('href')=='#main' for t,a in tags))
                self.assertFalse(any(t=='a' and 'README' in a.get('href','') for t,a in tags))

    def test_downloads_point_to_latest_published_release(self):
        for page in ALL_PAGES:
            with self.subTest(page=page):
                tags=self.parsed(page).tags
                downloads=[a for t,a in tags if t=='a' and 'download' in a.get('class','').split()]
                self.assertGreaterEqual(len(downloads),2)
                self.assertTrue(all(a.get('href')==RELEASE for a in downloads))
                content = page.read_text()
                for stale in ('v0.31.0', 'coming in 0.32', 'скоро в 0.32'):
                    self.assertNotIn(stale, content.lower())
                self.assertNotIn('releases/download/v0.32', content)
                self.assertFalse(any(a.get('http-equiv','').lower()=='refresh' for t,a in tags))

    def test_language_link_names_cover_both_visible_labels(self):
        for page in ALL_PAGES:
            with self.subTest(page=page):
                links = [(a, text) for a, text in self.parsed(page).links if a.get('class') == 'lang']
                self.assertEqual(len(links), 1)
                attrs, text = links[0]
                language = attrs['hreflang']
                name = {'ru': 'Русский', 'en': 'English'}[language]
                self.assertEqual(text, f'{name} {language.upper()}')
                self.assertEqual(attrs['aria-label'], f'{name} ({language.upper()})')

    def test_download_section_and_external_release_have_distinct_labels(self):
        for page in PAGES:
            with self.subTest(page=page):
                links = self.parsed(page).links
                local, = [text.rstrip(' ↓') for a, text in links if a['href'] == '#download']
                external = [text.rstrip(' ↗') for a, text in links if a['href'] == RELEASE]
                self.assertTrue(local)
                self.assertNotIn(local, external)

    def test_local_links_images_and_alt_text(self):
        for page in ALL_PAGES:
            with self.subTest(page=page):
                tags=self.parsed(page).tags
                for tag, attrs in tags:
                    if tag=='img':
                        self.assertTrue(attrs.get('alt'))
                        self.assertTrue(attrs.get('width') and attrs.get('height'))
                    for key in ('href','src','poster'):
                        link=attrs.get(key,'')
                        if not link or link.startswith(('mailto:','tel:','http:','https:','data:')): continue
                        path=unquote(urlsplit(link).path)
                        target = page if not path else page.parent / path
                        if path.startswith('/Selective-Remote/'):
                            target = ROOT / path[len('/Selective-Remote/'):]
                        if target.is_dir():
                            target = target / 'index.html'
                        self.assertTrue(target.is_file(), f'{page}: broken {key}={link}')
                        if urlsplit(link).fragment:
                            self.assertIn(urlsplit(link).fragment, [a.get('id') for _, a in self.parsed(target).tags])
                text=page.read_text()
                self.assertNotIn('images/connection-center.png',text)
                self.assertNotIn('images/forwarding-manager.png',text)

    def test_guides_and_accessibility_hooks(self):
        css=(ROOT/'site.css').read_text()
        self.assertIn('prefers-reduced-motion',css)
        self.assertIn(':focus-visible',css)
        for page in PAGES:
            tags=self.parsed(page).tags
            links=[a.get('href') for t,a in tags if t=='a']
            self.assertTrue(any('multi-monitor-rdp-macos.html' in (u or '') for u in links))
            self.assertTrue(any('server-to-server-sftp-macos.html' in (u or '') for u in links))
            self.assertTrue(any(t=='nav' and a.get('aria-label') for t,a in tags))
            self.assertTrue(any(t=='button' and a.get('aria-controls')=='site-menu' for t,a in tags))

    def test_generator_reproduces_checked_in_pages_and_sitemap(self):
        with TemporaryDirectory() as out:
            generate_product_pages.generate(Path(out))
            for page in ALL_PAGES + [ROOT / 'sitemap.xml']:
                self.assertEqual((Path(out) / page.relative_to(ROOT)).read_bytes(), page.read_bytes(),
                                 f'Regenerate {page.name} with scripts/generate_product_pages.py')

    def test_guide_language_switch_and_canonicals(self):
        site = 'https://pastfly.github.io/Selective-Remote/'
        urls = []
        for page in ALL_PAGES:
            with self.subTest(page=page):
                tags = self.parsed(page).tags
                slug = page.relative_to(ROOT).as_posix().removesuffix('index.html')
                lang, other = ('ru', 'en') if slug.startswith('ru/') else ('en', 'ru')
                other_slug = slug.removeprefix('ru/') if lang == 'ru' else 'ru/' + slug
                urls.append(site + slug)
                self.assertIn(('html', {'lang': lang}), tags)
                self.assertEqual(sum(tag == 'h1' for tag, _ in tags), 1)
                self.assertIn(site + slug, [a['href'] for t, a in tags if t == 'link' and a.get('rel') == 'canonical'])
                self.assertIn(site + other_slug, [a['href'] for t, a in tags
                                                  if t == 'link' and a.get('hreflang') == other])
                self.assertIn('/Selective-Remote/' + other_slug, [a['href'] for t, a in tags
                                                                if t == 'a' and a.get('hreflang') == other])
                if page in PAGES:
                    for guide in GUIDES:
                        self.assertIn('/Selective-Remote/' + slug + 'guides/' + guide,
                                      [a['href'] for t, a in tags if t == 'a'])
        self.assertCountEqual(urls, [e.text for e in ElementTree.parse(ROOT / 'sitemap.xml').findall('.//{*}loc')])

    def test_release_and_display_example_match_each_locale(self):
        for page, lang in zip(PAGES, ['en', 'ru']):
            html = page.read_text()
            self.assertIn('0.32.17 (213)', html)
            self.assertIn('datetime="2026-12-21"', html)
            self.assertIn('releases/tag/v0.32.17', html)
            self.assertIn('CHANGELOG_EN.md' if lang == 'en' else 'CHANGELOG.md', html)
            self.assertIn(f'docs/FEATURES-{lang.upper()}.md', html)
            self.assertIn('two of three physical displays' if lang == 'en' else 'два из трёх физических экранов', html)
            self.assertIn('Example layout' if lang == 'en' else 'Пример конфигурации', html)
            self.assertEqual(html.count('class="monitor"'), 2)
            self.assertEqual(html.count('class="laptop"'), 1)

    def test_no_unverified_capture_is_presented_as_the_current_app(self):
        # Only 0.32.0 and 0.32.13 have paired, reviewed assets. Use a labelled diagram
        # until new window-only captures in both locales have documented provenance.
        for page in ALL_PAGES:
            self.assertNotIn('images/demo-', page.read_text())
            self.assertFalse(any(tag in ('img', 'picture', 'video') for tag, _ in self.parsed(page).tags))
        self.assertNotIn('images/demo-', (ROOT / 'site.css').read_text())

    def test_archived_real_capture_assets_are_present_and_distinct(self):
        digests = []
        for lang in ['en', 'ru']:
            captures = list((ROOT / 'images').glob(f'demo-03213-{lang}-*.webp'))
            self.assertEqual(len(captures), 6)
            for path in captures:
                data = path.read_bytes()
                self.assertGreater(len(data), 20_000, f'{path}: capture is unexpectedly small')
                self.assertEqual(data[:4], b'RIFF', f'{path}: invalid WebP signature')
                self.assertEqual(data[8:12], b'WEBP', f'{path}: invalid WebP signature')
                digests.append(hashlib.sha256(data).digest())
        self.assertEqual(len(set(digests)), len(digests))

if __name__=='__main__': unittest.main()
