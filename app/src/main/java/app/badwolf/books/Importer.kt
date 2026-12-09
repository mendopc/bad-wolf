package app.badwolf.books

import android.content.Context
import android.net.Uri
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.File
import java.io.IOException
import java.util.zip.ZipInputStream

// Unpacks an EPUB the user picked and joins its chapters into one HTML page for the reader.
object Importer {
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
