(() => {
  const original = 'https://github.com/houleixx/PicSee/releases/latest/download/PicSee.dmg';
  const proxy = 'https://picsee.pages.dev/download/PicSee.dmg';
  if (!window.AbortController) return;
  let busy = false;
  for (const link of document.querySelectorAll('a[href="' + proxy + '"]')) {
    link.addEventListener('click', async event => {
      if (event.defaultPrevented || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button) return;
      event.preventDefault();
      if (busy) return;
      busy = true;
      const label = link.textContent;
      link.textContent = document.documentElement.lang === 'en' ? 'Downloading…' : '正在下载…';
      const controller = new AbortController();
      let timeout = setTimeout(() => controller.abort(), 12000);
      try {
        const response = await fetch(proxy, {
          credentials: 'omit', redirect: 'error', signal: controller.signal, referrerPolicy: 'no-referrer',
        });
        if (response.status !== 200 || response.headers.get('Content-Type') !== 'application/octet-stream') {
          throw new Error();
        }
        clearTimeout(timeout);
        timeout = setTimeout(() => controller.abort(), 90000);
        const blob = await response.blob();
        const size = response.headers.get('Content-Length');
        // Reject incomplete downloads and HTML error pages returned with a 200 status.
        if ((size && Number(size) !== blob.size) || blob.size < 512 ||
            await blob.slice(-512, -508).text() !== 'koly') throw new Error();
        const save = document.createElement('a');
        save.href = URL.createObjectURL(blob);
        const disposition = response.headers.get('Content-Disposition');
        save.download = /filename="(PicSee-\d+\.\d+\.\d+\.dmg)"/.exec(disposition)?.[1] || 'PicSee.dmg';
        save.click();
        setTimeout(() => URL.revokeObjectURL(save.href), 60000);
      } catch {
        location.assign(original);
      } finally {
        clearTimeout(timeout);
        link.textContent = label;
        busy = false;
      }
    });
  }
})();
