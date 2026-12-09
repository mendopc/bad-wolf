package app.badwolf.books

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.net.Uri
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.File
import java.io.IOException
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

// Unpacks an EPUB the user picked and joins its chapters into one HTML page for the reader.
object Importer {
    private fun newId(): Int = -((System.currentTimeMillis() / 1000) % 2000000000L).toInt()

    private fun displayName(context: Context, uri: Uri): String {
        if (uri.scheme == "file") return uri.lastPathSegment ?: "book"
        try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) return c.getString(0) ?: "book"
            }
        } catch (e: Exception) {
            // fall through
        }
        return "book"
    }

    private fun esc(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

    // Opens EPUB, PDF, comic (CBZ), plain text and HTML files.
    fun importAny(context: Context, uri: Uri): Ebook {
        val name = displayName(context, uri)
        val lower = name.lowercase()
        val title = name.substringBeforeLast('.').ifBlank { "Untitled" }
        val tmp = File(context.cacheDir, "import_" + System.currentTimeMillis())
        val input = context.contentResolver.openInputStream(uri) ?: throw IOException("Can't open that file")
        input.use { inp -> tmp.outputStream().use { inp.copyTo(it) } }
        val head = ByteArray(1024)
        val n = tmp.inputStream().use { it.read(head) }
        try {
            if (n <= 0) throw IOException("That file is empty")
            fun has(s: String) = n >= s.length && s.indices.all { head[it] == s[it].code.toByte() }
            if (has("PK")) {
                val isEpub = ZipFile(tmp).use { it.getEntry("META-INF/container.xml") != null }
                return if (isEpub) importEpub(context, Uri.fromFile(tmp)) else importComic(context, tmp, title)
            }
            if (lower.endsWith(".mobi") || lower.endsWith(".azw") || lower.endsWith(".azw3")) {
                throw IOException("Kindle (MOBI/AZW) files aren't supported yet. Convert them to EPUB first, for example with Calibre.")
            }
            if (!has("%PDF") && (0 until n).any { head[it] == 0.toByte() }) {
                throw IOException("That file type isn't supported. Bad Wolf opens EPUB, PDF, CBZ, TXT and HTML.")
            }
            val id = newId()
            val dir = File(context.filesDir, "imports/book" + (-id))
            dir.mkdirs()
            if (has("%PDF")) {
                val pdf = File(dir, "book.pdf")
                tmp.copyTo(pdf, true)
                val cover = pdfCover(pdf, File(dir, "cover.png"))
                return Ebook(id, title, "", cover, "pdf:" + pdf.absolutePath)
            }
            val raw = tmp.readText()
            val html = if (lower.endsWith(".html") || lower.endsWith(".htm") || lower.endsWith(".xhtml") || raw.trimStart().startsWith("<")) {
                raw
            } else {
                val paras = raw.replace("\r", "").split("\n\n").filter { it.isNotBlank() }
                "<!DOCTYPE html><html><head><meta charset='utf-8'><title>" + esc(title) + "</title></head><body>" +
                    paras.joinToString("") { "<p>" + esc(it.trim()).replace("\n", "<br>") + "</p>" } + "</body></html>"
            }
            val out = File(dir, "book.html")
            out.writeText(html)
            return Ebook(id, title, "", "", Uri.fromFile(out).toString())
        } finally {
            tmp.delete()
        }
    }

    private fun importComic(context: Context, zip: File, title: String): Ebook {
        val id = newId()
        val pages = File(context.filesDir, "imports/book" + (-id) + "/pages")
        pages.mkdirs()
        val exts = listOf(".jpg", ".jpeg", ".png", ".webp", ".gif")
        var count = 0
        ZipInputStream(zip.inputStream().buffered()).use { z ->
            while (true) {
                val entry = z.nextEntry ?: break
                val nm = entry.name.lowercase()
                if (entry.isDirectory || exts.none { nm.endsWith(it) } || nm.contains("__macosx")) continue
                File(pages, entry.name.replace('/', '_')).outputStream().use { z.copyTo(it) }
                count++
            }
        }
        if (count == 0) {
            pages.parentFile?.deleteRecursively()
            throw IOException("That zip has no EPUB or comic pages in it")
        }
        val first = (pages.listFiles() ?: emptyArray()).filter { it.isFile }.minByOrNull { it.name }
        return Ebook(id, title, "", if (first != null) Uri.fromFile(first).toString() else "", "cbz:" + pages.absolutePath)
    }

    private fun pdfCover(pdf: File, out: File): String = try {
        ParcelFileDescriptor.open(pdf, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { r ->
                r.openPage(0).use { page ->
                    val w = 400
                    val h = (w.toLong() * page.height / page.width).toInt()
                    val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    bmp.eraseColor(Color.WHITE)
                    page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    out.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 90, it) }
                }
            }
        }
        Uri.fromFile(out).toString()
    } catch (e: Exception) {
        ""
    }

    fun importEpub(context: Context, uri: Uri): Ebook {
        val id = -((System.currentTimeMillis() / 1000) % 2000000000L).toInt()
        val dir = File(context.filesDir, "imports/book" + (-id))
        dir.mkdirs()
        val root = dir.canonicalPath
        val input = context.contentResolver.openInputStream(uri) ?: throw IOException("Can't open that file")
        var entries = 0
        ZipInputStream(input.buffered()).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                val out = File(dir, entry.name).canonicalFile
                if (!out.path.startsWith(root)) continue
                if (entry.isDirectory) {
                    out.mkdirs()
                    continue
                }
                out.parentFile?.mkdirs()
                out.outputStream().use { zip.copyTo(it) }
                entries++
            }
        }
        val container = File(dir, "META-INF/container.xml")
        if (entries == 0 || !container.exists()) {
            dir.deleteRecursively()
            throw IOException("That file isn't an EPUB")
        }
        val opfPath = attrOf(container, "rootfile", "full-path") ?: throw IOException("Broken EPUB (no package file)")
        val opf = File(dir, opfPath)
        val opfDir = opf.parentFile ?: dir

        val manifest = HashMap<String, Pair<String, String>>()
        val spine = ArrayList<String>()
        var title = ""
        var author = ""
        var coverId: String? = null
        val p = Xml.newPullParser()
        p.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, false)
        opf.inputStream().use { stream ->
            p.setInput(stream, null)
            var ev = p.eventType
            while (ev != XmlPullParser.END_DOCUMENT) {
                if (ev == XmlPullParser.START_TAG) {
                    val name = p.name.substringAfter(':')
                    if (name == "item") {
                        val itemId = p.getAttributeValue(null, "id") ?: ""
                        manifest[itemId] = Pair(p.getAttributeValue(null, "href") ?: "", p.getAttributeValue(null, "properties") ?: "")
                    } else if (name == "itemref") {
                        val ref = p.getAttributeValue(null, "idref")
                        if (ref != null) spine.add(ref)
                    } else if (name == "meta") {
                        if (p.getAttributeValue(null, "name") == "cover") coverId = p.getAttributeValue(null, "content")
                    } else if (name == "title" && title.isEmpty()) {
                        title = p.nextText().trim()
                    } else if (name == "creator" && author.isEmpty()) {
                        author = p.nextText().trim()
                    }
                }
                ev = p.next()
            }
        }
        if (spine.isEmpty()) throw IOException("Broken EPUB (no chapters)")

        val q = '"'
        val bodyRe = Regex("<body[^>]*>(.*)</body>", setOf(RegexOption.DOT_MATCHES_ALL, RegexOption.IGNORE_CASE))
        val scriptRe = Regex("<script.*?</script>", setOf(RegexOption.DOT_MATCHES_ALL, RegexOption.IGNORE_CASE))
        val attrRe = Regex("""(src|xlink:href)="([^"]*)"""")
        val sb = StringBuilder()
        sb.append("<!DOCTYPE html><html><head><meta charset='utf-8'><title>")
        sb.append(title.replace("<", "")).append("</title></head><body>")
        for (idref in spine) {
            val href = manifest[idref]?.first ?: continue
            val f = File(opfDir, Uri.decode(href.substringBefore('#')))
            if (!f.exists()) continue
            val docDir = f.parentFile ?: opfDir
            val html = f.readText()
            val body = bodyRe.find(html)?.groupValues?.get(1) ?: html
            val fixed = attrRe.replace(scriptRe.replace(body, "")) { m ->
                val value = m.groupValues[2]
                if (value.isEmpty() || value.startsWith("#") || value.contains(":")) {
                    m.value
                } else {
                    val abs = Uri.fromFile(File(docDir, Uri.decode(value)).canonicalFile).toString()
                    m.groupValues[1] + "=" + q + abs + q
                }
            }
            sb.append("<section class='bw-chapter'>").append(fixed).append("</section>")
        }
        sb.append("</body></html>")
        val out = File(dir, "book.html")
        out.writeText(sb.toString())

        val coverHref = manifest.values.firstOrNull { it.second.contains("cover-image") }?.first
            ?: coverId?.let { manifest[it]?.first }
        val cover = if (coverHref != null) Uri.fromFile(File(opfDir, Uri.decode(coverHref))).toString() else ""
        return Ebook(id, title.ifBlank { "Untitled" }, author, cover, Uri.fromFile(out).toString())
    }

    private fun attrOf(file: File, tag: String, attr: String): String? {
        val p = Xml.newPullParser()
        file.inputStream().use { s ->
            p.setInput(s, null)
            var ev = p.eventType
            while (ev != XmlPullParser.END_DOCUMENT) {
                if (ev == XmlPullParser.START_TAG && p.name.substringAfter(':') == tag) return p.getAttributeValue(null, attr)
                ev = p.next()
            }
        }
        return null
    }
}
