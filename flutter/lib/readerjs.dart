// Turns a book page into Kindle-style pages: one screen at a time, follows the finger, snaps to the next page.
const readerJs = r'''
(function(){if(!window.BW){window.BW={onPage:function(p,t,l,n){BWC.postMessage('p:'+p+':'+t+':'+encodeURIComponent(l||'')+':'+encodeURIComponent(n||''));},tap:function(z){BWC.postMessage('t:'+z);},toggle:function(){BWC.postMessage('t:menu');},fit:function(s){BWC.postMessage('f:'+s);}};}})();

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
  function setX(x, anim) {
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
  function layout() {
    var sw = bw.scrollWidth + gap;
    total = Math.max(1, Math.round(sw / pw()));
    period = sw / total;
    findMarks();
  }
  function show() {
    if (page > total - 1) page = total - 1;
    if (page < 0) page = 0;
    setX(-page * period, true);
    BW.onPage(page, total, printLabel(), lastPrint);
  }
  function relayout() { var f = total > 1 ? page / (total - 1) : 0; layout(); page = Math.round(f * (total - 1)); show(); }
  window.bwGo = function(p) { page = p; show(); };
  window.bwStep = function(d) { page += d; show(); };
  var cur = {};
  function css(size) {
    var c = cur, m = c.margin;
    gap = m * 2;
    st.textContent = 'html,body{height:100%!important;margin:0!important;padding:0!important;overflow:hidden!important;max-width:none!important;width:auto!important;touch-action:none!important;overscroll-behavior:none!important;background:' + c.bg + '!important;color:' + c.fg + '!important;}'
      + '#bw{box-sizing:border-box;height:' + Math.floor(window.innerHeight) + 'px;width:' + (pw() - gap) + 'px;padding:24px 0 32px 0;margin:0 ' + m + 'px;column-width:' + (pw() - gap) + 'px;column-gap:' + gap + 'px;column-fill:auto;font-size:' + size + 'px;line-height:' + (c.lh || 1.6) + ';font-family:' + (c.fam || 'Georgia,serif') + ';' + (scroller ? '' : 'transition:transform .18s ease;will-change:transform;') + '}'
      + '#bwv{position:fixed!important;left:0;top:0;width:' + pw() + 'px;height:' + Math.floor(window.innerHeight) + 'px;overflow:hidden!important;}'
      + '#bw *{max-width:100%!important;color:inherit!important;background:transparent!important;border-color:currentColor!important;}'
      + '#bw img{height:auto!important;max-height:70vh!important;}'
      + '#bw p{text-align:justify;}'
      + '#bw .pagenum,#bw .pageno,#bw [class*=pagenum],#bw [role=doc-pagebreak]{display:inline!important;font-size:0!important;line-height:0!important;}'
      + '#bw *{position:static!important;}';
  }
  window.bwSetup = function(size, bg, fg, frac, lh, fam, margin) {
    cur = {bg: bg, fg: fg, lh: lh, fam: fam, margin: margin || 22};
    css(size);
    setTimeout(function() { layout(); page = Math.round(frac * (total - 1)); show(); }, 300);
  };
  // Picks the text size whose page count is closest to the printed book's.
  window.bwFit = function(target) {
    var f = total > 1 ? page / (total - 1) : 0;
    var lo = 10, hi = 34, best = 18, bestDiff = 1e9;
    for (var i = 0; i < 9; i++) {
      var mid = (lo + hi) / 2;
      css(mid); layout();
      var diff = Math.abs(total - target);
      if (diff < bestDiff) { bestDiff = diff; best = mid; }
      if (total > target) hi = mid; else lo = mid;
    }
    best = Math.round(best * 4) / 4;
    css(best); layout();
    page = Math.round(f * (total - 1)); show();
    BW.fit(best);
  };
  document.querySelectorAll('img').forEach(function(i) { i.addEventListener('load', relayout); });
  window.addEventListener('resize', relayout);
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
