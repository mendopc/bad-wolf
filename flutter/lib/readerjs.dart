// Turns a book page into Kindle-style pages: one screen at a time, follows the finger, snaps to the next page.
const readerJs = r'''
(function(){if(!window.BW){window.BW={onPage:function(p,t){BWC.postMessage('p:'+p+':'+t);},tap:function(z){BWC.postMessage('t:'+z);},toggle:function(){BWC.postMessage('t:menu');}};}})();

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
  function setX(x, anim) {
    bw.style.transition = anim ? 'transform .22s cubic-bezier(.2,.8,.2,1)' : 'none';
    bw.style.transform = 'translateX(' + x + 'px)';
  }
  function pw() { return Math.floor(window.innerWidth); }
  function layout() {
    var sw = bw.scrollWidth + 44;
    total = Math.max(1, Math.round(sw / pw()));
    period = sw / total;
  }
  function show() {
    if (page > total - 1) page = total - 1;
    if (page < 0) page = 0;
    setX(-page * period, true);
    BW.onPage(page, total);
  }
  function relayout() { var f = total > 1 ? page / (total - 1) : 0; layout(); page = Math.round(f * (total - 1)); show(); }
  window.bwGo = function(p) { page = p; show(); };
  window.bwStep = function(d) { page += d; show(); };
  window.bwSetup = function(size, bg, fg, frac, lh, fam) {
    st.textContent = 'html,body{height:100%!important;margin:0!important;padding:0!important;overflow:hidden!important;max-width:none!important;width:auto!important;background:' + bg + '!important;color:' + fg + '!important;}'
      + '#bw{box-sizing:border-box;height:' + Math.floor(window.innerHeight) + 'px;width:' + (pw() - 44) + 'px;padding:24px 0 32px 0;margin:0 22px;column-width:' + (pw() - 44) + 'px;column-gap:44px;column-fill:auto;font-size:' + size + 'px;line-height:' + (lh || 1.6) + ';font-family:' + (fam || 'Georgia,serif') + ';transition:transform .25s ease;}'
      + '#bw *{max-width:100%!important;color:inherit!important;background:transparent!important;border-color:currentColor!important;}'
      + '#bw img{height:auto!important;max-height:70vh!important;}'
      + '#bw p{text-align:justify;}'
      + '#bw .pagenum,#bw .pageno,#bw [class*=pagenum]{display:none!important;}'
      + '#bw *{position:static!important;}';
    setTimeout(function() { layout(); page = Math.round(frac * (total - 1)); show(); }, 300);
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
    if (dx < -w * 0.2 || v < -0.4) page += 1;
    else if (dx > w * 0.2 || v > 0.4) page -= 1;
    show();
  }, {passive: true});
  // Tap the right side for the next page, the left side to go back, the top or middle for the menu.
  document.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    if (moved) { moved = false; return; }
    var x = e.clientX / window.innerWidth, y = e.clientY / window.innerHeight;
    BW.tap(y < 0.18 ? 'menu' : x < 0.35 ? 'prev' : x > 0.65 ? 'next' : 'menu');
  }, true);
})();

''';
