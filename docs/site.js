(() => {
  const sections = new Set(['product', 'workspace', 'displays', 'tools', 'download', 'cloud', 'teams', 'security', 'guides', 'about']);
  document.querySelectorAll('a[hreflang]').forEach(link => {
    const base = link.getAttribute('href');
    link.addEventListener('click', () => {
      const section = window.location.hash.slice(1);
      link.setAttribute('href', sections.has(section) ? `${base}#${section}` : base);
    });
  });
  const button = document.querySelector('[aria-controls="site-menu"]');
  const menu = document.getElementById('site-menu');
  if (!button || !menu) return;
  const isOpen = () => button.getAttribute('aria-expanded') === 'true';
  const setOpen = open => {
    button.setAttribute('aria-expanded', String(open));
    menu.dataset.open = String(open);
  };
  button.addEventListener('click', () => {
    setOpen(!isOpen());
    if (isOpen()) menu.querySelector('a[href]')?.focus();
  });
  menu.addEventListener('click', event => {
    const link = event.target.closest('a[href]');
    if (!link || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    setOpen(false);

    const { origin, pathname, search } = window.location;
    if (link.origin !== origin || link.pathname !== pathname || link.search !== search || (link.target && link.target !== '_self')) return;
    const section = document.getElementById(link.hash.slice(1));
    if (!section) return;
    if (!section.hasAttribute('tabindex')) section.setAttribute('tabindex', '-1');
    section.focus({ preventScroll: true });
  });
  document.addEventListener('click', event => {
    if (isOpen() && !button.contains(event.target) && !menu.contains(event.target)) setOpen(false);
  });
  document.addEventListener('focusin', event => {
    if (isOpen() && event.target !== button && !menu.contains(event.target)) setOpen(false);
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && isOpen()) {
      setOpen(false);
      button.focus({ preventScroll: true });
    }
  });
  window.matchMedia('(min-width: 851px)').addEventListener('change', event => {
    if (event.matches) setOpen(false);
  });
  const header = button.closest('.site-header');
  if (header) header.dataset.menuReady = 'true';
})();
