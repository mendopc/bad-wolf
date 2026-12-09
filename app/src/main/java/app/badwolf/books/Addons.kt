package app.badwolf.books

import android.content.Context
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

// User-installed addons. Format is described in ADDONS.md in the repo.
class AddonCatalog(val id: String, val name: String, val type: String)

class Addon(
    val url: String,
    val id: String,
    val name: String,
    val description: String,
    val catalogs: List<AddonCatalog>,
    val search: Boolean,
    val sources: Boolean
) {
    val base: String get() = url.substringBeforeLast('/') + "/"
}

class AddonItem(val addonId: String, val id: String, val type: String, val title: String, val author: String, val cover: String)

class Source(val name: String, val kind: String, val url: String, val chapters: List<Chapter>)

object Addons {
    private fun prefs(c: Context) = c.getSharedPreferences("badwolf", Context.MODE_PRIVATE)

    private fun parse(url: String, j: JSONObject): Addon {
        val cats = ArrayList<AddonCatalog>()
        val arr = j.optJSONArray("catalogs") ?: JSONArray()
        for (i in 0 until arr.length()) {
            val c = arr.getJSONObject(i)
            val id = c.getString("id")
            cats.add(AddonCatalog(id, c.optString("name", id), c.optString("type", "ebook")))
        }
        val id = j.getString("id")
        return Addon(url, id, j.optString("name", id), j.optString("description"), cats, j.optBoolean("search"), j.optBoolean("sources"))
    }

    private fun saved(c: Context): JSONArray = JSONArray(prefs(c).getString("addons", "[]") ?: "[]")

    fun list(c: Context): List<Addon> {
        val arr = saved(c)
        val out = ArrayList<Addon>()
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            try {
                out.add(parse(o.getString("url"), o.getJSONObject("manifest")))
            } catch (e: Exception) {
                // skip a broken entry
            }
        }
        return out
    }

    fun find(c: Context, id: String): Addon? = list(c).firstOrNull { it.id == id }

    suspend fun install(c: Context, rawUrl: String): Addon {
        var url = rawUrl.trim()
        if (url.startsWith("badwolf://")) url = "https://" + url.removePrefix("badwolf://")
        if (!url.endsWith(".json")) url = url.trimEnd('/') + "/manifest.json"
        val j = try {
            JSONObject(Net.text(url))
        } catch (e: Exception) {
            throw IOException("Couldn't read an addon manifest at that address")
        }
        if (!j.has("id")) throw IOException("That manifest has no id")
        val addon = parse(url, j)
        val old = saved(c)
        val arr = JSONArray()
        for (i in 0 until old.length()) {
            val o = old.getJSONObject(i)
            if (o.optString("url") != url) arr.put(o)
        }
        arr.put(JSONObject().put("url", url).put("manifest", j))
        prefs(c).edit().putString("addons", arr.toString()).apply()
        return addon
    }

    fun remove(c: Context, url: String) {
        val old = saved(c)
        val arr = JSONArray()
        for (i in 0 until old.length()) {
            val o = old.getJSONObject(i)
            if (o.optString("url") != url) arr.put(o)
        }
        prefs(c).edit().putString("addons", arr.toString()).apply()
    }

    private fun items(addon: Addon, j: JSONObject): List<AddonItem> {
        val arr = j.optJSONArray("items") ?: j.optJSONArray("metas") ?: JSONArray()
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            AddonItem(
                addon.id,
                o.getString("id"),
                o.optString("type", "ebook"),
                o.optString("title", o.optString("name")),
                o.optString("author"),
                o.optString("cover", o.optString("poster"))
            )
        }
    }

    private fun endpoint(addon: Addon, vararg segments: String) = addon.base.toHttpUrl().newBuilder().apply {
        segments.forEach { addPathSegment(it) }
    }

    suspend fun catalog(addon: Addon, cat: AddonCatalog): List<AddonItem> {
        val url = endpoint(addon, "catalog", cat.type, cat.id + ".json").build().toString()
        return items(addon, JSONObject(Net.text(url)))
    }

    suspend fun search(addon: Addon, type: String, q: String): List<AddonItem> {
        val url = endpoint(addon, "search", type + ".json").addQueryParameter("q", q).build().toString()
        return items(addon, JSONObject(Net.text(url)))
    }

    suspend fun sources(addon: Addon, type: String, id: String, title: String, author: String): List<Source> {
        val url = endpoint(addon, "sources", type, id + ".json")
            .addQueryParameter("title", title)
            .addQueryParameter("author", author)
            .build().toString()
        val arr = JSONObject(Net.text(url)).optJSONArray("sources") ?: JSONArray()
        val out = ArrayList<Source>()
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            val chs = ArrayList<Chapter>()
            val ca = o.optJSONArray("chapters")
            if (ca != null) {
                for (k in 0 until ca.length()) {
                    val c = ca.getJSONObject(k)
                    chs.add(Chapter(c.optString("title", "Part " + (k + 1)), c.getString("url")))
                }
            }
            out.add(Source(o.optString("name", addon.name), o.optString("kind", "epub"), o.optString("url"), chs))
        }
        return out
    }
}
