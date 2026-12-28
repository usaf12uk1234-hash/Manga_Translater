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
      // 아직 덜 받은 그림은 크기가 0이다.
      if ([child, ...child.querySelectorAll('*')]
        .some(item => area(item) > 0 || item.matches('img, iframe, canvas, video'))) return true;
      const range = document.createRange();
      range.selectNodeContents(child);
      return [...range.getClientRects()].some(box => box.width * box.height > 0);
    };
    const target = document.elementFromPoint(left, top);
    if (isRoot(target)) return null;

    // popup, banner 는 만화 창이나 표지의 이름으로도 쓰여 넣지 않는다.
    // 숫자가 길게 든 이름은 열 때마다 바뀌는 경우가 많다.
    const isStable = name => name.length < 60 && !/\d{3,}/.test(name);
    const adWords = new Set(['ad', 'ads', 'adv', 'advert', 'advertisement', 'advertising', 'adsense', 'adsbygoogle',
      'adbox', 'adwrap', 'adarea', 'sponsor', 'sponsored']);
    const isAdName = name => name.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().split(/[^a-z]+/)
      .some(word => adWords.has(word));

    const stableNames = item => [item.id, ...[...item.classList].filter(isStable).slice(0, 4)]
      .filter(name => name && isStable(name));
    // 여러 내용이 든 상자의 빈 곳을 눌렀으면, 광고 상자가 아닌 한 만화까지 숨길 수 있다.
    // 창(dialog)은 그림이 여럿이면 만화 창으로 본다. 창 바깥을 눌러도 창이 눌린 것으로 나온다.
    const count = target.localName === 'dialog'
      ? target.querySelectorAll('img, iframe, canvas, video').length
      : [...target.childNodes].filter(isShown).length;
    if (count > 1 && !stableNames(target).some(isAdName)) return null;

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

    // 이름에 광고라고 적힌 상자: 그 자리의 상자를 가리킨다. 광고라고 적힌 이름은 선택자에 꼭 남긴다.
    const byName = () => {
      if (!stableNames(node).some(isAdName)) return '';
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

    // 누른 자리의 링크나 창이 다른 사이트의 것일 때: 상자가 아니라 똑같은 주소의 링크만 가리킨다.
    // 만화 그림을 두는 사이트일 수도 있어, 사이트 이름에 광고라고 적혀 있을 때만 그 사이트 전체를 가리킨다.
    const byLink = () => {
      const site = host => host.split('.').slice(-2).join('.');
      const link = target.closest('a[href], iframe[src]');
      if (!link) return '';
      // 링크 안에 누른 것 말고 다른 내용이 있으면 함께 숨겨지므로 쓰지 않는다.
      for (let item = target; item !== link; item = item.parentElement) {
        if ([...item.parentElement.childNodes].some(child => child !== item && isShown(child))) return '';
      }
      const name = link.localName === 'a' ? 'href' : 'src';
      const raw = link.getAttribute(name);
      // 사이트 이름이 없는 주소는 다른 쪽에서 다른 곳을 가리킬 수 있다.
      if (!/^(https?:)?\/\//i.test(raw) || /[\n\r\f]/.test(raw)) return '';
      let url;
      try { url = new URL(raw, document.baseURI); } catch (e) { return ''; }
      if (site(url.hostname) === site(location.hostname)) return '';
      // 만화 그림에도 같은 광고 링크를 걸어 두는 사이트가 있다. 더 큰 것이나 덜 받은 그림(임시 그림 포함)이 함께 걸리면 쓰지 않는다.
      const size = Math.max(area(link), area(target));
      const isSafe = selector => [...document.querySelectorAll(selector)].every(other => other === link
        || ([other, ...other.querySelectorAll('*')].every(item => area(item) <= size * 1.5)
          && [...other.querySelectorAll('img')].every(image => image.complete && image.naturalWidth > 2)));
      const start = raw.match(/^(?:https?:)?\/\/([^\/?#]+)\//i);
      if (start && start[1] === url.hostname && isAdName(url.hostname)) {
        const whole = link.localName + '[' + name + '^="' + start[0] + '"]';
        if (isSafe(whole)) return whole;
      }
      const exact = link.localName + '[' + name + '="' + raw.replace(/["\\]/g, '\\$&') + '"]';
      return isSafe(exact) ? exact : '';
    };

    // 만화 보는 창 안의 광고를 눌렀을 때 창까지 닫지 않게, 다른 그림이 남아 있으면 광고만 숨긴다.
    const hasOtherMedia = box => [...box.querySelectorAll('img, iframe, canvas, video')]
      .some(item => !node.contains(item) && !item.contains(node));
    const modal = [...document.querySelectorAll('dialog[open]')]
      .find(box => box.matches(':modal') && (node.contains(box) || (box.contains(node) && !hasOtherMedia(box))));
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
    const hidden = window.__adPickHidden || [];
    if (hidden.length === 0) return true;
    const [node, value, priority, modal] = hidden[hidden.length - 1];
    if (value) node.style.setProperty('display', value, priority); else node.style.removeProperty('display');
    if (modal && modal.isConnected && !modal.open) modal.showModal();
    // 되돌리다 실패하면 남겨 두어 다시 되돌릴 수 있게 한다.
    hidden.pop();
    return true;
    """#
}
