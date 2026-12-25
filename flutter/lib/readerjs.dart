// Turns a book page into Kindle-style pages: one screen at a time, follows the finger, snaps to the next page.
const readerJs = r'''
(function(){if(!window.BW){window.BW={onPage:function(p,t,l,n){BWC.postMessage('p:'+p+':'+t+':'+encodeURIComponent(l||'')+':'+encodeURIComponent(n||''));},tap:function(z){BWC.postMessage('t:'+z);},toggle:function(){BWC.postMessage('t:menu');},fit:function(s){BWC.postMessage('f:'+s);},chapters:function(a){BWC.postMessage('c:'+JSON.stringify(a));}};}})();

(function(){
  if (window.bwReady) return;
  window.bwReady = true;
  var vm = document.querySelector('meta[name=viewport]') || document.createElement('meta');
  vm.name = 'viewport';
  vm.content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no';
  document.head.appendChild(vm);
  ['pg-header', 'pg-footer'].forEach(function(id){ var x = document.getElementById(id); if (x) x.remove(); });
  var bw = document.createElement('div');
  bw.id = 'bw';
  while (document.body.firstChild) bw.appendChild(document.body.firstChild);
  document.body.appendChild(bw);
  var st = document.createElement('style');
  document.head.appendChild(st);
  var page = 0, total = 1, period = 1, moved = false, sx = 0, sy = 0, t0 = 0, dragging = false;
  var gap = 44, marks = [], lastPrint = '';
  // Printed page numbers the publisher left in the book (EPUB page breaks, Gutenberg page numbers).
  function findMarks() {
    var els = bw.querySelectorAll('[epub\\:type~=pagebreak],[role=doc-pagebreak],.pagenum,.pageno,[class*=pagenum]');
    var base = bw.getBoundingClientRect().left, out = [];
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      var label = el.getAttribute('title') || el.getAttribute('aria-label') || el.textContent || '';
      if (!label.trim()) { var m = (el.id || '').match(/(\d+)\s*$/); label = m ? m[1] : ''; }
      label = label.replace(/[\[\]{}]/g, '').replace(/^\s*(page|p\.?)\s*/i, '').trim();
      if (!label || label.length > 8) continue;
      var x = el.getBoundingClientRect().left - base;
      out.push([Math.max(0, Math.floor((x + 2) / period)), label]);
    }
    marks = out;
    lastPrint = '';
    for (var j = out.length - 1; j >= 0; j--) { if (/^\d+$/.test(out[j][1])) { lastPrint = out[j][1]; break; } }
  }
  function printLabel() {
    var l = '';
    for (var i = 0; i < marks.length; i++) { if (marks[i][0] <= page) l = marks[i][1]; else break; }
    return l;
  }
  // Whole pixels only, so a page never lands a sliver off and shows the edge of the next one.
  // Android's WebView turns the whole book (hundreds of screens wide) into one giant moving layer, which made every
  // page turn take seconds. There the book sits in a clipped box that is scrolled instead, so only the visible page is drawn.
  var scroller = null, raf = 0;
  if (/Android/i.test(navigator.userAgent)) {
    scroller = document.createElement('div');
    scroller.id = 'bwv';
    document.body.appendChild(scroller);
    scroller.appendChild(bw);
  }
  var battery = false;
  window.bwBattery = function(on) { battery = !!on; };
  function setX(x, anim) {
    if (battery) anim = false; // battery saver: pages turn instantly
    if (scroller) {
      var to = Math.max(0, Math.round(-x));
      cancelAnimationFrame(raf);
      var from = scroller.scrollLeft;
      if (!anim || from === to) { scroller.scrollLeft = to; return; }
      var t = performance.now();
      var step = function(now) {
        var k = Math.min(1, (now - t) / 160), e = 1 - Math.pow(1 - k, 3);
        scroller.scrollLeft = Math.round(from + (to - from) * e);
        if (k < 1) raf = requestAnimationFrame(step); else scroller.scrollLeft = to;
      };
      raf = requestAnimationFrame(step);
      return;
    }
    bw.style.transition = anim ? 'transform .18s cubic-bezier(.2,.8,.2,1)' : 'none';
    bw.style.transform = 'translate3d(' + Math.round(x) + 'px,0,0)';
  }
  function pw() { return Math.floor(window.innerWidth); }
  // Checks every picture on the page and shrinks any that is bigger than the page, so covers and plates always fit.
  // SVG pictures with no size info (common for covers) show only their top-left corner, so they get a size from their content.
  function fitMedia() {
    var W = pw() - gap, H = Math.floor(window.innerHeight) - 56;
    if (W < 50 || H < 50) return;
    bw.querySelectorAll('svg, img, video, canvas').forEach(function(el) {
      if (el.__bwStyle === undefined) el.__bwStyle = el.getAttribute('style') || '';
      el.setAttribute('style', el.__bwStyle);
      var w, h;
      if (el.tagName.toLowerCase() === 'svg') {
        if (el.closest('svg') !== el) return; // only the outermost svg
        var vb = el.viewBox && el.viewBox.baseVal;
        if (vb && vb.width > 0 && vb.height > 0) { w = vb.width; h = vb.height; }
        else {
          try {
            var b = el.getBBox();
            if (!(b.width > 0 && b.height > 0)) return;
            el.setAttribute('viewBox', b.x + ' ' + b.y + ' ' + b.width + ' ' + b.height);
            w = b.width; h = b.height;
          } catch (x) { return; }
        }
        // Percent sizes are what made it huge or tiny: use the shape of the picture instead.
        el.setAttribute('preserveAspectRatio', 'xMidYMid meet');
      } else {
        w = el.naturalWidth || el.videoWidth || el.width; h = el.naturalHeight || el.videoHeight || el.height;
        if (!(w > 0 && h > 0)) return;
      }
      var r = el.getBoundingClientRect();
      var tooBig = r.width > W + 1 || r.height > H + 1;
      var isSvg = el.tagName.toLowerCase() === 'svg';
      if (!tooBig && !isSvg) return;
      var k = Math.min(1, W / w, H / h);
      if (isSvg && !tooBig && r.width > 0 && r.height > 0) k = Math.min(r.width / w, r.height / h, 1);
      var fw = Math.max(1, Math.floor(w * k)), fh = Math.max(1, Math.floor(h * k));
      if (isSvg || tooBig) {
        el.style.setProperty('width', fw + 'px', 'important');
        el.style.setProperty('height', fh + 'px', 'important');
        el.style.setProperty('max-width', 'none', 'important');
        el.style.setProperty('max-height', 'none', 'important');
      }
    });
  }
  function layout() {
    fitMedia();
    var sw = bw.scrollWidth + gap;
    total = Math.max(1, Math.round(sw / pw()));
    // Columns are laid out exactly one screen apart, whatever the book contains. Dividing the total width instead
    // drifts a little more on every page when anything overflows, which pushed pages sideways deep into a book.
    period = pw();
    findMarks();
    if (!quiet) sendChapters();
  }
  // Where each chapter of the table of contents starts, as page numbers (-1 = couldn't find it in the text).
  var tocList = null, quiet = false;
  function sendChapters() {
    if (!tocList) return;
    var secs = bw.querySelectorAll('section.bw-chapter');
    var base = bw.getBoundingClientRect().left, out = [];
    for (var i = 0; i < tocList.length; i++) {
      var s = secs[tocList[i][0]], f = tocList[i][1], el = s;
      if (s && f) {
        el = null;
        var all = s.querySelectorAll('[id],[name]');
        for (var j = 0; j < all.length; j++) { if (all[j].id === f || all[j].getAttribute('name') === f) { el = all[j]; break; } }
      }
      if (!el) { out.push(-1); continue; }
      var x = el.getBoundingClientRect().left - base;
      out.push(Math.max(0, Math.min(total - 1, Math.floor((x + 2) / period))));
    }
    BW.chapters(out);
  }
  window.bwToc = function(list) { tocList = list; if (laidOut) sendChapters(); };
  function show() {
    if (page > total - 1) page = total - 1;
    if (page < 0) page = 0;
    setX(-page * period, true);
    BW.onPage(page, total, printLabel(), lastPrint);
  }
  var laidOut = false, curSize = 19, lastW = 0, lastH = 0;
  // The screen size can still be settling when the book first loads, so everything is measured again if it changes.
  function relayout() { if (!laidOut) return; var f = total > 1 ? page / (total - 1) : 0; css(curSize); layout(); page = Math.round(f * (total - 1)); show(); }
  function recheck() { if (laidOut && (pw() !== lastW || Math.floor(window.innerHeight) !== lastH)) relayout(); }
  window.bwGo = function(p) { page = p; show(); };
  window.bwStep = function(d) { page += d; show(); };
  var cur = {}, warm = 0;
  // Only the colours: nothing is measured or moved.
  window.bwColors = function(bg, fg, w) {
    warm = w || 0;
    if (!laidOut) return;
    cur.bg = bg; cur.fg = fg;
    css(curSize);
  };
  function css(size) {
    curSize = size; lastW = pw(); lastH = Math.floor(window.innerHeight);
    var c = cur, m = c.margin;
    gap = m * 2;
    st.textContent = 'html,body{height:100%!important;margin:0!important;padding:0!important;overflow:hidden!important;max-width:none!important;width:auto!important;touch-action:none!important;overscroll-behavior:none!important;background:' + c.bg + '!important;color:' + c.fg + '!important;}'
      + '#bw{box-sizing:border-box;height:' + Math.floor(window.innerHeight) + 'px;width:' + (pw() - gap) + 'px;padding:24px 0 32px 0;margin:0 ' + m + 'px;column-width:' + (pw() - gap) + 'px;column-gap:' + gap + 'px;column-fill:auto;font-size:' + size + 'px;line-height:' + (c.lh || 1.6) + ';font-family:' + (c.fam || 'Georgia,serif') + ';' + (scroller ? '' : 'transition:transform .18s ease;will-change:transform;') + '}'
      + '#bwv{position:fixed!important;left:0;top:0;width:' + pw() + 'px;height:' + Math.floor(window.innerHeight) + 'px;overflow:hidden!important;}'
      + '#bw *{max-width:100%!important;color:inherit!important;background:transparent!important;border-color:currentColor!important;}'
      + '#bw img{height:auto!important;max-height:70vh!important;}'
      + (warm > 0 ? '#bw img,#bw svg,#bw video{filter:sepia(' + (warm * 0.9).toFixed(2) + ') brightness(' + (1 - warm * 0.2).toFixed(2) + ')!important;}' : '')
      + '#bw p{text-align:' + (/^OpenDyslexic/.test(c.fam || '') ? 'left' : 'justify') + ';}'
      + '#bw .pagenum,#bw .pageno,#bw [class*=pagenum],#bw [role=doc-pagebreak]{display:inline!important;font-size:0!important;line-height:0!important;}'
      + '#bw *{position:static!important;}';
  }
  // A font that comes with the app: its file, as text.
  var fontsDue = [];
  window.bwFont = function(name, weight, style, file) {
    try {
      var t = atob(file), b = new Uint8Array(t.length);
      for (var i = 0; i < t.length; i++) b[i] = t.charCodeAt(i);
      var f = new FontFace(name, b.buffer, {weight: weight, style: style});
      document.fonts.add(f);
      fontsDue.push(f.load().catch(function() {}));
    } catch (e) {}
  };
  window.bwSetup = function(size, bg, fg, frac, lh, fam, margin) {
    cur = {bg: bg, fg: fg, lh: lh, fam: fam, margin: margin || 22};
    css(size);
    function go() {
      css(size); layout(); laidOut = true; page = Math.round(frac * (total - 1)); show();
      setTimeout(recheck, 700); setTimeout(recheck, 1800); setTimeout(recheck, 4000);
    }
    // Pages are only counted once the letters are the right ones.
    setTimeout(function() { if (fontsDue.length) { var l = fontsDue; fontsDue = []; Promise.all(l).then(go); } else go(); }, 300);
  };
  // Picks the text size whose page count is closest to the printed book's.
  window.bwFit = function(target) {
    var f = total > 1 ? page / (total - 1) : 0;
    var lo = 10, hi = 34, best = 18, bestDiff = 1e9;
    quiet = true;
    for (var i = 0; i < 9; i++) {
      var mid = (lo + hi) / 2;
      css(mid); layout();
      var diff = Math.abs(total - target);
      if (diff < bestDiff) { bestDiff = diff; best = mid; }
      if (total > target) hi = mid; else lo = mid;
    }
    best = Math.round(best * 4) / 4;
    quiet = false;
    css(best); layout();
    page = Math.round(f * (total - 1)); show();
    BW.fit(best);
  };
  document.querySelectorAll('img').forEach(function(i) { i.addEventListener('load', relayout); });
  window.addEventListener('resize', function() { if (laidOut) relayout(); });
  if (window.visualViewport) window.visualViewport.addEventListener('resize', recheck);
  // Pages follow the finger, then snap to the next or previous page.
  document.addEventListener('touchstart', function(e) {
    sx = e.touches[0].clientX; sy = e.touches[0].clientY; t0 = Date.now(); moved = false; dragging = false;
  }, {passive: true});
  document.addEventListener('touchmove', function(e) {
    var dx = e.touches[0].clientX - sx, dy = e.touches[0].clientY - sy;
    if (!dragging && Math.abs(dx) > 10 && Math.abs(dx) > Math.abs(dy)) dragging = true;
    if (!dragging) return;
    e.preventDefault();
    var d = dx;
    if ((page == 0 && d > 0) || (page == total - 1 && d < 0)) d = d / 3;
    setX(-page * period + d, false);
  }, {passive: false});
  document.addEventListener('touchend', function(e) {
    if (!dragging) return;
    dragging = false;
    moved = true;
    var dx = e.changedTouches[0].clientX - sx;
    var v = dx / Math.max(1, Date.now() - t0);
    var w = pw();
    if (dx < -w * 0.2 || v < -0.3) page += 1;
    else if (dx > w * 0.2 || v > 0.3) page -= 1;
    show();
  }, {passive: true});
  // If the phone interrupts a swipe (back gesture, notification…), settle on the nearest page instead of stopping halfway.
  document.addEventListener('touchcancel', function() {
    if (!dragging) return;
    dragging = false;
    moved = true;
    show();
  }, {passive: true});
  // Tap the right side for the next page, the left side to go back, the top or middle for the menu.
  document.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    if (moved) { moved = false; return; }
    var x = e.clientX / window.innerWidth, y = e.clientY / window.innerHeight;
    var zone = y < 0.18 ? 'menu' : x < 0.35 ? 'prev' : x > 0.65 ? 'next' : 'menu';
    if (!window.bwMenu && zone != 'menu') { page += zone == 'next' ? 1 : -1; show(); return; }
    BW.tap(zone);
  }, true);
})();

''';
