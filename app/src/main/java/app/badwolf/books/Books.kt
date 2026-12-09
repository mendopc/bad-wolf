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
        val ed = prefs(c).edit().putString("ebooks", arr.toString())
        if (!prefs(c).contains("added_" + e.id)) ed.putLong("added_" + e.id, System.currentTimeMillis())
        ed.apply()
    }

    fun added(c: Context, id: Int): Long = prefs(c).getLong("added_" + id, 0L)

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

    // Replaces a book's details (name, author, cover) without moving it on the shelf.
    fun update(c: Context, e: Ebook) {
        val arr = JSONArray()
        list(c).forEach { arr.put(if (it.id == e.id) e.toJson() else it.toJson()) }
        prefs(c).edit().putString("ebooks", arr.toString()).apply()
    }

    fun progress(c: Context, id: Int): Float = prefs(c).getFloat("eprog_" + id, 0f)

    fun setProgress(c: Context, id: Int, f: Float) {
        prefs(c).edit().putFloat("eprog_" + id, f).putLong("seen_e" + id, System.currentTimeMillis()).apply()
    }

    fun lastRead(c: Context, id: Int): Long = prefs(c).getLong("seen_e" + id, 0L)

    fun bookmarks(c: Context, id: Int): List<Float> =
        (prefs(c).getString("bm_" + id, "") ?: "").split(",").mapNotNull { it.toFloatOrNull() }.sorted()

    fun setBookmarks(c: Context, id: Int, marks: List<Float>) {
        prefs(c).edit().putString("bm_" + id, marks.sorted().joinToString(",")).apply()
    }

    // -1 means follow the phone's own brightness.
    fun brightness(c: Context): Float = prefs(c).getFloat("read_bright", -1f)

    fun setBrightness(c: Context, v: Float) {
        prefs(c).edit().putFloat("read_bright", v).apply()
    }

    // 0 = tight, 1 = normal, 2 = loose
    fun spacing(c: Context): Int = prefs(c).getInt("read_spacing", 1)

    fun setSpacing(c: Context, v: Int) {
        prefs(c).edit().putInt("read_spacing", v).apply()
    }

    // 0 = serif, 1 = sans
    fun font(c: Context): Int = prefs(c).getInt("read_font", 0)

    fun setFont(c: Context, v: Int) {
        prefs(c).edit().putInt("read_font", v).apply()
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

class BookMatch(val title: String, val author: String, val cover: String)

// Cleans up messy file names and looks books up in Open Library to suggest a proper title, author and cover.
object Meta {
    fun decode(s: String): String =
        if (s.contains('&')) android.text.Html.fromHtml(s, android.text.Html.FROM_HTML_MODE_LEGACY).toString() else s

    private val ext = Regex("\\.(epub|pdf|cbz|cbr|txt|html?|mobi|azw3?|m4b|mp3)$", RegexOption.IGNORE_CASE)
    private val junk = Regex(
        "(?i)\\b(epub|pdf|mobi|azw3?|cbz|cbr|txt|retail|ebook|e-book|audiobook|unabridged|abridged|mp3|m4b|aac|\\d{2,3} ?kbps|librivox|ocr|\\d{3,4}p|x26[45]|hevc|webrip|bluray|z-library|libgen)\\b"
    )

    fun clean(raw: String): String {
        var s = decode(raw).trim().replace(ext, "")
        s = s.replace(Regex("[\\[{].*?[\\]}]"), " ").replace('_', ' ')
        if (!s.contains(' ') && s.count { it == '-' } >= 2) s = s.replace('-', ' ')
        if (!s.contains(' ') && s.count { it == '.' } >= 2) s = s.replace('.', ' ')
        s = junk.replace(s, " ")
        s = s.replace(Regex("\\s+-\\s+|--+"), " - ").replace(Regex("\\s+"), " ")
        return s.trim(' ', '-', '.', ',', ';')
    }

    private val stop = setOf("the", "and", "of", "a", "an", "by", "in", "to")

    private fun words(s: String): Set<String> =
        s.lowercase().split(Regex("[^\\p{L}\\p{N}]+")).filter { it.length > 1 && it !in stop }.toSet()

    // True when most of the found title's words appear in the name we started with.
    fun similar(found: String, raw: String): Boolean {
        val f = words(found)
        if (f.isEmpty()) return false
        val r = words(raw)
        return f.count { it in r } * 3 >= f.size * 2
    }

    private fun norm(s: String): String = words(s).sorted().joinToString(" ")

    fun differs(title: String, author: String, m: BookMatch): Boolean =
        title.trim() != m.title.trim() || (m.author.isNotBlank() && norm(author) != norm(m.author))

    suspend fun lookup(raw: String, author: String = "", maxQueries: Int = 4): BookMatch? {
        val c = clean(raw)
        if (c.length < 3) return null
        val queries = LinkedHashSet<String>()
        val by = c.split(Regex("(?i)\\s+by\\s+"), 2)
        if (by.size == 2) queries.add(by[0] + " " + by[1])
        queries.add((c + " " + author).trim())
        val parts = c.split(" - ").map { it.trim() }.filter { it.length > 2 }
        if (parts.size > 1) {
            val longest = parts.maxByOrNull { it.length } ?: c
            queries.add(longest + " " + parts.first())
            queries.add(longest)
        }
        queries.add(c.replace(Regex("\\b\\d{1,2}\\b"), " ").replace(Regex("\\s+"), " ").trim())
        for (q in queries.filter { it.length >= 3 }.take(maxQueries)) {
            val url = "https://openlibrary.org/search.json".toHttpUrl().newBuilder()
                .addQueryParameter("q", q)
                .addQueryParameter("limit", "5")
                .addQueryParameter("fields", "title,author_name,cover_i")
                .build().toString()
            val docs = runCatching { JSONObject(Net.text(url)).getJSONArray("docs") }.getOrNull() ?: continue
            for (i in 0 until docs.length()) {
                val d = docs.getJSONObject(i)
                val t = d.optString("title")
                if (t.isBlank() || !similar(t, c)) continue
                val a = d.optJSONArray("author_name")?.optString(0) ?: ""
                val cov = d.optInt("cover_i", 0)
                return BookMatch(t, a, if (cov > 0) "https://covers.openlibrary.org/b/id/" + cov + "-L.jpg" else "")
            }
        }
        return null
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
"""
