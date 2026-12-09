package app.badwolf.books

import android.content.Context
import android.net.Uri
import java.io.File
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.json.JSONArray
import org.json.JSONObject

data class Ebook(val id: Int, val title: String, val author: String, val cover: String, val url: String) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("title", title).put("author", author).put("cover", cover).put("url", url)

    companion object {
        fun fromJson(o: JSONObject) = Ebook(
            o.getInt("id"), o.optString("title"), o.optString("author"), o.optString("cover"), o.optString("url")
        )
    }
}

object Gutenberg {
    suspend fun search(query: String, topic: String? = null): List<Ebook> {
        val b = "https://gutendex.com/books/".toHttpUrl().newBuilder().addQueryParameter("languages", "en")
        val words = query.trim()
        if (words.isNotEmpty()) b.addQueryParameter("search", words)
        if (topic != null) b.addQueryParameter("topic", topic)
        val results = JSONObject(Net.text(b.build().toString())).getJSONArray("results")
        val out = ArrayList<Ebook>()
        for (i in 0 until results.length()) {
            val r = results.getJSONObject(i)
            val formats = r.optJSONObject("formats") ?: continue
            val html = formats.optString("text/html")
            if (html.isBlank()) continue
            val authors = r.optJSONArray("authors")
            val author = if (authors != null && authors.length() > 0) flipName(authors.getJSONObject(0).optString("name")) else ""
            out.add(Ebook(r.getInt("id"), r.optString("title"), author, formats.optString("image/jpeg"), html))
        }
        return out
    }

    private fun flipName(n: String): String {
        val parts = n.split(", ")
        return if (parts.size == 2) parts[1] + " " + parts[0] else n
    }
}

object Shelf {
    private fun prefs(c: Context) = c.getSharedPreferences("badwolf", Context.MODE_PRIVATE)

    fun list(c: Context): List<Ebook> {
        val arr = JSONArray(prefs(c).getString("ebooks", "[]") ?: "[]")
        return (0 until arr.length()).map { Ebook.fromJson(arr.getJSONObject(it)) }
    }

    fun add(c: Context, e: Ebook) {
        val all = listOf(e) + list(c).filter { it.id != e.id }
        val arr = JSONArray()
        all.take(200).forEach { arr.put(it.toJson()) }
        prefs(c).edit().putString("ebooks", arr.toString()).apply()
    }

    // Takes a book off the shelf; for downloaded or imported books, also deletes its files.
    fun remove(c: Context, e: Ebook) {
        val arr = JSONArray()
        list(c).filter { it.id != e.id }.forEach { arr.put(it.toJson()) }
        prefs(c).edit().putString("ebooks", arr.toString()).remove("eprog_" + e.id).apply()
        val path = when {
            e.url.startsWith("file:") -> Uri.parse(e.url).path
            e.url.startsWith("pdf:") || e.url.startsWith("cbz:") -> e.url.substringAfter(':')
            else -> null
        } ?: return
        val root = File(c.filesDir, "imports").canonicalFile
        var f = File(path).canonicalFile
        while (true) {
            val parent = f.parentFile ?: return
            if (parent == root) break
            f = parent
        }
        f.deleteRecursively()
    }

    fun progress(c: Context, id: Int): Float = prefs(c).getFloat("eprog_" + id, 0f)

    fun setProgress(c: Context, id: Int, f: Float) {
        prefs(c).edit().putFloat("eprog_" + id, f).apply()
    }

    fun fontSize(c: Context): Int = prefs(c).getInt("read_size", 19)

    fun setFontSize(c: Context, size: Int) {
        prefs(c).edit().putInt("read_size", size).apply()
    }

    fun theme(c: Context): Int = prefs(c).getInt("read_theme", 0)

    fun setTheme(c: Context, t: Int) {
        prefs(c).edit().putInt("read_theme", t).apply()
    }
}

// Injected into each Gutenberg book page: turns it into a paged, Kindle-style reader.
const val READER_JS = """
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
  var page = 0, total = 1, period = 1, moved = false, sx = 0, sy = 0;
  function pw() { return Math.floor(window.innerWidth); }
  function layout() {
    var sw = bw.scrollWidth + 44;
    total = Math.max(1, Math.round(sw / pw()));
    period = sw / total;
  }
  function show() {
    if (page > total - 1) page = total - 1;
    if (page < 0) page = 0;
    bw.style.transform = 'translateX(' + (-page * period) + 'px)';
    BW.onPage(page, total);
  }
  function relayout() { var f = total > 1 ? page / (total - 1) : 0; layout(); page = Math.round(f * (total - 1)); show(); }
  window.bwGo = function(p) { page = p; show(); };
  window.bwStep = function(d) { page += d; show(); };
  window.bwSetup = function(size, bg, fg, frac) {
    st.textContent = 'html,body{height:100%!important;margin:0!important;padding:0!important;overflow:hidden!important;max-width:none!important;width:auto!important;background:' + bg + '!important;color:' + fg + '!important;}'
      + '#bw{box-sizing:border-box;height:' + Math.floor(window.innerHeight) + 'px;width:' + (pw() - 44) + 'px;padding:24px 0 32px 0;margin:0 22px;column-width:' + (pw() - 44) + 'px;column-gap:44px;column-fill:auto;font-size:' + size + 'px;line-height:1.6;font-family:Georgia,serif;transition:transform .25s ease;}'
      + '#bw *{max-width:100%!important;color:inherit!important;background:transparent!important;border-color:currentColor!important;}'
      + '#bw img{height:auto!important;max-height:70vh!important;}'
      + '#bw p{text-align:justify;}'
      + '#bw .pagenum,#bw .pageno,#bw [class*=pagenum]{display:none!important;}'
      + '#bw *{position:static!important;}';
    setTimeout(function() { layout(); page = Math.round(frac * (total - 1)); show(); }, 300);
  };
  document.querySelectorAll('img').forEach(function(i) { i.addEventListener('load', relayout); });
  window.addEventListener('resize', relayout);
  document.addEventListener('touchstart', function(e) { sx = e.touches[0].clientX; sy = e.touches[0].clientY; moved = false; }, {passive: true});
  document.addEventListener('touchend', function(e) {
    var dx = e.changedTouches[0].clientX - sx, dy = e.changedTouches[0].clientY - sy;
    if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)) { moved = true; window.bwStep(dx < 0 ? 1 : -1); }
  }, {passive: true});
  document.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    if (moved) { moved = false; return; }
    var x = e.clientX / window.innerWidth;
    if (x < 0.3) window.bwStep(-1); else if (x > 0.7) window.bwStep(1); else BW.toggle();
  }, true);
})();
"""
