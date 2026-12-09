package app.badwolf.books

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

data class Book(val id: String, val title: String, val author: String) {
    val cover: String get() = "https://archive.org/services/img/" + id

    fun toJson(): JSONObject = JSONObject().put("id", id).put("title", title).put("author", author)

    companion object {
        fun fromJson(o: JSONObject) = Book(o.getString("id"), o.optString("title"), o.optString("author"))
    }
}

data class Chapter(val title: String, val url: String)

data class Progress(val chapter: Int, val positionMs: Long)

class Store(context: Context) {
    private val prefs = context.getSharedPreferences("badwolf", Context.MODE_PRIVATE)

    var apiKey: String
        get() = prefs.getString("api_key", "") ?: ""
        set(value) { prefs.edit().putString("api_key", value.trim()).apply() }

    var useTorBox: Boolean
        get() = prefs.getBoolean("use_torbox", true)
        set(value) { prefs.edit().putBoolean("use_torbox", value).apply() }

    var speed: Float
        get() = prefs.getFloat("speed", 1f)
        set(value) { prefs.edit().putFloat("speed", value).apply() }

    fun library(): List<Book> {
        val arr = JSONArray(prefs.getString("library", "[]") ?: "[]")
        return (0 until arr.length()).map { Book.fromJson(arr.getJSONObject(it)) }
    }

    fun addToLibrary(book: Book) {
        val list = listOf(book) + library().filter { it.id != book.id }
        val arr = JSONArray()
        list.take(200).forEach { arr.put(it.toJson()) }
        prefs.edit().putString("library", arr.toString()).apply()
    }

    fun progress(bookId: String): Progress? {
        val s = prefs.getString("prog_" + bookId, null) ?: return null
        val parts = s.split("|")
        val chapter = parts[0].toIntOrNull() ?: return null
        return Progress(chapter, parts.getOrNull(1)?.toLongOrNull() ?: 0L)
    }

    fun saveProgress(bookId: String, chapter: Int, positionMs: Long) {
        prefs.edit().putString("prog_" + bookId, chapter.toString() + "|" + positionMs).putLong("seen_a" + bookId, System.currentTimeMillis()).apply()
    }

    fun removeFromLibrary(id: String) {
        val arr = JSONArray()
        library().filter { it.id != id }.forEach { arr.put(it.toJson()) }
        prefs.edit().putString("library", arr.toString()).remove("prog_" + id).apply()
    }

    fun lastPlayed(id: String): Long = prefs.getLong("seen_a" + id, 0L)

    fun clearProgress(id: String) {
        prefs.edit().remove("prog_" + id).apply()
    }

    fun chapterCount(bookId: String): Int = prefs.getInt("count_" + bookId, 0)

    fun setChapterCount(bookId: String, count: Int) {
        prefs.edit().putInt("count_" + bookId, count).apply()
    }

    fun torrentId(bookId: String): Int? = prefs.getInt("tid_" + bookId, -1).takeIf { it >= 0 }

    fun setTorrentId(bookId: String, id: Int) {
        prefs.edit().putInt("tid_" + bookId, id).apply()
    }
}

object Net {
    val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .callTimeout(30, TimeUnit.SECONDS)
        .build()

    suspend fun text(url: String, auth: String? = null): String = withContext(Dispatchers.IO) {
        val b = Request.Builder().url(url).header("User-Agent", "BadWolf/0.1")
        if (auth != null) b.header("Authorization", "Bearer " + auth)
        http.newCall(b.build()).execute().use { r ->
            val body = r.body?.string() ?: ""
            if (!r.isSuccessful) throw IOException("HTTP " + r.code + ": " + body.take(200))
            body
        }
    }

    // For big files: no overall time limit, streamed straight to disk.
    private val downloader: OkHttpClient by lazy { http.newBuilder().callTimeout(0, TimeUnit.SECONDS).build() }

    suspend fun download(url: String, out: File) = withContext(Dispatchers.IO) {
        val req = Request.Builder().url(url).header("User-Agent", "BadWolf/0.1").build()
        downloader.newCall(req).execute().use { r ->
            if (!r.isSuccessful) throw IOException("HTTP " + r.code)
            val body = r.body ?: throw IOException("Empty download")
            out.outputStream().use { body.byteStream().copyTo(it) }
        }
    }

    suspend fun bytes(url: String): ByteArray = withContext(Dispatchers.IO) {
        val req = Request.Builder().url(url).header("User-Agent", "BadWolf/0.1").build()
        http.newCall(req).execute().use { r ->
            if (!r.isSuccessful) throw IOException("HTTP " + r.code)
            r.body?.bytes() ?: ByteArray(0)
        }
    }
}

object Archive {
    data class AudioFile(val name: String, val title: String)

    suspend fun search(query: String, subject: String? = null): List<Book> {
        val words = query.filter { it.isLetterOrDigit() || it == ' ' }.trim()
        var base = "mediatype:audio AND (collection:librivoxaudio OR (collection:audio_bookspoetry AND licenseurl:*creativecommons*))"
        if (subject != null) base += " AND subject:(" + subject + ")"
        val q = if (words.isEmpty()) base
        else base + " AND (title:(" + words + ") OR creator:(" + words + "))"
        val url = "https://archive.org/advancedsearch.php".toHttpUrl().newBuilder()
            .addQueryParameter("q", q)
            .addQueryParameter("fl[]", "identifier")
            .addQueryParameter("fl[]", "title")
            .addQueryParameter("fl[]", "creator")
            .addQueryParameter("sort[]", "downloads desc")
            .addQueryParameter("rows", "60")
            .addQueryParameter("output", "json")
            .build().toString()
        val docs = JSONObject(Net.text(url)).getJSONObject("response").getJSONArray("docs")
        return (0 until docs.length()).map { i ->
            val d = docs.getJSONObject(i)
            Book(d.getString("identifier"), str(d.opt("title")), str(d.opt("creator")))
        }
    }

    private fun str(v: Any?): String = when (v) {
        null -> ""
        is JSONArray -> if (v.length() > 0) v.optString(0) else ""
        else -> v.toString()
    }

    suspend fun audioFiles(id: String): List<AudioFile> {
        val meta = JSONObject(Net.text("https://archive.org/metadata/" + id))
        val files = meta.optJSONArray("files") ?: JSONArray()
        val all = (0 until files.length()).map { files.getJSONObject(it) }
        val mp3 = all.filter { it.optString("name").lowercase().endsWith(".mp3") }
        val low = mp3.filter { it.optString("format") == "64Kbps MP3" }
        val pick = if (low.isNotEmpty()) low else mp3
        return pick.map { f ->
            val name = f.getString("name")
            val title = f.optString("title").ifBlank { name.substringAfterLast('/').removeSuffix(".mp3") }
            AudioFile(name, title)
        }.sortedBy { it.name }
    }

    fun directUrl(id: String, name: String): String {
        val b = "https://archive.org/download".toHttpUrl().newBuilder().addPathSegment(id)
        name.split("/").forEach { b.addPathSegment(it) }
        return b.build().toString()
    }

    // Public-domain scanned books (published 1930 or earlier) that have an EPUB, excluding lending-library items.
    suspend fun searchTexts(query: String): List<Ebook> {
        val words = query.filter { it.isLetterOrDigit() || it == ' ' }.trim()
        var q = "mediatype:texts AND format:EPUB AND year:[1 TO 1930] AND NOT collection:inlibrary AND NOT collection:printdisabled AND NOT collection:lendinglibrary"
        if (words.isNotEmpty()) q += " AND (title:(" + words + ") OR creator:(" + words + "))"
        val url = "https://archive.org/advancedsearch.php".toHttpUrl().newBuilder()
            .addQueryParameter("q", q)
            .addQueryParameter("fl[]", "identifier")
            .addQueryParameter("fl[]", "title")
            .addQueryParameter("fl[]", "creator")
            .addQueryParameter("sort[]", "downloads desc")
            .addQueryParameter("rows", "30")
            .addQueryParameter("output", "json")
            .build().toString()
        val docs = JSONObject(Net.text(url)).getJSONObject("response").getJSONArray("docs")
        return (0 until docs.length()).map { i ->
            val d = docs.getJSONObject(i)
            val id = d.getString("identifier")
            Ebook(0, str(d.opt("title")), str(d.opt("creator")), "https://archive.org/services/img/" + id, "ia:" + id)
        }
    }

    suspend fun downloadEpub(context: Context, id: String): File {
        val meta = JSONObject(Net.text("https://archive.org/metadata/" + id))
        val files = meta.optJSONArray("files") ?: JSONArray()
        var name: String? = null
        for (i in 0 until files.length()) {
            val f = files.getJSONObject(i)
            if (f.optString("name").lowercase().endsWith(".epub") && f.optString("private") != "true") {
                name = f.optString("name")
                break
            }
        }
        val n = name ?: throw IOException("This book has no EPUB to download")
        val out = File(context.cacheDir, id + ".epub")
        out.writeBytes(Net.bytes(directUrl(id, n)))
        return out
    }

    fun torrentUrl(id: String): String = "https://archive.org/download/" + id + "/" + id + "_archive.torrent"
}

object TorBox {
    private const val BASE = "https://api.torbox.app/v1/api"

    class Status(val ready: Boolean, val progress: Double, val files: Map<String, Int>, val name: String = "")

    suspend fun add(key: String, torrent: ByteArray, name: String): Int = withContext(Dispatchers.IO) {
        val body = MultipartBody.Builder().setType(MultipartBody.FORM)
            .addFormDataPart("file", name + ".torrent", torrent.toRequestBody("application/x-bittorrent".toMediaType()))
            .addFormDataPart("name", name)
            .build()
        val req = Request.Builder().url(BASE + "/torrents/createtorrent")
            .header("Authorization", "Bearer " + key)
            .post(body)
            .build()
        Net.http.newCall(req).execute().use { r ->
            val s = r.body?.string() ?: ""
            val j = try { JSONObject(s) } catch (e: Exception) { throw IOException("TorBox HTTP " + r.code) }
            if (!j.optBoolean("success")) throw IOException(j.optString("detail", "TorBox refused the torrent"))
            j.getJSONObject("data").getInt("torrent_id")
        }
    }

    suspend fun addMagnet(key: String, magnet: String): Int = withContext(Dispatchers.IO) {
        val body = MultipartBody.Builder().setType(MultipartBody.FORM)
            .addFormDataPart("magnet", magnet)
            .build()
        val req = Request.Builder().url(BASE + "/torrents/createtorrent")
            .header("Authorization", "Bearer " + key)
            .post(body)
            .build()
        Net.http.newCall(req).execute().use { r ->
            val s = r.body?.string() ?: ""
            val j = try { JSONObject(s) } catch (e: Exception) { throw IOException("TorBox HTTP " + r.code) }
            if (!j.optBoolean("success")) throw IOException(j.optString("detail", "TorBox refused the link"))
            j.getJSONObject("data").getInt("torrent_id")
        }
    }

    suspend fun status(key: String, torrentId: Int): Status {
        val j = JSONObject(Net.text(BASE + "/torrents/mylist?bypass_cache=true&id=" + torrentId, key))
        if (!j.optBoolean("success")) throw IOException(j.optString("detail", "TorBox error"))
        val d = j.optJSONObject("data") ?: j.optJSONArray("data")?.optJSONObject(0)
            ?: throw IOException("Torrent not found on TorBox")
        val files = HashMap<String, Int>()
        val arr = d.optJSONArray("files") ?: JSONArray()
        for (i in 0 until arr.length()) {
            val f = arr.getJSONObject(i)
            val short = f.optString("short_name").ifBlank { f.optString("name").substringAfterLast('/') }
            files[short] = f.getInt("id")
        }
        val ready = d.optBoolean("download_finished") || d.optBoolean("download_present")
        return Status(ready, d.optDouble("progress", 0.0), files, d.optString("name"))
    }

    fun streamUrl(key: String, torrentId: Int, fileId: Int): String =
        BASE + "/torrents/requestdl?token=" + key + "&torrent_id=" + torrentId + "&file_id=" + fileId + "&redirect=true"
}

class Resolver(private val store: Store) {
    private suspend fun torboxChapters(book: Book, onStatus: (String) -> Unit): List<Chapter> {
        val key = store.apiKey
        if (key.isBlank()) throw IOException("Add your TorBox API key in Settings first")
        val tid = book.id.removePrefix("tb_").toInt()
        onStatus("Checking TorBox…")
        val s = TorBox.status(key, tid)
        if (!s.ready) throw IOException("TorBox is still downloading this (" + (s.progress * 100).toInt() + "%). Try again soon.")
        val audio = s.files.entries.filter { isAudio(it.key) }.sortedBy { it.key }
        if (audio.isEmpty()) throw IOException("No audio files in this download")
        onStatus("Streaming through TorBox")
        return audio.map { Chapter(it.key.substringBeforeLast('.'), TorBox.streamUrl(key, tid, it.value)) }
    }

    // The listener picks the source: Internet Archive streaming, or TorBox. Nothing switches automatically.
    suspend fun chapters(book: Book, viaTorBox: Boolean, onStatus: (String) -> Unit): List<Chapter> {
        if (book.id.startsWith("tb_")) return torboxChapters(book, onStatus)
        onStatus("Loading chapters…")
        val files = Archive.audioFiles(book.id)
        if (files.isEmpty()) throw IOException("No audio files found for this book")
        if (!viaTorBox) {
            onStatus("Streaming from the Internet Archive")
            return files.map { Chapter(it.title, Archive.directUrl(book.id, it.name)) }
        }
        val key = store.apiKey
        if (key.isBlank()) throw IOException("Add your TorBox API key in Settings first")
        var tid = store.torrentId(book.id)
        var known: TorBox.Status? = null
        if (tid != null) known = try { TorBox.status(key, tid) } catch (e: Exception) { null }
        if (known == null) {
            onStatus("Sending to TorBox…")
            val newId = TorBox.add(key, Net.bytes(Archive.torrentUrl(book.id)), book.id)
            store.setTorrentId(book.id, newId)
            tid = newId
        }
        val id: Int = tid ?: throw IOException("No TorBox id")
        var s = TorBox.status(key, id)
        var waited = 0
        while (!s.ready && waited < 30) {
            onStatus("TorBox is fetching it… " + (s.progress * 100).toInt() + "%")
            delay(3000)
            waited += 3
            s = TorBox.status(key, id)
        }
        if (!s.ready) {
            throw IOException("TorBox is still fetching this book (" + (s.progress * 100).toInt() + "%). It is in your TorBox list, so check back later, or stream from the Internet Archive.")
        }
        onStatus("Streaming through TorBox")
        val done = s
        val chapters = files.mapNotNull { f ->
            val fid = done.files[f.name.substringAfterLast('/')]
            if (fid != null) Chapter(f.title, TorBox.streamUrl(key, id, fid)) else null
        }
        if (chapters.isEmpty()) throw IOException("TorBox finished, but the audio files were not found in it")
        return chapters
    }
}

fun isAudio(name: String): Boolean {
    val n = name.lowercase()
    return listOf(".mp3", ".m4a", ".m4b", ".ogg", ".opus", ".flac", ".aac", ".wav").any { n.endsWith(it) }
}

// Books the user already has in their own TorBox account (torrents, Usenet and web downloads).
class TbFile(val kind: String, val downloadId: Int, val downloadName: String, val fileId: Int, val name: String)

class TbDownload(val kind: String, val id: Int, val name: String, val progress: Float, val size: Long, val state: String, val finished: Boolean, val created: String)

object TorBoxLibrary {
    // Everything in the user's own TorBox account, newest first, with progress for downloads still running.
    suspend fun downloads(key: String): List<TbDownload> {
        val out = ArrayList<TbDownload>()
        for (kind in listOf("torrents", "usenet", "webdl")) {
            val j = try {
                JSONObject(Net.text("https://api.torbox.app/v1/api/" + kind + "/mylist?bypass_cache=true", key))
            } catch (e: Exception) {
                continue
            }
            val arr = j.optJSONArray("data") ?: continue
            for (i in 0 until arr.length()) {
                val d = arr.getJSONObject(i)
                out.add(
                    TbDownload(
                        kind, d.optInt("id"), d.optString("name"), d.optDouble("progress", 0.0).toFloat(), d.optLong("size"),
                        d.optString("download_state"), d.optBoolean("download_finished") || d.optBoolean("download_present"), d.optString("created_at")
                    )
                )
            }
        }
        return out.sortedByDescending { it.created }
    }

    private var cache: List<TbFile>? = null
    private var cachedAt = 0L

    suspend fun files(key: String, refresh: Boolean = false): List<TbFile> {
        val c = cache
        if (!refresh && c != null && System.currentTimeMillis() - cachedAt < 300000) return c
        val out = ArrayList<TbFile>()
        for (kind in listOf("torrents", "usenet", "webdl")) {
            val j = try {
                JSONObject(Net.text("https://api.torbox.app/v1/api/" + kind + "/mylist?bypass_cache=true", key))
            } catch (e: Exception) {
                continue
            }
            val arr = j.optJSONArray("data") ?: continue
            for (i in 0 until arr.length()) {
                val d = arr.getJSONObject(i)
                if (!(d.optBoolean("download_finished") || d.optBoolean("download_present"))) continue
                val files = d.optJSONArray("files") ?: continue
                for (k in 0 until files.length()) {
                    val f = files.getJSONObject(k)
                    val name = f.optString("short_name").ifBlank { f.optString("name").substringAfterLast('/') }
                    if (isAudio(name) || name.lowercase().endsWith(".epub")) {
                        out.add(TbFile(kind, d.getInt("id"), d.optString("name"), f.getInt("id"), name))
                    }
                }
            }
        }
        cache = out
        cachedAt = System.currentTimeMillis()
        return out
    }

    fun url(key: String, f: TbFile): String {
        val idParam = when (f.kind) {
            "usenet" -> "usenet_id"
            "webdl" -> "web_id"
            else -> "torrent_id"
        }
        return "https://api.torbox.app/v1/api/" + f.kind + "/requestdl?token=" + key + "&" + idParam + "=" + f.downloadId + "&file_id=" + f.fileId + "&redirect=true"
    }

    private val stop = setOf("the", "and", "of", "an", "in", "to", "for")

    private fun words(s: String): List<String> =
        s.lowercase().map { if (it.isLetterOrDigit()) it else ' ' }.joinToString("").split(' ').filter { it.length > 1 && it !in stop }

    // True when most of the book title's words appear in the file or download name.
    fun matches(title: String, name: String): Boolean {
        val t = words(title.substringBefore(';').substringBefore(':'))
        if (t.isEmpty()) return false
        val n = words(name).toSet()
        return t.count { it in n } >= maxOf(1, (t.size * 0.7).toInt())
    }
}
