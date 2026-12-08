// Paints this page's saved highlights inside the page with the CSS Custom Highlight API, so the
// browser keeps them under the page's own header and reply box and moves them as the page scrolls.
// The quote is found by its text and the words around it (whitespace and invisible characters
// ignored), as in reader-parser's source-page replay. Chat sites load and swap conversations without
// a page load, so paint is cleared the moment the address changes and found again as messages arrive.
(() => {
  const PREFIX = 'highlight-anything-';
  const COLOURS = {
    yellow: 'rgba(255, 214, 10, 0.38)', blue: 'rgba(10, 132, 255, 0.30)', green: 'rgba(48, 209, 88, 0.30)',
    orange: 'rgba(255, 159, 10, 0.32)', red: 'rgba(255, 69, 58, 0.30)', purple: 'rgba(191, 90, 242, 0.30)',
  };
  const ignored = /[\s​‌‍⁠﻿]/u;
  const fold = value => [...String(value || '')].filter(c => !ignored.test(c)).join('');
  const pageOf = url => url.split('#')[0];

  let page = pageOf(location.href);
  let anchors = [];
  let paintedIds = [];

  if (CSS.highlights && !document.getElementById('highlight-anything-style')) {
    const style = document.createElement('style');
    style.id = 'highlight-anything-style';
    style.textContent = Object.entries(COLOURS).map(([name, colour]) => `::highlight(${PREFIX}${name}) { background-color: ${colour}; }`).join('\n');
    (document.head || document.documentElement).append(style);
  }

  // The page's visible text as one string with whitespace taken out, and where each character came from.
  function textIndex() {
    const pieces = [], map = [];
    let visited = 0;
    const visit = (node, depth) => {
      if (++visited > 250000 || depth > 128) return false;
      if (node.nodeType === Node.ELEMENT_NODE && node.matches('script,style,noscript,textarea,input,[contenteditable]')) return true;
      if (node.nodeType === Node.TEXT_NODE) {
        const value = node.textContent;
        for (let offset = 0; offset < value.length;) {
          const character = String.fromCodePoint(value.codePointAt(offset));
          const end = offset + character.length;
          if (!ignored.test(character)) {
            pieces.push(character);
            const point = { node, start: offset, end };
            for (let unit = 0; unit < character.length; unit++) map.push(point);
            if (map.length > 2000000) return false;
          }
          offset = end;
        }
      }
      if (node.shadowRoot && !visit(node.shadowRoot, depth + 1)) return false;
      for (const child of node.childNodes) if (!visit(child, depth + 1)) return false;
      return true;
    };
    if (!document.body || !visit(document.body, 0)) return null;
    return { text: pieces.join(''), map };
  }

  // The one place the quote is, judged by how much of its surroundings match; none when tied.
  function find(index, anchor) {
    const quote = fold(anchor.quote);
    if (!index || !quote) return null;
    const before = fold(anchor.prefix), after = fold(anchor.suffix);
    let best = null, tied = false, count = 0, position = -1;
    while ((position = index.text.indexOf(quote, position + 1)) !== -1) {
      if (++count > 10000) return null;
      let left = 0, right = 0;
      while (left < before.length && position - left > 0 && index.text[position - left - 1] === before[before.length - left - 1]) left++;
      while (right < after.length && position + quote.length + right < index.text.length
        && index.text[position + quote.length + right] === after[right]) right++;
      const score = left + right;
      if (!best || score > best.score) { best = { position, score }; tied = false; }
      else if (score === best.score) tied = true;
    }
    if (!best || (count > 1 && (best.score === 0 || tied))) return null;
    const first = index.map[best.position], last = index.map[best.position + quote.length - 1];
    if (!first || !last) return null;
    const range = document.createRange();
    range.setStart(first.node, first.start);
    range.setEnd(last.node, last.end);
    return fold(range.toString()) === quote ? range : null;
  }

  function clear() {
    for (const name of Object.keys(COLOURS)) CSS.highlights?.delete(PREFIX + name);
  }

  function paint() {
    if (!CSS.highlights || !window.Highlight) return;
    const index = anchors.length ? textIndex() : null;
    const byColour = {};
    const ids = [];
    for (const anchor of anchors) {
      const range = find(index, anchor);
      if (!range) continue;
      (byColour[anchor.color] ||= []).push(range);
      ids.push(anchor.id);
    }
    clear();
    for (const [colour, ranges] of Object.entries(byColour)) {
      CSS.highlights.set(PREFIX + (COLOURS[colour] ? colour : 'yellow'), new Highlight(...ranges));
    }
    paintedIds = ids;
    report();
  }

  function report() {
    chrome.runtime.sendMessage({ type: 'painted', url: location.href, ids: paintedIds }).catch(() => {});
  }

  // True when every painted range is still in the page and still spells its quote.
  function stillPainted() {
    const ranges = Object.keys(COLOURS).flatMap(name => [...(CSS.highlights?.get(PREFIX + name) || [])]);
    if (ranges.length !== paintedIds.length) return false;
    try {
      return ranges.every(range => range.startContainer.isConnected && range.endContainer.isConnected && fold(range.toString()));
    } catch (_) {
      return false;
    }
  }

  async function load() {
    const asked = page;
    const reply = await chrome.runtime.sendMessage({ type: 'highlights', url: location.href }).catch(() => null);
    if (asked !== page) return; // the conversation changed while asking
    anchors = reply?.items || [];
    paint();
  }

  // New messages, or the page rebuilding the one a highlight was in.
  let pending = null;
  new MutationObserver(() => {
    if (pending || !anchors.length) return;
    pending = setTimeout(() => {
      pending = null;
      if (!stillPainted() || paintedIds.length < anchors.length) paint();
    }, 250);
  }).observe(document.documentElement, { childList: true, characterData: true, subtree: true });

  // The address changing without a page load: another conversation. Its old paint goes at once.
  function checkAddress() {
    const now = pageOf(location.href);
    if (now === page) return;
    page = now;
    anchors = [];
    paintedIds = [];
    clear();
    load();
  }
  window.addEventListener('popstate', checkAddress);
  // Pages that change address with history.pushState are seen at once through the Navigation API.
  window.navigation?.addEventListener('currententrychange', checkAddress);
  setInterval(checkAddress, 300);

  chrome.runtime.onMessage.addListener(message => {
    if (message.type === 'changed') load();
  });

  // Reported again while showing, so the overlay knows the extension is still painting this page.
  setInterval(() => {
    if (document.visibilityState === 'visible') report();
  }, 5000);

  load();
})();
