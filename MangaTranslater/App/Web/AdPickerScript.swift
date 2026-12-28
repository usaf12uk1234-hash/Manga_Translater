//
//  AdPickerScript.swift
//  MangaTranslater
//
//  추가(2026-12): 화면에서 누른 광고를 찾아 숨기는 스크립트.
//
//  화면 전체에 투명한 막을 씌우고 누른 자리의 요소를 찾는다. 막이 없으면 광고가 눌려 다른 사이트로 넘어간다.
//

enum AdPickerScript {

    /// 한 번 누를 때까지 기다린다. 그만두면 null, 숨길 수 없는 곳이면 빈 selector.
    ///
    /// `isSpecific` 은 다음에 와도 같은 광고를 가리킬 만큼 뚜렷한지다. 자리 순서로만 찾은 요소를 저장하면
    /// 같은 사이트의 다른 쪽에서 만화를 숨길 수 있다.
    static let pick = #"""
    if (window.__adPickCancel) window.__adPickCancel();
    return await new Promise(resolve => {
      const cover = document.createElement('div');
      cover.style.cssText = 'all:initial;display:block;position:fixed;inset:0;width:100vw;height:100vh;'
        + 'z-index:2147483647;cursor:pointer;background:rgba(90,70,200,0.10)';
      const finish = value => {
        cover.remove();
        window.removeEventListener('pagehide', cancel);
        window.__adPickCancel = null;
        window.__adPickCover = null;
        resolve(value);
      };
      const cancel = () => finish(null);
      const area = node => { const box = node.getBoundingClientRect(); return box.width * box.height; };
      const isRoot = node => !node || node === document.body || node === document.documentElement;

      // 광고를 감싼 빈 상자까지 고른다. 다른 내용이 함께 든 상자로는 올라가지 않는다.
      const widen = start => {
        let node = start;
        for (;;) {
          const parent = node.parentElement;
          if (isRoot(parent)) return node;
          const own = area(node), outer = area(parent);
          if (outer < own * 0.9 || outer > own * 1.3) return node;
          const hasMore = [...parent.childNodes].some(child => child !== node
            && (child.nodeType === 3 ? child.data.trim() !== '' : child.nodeType === 1 && area(child) > 0));
          if (hasMore) return node;
          node = parent;
        }
      };

      // 숫자가 길게 든 이름은 열 때마다 바뀌는 경우가 많다.
      const isStable = name => name.length < 60 && !/\d{3,}/.test(name);
      const describe = node => {
        const parts = [];
        let isSpecific = false;
        for (let current = node; !isRoot(current); current = current.parentElement) {
          if (current.id && isStable(current.id)
              && document.querySelectorAll('#' + CSS.escape(current.id)).length === 1) {
            parts.unshift('#' + CSS.escape(current.id));
            if (current === node) isSpecific = true;
            return { selector: parts.join(' > '), isSpecific };
          }
          const names = [...current.classList].filter(isStable).slice(0, 4);
          let part = CSS.escape(current.localName) + names.map(name => '.' + CSS.escape(name)).join('');
          if (current === node && names.length > 0) isSpecific = true;
          const siblings = [...(current.parentElement ? current.parentElement.children : [])]
            .filter(other => other.localName === current.localName);
          if (siblings.length > 1) part += ':nth-of-type(' + (siblings.indexOf(current) + 1) + ')';
          parts.unshift(part);
        }
        return { selector: ['body', ...parts].join(' > '), isSpecific };
      };

      cover.addEventListener('click', event => {
        event.preventDefault();
        event.stopPropagation();
        cover.style.display = 'none';
        const target = document.elementFromPoint(event.clientX, event.clientY);
        const host = location.hostname;
        if (isRoot(target)) return finish({ host, selector: '', isSpecific: false });
        const node = widen(target);
        const found = describe(node);
        const matches = document.querySelectorAll(found.selector);
        if (matches.length !== 1 || matches[0] !== node) found.isSpecific = false;
        window.__adPickHidden = window.__adPickHidden || [];
        window.__adPickHidden.push([
          node, node.style.getPropertyValue('display'), node.style.getPropertyPriority('display')
        ]);
        node.style.setProperty('display', 'none', 'important');
        // 창(dialog)은 숨기기만 하면 뒤쪽 화면이 계속 눌리지 않는다. 닫아야 하므로 저장할 수도 없다.
        if (modal && (node === modal || node.contains(modal))) {
          modal.close();
          found.isSpecific = false;
        }
        finish({ host, ...found });
      });
      window.addEventListener('pagehide', cancel);
      window.__adPickCancel = cancel;
      window.__adPickCover = cover;
      // 창(dialog)이 떠 있으면 그 밖은 눌리지 않으므로 창 안에 넣는다.
      const modal = [...document.querySelectorAll('dialog[open]')].filter(box => box.matches(':modal')).pop();
      (modal || document.documentElement).appendChild(cover);
      // 맨 앞에 뜨는 광고보다도 위에 놓는다.
      try { cover.popover = 'manual'; cover.showPopover(); } catch (e) {}
    });
    """#

    static let cancel = "if (window.__adPickCancel) window.__adPickCancel();"

    /// 마지막에 숨긴 것을 다시 보인다.
    static let undo = #"""
    const last = (window.__adPickHidden || []).pop();
    if (!last) return;
    const [node, value, priority] = last;
    if (value) node.style.setProperty('display', value, priority); else node.style.removeProperty('display');
    """#
}
