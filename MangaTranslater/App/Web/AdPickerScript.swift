//
//  AdPickerScript.swift
//  MangaTranslater
//
//  추가(2026-12): 화면에서 누른 자리의 광고를 찾아 숨기는 스크립트.
//
//  누르는 것은 앱이 웹 화면 위에 씌운 막이 받고(`AdPickingCover`), 여기에는 좌표만 넘어온다.
//  페이지가 누르기를 가로채거나 거짓으로 만들어 낼 수 없다.
//

enum AdPickerScript {

    /// 인자 x, y: 웹 화면 왼쪽 위에서 잰 자리. 숨길 수 없는 곳이면 null.
    ///
    /// `selector` 는 다음에 와도 같은 광고만 가리킬 때만 준다. 자리 순서나 흔한 이름만으로 저장하면
    /// 같은 사이트의 다른 쪽에서 만화를 숨길 수 있다.
    static let pick = #"""
    const view = window.visualViewport;
    const left = x / (view ? view.scale : 1) + (view ? view.offsetLeft : 0);
    const top = y / (view ? view.scale : 1) + (view ? view.offsetTop : 0);
    const isRoot = node => !node || node === document.body || node === document.documentElement;
    const area = node => { const box = node.getBoundingClientRect(); return box.width * box.height; };
    // 상자 자신은 크기가 없어도(display: contents 등) 안의 것이 보일 수 있다.
    const isShown = child => {
      if (child.nodeType !== 1) return child.nodeType === 3 && child.data.trim() !== '';
      if ([child, ...child.querySelectorAll('*')].some(item => area(item) > 0)) return true;
      const range = document.createRange();
      range.selectNodeContents(child);
      return [...range.getClientRects()].some(box => box.width * box.height > 0);
    };
    const target = document.elementFromPoint(left, top);
    if (isRoot(target)) return null;

    // 광고를 감싼 빈 상자까지 고른다. 다른 내용이 함께 든 상자로는 올라가지 않는다.
    let node = target;
    for (;;) {
      const parent = node.parentElement;
      if (isRoot(parent)) break;
      const own = area(node), outer = area(parent);
      if (outer < own * 0.9 || outer > own * 1.3) break;
      if ([...parent.childNodes].some(child => child !== node && isShown(child))) break;
      node = parent;
    }

    // popup 은 만화 보는 창의 이름으로도 쓰여 넣지 않는다.
    // 숫자가 길게 든 이름은 열 때마다 바뀌는 경우가 많다.
    const isStable = name => name.length < 60 && !/\d{3,}/.test(name);
    const adWords = new Set(['ad', 'ads', 'adv', 'advert', 'advertisement', 'advertising', 'adsense', 'adsbygoogle',
      'adbox', 'adwrap', 'adarea', 'banner', 'banners', 'sponsor', 'sponsored']);
    const isAdName = name => name.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().split(/[^a-z]+/)
      .some(word => adWords.has(word));

    // 이름에 광고라고 적힌 상자: 그 자리의 상자를 가리킨다. 광고라고 적힌 이름은 선택자에 꼭 남긴다.
    const byName = () => {
      const ownNames = [node.id, ...[...node.classList].filter(isStable).slice(0, 4)].filter(name => name && isStable(name));
      if (!ownNames.some(isAdName)) return '';
      const parts = [];
      let current = node;
      for (; !isRoot(current); current = current.parentElement) {
        const names = [...current.classList].filter(isStable).slice(0, 4)
          .map(name => '.' + CSS.escape(name)).join('');
        const id = current.id && isStable(current.id) ? '#' + CSS.escape(current.id) : '';
        if (id && document.querySelectorAll(id).length === 1) {
          parts.unshift(id + (current === node ? names : ''));
          break;
        }
        let part = CSS.escape(current.localName) + (current === node ? id : '') + names;
        const siblings = [...(current.parentElement ? current.parentElement.children : [])]
          .filter(other => other.localName === current.localName);
        if (siblings.length > 1) part += ':nth-of-type(' + (siblings.indexOf(current) + 1) + ')';
        parts.unshift(part);
      }
      if (isRoot(current)) parts.unshift('body');
      const selector = parts.join(' > ');
      const matches = document.querySelectorAll(selector);
      return matches.length === 1 && matches[0] === node ? selector : '';
    };

    // 다른 사이트로 가는 링크나 다른 사이트의 창: 상자가 아니라 똑같은 주소의 링크만 가리킨다.
    // 만화 그림을 두는 사이트일 수도 있어, 사이트 이름에 광고라고 적혀 있을 때만 그 사이트 전체를 가리킨다.
    const byLink = () => {
      const site = host => host.split('.').slice(-2).join('.');
      const found = new Set();
      const inside = [node, ...node.querySelectorAll('a[href], iframe[src]')];
      // 감싼 링크는 고른 것 말고 다른 내용이 없을 때만 쓴다.
      const around = node.closest('a[href]');
      let isAlone = !!around;
      for (let item = node; isAlone && item !== around; item = item.parentElement) {
        isAlone = ![...item.parentElement.childNodes].some(child => child !== item && isShown(child));
      }
      for (const item of isAlone ? [around, ...inside] : inside) {
        const name = { a: 'href', iframe: 'src' }[item.localName];
        if (!name || !item.getAttribute(name)) continue;
        let url;
        try { url = new URL(item.getAttribute(name), document.baseURI); } catch (e) { continue; }
        if (!/^https?:$/.test(url.protocol) || !/^[a-z0-9.-]+$/.test(url.hostname)) continue;
        if (site(url.hostname) === site(location.hostname)) continue;
        const raw = item.getAttribute(name);
        const start = raw.match(/^(?:https?:)?\/\/([^\/?#]+)\//i);
        if (start && start[1] === url.hostname && isAdName(url.hostname)) {
          found.add(item.localName + '[' + name + '^="' + start[0] + '"]');
        }
        else if (!/[\n\r\f]/.test(raw)) found.add(item.localName + '[' + name + '="' + raw.replace(/["\\]/g, '\\$&') + '"]');
      }
      return found.size > 0 && found.size <= 3 ? [...found].join(', ') : '';
    };

    const modal = [...document.querySelectorAll('dialog[open]')]
      .find(box => box.matches(':modal') && (box.contains(node) || node.contains(box)));
    // 창(dialog)은 숨기기만 하면 뒤쪽 화면이 계속 눌리지 않는다. 닫아야 하므로 저장할 수 없다.
    const selector = modal ? '' : (byName() || byLink());

    window.__adPickHidden = window.__adPickHidden || [];
    window.__adPickHidden.push([
      node, node.style.getPropertyValue('display'), node.style.getPropertyPriority('display'), modal || null
    ]);
    node.style.setProperty('display', 'none', 'important');
    if (modal) modal.close();
    return { host: location.hostname, selector };
    """#

    /// 마지막에 숨긴 것을 다시 보인다.
    static let undo = #"""
    const last = (window.__adPickHidden || []).pop();
    if (!last) return true;
    const [node, value, priority, modal] = last;
    if (value) node.style.setProperty('display', value, priority); else node.style.removeProperty('display');
    if (modal && modal.isConnected && !modal.open) modal.showModal();
    return true;
    """#
}
