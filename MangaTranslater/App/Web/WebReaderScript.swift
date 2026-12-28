//
//  WebReaderScript.swift
//  MangaTranslater
//
//  추가(2026-12): 웹 페이지 안에서 만화 그림을 찾고 번역한 그림으로 바꾸는 스크립트.
//
//  페이지 자체의 스크립트와 섞이지 않는 별도 영역(WKContentWorld)에서 돈다.
//  다음에 번역할 그림은 앱이 물어볼 때마다 정하므로 항상 지금 보는 곳부터 번역된다.
//

enum WebReaderScript {

    static let messageName = "mangaTranslator"

    static let source = #"""
    (() => {
      if (window.__mangaTranslator) return;
      const token = Math.random().toString(36).slice(2);
      const records = new Map();
      const idOf = new WeakMap();
      let counter = 0;

      const wake = () => {
        try { window.webkit.messageHandlers.mangaTranslator.postMessage('wake'); } catch (e) {}
      };
      let timer = null;
      const wakeSoon = () => {
        if (timer) return;
        timer = setTimeout(() => { timer = null; wake(); }, 250);
      };

      const sourceOf = img => img.currentSrc || img.src || '';

      const visibleBox = img => {
        if (!img.complete || img.naturalWidth < 250 || img.naturalHeight < 250) return null;
        const ratio = img.naturalHeight / img.naturalWidth;
        if (ratio < 0.4) return null;
        const box = img.getBoundingClientRect();
        if (box.width < Math.min(240, window.innerWidth * 0.5) || box.height < 150) return null;
        return box;
      };

      const restore = record => {
        const img = record.img;
        for (const [node, name, value] of record.saved || []) {
          if (value === null) node.removeAttribute(name); else node.setAttribute(name, value);
        }
        if (record.shown && record.shown.startsWith('blob:')) URL.revokeObjectURL(record.shown);
        record.saved = null;
        record.shown = null;
      };

      // 페이지가 같은 자리에 다른 그림을 넣었으면 새 그림으로 본다.
      const recordOf = img => {
        const current = sourceOf(img);
        const known = records.get(idOf.get(img));
        if (known && current === known.shown) return known;
        if (known && current === known.source) {
          // 번역 그림을 넣었는데 페이지가 원본으로 되돌린 경우. 끝없이 반복하지 않도록 세 번까지만 다시 넣는다.
          if (known.shown) {
            if (known.shown.startsWith('blob:')) URL.revokeObjectURL(known.shown);
            known.shown = null;
            known.saved = null;
            if (++known.repeats <= 3) known.state = 'waiting';
          }
          return known;
        }
        if (known) {
          if (known.shown && known.shown.startsWith('blob:')) URL.revokeObjectURL(known.shown);
          records.delete(known.id);
        }
        const record = {
          id: token + '-' + (++counter), img, source: current,
          state: 'waiting', saved: null, shown: null, repeats: 0
        };
        records.set(record.id, record);
        idOf.set(img, record.id);
        return record;
      };

      const load = (img, url) => new Promise(resolve => {
        const finish = ok => {
          img.removeEventListener('load', onLoad);
          img.removeEventListener('error', onError);
          clearTimeout(limit);
          resolve(ok);
        };
        const onLoad = () => finish(true);
        const onError = () => finish(false);
        const limit = setTimeout(() => finish(img.complete && img.naturalWidth > 0), 5000);
        img.addEventListener('load', onLoad);
        img.addEventListener('error', onError);
        img.setAttribute('src', url);
      });

      window.__mangaTranslator = {
        next() {
          for (const [id, record] of records) {
            if (!record.img.isConnected) {
              if (record.shown && record.shown.startsWith('blob:')) URL.revokeObjectURL(record.shown);
              records.delete(id);
              idOf.delete(record.img);
            }
          }
          const height = window.innerHeight;
          let best = null, bestDistance = Infinity;
          for (const img of document.images) {
            const box = visibleBox(img);
            if (!box) continue;
            // 화면 아래로 세 화면, 위로 한 화면까지만 미리 번역한다.
            if (box.top > height * 4 || box.bottom < -height) continue;
            const record = recordOf(img);
            if (record.state !== 'waiting' || !record.source) continue;
            const distance = box.top > height ? box.top - height : (box.bottom < 0 ? height * 2 - box.bottom : 0);
            const score = distance * 10 + Math.max(0, box.top);
            if (score < bestDistance) { best = record; bestDistance = score; }
          }
          // 어느 페이지의 그림인지 함께 알린다. 이동 중에는 앱이 아는 주소와 다를 수 있다.
            return best ? { id: best.id, url: best.source, page: location.href } : null;
        },

        // 앱이 직접 받을 수 없는 그림(blob: 등)을 페이지 안에서 읽는다.
        async read(id) {
          const record = records.get(id);
          if (!record) return null;
          try {
            const canvas = document.createElement('canvas');
            canvas.width = record.img.naturalWidth;
            canvas.height = record.img.naturalHeight;
            canvas.getContext('2d').drawImage(record.img, 0, 0);
            const data = canvas.toDataURL('image/jpeg', 0.95);
            if (data.length > 100) return data.slice(data.indexOf(',') + 1);
          } catch (e) {}
          // 인터넷 주소를 여기서 다시 받으면 앱의 쿠키·주소 검사를 거치지 않는다. 페이지 안의 자료만 읽는다.
          if (!/^(blob|data):/i.test(record.source)) return null;
          try {
            const blob = await (await fetch(record.source)).blob();
            return await new Promise((resolve, reject) => {
              const reader = new FileReader();
              reader.onload = () => resolve(String(reader.result).split(',')[1] || null);
              reader.onerror = reject;
              reader.readAsDataURL(blob);
            });
          } catch (e) { return null; }
        },

        mark(id, state) {
          const record = records.get(id);
          if (record) record.state = state;
        },

        async show(id, base64) {
          const record = records.get(id);
          if (!record || sourceOf(record.img) !== record.source) return false;
          const img = record.img;
          const width = img.naturalWidth;
          const saved = [[img, 'src', img.getAttribute('src')], [img, 'srcset', img.getAttribute('srcset')]];
          if (img.parentElement && img.parentElement.tagName === 'PICTURE') {
            for (const node of img.parentElement.querySelectorAll('source')) {
              saved.push([node, 'srcset', node.getAttribute('srcset')]);
            }
          }
          const hadSet = saved.some(([, name, value]) => name === 'srcset' && value !== null);
          // srcset 을 떼면 원래 크기 계산이 달라지므로 크기를 정해 준다.
          if (hadSet && !img.hasAttribute('width')) saved.push([img, 'width', null]);
          record.saved = saved;
          record.state = 'done';

          const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
          const candidates = [
            () => URL.createObjectURL(new Blob([bytes], { type: 'image/jpeg' })),
            () => 'data:image/jpeg;base64,' + base64
          ];
          for (const make of candidates) {
            const url = make();
            record.shown = url;
            for (const [node, name] of saved) if (name === 'srcset') node.removeAttribute('srcset');
            if (hadSet && !img.hasAttribute('width')) img.setAttribute('width', width);
            const loaded = await load(img, url);
            // 기다리는 사이 번역을 껐으면(reset) 원본으로 되돌린다.
            if (records.get(id) !== record) { restore(record); return false; }
            if (loaded) return true;
            if (url.startsWith('blob:')) URL.revokeObjectURL(url);
            // 기다리는 사이 페이지가 그림을 바꿨으면 건드리지 않는다.
            if (sourceOf(img) !== url) { record.saved = null; record.shown = null; return false; }
          }
          restore(record);
          return false;
        },

        reset() {
          for (const record of records.values()) {
            if (record.shown && sourceOf(record.img) === record.shown) restore(record);
            idOf.delete(record.img);
          }
          records.clear();
        }
      };

      addEventListener('scroll', wakeSoon, { passive: true, capture: true });
      addEventListener('resize', wakeSoon);
      addEventListener('pageshow', wakeSoon);
      document.addEventListener('load', e => { if (e.target && e.target.tagName === 'IMG') wakeSoon(); }, true);
      new MutationObserver(wakeSoon).observe(document.documentElement, {
        childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'srcset', 'class', 'style']
      });
      wakeSoon();
    })();
    """#
}
