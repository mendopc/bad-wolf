package app.badwolf.books

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.AlertDialog
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.ColorMatrixColorFilter
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.text.InputType
import android.util.LruCache
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import coil.load
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import org.json.JSONObject

private const val MATCH = -1
private const val WRAP = -2

class MainActivity : ComponentActivity() {
    private class Item(val title: String, val author: String, val cover: String, val audio: Book?, val ebook: Ebook?, val extra: AddonItem? = null)
    private class Row(val title: String, val subtitle: String, val cover: String?, val onClick: (() -> Unit)?) {
        var item: Item? = null
    }
    private class Results(val audio: List<Book>, val ebooks: List<Ebook>, val scans: List<Ebook>, val extra: List<AddonItem> = emptyList())

    private lateinit var store: Store
    private lateinit var resolver: Resolver
    private lateinit var content: FrameLayout
    private lateinit var miniBar: LinearLayout
    private lateinit var miniTitle: TextView
    private lateinit var miniPlay: Button
    private val tabs = ArrayList<Button>()
    private val stack = ArrayList<() -> View>()
    private var controller: MediaController? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private val handler = Handler(Looper.getMainLooper())
    private var ticker: (() -> Unit)? = null
    private val chapterCache = HashMap<String, List<Chapter>>()
    private val rowCache = HashMap<String, List<Item>>()
    private var lastQuery = ""
    private var lastResults: Results? = null
    private var sleepMinutes = 0

    private val bg = Color.parseColor("#0B0F17")
    private val cardColor = Color.parseColor("#1C2433")
    private val accent = Color.parseColor("#34D399")
    private val muted = Color.parseColor("#94A3B8")
    private val panel = Color.parseColor("#131A26")
    private val stroke = Color.parseColor("#24324A")
    private val blue = Color.parseColor("#60A5FA")

    private val importLauncher = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) importBook(uri)
    }

    private val loop = object : Runnable {
        override fun run() {
            ticker?.invoke()
            refreshMini()
            handler.postDelayed(this, 500)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store(this)
        resolver = Resolver(store)
        window.statusBarColor = bg
        window.navigationBarColor = bg

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(8), dp(8), dp(8), dp(4))
        }
        listOf("Home", "Search", "Library", "Settings").forEachIndexed { i, name ->
            val b = Button(this).apply {
                text = name
                isAllCaps = false
                textSize = 14f
                setOnClickListener { selectTab(i) }
            }
            header.addView(b, LinearLayout.LayoutParams(0, dp(44), 1f).apply { setMargins(dp(3), 0, dp(3), 0) })
            tabs.add(b)
        }
        root.addView(header)

        content = FrameLayout(this)
        root.addView(content, LinearLayout.LayoutParams(MATCH, 0, 1f))

        miniBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(8), dp(8))
            setBackgroundColor(cardColor)
            visibility = View.GONE
            setOnClickListener { push { playerScreen() } }
        }
        miniTitle = text("", 14f, Color.WHITE).apply { maxLines = 2 }
        miniBar.addView(miniTitle, LinearLayout.LayoutParams(0, WRAP, 1f))
        miniPlay = button("Play", true) { togglePlay() }
        miniBar.addView(miniPlay, LinearLayout.LayoutParams(dp(88), dp(44)))
        root.addView(miniBar)
        setContentView(root)

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (stack.size > 1) {
                    stack.removeAt(stack.size - 1)
                    render()
                } else {
                    moveTaskToBack(true)
                }
            }
        })

        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }

        selectTab(0)
    }

    override fun onStart() {
        super.onStart()
        val token = SessionToken(this, ComponentName(this, PlaybackService::class.java))
        val f = MediaController.Builder(this, token).buildAsync()
        controllerFuture = f
        f.addListener({
            try {
                controller = f.get()
            } catch (e: Exception) {
                toast("Player failed to start: " + e.message)
            }
        }, ContextCompat.getMainExecutor(this))
        handler.post(loop)
    }

    override fun onStop() {
        handler.removeCallbacks(loop)
        controllerFuture?.let { MediaController.releaseFuture(it) }
        controller = null
        super.onStop()
    }

    // ---------- navigation ----------

    private fun selectTab(i: Int) {
        tabs.forEachIndexed { j, b ->
            b.background = pill(if (j == i) accent else cardColor)
            b.setTextColor(if (j == i) Color.BLACK else Color.WHITE)
        }
        val screen: () -> View = when (i) {
            0 -> { { homeScreen() } }
            1 -> { { searchScreen() } }
            2 -> { { libraryScreen() } }
            else -> { { settingsScreen() } }
        }
        stack.clear()
        stack.add(screen)
        render()
    }

    private fun push(screen: () -> View) {
        stack.add(screen)
        render()
    }

    private var ownBack = false

    private fun render() {
        ticker = null
        ownBack = false
        closePdf()
        applyBrightness(-1f)
        content.removeAllViews()
        val screen: () -> View = stack[stack.size - 1]
        val v = screen()
        if (stack.size > 1 && !ownBack) {
            val wrap = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val bar = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(dp(12), dp(4), dp(12), dp(4))
            }
            bar.addView(button("‹ Back") { onBackPressedDispatcher.onBackPressed() }, LinearLayout.LayoutParams(dp(100), dp(40)))
            wrap.addView(bar)
            wrap.addView(v, LinearLayout.LayoutParams(MATCH, 0, 1f))
            content.addView(wrap)
        } else {
            content.addView(v)
        }
    }

    // ---------- home catalog ----------

    private fun itemOf(b: Book) = Item(b.title, b.author, b.cover, b, null)

    private fun itemOf(e: Ebook) = Item(e.title, e.author, e.cover, null, e)

    // Every row Home can show, in order. The user can switch any of them off in Settings.
    private fun homeRows(): List<Pair<String, String>> {
        val specs = ArrayList<Pair<String, String>>()
        specs.add(Pair("Continue reading", "c:"))
        specs.add(Pair("Recently added", "r:"))
        if (store.apiKey.isNotBlank()) specs.add(Pair("TorBox downloads", "d:"))
        val authors = recentItems().map { it.author }.filter { it.isNotBlank() && it != "In your TorBox" && it != "From TorBox" }.distinct().take(2)
        authors.forEach { specs.add(Pair("Because you read " + it, "e:author:" + it)) }
        specs.add(Pair("Top ebooks", "e:"))
        specs.add(Pair("Top audiobooks", "a:"))
        specs.add(Pair("Mystery & detective", "e:topic:detective"))
        specs.add(Pair("Mystery audiobooks", "a:subject:mystery"))
        specs.add(Pair("Adventure", "e:topic:adventure"))
        specs.add(Pair("Science fiction", "e:topic:science fiction"))
        specs.add(Pair("Sci-fi audiobooks", "a:subject:science fiction"))
        specs.add(Pair("Horror & ghost stories", "e:topic:horror"))
        specs.add(Pair("Romance", "e:topic:love stories"))
        specs.add(Pair("Fairy tales & fantasy", "e:topic:fairy tales"))
        specs.add(Pair("Poetry", "e:topic:poetry"))
        Addons.list(this).forEach { ad ->
            ad.catalogs.forEach { cat -> specs.add(Pair(cat.name + "  ·  " + ad.name, "x:" + ad.id + "\u0001" + cat.id)) }
        }
        if (store.apiKey.isNotBlank()) specs.add(Pair("In your TorBox", "t:"))
        return specs
    }

    private fun rowKey(spec: String): String = if (spec.startsWith("e:author:")) "e:author:" else spec

    private fun hiddenRows(): Set<String> =
        getSharedPreferences("badwolf", MODE_PRIVATE).getStringSet("hidden_rows", emptySet()) ?: emptySet()

    private fun setRowHidden(key: String, hidden: Boolean) {
        val set = HashSet(hiddenRows())
        if (hidden) set.add(key) else set.remove(key)
        getSharedPreferences("badwolf", MODE_PRIVATE).edit().putStringSet("hidden_rows", set).apply()
    }

    private fun homeScreen(): View {
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, 0, 0, dp(24))
        }
        col.addView(dashHeader())
        col.addView(statTiles())
        val hidden = hiddenRows()
        for ((title, spec) in homeRows()) {
            if (rowKey(spec) in hidden) continue
            if (spec == "r:") {
                val added = Shelf.list(this).sortedByDescending { Shelf.added(this, it.id) }.take(15)
                if (added.isNotEmpty()) {
                    val strip = rowViews(col, title).second
                    added.forEach { strip.addView(coverCard(itemOf(it))) }
                }
            } else if (spec == "d:") {
                addTorBoxCards(col)
            } else if (spec == "c:") {
                val cont = recentItems().filter { it.ebook == null || Shelf.progress(this, it.ebook.id) < 0.99f }.take(15)
                if (cont.isNotEmpty()) {
                    val strip = rowViews(col, title).second
                    cont.forEach { strip.addView(coverCard(it, readLabel(it))) }
                }
            } else {
                addAsyncRow(col, title, spec)
            }
        }
        if (col.childCount == 2) {
            col.addView(text("All Home rows are switched off. Turn some on in Settings.", 15f, muted).apply { setPadding(dp(16), dp(24), dp(16), 0) })
        }
        return scroll(col)
    }

    // ---------- dashboard pieces ----------

    private fun panelBg(radius: Int = 18): GradientDrawable = GradientDrawable().apply {
        setColor(panel)
        cornerRadius = dp(radius).toFloat()
        setStroke(dp(1), stroke)
    }

    private fun boxed(v: View, top: Int = 12): View {
        v.layoutParams = LinearLayout.LayoutParams(MATCH, WRAP).apply { setMargins(dp(12), dp(top), dp(12), 0) }
        return v
    }

    private fun dashHeader(): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(18), dp(20), dp(18))
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR, intArrayOf(Color.parseColor("#17324A"), panel, Color.parseColor("#1A1F33"))).apply {
                cornerRadius = dp(22).toFloat()
                setStroke(dp(1), stroke)
            }
        }
        val hour = java.util.Calendar.getInstance().get(java.util.Calendar.HOUR_OF_DAY)
        val greet = if (hour < 5) "Up late?" else if (hour < 12) "Good morning" else if (hour < 17) "Good afternoon" else "Good evening"
        box.addView(text(greet + ",", 24f, Color.WHITE, true))
        box.addView(text("ready to read?", 24f, accent, true))
        val reading = recentItems().count { it.ebook == null || Shelf.progress(this, it.ebook.id) < 0.99f }
        val base = if (reading == 0) "Nothing in progress yet. Pick something below." else reading.toString() + (if (reading == 1) " book" else " books") + " in progress."
        val sub = text(base, 14f, muted).apply { setPadding(0, dp(8), 0, 0) }
        box.addView(sub)
        val key = store.apiKey
        if (key.isNotBlank()) {
            lifecycleScope.launch {
                val ds = runCatching { TorBoxLibrary.downloads(key) }.getOrNull() ?: return@launch
                val active = ds.count { !it.finished }
                if (active > 0) sub.text = base + " " + active + " downloading in TorBox."
            }
        }
        return boxed(box, 8)
    }

    private fun statTile(label: String, big: String, small: String, color: Int): Pair<View, TextView> {
        val t = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = panelBg(16)
        }
        t.addView(text(label, 13f, color, true))
        t.addView(text(big, 22f, Color.WHITE, true).apply { setPadding(0, dp(6), 0, 0) })
        val s = text(small, 12f, muted)
        t.addView(s)
        t.layoutParams = LinearLayout.LayoutParams(dp(150), WRAP).apply { setMargins(dp(4), 0, dp(4), 0) }
        return Pair(t, s)
    }

    private fun statTiles(): View {
        val strip = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(8), 0, dp(8), 0)
        }
        val ebooks = Shelf.list(this)
        val local = ebooks.count { isLocal(it) }
        val started = ebooks.filter { Shelf.progress(this, it.id) > 0f }
        val finished = started.count { Shelf.progress(this, it.id) >= 0.99f }
        val audio = store.library()
        val marks = ebooks.sumOf { Shelf.bookmarks(this, it.id).size }
        strip.addView(statTile("On this device", local.toString(), "ebooks", accent).first)
        strip.addView(statTile("Reading", (started.size - finished).toString(), finished.toString() + " finished", blue).first)
        strip.addView(statTile("Audiobooks", audio.size.toString(), audio.count { store.progress(it.id) != null }.toString() + " started", Color.parseColor("#F59E0B")).first)
        strip.addView(statTile("Bookmarks", marks.toString(), "saved pages", Color.parseColor("#C084FC")).first)
        val key = store.apiKey
        if (key.isNotBlank()) {
            val (tile, small) = statTile("TorBox", "…", "checking", Color.parseColor("#F472B6"))
            strip.addView(tile)
            lifecycleScope.launch {
                val ds = runCatching { TorBoxLibrary.downloads(key) }.getOrNull()
                val bigView = (tile as LinearLayout).getChildAt(1) as TextView
                if (ds == null) {
                    bigView.text = "–"
                    small.text = "couldn't reach TorBox"
                } else {
                    bigView.text = ds.size.toString()
                    small.text = ds.count { it.finished }.toString() + " ready · " + ds.count { !it.finished } + " downloading"
                }
            }
        }
        val hs = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(strip)
        }
        hs.layoutParams = LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(12) }
        return hs
    }

    private fun progressBar(frac: Float, color: Int): View {
        val f = frac.coerceIn(0f, 1f)
        val track = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#263248"))
                cornerRadius = dp(3).toFloat()
            }
        }
        track.addView(View(this).apply {
            background = GradientDrawable().apply {
                setColor(color)
                cornerRadius = dp(3).toFloat()
            }
        }, LinearLayout.LayoutParams(0, MATCH, maxOf(0.02f, f)))
        track.addView(View(this), LinearLayout.LayoutParams(0, MATCH, maxOf(0.0001f, 1f - f)))
        return track
    }

    private fun sizeLabel(bytes: Long): String =
        if (bytes >= 1_000_000_000L) String.format("%.1f GB", bytes / 1e9) else String.format("%.0f MB", bytes / 1e6)

    private fun dashCard(col: LinearLayout, title: String, action: String?, onAction: (() -> Unit)?): LinearLayout {
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(14), dp(16), dp(14))
            background = panelBg()
        }
        val head = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        head.addView(text(title, 17f, Color.WHITE, true), LinearLayout.LayoutParams(0, WRAP, 1f))
        if (action != null && onAction != null) {
            head.addView(text(action + "  ›", 13f, blue).apply {
                setPadding(dp(8), dp(6), 0, dp(6))
                setOnClickListener { onAction() }
            })
        }
        card.addView(head)
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(text("Loading…", 13f, muted).apply { setPadding(0, dp(10), 0, 0) })
        card.addView(body)
        col.addView(boxed(card, 18))
        return body
    }

    // "Downloading now" and "Recently downloaded", read from the user's own TorBox account.
    private fun addTorBoxCards(col: LinearLayout) {
        val key = store.apiKey
        val now = dashCard(col, "Downloading now", "Add a link") { push { linkScreen() } }
        val done = dashCard(col, "Recently downloaded", null, null)
        lifecycleScope.launch {
            val ds = runCatching { TorBoxLibrary.downloads(key) }.getOrNull()
            val files = runCatching { TorBoxLibrary.files(key, true) }.getOrDefault(emptyList())
            now.removeAllViews()
            done.removeAllViews()
            if (ds == null) {
                now.addView(text("Couldn't reach TorBox. Check your key in Settings.", 13f, muted).apply { setPadding(0, dp(10), 0, 0) })
                (done.parent as View).visibility = View.GONE
                return@launch
            }
            val active = ds.filter { !it.finished }.take(6)
            if (active.isEmpty()) now.addView(text("Nothing downloading right now.", 13f, muted).apply { setPadding(0, dp(10), 0, 0) })
            active.forEach { d ->
                val row = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(0, dp(12), 0, 0)
                }
                val line = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                line.addView(text(Meta.decode(d.name), 14f, Color.WHITE, true).apply { maxLines = 1 }, LinearLayout.LayoutParams(0, WRAP, 1f))
                line.addView(text(d.state.ifBlank { "downloading" }, 11f, blue).apply {
                    setPadding(dp(8), dp(2), dp(8), dp(2))
                    background = GradientDrawable().apply {
                        setColor(Color.parseColor("#1E2B45"))
                        cornerRadius = dp(8).toFloat()
                    }
                })
                row.addView(line)
                val meter = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(0, dp(6), 0, 0)
                }
                meter.addView(progressBar(d.progress, blue), LinearLayout.LayoutParams(0, dp(6), 1f))
                meter.addView(text((d.progress * 100).toInt().toString() + "%  ·  " + sizeLabel(d.size), 12f, muted).apply { setPadding(dp(10), 0, 0, 0) })
                row.addView(meter)
                now.addView(row)
            }
            val ready = ds.filter { d -> d.finished && files.any { it.kind == d.kind && it.downloadId == d.id } }.take(6)
            if (ready.isEmpty()) {
                (done.parent as View).visibility = View.GONE
                return@launch
            }
            ready.forEach { d ->
                val fs = files.filter { it.kind == d.kind && it.downloadId == d.id }
                val audio = fs.any { isAudio(it.name) }
                val name = Meta.decode(d.name)
                val item = if (audio) {
                    Item(name, "In your TorBox", "", null, null, AddonItem("torbox", "tbx:" + d.kind + ":" + d.id, "audiobook", name, "In your TorBox", ""))
                } else {
                    val f = fs.first()
                    Item(name, "In your TorBox", "", null, null, AddonItem("torbox", "tbx:" + f.kind + ":" + f.downloadId + ":" + f.fileId, "ebook", name, "In your TorBox", ""))
                }
                val row = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(0, dp(12), 0, 0)
                    setOnClickListener { openItem(item) }
                }
                row.addView(text("✓", 14f, accent, true).apply {
                    gravity = Gravity.CENTER
                    background = GradientDrawable().apply {
                        setColor(Color.parseColor("#163A2E"))
                        cornerRadius = dp(10).toFloat()
                    }
                }, LinearLayout.LayoutParams(dp(34), dp(34)))
                val c = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(12), 0, 0, 0)
                }
                c.addView(text(name, 14f, Color.WHITE, true).apply { maxLines = 1 })
                c.addView(text((if (audio) "Audiobook" else "Ebook") + "  ·  " + sizeLabel(d.size), 12f, muted))
                row.addView(c, LinearLayout.LayoutParams(0, WRAP, 1f))
                done.addView(row)
            }
        }
    }

    private suspend fun fetchRow(spec: String): List<Item> {
        if (spec == "t:") {
            val files = TorBoxLibrary.files(store.apiKey, true)
            val items = ArrayList<Item>()
            files.filter { it.name.lowercase().endsWith(".epub") }.forEach { f ->
                val t = Meta.decode(f.name.substringBeforeLast('.'))
                items.add(Item(t, "In your TorBox", "", null, null, AddonItem("torbox", "tbx:" + f.kind + ":" + f.downloadId + ":" + f.fileId, "ebook", t, "In your TorBox", "")))
            }
            files.filter { isAudio(it.name) }.groupBy { it.kind + ":" + it.downloadId }.forEach { (k, fs) ->
                val t = Meta.decode(fs[0].downloadName)
                items.add(Item(t, "In your TorBox", "", null, null, AddonItem("torbox", "tbx:" + k, "audiobook", t, "In your TorBox", "")))
            }
            return coroutineScope {
                items.map { it2 ->
                    async {
                        val x = it2.extra ?: return@async it2
                        val m = withTimeoutOrNull(15000) { runCatching { Meta.lookup(it2.title, "", 2) }.getOrNull() }
                        if (m == null || m.cover.isBlank()) it2
                        else Item(it2.title, it2.author, m.cover, null, null, AddonItem(x.addonId, x.id, x.type, x.title, x.author, m.cover))
                    }
                }.map { it.await() }
            }
        }
        if (spec.startsWith("x:")) {
            val addonId = spec.removePrefix("x:").substringBefore("")
            val catId = spec.substringAfter("")
            val ad = Addons.find(this, addonId) ?: return emptyList()
            val cat = ad.catalogs.firstOrNull { it.id == catId } ?: return emptyList()
            return Addons.catalog(ad, cat).map { Item(it.title, it.author, it.cover, null, null, it) }
        }
        val kind = spec.substringBefore(':')
        val rest = spec.substringAfter(':')
        if (kind == "a") {
            val subject = if (rest.startsWith("subject:")) rest.removePrefix("subject:") else null
            return Archive.search("", subject).map { itemOf(it) }
        }
        return when {
            rest.startsWith("author:") -> Gutenberg.search(rest.removePrefix("author:")).map { itemOf(it) }
            rest.startsWith("topic:") -> Gutenberg.search("", rest.removePrefix("topic:")).map { itemOf(it) }
            else -> Gutenberg.search("").map { itemOf(it) }
        }
    }

    private fun rowViews(parent: LinearLayout, title: String): Pair<TextView, LinearLayout> {
        val header = text(title, 18f, Color.WHITE, true).apply { setPadding(dp(16), dp(18), dp(16), dp(8)) }
        val strip = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(10), 0, dp(10), 0)
        }
        val hs = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(strip)
        }
        parent.addView(header)
        parent.addView(hs)
        return Pair(header, strip)
    }

    private fun addRow(parent: LinearLayout, title: String, items: List<Item>) {
        val strip = rowViews(parent, title).second
        items.forEach { strip.addView(coverCard(it)) }
    }

    private fun addAsyncRow(parent: LinearLayout, title: String, spec: String) {
        val views = rowViews(parent, title)
        val strip = views.second
        strip.addView(text("Loading…", 13f, muted).apply { setPadding(dp(6), dp(24), 0, dp(24)) })
        lifecycleScope.launch {
            try {
                val items = rowCache[spec] ?: fetchRow(spec).also { rowCache[spec] = it }
                strip.removeAllViews()
                if (items.isEmpty()) views.first.visibility = View.GONE
                items.forEach { strip.addView(coverCard(it)) }
            } catch (e: Exception) {
                strip.removeAllViews()
                strip.addView(text("Couldn't load this row", 13f, muted).apply { setPadding(dp(6), dp(8), 0, dp(8)) })
            }
        }
    }

    private fun coverCard(item: Item, note: String? = null): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(6), 0, dp(6), 0)
            setOnClickListener { openItem(item) }
            setOnLongClickListener {
                bookMenu(item)
                true
            }
        }
        val img = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = GradientDrawable().apply {
                setColor(cardColor)
                cornerRadius = dp(12).toFloat()
                setStroke(dp(1), stroke)
            }
            clipToOutline = true
        }
        if (item.cover.isNotBlank()) img.load(item.cover)
        box.addView(img, LinearLayout.LayoutParams(dp(110), dp(160)))
        box.addView(text(item.title, 13f, Color.WHITE, true).apply {
            maxLines = 2
            setPadding(0, dp(6), 0, 0)
        }, LinearLayout.LayoutParams(dp(110), WRAP))
        val tag = note ?: if (item.audio != null || item.extra?.type == "audiobook") "Audiobook" else "Ebook"
        box.addView(text(tag, 11f, if (note != null) accent else muted), LinearLayout.LayoutParams(dp(110), WRAP))
        return box
    }

    private fun openItem(item: Item) {
        val x = item.extra
        if (x != null) {
            push { addonDetail(x) }
            return
        }
        val a = item.audio
        val e = item.ebook
        if (a != null) push { audioDetail(a) } else if (e != null) push { ebookDetail(e) }
    }

    // ---------- search ----------

    private fun searchScreen(): View {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        val input = EditText(this).apply {
            hint = "Search audiobooks and ebooks"
            setText(lastQuery)
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
        }
        bar.addView(input, LinearLayout.LayoutParams(0, WRAP, 1f))
        val status = text("", 13f, muted).apply { setPadding(dp(16), 0, dp(16), dp(4)) }
        val listHolder = FrameLayout(this)

        fun show(r: Results) {
            val rows = ArrayList<Row>()
            if (r.audio.isNotEmpty()) {
                rows.add(Row("Audiobooks", "", null, null))
                r.audio.forEach { b -> rows.add(Row(b.title, b.author, b.cover) { openItem(itemOf(b)) }.apply { item = itemOf(b) }) }
            }
            if (r.ebooks.isNotEmpty()) {
                rows.add(Row("Ebooks", "", null, null))
                r.ebooks.forEach { e -> rows.add(Row(e.title, e.author + "  ·  Project Gutenberg", e.cover) { openItem(itemOf(e)) }.apply { item = itemOf(e) }) }
            }
            if (r.scans.isNotEmpty()) {
                rows.add(Row("Scanned books", "", null, null))
                r.scans.forEach { e -> rows.add(Row(e.title, e.author + "  ·  Internet Archive", e.cover) { openItem(itemOf(e)) }.apply { item = itemOf(e) }) }
            }
            if (r.extra.isNotEmpty()) {
                rows.add(Row("From your addons", "", null, null))
                r.extra.forEach { it2 -> rows.add(Row(it2.title, it2.author + "  ·  " + it2.type, it2.cover) { openItem(Item(it2.title, it2.author, it2.cover, null, null, it2)) }) }
            }
            listHolder.removeAllViews()
            listHolder.addView(rowList(rows))
        }

        fun label(r: Results): String = (r.audio.size + r.ebooks.size + r.scans.size + r.extra.size).toString() + " results"

        fun doSearch() {
            lastQuery = input.text.toString().trim()
            hideKeyboard(input)
            if (lastQuery.isEmpty()) {
                status.text = "Type a title or an author"
                return
            }
            status.text = "Searching…"
            lifecycleScope.launch {
                val q = lastQuery
                val a = async { runCatching { Archive.search(q) }.getOrDefault(emptyList()) }
                val e = async { runCatching { Gutenberg.search(q) }.getOrDefault(emptyList()) }
                val s = async { runCatching { Archive.searchTexts(q) }.getOrDefault(emptyList()) }
                val x = async { addonSearch(q) }
                val r = Results(a.await(), e.await(), s.await(), x.await())
                lastResults = r
                status.text = label(r)
                show(r)
            }
        }

        bar.addView(button("Go", true) { doSearch() }, LinearLayout.LayoutParams(dp(64), dp(44)).apply { setMargins(dp(8), 0, 0, 0) })
        input.setOnEditorActionListener { _, _, _ ->
            doSearch()
            true
        }
        col.addView(bar)
        col.addView(status)
        col.addView(listHolder, LinearLayout.LayoutParams(MATCH, 0, 1f))
        val cached = lastResults
        if (cached != null) {
            status.text = label(cached)
            show(cached)
        } else {
            status.text = "Searches LibriVox, Project Gutenberg and the Internet Archive at once."
        }
        return col
    }

    // ---------- library ----------

    // Books with any reading or listening, most recent first.
    private fun recentItems(): List<Item> {
        val out = ArrayList<Pair<Long, Item>>()
        Shelf.list(this).forEach { e ->
            val t = Shelf.lastRead(this, e.id)
            if (t > 0 || Shelf.progress(this, e.id) > 0f) out.add(Pair(t, itemOf(e)))
        }
        store.library().forEach { b ->
            val t = store.lastPlayed(b.id)
            if (t > 0 || store.progress(b.id) != null) out.add(Pair(t, itemOf(b)))
        }
        return out.sortedByDescending { it.first }.map { it.second }
    }

    private fun readLabel(item: Item): String {
        val e = item.ebook
        if (e != null) {
            val pct = (Shelf.progress(this, e.id) * 100).toInt()
            return if (pct >= 99) "Finished" else pct.toString() + "% read"
        }
        val b = item.audio ?: return ""
        val p = store.progress(b.id) ?: return "Audiobook"
        return "Chapter " + (p.chapter + 1) + "  ·  " + fmt(p.positionMs)
    }

    private fun libraryScreen(): View {
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, 0, 0, dp(24))
        }
        val head = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(12), 0)
        }
        head.addView(text("Your Library", 22f, Color.WHITE, true), LinearLayout.LayoutParams(0, WRAP, 1f))
        head.addView(button("+ Add books") { push { linkScreen() } }, LinearLayout.LayoutParams(dp(130), dp(40)))
        col.addView(head)

        val recent = recentItems().take(15)
        if (recent.isNotEmpty()) {
            val strip = rowViews(col, "Recently read").second
            recent.forEach { strip.addView(coverCard(it, readLabel(it))) }
        }

        val ebooks = Shelf.list(this)
        val onDevice = ebooks.filter { isLocal(it) }.sortedByDescending { Shelf.lastRead(this, it.id) }
        col.addView(text("On this device", 18f, Color.WHITE, true).apply { setPadding(dp(16), dp(22), dp(16), dp(4)) })
        if (onDevice.isEmpty()) {
            col.addView(text("No books on this phone yet. Tap + Add books to import your own files.", 14f, muted).apply { setPadding(dp(16), dp(4), dp(16), dp(8)) })
        }
        onDevice.forEach { e -> col.addView(listEntry(itemOf(e), ebookLabel(e))) }

        val online = ebooks.filter { !isLocal(it) }
        val audio = store.library()
        if (online.isNotEmpty() || audio.isNotEmpty()) {
            col.addView(text("Saved, not downloaded", 18f, Color.WHITE, true).apply { setPadding(dp(16), dp(22), dp(16), dp(4)) })
            online.forEach { e -> col.addView(listEntry(itemOf(e), ebookLabel(e))) }
            audio.forEach { b -> col.addView(listEntry(itemOf(b), progressLabel(b))) }
        }
        return scroll(col)
    }

    private fun listEntry(item: Item, subtitle: String): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
            setOnClickListener { openItem(item) }
            setOnLongClickListener {
                bookMenu(item)
                true
            }
        }
        val img = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setBackgroundColor(cardColor)
        }
        if (item.cover.isNotBlank()) img.load(item.cover)
        row.addView(img, LinearLayout.LayoutParams(dp(56), dp(80)))
        val c = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), 0, 0, 0)
        }
        c.addView(text(item.title, 16f, Color.WHITE, true).apply { maxLines = 2 })
        c.addView(text(subtitle, 13f, muted).apply { maxLines = 2 })
        row.addView(c, LinearLayout.LayoutParams(0, WRAP, 1f))
        return row
    }

    private fun ebookLabel(e: Ebook): String =
        (Shelf.progress(this, e.id) * 100).toInt().toString() + "% read" + (if (e.author.isNotBlank()) "  ·  " + e.author else "")

    private fun linkScreen(): View {
        val col = column()
        col.addView(text("Import from this phone", 20f, Color.WHITE, true))
        col.addView(text("Pick an EPUB, PDF, CBZ, TXT or HTML file you own.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        col.addView(button("Import book", true) { importLauncher.launch(arrayOf("*/*")) }, full(0))
        col.addView(text("Add from a link", 20f, Color.WHITE, true).apply { setPadding(0, dp(28), 0, 0) })
        col.addView(text("Paste a magnet or .torrent link you have. Bad Wolf sends it to TorBox, then plays the audio or opens the EPUB.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val link = EditText(this).apply {
            hint = "magnet:?xt=... or https://...torrent"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
        }
        col.addView(link)
        col.addView(button("Send to TorBox", true) {
            hideKeyboard(link)
            addLink(link.text.toString().trim())
        }, full(8))
        col.addView(text("Download from a link", 20f, Color.WHITE, true).apply { setPadding(0, dp(28), 0, 0) })
        col.addView(text("Paste a direct link to a PDF, EPUB, CBZ, TXT or HTML file. Bad Wolf downloads it and adds it to your Library.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val fileLink = EditText(this).apply {
            hint = "https://.../book.pdf"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
        }
        col.addView(fileLink)
        col.addView(button("Download and import", true) {
            hideKeyboard(fileLink)
            downloadLink(fileLink.text.toString().trim())
        }, full(8))
        return scroll(col)
    }

    // ---------- settings ----------

    private fun settingsScreen(): View {
        val col = column()
        col.addView(text("TorBox", 20f, Color.WHITE, true))
        col.addView(text("Paste your TorBox API key (torbox.app, Settings, API). It is only stored on this phone. TorBox is only used when you choose it on a book or add a link.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val key = EditText(this).apply {
            setText(store.apiKey)
            hint = "API key"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        col.addView(key)
        col.addView(button("Save", true) {
            store.apiKey = key.text.toString()
            chapterCache.clear()
            hideKeyboard(key)
            toast("Saved")
        }, full(12))
        col.addView(text("Home screen", 20f, Color.WHITE, true).apply { setPadding(0, dp(28), 0, 0) })
        col.addView(text("Choose which rows show on Home.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(4)) })
        val hiddenNow = hiddenRows()
        homeRows().forEach { (title, spec) ->
            val sw = Switch(this).apply {
                text = title
                setTextColor(Color.WHITE)
                isChecked = rowKey(spec) !in hiddenNow
                setPadding(0, dp(8), 0, dp(8))
                setOnCheckedChangeListener { _, on -> setRowHidden(rowKey(spec), !on) }
            }
            col.addView(sw, LinearLayout.LayoutParams(MATCH, WRAP))
        }
        col.addView(text("Addons", 20f, Color.WHITE, true).apply { setPadding(0, dp(28), 0, 0) })
        col.addView(text("Add your own catalogs, search and sources by pasting an addon's manifest link.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        Addons.list(this).forEach { ad ->
            val line = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, dp(6), 0, dp(6))
            }
            val info = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            info.addView(text(ad.name, 16f, Color.WHITE, true))
            val caps = listOfNotNull(
                if (ad.catalogs.isNotEmpty()) ad.catalogs.size.toString() + " catalogs" else null,
                if (ad.search) "search" else null,
                if (ad.sources) "sources" else null
            ).joinToString("  ·  ")
            info.addView(text(caps, 12f, muted))
            line.addView(info, LinearLayout.LayoutParams(0, WRAP, 1f))
            line.addView(button("Remove") {
                Addons.remove(this, ad.url)
                rowCache.clear()
                render()
            }, LinearLayout.LayoutParams(dp(96), dp(40)))
            col.addView(line)
        }
        val addonUrl = EditText(this).apply {
            hint = "https://.../manifest.json"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
        }
        col.addView(addonUrl)
        col.addView(button("Install addon", true) {
            hideKeyboard(addonUrl)
            installAddon(addonUrl.text.toString())
        }, full(8))
        col.addView(text("Sources: LibriVox and Creative Commons audiobooks and public-domain scanned books from the Internet Archive, and ebooks from Project Gutenberg.", 13f, muted).apply { setPadding(0, dp(24), 0, 0) })
        return scroll(col)
    }

    // ---------- book pages ----------

    private fun detailHeader(col: LinearLayout, cover: String, title: String, author: String, kind: String) {
        val img = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
        if (cover.isNotBlank()) img.load(cover)
        col.addView(img, LinearLayout.LayoutParams(MATCH, dp(240)))
        col.addView(text(title, 22f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, 0)
        })
        col.addView(text(author, 15f, muted).apply { gravity = Gravity.CENTER })
        col.addView(text(kind, 12f, accent).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(4), 0, 0)
        })
    }

    private fun audioDetail(b: Book): View {
        val col = column()
        detailHeader(col, b.cover, b.title, b.author, "Audiobook")
        val status = text("Choose where to listen from:", 14f, muted).apply { setPadding(0, dp(16), 0, dp(8)) }
        col.addView(status)
        val choices = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(choices)
        val chapterBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(12), 0, 0)
        }
        col.addView(chapterBox)

        fun load(viaTorBox: Boolean) {
            val cacheKey = b.id + "|" + viaTorBox
            choices.visibility = View.GONE
            val cached = chapterCache[cacheKey]
            if (cached != null) {
                status.text = if (viaTorBox) "Streaming through TorBox" else "Streaming from the Internet Archive"
                showChapters(b, cached, chapterBox)
                return
            }
            lifecycleScope.launch {
                try {
                    val chs = resolver.chapters(b, viaTorBox) { s -> status.text = s }
                    chapterCache[cacheKey] = chs
                    store.setChapterCount(b.id, chs.size)
                    showChapters(b, chs, chapterBox)
                } catch (e: Exception) {
                    status.text = e.message ?: "Something went wrong"
                    choices.visibility = View.VISIBLE
                }
            }
        }

        if (b.id.startsWith("ad_")) {
            status.text = ""
            loadSources(choices, "audiobook", b.id.substringAfter('~'), b.title, b.author, "")
            return scroll(col)
        }
        if (b.id.startsWith("tb_")) {
            choices.addView(button("Play from TorBox", true) { load(true) }, full(0))
        } else {
            choices.addView(button("Stream from Internet Archive", true) { load(false) }, full(0))
            choices.addView(button("Get it through TorBox") { load(true) }, full(8))
            loadSources(col, "audiobook", "lv:" + b.id, b.title, b.author, b.cover)
        }
        return scroll(col)
    }

    private fun showChapters(b: Book, chs: List<Chapter>, box: LinearLayout) {
        box.removeAllViews()
        val prog = store.progress(b.id)
        val label = if (prog != null && prog.chapter < chs.size) "Resume chapter " + (prog.chapter + 1) else "Play"
        box.addView(button(label, true) {
            val p = store.progress(b.id)
            if (p != null && p.chapter < chs.size) play(b, chs, p.chapter, p.positionMs) else play(b, chs, 0, 0L)
        }, full(0))
        chs.forEachIndexed { i, c ->
            val color = if (prog != null && prog.chapter == i) accent else Color.WHITE
            box.addView(text((i + 1).toString() + ".  " + c.title, 15f, color).apply {
                setPadding(0, dp(10), 0, dp(10))
                setOnClickListener { play(b, chs, i, 0L) }
            })
        }
    }

    private fun ebookDetail(e: Ebook): View {
        val col = column()
        val kind = when {
            isLocal(e) -> "Ebook  ·  on this device"
            e.url.startsWith("ia:") -> "Scanned book  ·  Internet Archive"
            e.id >= 1000000000 -> "Ebook  ·  from an addon"
            else -> "Ebook  ·  Project Gutenberg"
        }
        detailHeader(col, e.cover, e.title, e.author, kind)
        val pct = (Shelf.progress(this, e.id) * 100).toInt()
        if (pct > 0) col.addView(text(pct.toString() + "% read", 14f, muted).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, 0)
        })
        col.addView(text("Choose where to read it from:", 14f, muted).apply { setPadding(0, dp(16), 0, dp(8)) })
        when {
            isLocal(e) -> col.addView(button("Read", true) { push { readerScreen(e) } }, full(0))
            e.id >= 1000000000 -> col.addView(button("Read online", true) { push { readerScreen(e) } }, full(0))
            e.url.startsWith("ia:") -> col.addView(button("Download from Internet Archive", true) {
                downloadEbook(e.title) { Archive.downloadEpub(this, e.url.removePrefix("ia:")) }
            }, full(0))
            else -> {
                col.addView(button("Read online (Project Gutenberg)", true) { push { readerScreen(e) } }, full(0))
                col.addView(button("Download to this device") { downloadEbook(e.title) { gutenbergEpub(e.id) } }, full(8))
            }
        }
        if (!isLocal(e) && e.id < 1000000000) {
            loadSources(col, "ebook", if (e.url.startsWith("ia:")) e.url else "pg:" + e.id, e.title, e.author, e.cover)
        }
        return scroll(col)
    }

    private suspend fun gutenbergEpub(id: Int): File {
        val f = File(cacheDir, "pg" + id + ".epub")
        f.writeBytes(Net.bytes("https://www.gutenberg.org/ebooks/" + id + ".epub3.images"))
        return f
    }

    private fun downloadEbook(title: String, fetch: suspend () -> File) {
        toast("Downloading " + title + "…")
        lifecycleScope.launch {
            try {
                val book = withContext(Dispatchers.IO) { Importer.importEpub(this@MainActivity, Uri.fromFile(fetch())) }
                Shelf.add(this@MainActivity, book)
                toast("Saved to your Library")
                offerCleanup(book) { b -> push { readerScreen(b) } }
            } catch (ex: Exception) {
                toast("Couldn't download: " + (ex.message ?: "unknown error"))
            }
        }
    }

    private fun importBook(uri: Uri) {
        toast("Importing…")
        lifecycleScope.launch {
            try {
                val book = withContext(Dispatchers.IO) { Importer.importAny(this@MainActivity, uri) }
                Shelf.add(this@MainActivity, book)
                toast("Added " + book.title)
                offerCleanup(book) { b -> push { readerScreen(b) } }
            } catch (e: Exception) {
                toast("Couldn't import: " + (e.message ?: "unknown error"))
            }
        }
    }

    private fun downloadLink(url: String) {
        if (!url.startsWith("http")) {
            toast("Paste a link that starts with http")
            return
        }
        toast("Downloading…")
        lifecycleScope.launch {
            val dir = File(cacheDir, "dl_" + System.currentTimeMillis())
            try {
                dir.mkdirs()
                val name = Uri.decode(url.substringBefore('?').substringAfterLast('/')).replace('/', '_').ifBlank { "book" }
                val f = File(dir, name)
                Net.download(url, f)
                val book = withContext(Dispatchers.IO) { Importer.importAny(this@MainActivity, Uri.fromFile(f)) }
                Shelf.add(this@MainActivity, book)
                toast("Added " + book.title)
                offerCleanup(book) { b -> push { readerScreen(b) } }
            } catch (e: Exception) {
                toast("Couldn't download: " + (e.message ?: "error"))
            } finally {
                dir.deleteRecursively()
            }
        }
    }

    private fun addLink(link: String) {
        val key = store.apiKey
        if (key.isBlank()) {
            toast("Save your TorBox key in Settings first")
            return
        }
        if (link.isBlank()) {
            toast("Paste a link first")
            return
        }
        toast("Sending to TorBox…")
        lifecycleScope.launch {
            try {
                val tid = if (link.startsWith("magnet:")) {
                    TorBox.addMagnet(key, link)
                } else {
                    val name = link.substringAfterLast('/').substringBefore('?').removeSuffix(".torrent").ifBlank { "link" }
                    TorBox.add(key, Net.bytes(link), name)
                }
                var s = TorBox.status(key, tid)
                var waited = 0
                while (!s.ready && waited < 120) {
                    delay(4000)
                    waited += 4
                    s = TorBox.status(key, tid)
                }
                if (!s.ready) {
                    toast("TorBox is still downloading (" + (s.progress * 100).toInt() + "%). Send the same link again later.")
                    return@launch
                }
                handleTorBoxDownload(key, tid, s)
            } catch (e: Exception) {
                toast("TorBox: " + (e.message ?: "error"))
            }
        }
    }

    private suspend fun handleTorBoxDownload(key: String, tid: Int, s: TorBox.Status) {
        val epub = s.files.entries.firstOrNull { it.key.lowercase().endsWith(".epub") }
        val hasAudio = s.files.keys.any { isAudio(it) }
        if (hasAudio) {
            val b = Book("tb_" + tid, Meta.decode(s.name).ifBlank { "TorBox download" }, "From TorBox")
            store.addToLibrary(b)
            offerCleanupAudio(b) { nb -> push { audioDetail(nb) } }
        } else if (epub != null) {
            toast("Opening " + epub.key)
            val book = withContext(Dispatchers.IO) {
                val f = File(cacheDir, "tb_" + tid + ".epub")
                f.writeBytes(Net.bytes(TorBox.streamUrl(key, tid, epub.value)))
                Importer.importEpub(this@MainActivity, Uri.fromFile(f))
            }
            Shelf.add(this, book)
            offerCleanup(book) { b -> push { readerScreen(b) } }
        } else {
            toast("No audio or EPUB files found in that download")
        }
    }

    // ---------- tidy book names ----------

    // Looks the book up in Open Library; if the name there is cleaner, asks before changing it.
    private fun offerBetterName(title: String, author: String, quiet: Boolean, apply: (BookMatch) -> Unit, done: () -> Unit) {
        lifecycleScope.launch {
            val m = withTimeoutOrNull(15000) { runCatching { Meta.lookup(title, author) }.getOrNull() }
            if (m == null || !Meta.differs(title, author, m)) {
                if (!quiet) toast(if (m == null) "No match found in Open Library" else "The name already matches Open Library")
                done()
                return@launch
            }
            val found = m.title + (if (m.author.isNotBlank()) "\nby " + m.author else "")
            val mine = title + (if (author.isNotBlank()) "\nby " + author else "")
            var answered = false
            AlertDialog.Builder(this@MainActivity)
                .setTitle("Tidy up the name?")
                .setMessage("Open Library has this book as:\n\n" + found + "\n\nYours is called:\n\n" + mine)
                .setPositiveButton("Use the clean name") { _, _ ->
                    answered = true
                    apply(m)
                    toast("Updated")
                    done()
                }
                .setNegativeButton("Keep mine") { _, _ ->
                    answered = true
                    done()
                }
                .setOnDismissListener { if (!answered) done() }
                .show()
        }
    }

    private fun offerCleanup(e: Ebook, quiet: Boolean = true, then: (Ebook) -> Unit) {
        var result = e
        offerBetterName(e.title, e.author, quiet, { m ->
            result = e.copy(title = m.title, author = m.author.ifBlank { e.author }, cover = if (e.cover.isBlank()) m.cover else e.cover)
            Shelf.update(this, result)
            rowCache.clear()
        }) { then(result) }
    }

    private fun offerCleanupAudio(b: Book, quiet: Boolean = true, then: (Book) -> Unit) {
        var result = b
        offerBetterName(b.title, if (b.author == "From TorBox") "" else b.author, quiet, { m ->
            result = b.copy(title = m.title, author = m.author.ifBlank { b.author })
            store.addToLibrary(result)
        }) { then(result) }
    }

    private fun renameDialog(title: String, author: String, save: (String, String) -> Unit) {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(8), dp(20), 0)
        }
        val t = EditText(this).apply {
            setText(title)
            hint = "Title"
        }
        val a = EditText(this).apply {
            setText(author)
            hint = "Author"
        }
        box.addView(t)
        box.addView(a)
        AlertDialog.Builder(this)
            .setTitle("Edit name")
            .setView(box)
            .setPositiveButton("Save") { _, _ ->
                val nt = t.text.toString().trim()
                if (nt.isNotEmpty()) save(nt, a.text.toString().trim())
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    // ---------- addons ----------

    private fun installAddon(url: String) {
        if (url.isBlank()) {
            toast("Paste an addon link first")
            return
        }
        lifecycleScope.launch {
            try {
                val ad = Addons.install(this@MainActivity, url)
                rowCache.clear()
                toast("Installed " + ad.name)
                render()
            } catch (e: Exception) {
                toast("Couldn't install: " + (e.message ?: "error"))
            }
        }
    }

    private suspend fun addonSearch(q: String): List<AddonItem> {
        val out = ArrayList<AddonItem>()
        for (ad in Addons.list(this)) {
            if (!ad.search) continue
            for (type in listOf("ebook", "audiobook")) {
                out.addAll(runCatching { Addons.search(ad, type, q) }.getOrDefault(emptyList()))
            }
        }
        return out
    }

    private fun addonDetail(x: AddonItem): View {
        val col = column()
        val ad = Addons.find(this, x.addonId)
        val kind = if (x.type == "audiobook") "Audiobook" else "Ebook"
        detailHeader(col, x.cover, x.title, x.author, kind + "  ·  " + (ad?.name ?: if (x.addonId == "torbox") "Your TorBox" else "Addon"))
        loadSources(col, x.type, x.id, x.title, x.author, x.cover)
        return scroll(col)
    }

    // Searches every source separately and shows each copy the moment that source answers.
    private fun loadSources(box: LinearLayout, type: String, id: String, title: String, author: String, cover: String) {
        val addons = Addons.list(this).filter { it.sources }
        val useTb = store.apiKey.isNotBlank()
        val usePublic = !id.startsWith("tbx:")
        if (addons.isEmpty() && !useTb && !usePublic) return
        box.addView(text("Find a copy", 18f, Color.WHITE, true).apply { setPadding(0, dp(20), 0, dp(4)) })
        val status = text("", 13f, muted)
        box.addView(status)
        val results = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        box.addView(results)
        val pending = LinkedHashSet<String>()
        var found = 0

        fun refresh() {
            status.text = when {
                pending.isNotEmpty() -> "Searching " + pending.joinToString(", ") + "…  (" + found + " found so far)"
                found == 0 -> "Nothing found in your TorBox or the free libraries"
                else -> found.toString() + " found"
            }
        }

        fun task(name: String, work: suspend () -> List<View>) {
            pending.add(name)
            refresh()
            lifecycleScope.launch {
                val views = runCatching { work() }.getOrDefault(emptyList())
                views.forEach {
                    results.addView(it, full(8))
                    found++
                }
                pending.remove(name)
                refresh()
            }
        }

        if (useTb) {
            task("your TorBox") { torboxSources(type, id, title).map { src -> sourceButton(tbAddon, src, id, title, author, cover) } }
        }
        if (usePublic) {
            task("LibriVox") {
                Archive.search(title).filter { TorBoxLibrary.matches(title, it.title) && "lv:" + it.id != id }.take(3)
                    .map { b -> button("Audiobook: " + b.title + " (LibriVox)") { push { audioDetail(b) } } }
            }
            task("Project Gutenberg") {
                Gutenberg.search(title).filter { TorBoxLibrary.matches(title, it.title) && "pg:" + it.id != id }.take(3)
                    .map { e -> button("Ebook: " + e.title + " (Project Gutenberg)") { push { ebookDetail(e) } } }
            }
            task("Internet Archive") {
                Archive.searchTexts(title).filter { TorBoxLibrary.matches(title, it.title) && it.url != id }.take(3)
                    .map { e -> button("Scanned book: " + e.title + " (Internet Archive)") { push { ebookDetail(e) } } }
            }
            task("Open Library") {
                val url = openLibraryBorrow(title, author)
                if (url == null) emptyList() else listOf(button("Borrow free on Open Library") { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) })
            }
        }
        addons.forEach { ad ->
            task(ad.name) { Addons.sources(ad, type, id, title, author).map { src -> sourceButton(ad, src, id, title, author, cover) } }
        }
    }

    private val tbAddon = Addon("", "torbox", "Your TorBox", "", emptyList(), false, true)

    // Finds copies of a book that are already in the user's own TorBox account.
    private suspend fun torboxSources(type: String, id: String, title: String): List<Source> {
        val key = store.apiKey
        val files = runCatching { TorBoxLibrary.files(key) }.getOrDefault(emptyList())
        val out = ArrayList<Source>()
        if (id.startsWith("tbx:")) {
            val parts = id.removePrefix("tbx:").split(":")
            if (parts.size == 3) {
                files.filter { it.kind == parts[0] && it.downloadId.toString() == parts[1] && it.fileId.toString() == parts[2] }
                    .forEach { out.add(Source("Your TorBox: " + it.name, "epub", TorBoxLibrary.url(key, it), emptyList())) }
            } else if (parts.size == 2) {
                val fs = files.filter { it.kind == parts[0] && it.downloadId.toString() == parts[1] && isAudio(it.name) }.sortedBy { it.name }
                if (fs.isNotEmpty()) {
                    out.add(Source("Your TorBox: " + fs[0].downloadName, "audio", "", fs.map { Chapter(it.name.substringBeforeLast('.'), TorBoxLibrary.url(key, it)) }))
                }
            }
            return out
        }
        run {
            files.filter { it.name.lowercase().endsWith(".epub") && (TorBoxLibrary.matches(title, it.name) || TorBoxLibrary.matches(title, it.downloadName)) }
                .forEach { out.add(Source("Your TorBox: " + it.name, "epub", TorBoxLibrary.url(key, it), emptyList())) }
        }
        run {
            files.filter { isAudio(it.name) && TorBoxLibrary.matches(title, it.downloadName) }
                .groupBy { it.kind + ":" + it.downloadId }.values.forEach { fs ->
                    val sorted = fs.sortedBy { it.name }
                    out.add(Source("Your TorBox: " + sorted[0].downloadName, "audio", "", sorted.map { Chapter(it.name.substringBeforeLast('.'), TorBoxLibrary.url(key, it)) }))
                }
        }
        return out
    }

    // Free, legal copies in every format, searched at the same time: LibriVox, Project Gutenberg,
    // Internet Archive scans and Open Library loans. The book's own entry is left out.
    private suspend fun publicSources(id: String, title: String, author: String): List<Pair<String, () -> Unit>> = coroutineScope {
        val audioJob = async { runCatching { Archive.search(title) }.getOrDefault(emptyList()) }
        val pgJob = async { runCatching { Gutenberg.search(title) }.getOrDefault(emptyList()) }
        val iaJob = async { runCatching { Archive.searchTexts(title) }.getOrDefault(emptyList()) }
        val olJob = async { runCatching { openLibraryBorrow(title, author) }.getOrNull() }
        val out = ArrayList<Pair<String, () -> Unit>>()
        audioJob.await().filter { TorBoxLibrary.matches(title, it.title) && "lv:" + it.id != id }.take(3).forEach { b ->
            out.add(Pair("Audiobook: " + b.title + " (LibriVox)", { push { audioDetail(b) } }))
        }
        pgJob.await().filter { TorBoxLibrary.matches(title, it.title) && "pg:" + it.id != id }.take(3).forEach { e ->
            out.add(Pair("Ebook: " + e.title + " (Project Gutenberg)", { push { ebookDetail(e) } }))
        }
        iaJob.await().filter { TorBoxLibrary.matches(title, it.title) && it.url != id }.take(3).forEach { e ->
            out.add(Pair("Scanned book: " + e.title + " (Internet Archive)", { push { ebookDetail(e) } }))
        }
        val borrow = olJob.await()
        if (borrow != null) {
            out.add(Pair("Borrow free on Open Library", { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(borrow))) }))
        }
        out
    }

    private suspend fun openLibraryBorrow(title: String, author: String): String? {
        val url = Uri.parse("https://openlibrary.org/search.json").buildUpon()
            .appendQueryParameter("title", title)
            .appendQueryParameter("author", author)
            .appendQueryParameter("fields", "key,title,ebook_access")
            .appendQueryParameter("limit", "5")
            .build().toString()
        val docs = JSONObject(Net.text(url)).optJSONArray("docs") ?: return null
        for (i in 0 until docs.length()) {
            val d = docs.getJSONObject(i)
            val access = d.optString("ebook_access")
            if (access == "borrowable" || access == "public") return "https://openlibrary.org" + d.optString("key")
        }
        return null
    }

    private fun onlineId(url: String): Int = (url.hashCode() and 0x3fffffff) + 1000000000

    private fun sourceButton(ad: Addon, src: Source, id: String, title: String, author: String, cover: String): Button {
        val label = when (src.kind) {
            "audio" -> "Listen: " + src.name
            "html" -> "Read online: " + src.name
            "magnet", "torrent" -> "Send to TorBox: " + src.name
            else -> "Download EPUB: " + src.name
        }
        return button(label) {
            when (src.kind) {
                "audio" -> {
                    val b = Book("ad_" + ad.id + "~" + id, title, author)
                    if (src.chapters.isEmpty()) {
                        toast("This source has no audio files")
                    } else {
                        val p = store.progress(b.id)
                        if (p != null && p.chapter < src.chapters.size) play(b, src.chapters, p.chapter, p.positionMs) else play(b, src.chapters, 0, 0L)
                    }
                }
                "html" -> push { readerScreen(Ebook(onlineId(src.url), title, author, cover, src.url)) }
                "magnet", "torrent" -> addLink(src.url)
                else -> downloadEbook(title) {
                    val f = File(cacheDir, "addon_" + onlineId(src.url) + ".epub")
                    f.writeBytes(Net.bytes(src.url))
                    f
                }
            }
        }
    }

    // ---------- long-press book menu ----------

    private fun bookMenu(item: Item) {
        val e = item.ebook
        val b = item.audio
        val labels = ArrayList<String>()
        val actions = ArrayList<() -> Unit>()
        fun opt(label: String, action: () -> Unit) {
            labels.add(label)
            actions.add(action)
        }
        if (e != null) {
            val pct = (Shelf.progress(this, e.id) * 100).toInt()
            val online = e.url.startsWith("ia:")
            opt(if (pct > 0) "Resume (" + pct + "%)" else "Open") { if (online) openItem(item) else push { readerScreen(e) } }
            if (!online) {
                opt("Start from the beginning") {
                    Shelf.setProgress(this, e.id, 0f)
                    push { readerScreen(e) }
                }
                opt("Mark as finished") {
                    Shelf.setProgress(this, e.id, 1f)
                    toast("Marked as finished")
                    render()
                }
            }
            opt("Book details") { push { ebookDetail(e) } }
            if (Shelf.list(this).any { it.id == e.id }) {
                opt("Fix name and cover") { offerCleanup(e, false) { render() } }
                opt("Edit name") {
                    renameDialog(e.title, e.author) { t, a ->
                        Shelf.update(this, e.copy(title = t, author = a))
                        render()
                    }
                }
                val local = isLocal(e)
                opt(if (local) "Delete from this device" else "Remove from Library") {
                    confirmRemove(e.title, local) {
                        Shelf.remove(this, e)
                        toast(if (local) "Deleted" else "Removed")
                        render()
                    }
                }
            }
        } else if (b != null) {
            val p = store.progress(b.id)
            opt(if (p != null) "Resume" else "Play") { openItem(item) }
            if (p != null) {
                opt("Start from the beginning") {
                    store.clearProgress(b.id)
                    toast("Back to the start")
                    render()
                }
            }
            opt("Book details") { push { audioDetail(b) } }
            if (store.library().any { it.id == b.id }) {
                opt("Fix name") { offerCleanupAudio(b, false) { render() } }
                opt("Edit name") {
                    renameDialog(b.title, b.author) { t, a ->
                        store.addToLibrary(b.copy(title = t, author = a))
                        render()
                    }
                }
                opt("Remove from Library") {
                    confirmRemove(b.title, false) {
                        store.removeFromLibrary(b.id)
                        toast("Removed")
                        render()
                    }
                }
            }
        } else {
            opt("Open") { openItem(item) }
        }
        AlertDialog.Builder(this)
            .setTitle(item.title)
            .setItems(labels.toTypedArray()) { _, which -> actions[which]() }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun confirmRemove(title: String, deletesFile: Boolean, onYes: () -> Unit) {
        val msg = if (deletesFile) "This deletes the book's file from this phone. You can't undo this."
        else "It will leave your Library and Continue row, and your place in it will be forgotten."
        AlertDialog.Builder(this)
            .setTitle((if (deletesFile) "Delete " else "Remove ") + "“" + title + "”?")
            .setMessage(msg)
            .setPositiveButton(if (deletesFile) "Delete" else "Remove") { _, _ -> onYes() }
            .setNegativeButton("Cancel", null)
            .show()
    }

    // ---------- reader menu (shared by both readers) ----------

    private fun applyBrightness(v: Float) {
        val lp = window.attributes
        if (lp.screenBrightness == v) return
        lp.screenBrightness = v
        window.attributes = lp
    }

    private class Chrome(val top: LinearLayout, val bottom: LinearLayout, val pageLabel: TextView, val seek: SeekBar, val mark: Button, val buttons: LinearLayout) {
        fun toggle() {
            val vis = if (top.visibility == View.VISIBLE) View.GONE else View.VISIBLE
            top.visibility = vis
            bottom.visibility = vis
        }
    }

    // Hidden bars that appear when the middle of the page is tapped: back, bookmark, page slider, brightness and settings.
    private fun readerChrome(frame: FrameLayout, e: Ebook, seekMax: Int): Chrome {
        val barColor = Color.parseColor("#F21E1E1E")
        val top = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(barColor)
            setPadding(dp(8), dp(6), dp(8), dp(6))
            visibility = View.GONE
        }
        top.addView(button("‹ Back") { onBackPressedDispatcher.onBackPressed() }, LinearLayout.LayoutParams(dp(88), dp(40)))
        top.addView(text(e.title, 15f, Color.WHITE, true).apply {
            maxLines = 1
            setPadding(dp(10), 0, dp(6), 0)
        }, LinearLayout.LayoutParams(0, WRAP, 1f))
        val mark = button("Bookmark") {}
        top.addView(mark, LinearLayout.LayoutParams(dp(124), dp(40)))
        frame.addView(top, FrameLayout.LayoutParams(MATCH, WRAP, Gravity.TOP))

        val bottom = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(barColor)
            setPadding(dp(12), dp(8), dp(12), dp(12))
            visibility = View.GONE
        }
        val pageLabel = text("", 13f, muted).apply { gravity = Gravity.CENTER }
        bottom.addView(pageLabel, LinearLayout.LayoutParams(MATCH, WRAP))
        val seek = SeekBar(this).apply { max = maxOf(1, seekMax) }
        bottom.addView(seek, LinearLayout.LayoutParams(MATCH, dp(36)))

        val bRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        bRow.addView(text("Brightness", 13f, muted), LinearLayout.LayoutParams(dp(80), WRAP))
        val saved = Shelf.brightness(this)
        val bSeek = SeekBar(this).apply {
            max = 100
            progress = ((if (saved < 0) 0.5f else saved) * 100).toInt()
        }
        bRow.addView(bSeek, LinearLayout.LayoutParams(0, dp(36), 1f))
        val auto = button(if (saved < 0) "Auto ✓" else "Auto") {}
        bRow.addView(auto, LinearLayout.LayoutParams(dp(86), dp(36)))
        bSeek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar?, progress: Int, fromUser: Boolean) {
                if (!fromUser) return
                val v = maxOf(0.02f, progress / 100f)
                Shelf.setBrightness(this@MainActivity, v)
                applyBrightness(v)
                auto.text = "Auto"
            }
            override fun onStartTrackingTouch(s: SeekBar?) {}
            override fun onStopTrackingTouch(s: SeekBar?) {}
        })
        auto.setOnClickListener {
            Shelf.setBrightness(this, -1f)
            applyBrightness(-1f)
            auto.text = "Auto ✓"
        }
        bottom.addView(bRow, LinearLayout.LayoutParams(MATCH, WRAP))

        val buttons = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        bottom.addView(buttons, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(4) })
        frame.addView(bottom, FrameLayout.LayoutParams(MATCH, WRAP, Gravity.BOTTOM))
        applyBrightness(saved)
        return Chrome(top, bottom, pageLabel, seek, mark, buttons)
    }

    private fun ctlRow(parent: LinearLayout, vararg items: Button) {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        items.forEach { row.addView(it, LinearLayout.LayoutParams(0, dp(42), 1f).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }) }
        parent.addView(row, LinearLayout.LayoutParams(MATCH, WRAP))
    }

    private fun isMarked(e: Ebook, frac: Float, total: Int): Boolean {
        val span = maxOf(1, total - 1)
        return Shelf.bookmarks(this, e.id).any { Math.abs(it * span - frac * span) < 0.5f }
    }

    private fun toggleMark(e: Ebook, frac: Float, total: Int) {
        val span = maxOf(1, total - 1)
        val marks = Shelf.bookmarks(this, e.id)
        if (isMarked(e, frac, total)) {
            Shelf.setBookmarks(this, e.id, marks.filter { Math.abs(it * span - frac * span) >= 0.5f })
            toast("Bookmark removed")
        } else {
            Shelf.setBookmarks(this, e.id, marks + frac)
            toast("Bookmarked")
        }
    }

    private fun showBookmarks(e: Ebook, total: Int, changed: () -> Unit, jump: (Float) -> Unit) {
        val marks = Shelf.bookmarks(this, e.id)
        if (marks.isEmpty()) {
            toast("No bookmarks yet. Tap Bookmark at the top to mark a page.")
            return
        }
        val labels = marks.map { if (total > 1) "Page " + (Math.round(it * (total - 1)) + 1) + " of " + total else (it * 100).toInt().toString() + "%" }
        AlertDialog.Builder(this)
            .setTitle("Bookmarks")
            .setItems(labels.toTypedArray()) { _, i -> jump(marks[i]) }
            .setNeutralButton("Clear all") { _, _ ->
                Shelf.setBookmarks(this, e.id, emptyList())
                changed()
            }
            .setNegativeButton("Close", null)
            .show()
    }

    // ---------- PDF and comic pages ----------

    private fun isLocal(e: Ebook): Boolean =
        e.url.startsWith("file:") || e.url.startsWith("pdf:") || e.url.startsWith("cbz:")

    private var openPdf: PdfRenderer? = null

    private fun closePdf() {
        try {
            openPdf?.close()
        } catch (x: Exception) {
            // already closed
        }
        openPdf = null
    }

    // One page fills the screen; swipe or tap the edges to snap to the next or previous page. Tap the middle for the menu.
    private fun pageBookScreen(e: Ebook): View {
        Shelf.add(this, e)
        val isPdf = e.url.startsWith("pdf:")
        val path = e.url.substringAfter(':')
        val pdf = if (isPdf) runCatching { PdfRenderer(ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)) }.getOrNull() else null
        if (isPdf && pdf == null) return column().apply { addView(text("Couldn't open this PDF", 15f, muted)) }
        openPdf = pdf
        val images = if (isPdf) emptyList() else (File(path).listFiles() ?: emptyArray()).filter { it.isFile }.sortedBy { it.name }
        val count = pdf?.pageCount ?: images.size
        if (count == 0) return column().apply { addView(text("This book has no pages", 15f, muted)) }
        ownBack = true
        val screenW = resources.displayMetrics.widthPixels
        val cache = LruCache<Int, Bitmap>(6)
        val invert = ColorMatrixColorFilter(floatArrayOf(-1f, 0f, 0f, 0f, 255f, 0f, -1f, 0f, 0f, 255f, 0f, 0f, -1f, 0f, 255f, 0f, 0f, 0f, 1f, 0f))
        var dark = Shelf.theme(this) == 0

        fun pageBitmap(i: Int): Bitmap? {
            val p = pdf ?: return null
            val hit = cache.get(i)
            if (hit != null) return hit
            return try {
                val pg = p.openPage(i)
                val h = (screenW.toLong() * pg.height / pg.width).toInt()
                val bmp = Bitmap.createBitmap(screenW, h, Bitmap.Config.ARGB_8888)
                bmp.eraseColor(Color.WHITE)
                pg.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                pg.close()
                cache.put(i, bmp)
                bmp
            } catch (x: Exception) {
                null
            }
        }

        val frame = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        // Three page views side by side (previous, current, next) so the next page slides in under your finger.
        val pager = FrameLayout(this)
        frame.addView(pager, FrameLayout.LayoutParams(MATCH, MATCH))
        val views = Array(3) {
            ImageView(this).apply {
                scaleType = ImageView.ScaleType.FIT_CENTER
                setBackgroundColor(Color.BLACK)
            }
        }
        views.forEach { pager.addView(it, FrameLayout.LayoutParams(MATCH, MATCH)) }
        val ui = readerChrome(frame, e, count - 1)
        var page = (Shelf.progress(this, e.id) * (count - 1) + 0.5f).toInt().coerceIn(0, count - 1)
        var animating = false

        fun w(): Float = maxOf(1, pager.width).toFloat()
        fun place(dx: Float) {
            for (k in 0..2) views[k].translationX = (k - 1) * w() + dx
        }
        fun bind(v: ImageView, i: Int) {
            if (i < 0 || i >= count) {
                v.setImageDrawable(null)
                return
            }
            if (pdf != null) {
                v.setImageBitmap(pageBitmap(i))
                if (dark) v.colorFilter = invert else v.clearColorFilter()
            } else {
                v.load(images[i])
            }
        }
        fun frac(): Float = if (count > 1) page.toFloat() / (count - 1) else 0f
        fun refreshMark() {
            ui.mark.text = if (isMarked(e, frac(), count)) "Bookmarked ✓" else "Bookmark"
        }

        fun show(i: Int) {
            page = i.coerceIn(0, count - 1)
            bind(views[1], page)
            place(0f)
            val shown = page
            pager.post {
                if (page == shown) {
                    bind(views[0], shown - 1)
                    bind(views[2], shown + 1)
                }
            }
            ui.pageLabel.text = "Page " + (page + 1) + " of " + count
            ui.seek.progress = page
            Shelf.setProgress(this, e.id, frac())
            refreshMark()
        }

        // dir 1 = next page, -1 = previous, 0 = spring back to the current page.
        fun slide(dir0: Int) {
            if (animating) return
            val dir = if (page + dir0 < 0 || page + dir0 >= count) 0 else dir0
            animating = true
            ValueAnimator.ofFloat(views[1].translationX, -dir * w()).apply {
                duration = if (dir == 0) 160L else 220L
                interpolator = DecelerateInterpolator(1.8f)
                addUpdateListener { place(it.animatedValue as Float) }
                addListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        animating = false
                        if (dir != 0) show(page + dir) else place(0f)
                    }
                })
                start()
            }
        }

        pager.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> if (!animating) place(0f) }

        ui.mark.setOnClickListener {
            toggleMark(e, frac(), count)
            refreshMark()
        }
        val marksBtn = button("Bookmarks") { showBookmarks(e, count, { refreshMark() }) { f -> show(Math.round(f * (count - 1))) } }
        if (pdf != null) {
            val themeBtn = button(if (dark) "Dark pages" else "Light pages") {}
            themeBtn.setOnClickListener {
                dark = !dark
                Shelf.setTheme(this, if (dark) 0 else 2)
                themeBtn.text = if (dark) "Dark pages" else "Light pages"
                show(page)
            }
            ctlRow(ui.buttons, themeBtn, marksBtn)
        } else {
            ctlRow(ui.buttons, marksBtn)
        }

        var downX = 0f
        var downY = 0f
        var downT = 0L
        var dragging = false
        pager.setOnTouchListener { _, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = ev.x
                    downY = ev.y
                    downT = ev.eventTime
                    dragging = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = ev.x - downX
                    if (!dragging && Math.abs(dx) > dp(10) && Math.abs(dx) > Math.abs(ev.y - downY)) dragging = true
                    if (dragging && !animating) {
                        val d = if ((page == 0 && dx > 0) || (page == count - 1 && dx < 0)) dx / 3 else dx
                        place(d)
                    }
                }
                MotionEvent.ACTION_UP -> {
                    val dx = ev.x - downX
                    if (dragging) {
                        val v = dx / maxOf(1L, ev.eventTime - downT) / resources.displayMetrics.density
                        slide(if (dx < -w() * 0.2f || v < -0.4f) 1 else if (dx > w() * 0.2f || v > 0.4f) -1 else 0)
                    } else if (Math.abs(dx) < dp(12) && Math.abs(ev.y - downY) < dp(12)) {
                        val x = ev.x / w()
                        val y = ev.y / maxOf(1, pager.height)
                        when {
                            ui.top.visibility == View.VISIBLE -> ui.toggle()
                            y < 0.18f -> ui.toggle()
                            x < 0.35f -> slide(-1)
                            x > 0.65f -> slide(1)
                            else -> ui.toggle()
                        }
                    }
                    dragging = false
                }
                MotionEvent.ACTION_CANCEL -> {
                    if (dragging) slide(0)
                    dragging = false
                }
            }
            true
        }

        ui.seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar?, progress: Int, fromUser: Boolean) {
                if (fromUser) ui.pageLabel.text = "Page " + (progress + 1) + " of " + count
            }
            override fun onStartTrackingTouch(s: SeekBar?) {}
            override fun onStopTrackingTouch(s: SeekBar?) {
                show(ui.seek.progress)
            }
        })

        show(page)
        return frame
    }

    // ---------- reader ----------

    private fun readerScreen(e: Ebook): View {
        if (e.url.startsWith("pdf:") || e.url.startsWith("cbz:")) return pageBookScreen(e)
        ownBack = true
        Shelf.add(this, e)
        val themes = listOf(
            Triple("Dark", "#121212", "#E6E6E6"),
            Triple("Sepia", "#F4ECD8", "#3B2F2F"),
            Triple("Light", "#FFFFFF", "#111111")
        )
        val spacings = listOf(Pair("Tight", "1.35"), Pair("Normal", "1.6"), Pair("Loose", "1.9"))
        val fonts = listOf(Pair("Serif", "Georgia,serif"), Pair("Sans", "Roboto,Arial,sans-serif"))
        val frame = FrameLayout(this)
        val web = WebView(this)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.settings.allowFileAccess = true
        web.setBackgroundColor(Color.parseColor(themes[Shelf.theme(this) % themes.size].second))
        frame.addView(web, FrameLayout.LayoutParams(MATCH, MATCH))
        val ui = readerChrome(frame, e, 1000)
        ui.pageLabel.text = "Loading…"

        var total = 1
        var current = 0
        var dragging = false

        fun frac(): Float = if (total > 1) current.toFloat() / (total - 1) else 0f
        fun refreshMark() {
            ui.mark.text = if (isMarked(e, frac(), total)) "Bookmarked ✓" else "Bookmark"
        }

        fun restyle() {
            val t = themes[Shelf.theme(this) % themes.size]
            web.setBackgroundColor(Color.parseColor(t.second))
            val js = "window.bwSetup && window.bwSetup(" + Shelf.fontSize(this) + ",'" + t.second + "','" + t.third + "'," +
                Shelf.progress(this, e.id) + "," + spacings[Shelf.spacing(this) % spacings.size].second + ",'" + fonts[Shelf.font(this) % fonts.size].second + "')"
            web.evaluateJavascript(js, null)
        }

        val themeBtn = button(themes[Shelf.theme(this) % themes.size].first) {}
        themeBtn.setOnClickListener {
            val next = (Shelf.theme(this) + 1) % themes.size
            Shelf.setTheme(this, next)
            themeBtn.text = themes[next].first
            restyle()
        }
        val fontBtn = button(fonts[Shelf.font(this) % fonts.size].first) {}
        fontBtn.setOnClickListener {
            val next = (Shelf.font(this) + 1) % fonts.size
            Shelf.setFont(this, next)
            fontBtn.text = fonts[next].first
            restyle()
        }
        val spaceBtn = button("Spacing: " + spacings[Shelf.spacing(this) % spacings.size].first) {}
        spaceBtn.setOnClickListener {
            val next = (Shelf.spacing(this) + 1) % spacings.size
            Shelf.setSpacing(this, next)
            spaceBtn.text = "Spacing: " + spacings[next].first
            restyle()
        }
        ctlRow(ui.buttons,
            button("A-") {
                Shelf.setFontSize(this, maxOf(12, Shelf.fontSize(this) - 2))
                restyle()
            },
            button("A+") {
                Shelf.setFontSize(this, minOf(36, Shelf.fontSize(this) + 2))
                restyle()
            },
            themeBtn,
            fontBtn
        )
        ctlRow(ui.buttons, spaceBtn, button("Bookmarks") {
            showBookmarks(e, total, { refreshMark() }) { f ->
                web.evaluateJavascript("window.bwGo && window.bwGo(" + Math.round(f * (total - 1)) + ")", null)
            }
        })
        ui.mark.setOnClickListener {
            toggleMark(e, frac(), total)
            refreshMark()
        }

        ui.seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar?, progress: Int, fromUser: Boolean) {
                if (fromUser && total > 1) ui.pageLabel.text = "Page " + (progress * (total - 1) / 1000 + 1) + " of " + total
            }
            override fun onStartTrackingTouch(s: SeekBar?) {
                dragging = true
            }
            override fun onStopTrackingTouch(s: SeekBar?) {
                dragging = false
                val p = if (total > 1) ui.seek.progress * (total - 1) / 1000 else 0
                web.evaluateJavascript("window.bwGo && window.bwGo(" + p + ")", null)
            }
        })

        web.addJavascriptInterface(object {
            @JavascriptInterface
            fun onPage(p: Int, t: Int) {
                runOnUiThread {
                    total = t
                    current = p
                    ui.pageLabel.text = "Page " + (p + 1) + " of " + t
                    if (!dragging) ui.seek.progress = if (t > 1) p * 1000 / (t - 1) else 0
                    Shelf.setProgress(this@MainActivity, e.id, frac())
                    refreshMark()
                }
            }

            @JavascriptInterface
            fun toggle() {
                runOnUiThread { ui.toggle() }
            }

            @JavascriptInterface
            fun tap(zone: String) {
                runOnUiThread {
                    if (ui.top.visibility == View.VISIBLE) ui.toggle()
                    else when (zone) {
                        "prev" -> web.evaluateJavascript("window.bwStep && window.bwStep(-1)", null)
                        "next" -> web.evaluateJavascript("window.bwStep && window.bwStep(1)", null)
                        else -> ui.toggle()
                    }
                }
            }
        }, "BW")

        web.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView?, url: String?) {
                view?.evaluateJavascript(READER_JS, null)
                restyle()
            }
        }
        web.loadUrl(e.url)
        return frame
    }

    // ---------- player ----------

    private fun playerScreen(): View {
        val col = column()
        val img = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
        var artLoaded = false
        col.addView(img, LinearLayout.LayoutParams(MATCH, dp(260)))
        val bookTitle = text("", 20f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, 0)
        }
        val chTitle = text("", 15f, muted).apply { gravity = Gravity.CENTER }
        col.addView(bookTitle)
        col.addView(chTitle)

        val seek = SeekBar(this).apply { max = 1000 }
        col.addView(seek, LinearLayout.LayoutParams(MATCH, dp(48)).apply { topMargin = dp(16) })
        val times = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val pos = text("0:00", 13f, muted)
        val dur = text("0:00", 13f, muted).apply { gravity = Gravity.END }
        times.addView(pos, LinearLayout.LayoutParams(0, WRAP, 1f))
        times.addView(dur, LinearLayout.LayoutParams(0, WRAP, 1f))
        col.addView(times)

        var dragging = false
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar?, progress: Int, fromUser: Boolean) {}
            override fun onStartTrackingTouch(s: SeekBar?) {
                dragging = true
            }
            override fun onStopTrackingTouch(s: SeekBar?) {
                dragging = false
                val ctl = controller ?: return
                val d = ctl.duration
                if (d > 0) ctl.seekTo(d * seek.progress / 1000)
            }
        })

        fun addTo(row: LinearLayout, v: View, width: Int) {
            row.addView(v, LinearLayout.LayoutParams(dp(width), dp(52)).apply { setMargins(dp(4), 0, dp(4), 0) })
        }

        val row1 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, dp(16), 0, 0)
        }
        val playBtn = button("Play", true) { togglePlay() }
        addTo(row1, button("⏮") { controller?.seekToPreviousMediaItem() }, 52)
        addTo(row1, button("-30") { controller?.let { it.seekTo(maxOf(0L, it.currentPosition - 30000)) } }, 64)
        addTo(row1, playBtn, 88)
        addTo(row1, button("+30") { controller?.let { it.seekTo(it.currentPosition + 30000) } }, 64)
        addTo(row1, button("⏭") { controller?.seekToNextMediaItem() }, 52)
        col.addView(row1)

        val row2 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, 0)
        }
        val speeds = listOf(0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)
        val speedBtn = button(speedLabel(store.speed)) {}
        speedBtn.setOnClickListener {
            val next = speeds[(speeds.indexOf(store.speed) + 1) % speeds.size]
            store.speed = next
            controller?.setPlaybackSpeed(next)
            speedBtn.text = speedLabel(next)
        }
        val sleeps = listOf(0, 15, 30, 45, 60)
        val sleepBtn = button(sleepLabel()) {}
        sleepBtn.setOnClickListener {
            val cur = if (PlaybackService.sleepAtMs == 0L) 0 else sleepMinutes
            val next = sleeps[(sleeps.indexOf(cur) + 1) % sleeps.size]
            sleepMinutes = next
            PlaybackService.sleepAtMs = if (next == 0) 0L else System.currentTimeMillis() + next * 60000L
            sleepBtn.text = sleepLabel()
        }
        addTo(row2, speedBtn, 120)
        addTo(row2, sleepBtn, 150)
        col.addView(row2)

        ticker = {
            val ctl = controller
            if (ctl != null && ctl.mediaItemCount > 0) {
                val m = ctl.mediaMetadata
                if (!artLoaded && m.artworkUri != null) {
                    img.load(m.artworkUri)
                    artLoaded = true
                }
                bookTitle.text = (m.artist ?: "").toString()
                chTitle.text = (m.title ?: "").toString() + "  (" + (ctl.currentMediaItemIndex + 1) + "/" + ctl.mediaItemCount + ")"
                val d = ctl.duration
                val p = ctl.currentPosition
                if (!dragging && d > 0) seek.progress = (p * 1000 / d).toInt()
                pos.text = fmt(p)
                dur.text = if (d > 0) fmt(d) else "--:--"
                val busy = ctl.playWhenReady && ctl.playbackState == Player.STATE_BUFFERING
                playBtn.text = if (busy) "…" else if (ctl.isPlaying) "Pause" else "Play"
                sleepBtn.text = sleepLabel()
            }
        }
        return scroll(col)
    }

    private fun play(b: Book, chs: List<Chapter>, index: Int, positionMs: Long) {
        val c = controller
        if (c == null) {
            toast("Player is starting, try again in a second")
            return
        }
        val items = chs.mapIndexed { i, ch ->
            MediaItem.Builder()
                .setMediaId(b.id + "|" + i)
                .setUri(ch.url)
                .setRequestMetadata(MediaItem.RequestMetadata.Builder().setMediaUri(Uri.parse(ch.url)).build())
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle(ch.title)
                        .setArtist(b.title)
                        .setAlbumTitle(b.author)
                        .setArtworkUri(Uri.parse(b.cover))
                        .build()
                )
                .build()
        }
        c.setMediaItems(items, index, positionMs)
        c.setPlaybackSpeed(store.speed)
        c.prepare()
        c.play()
        store.addToLibrary(b)
        push { playerScreen() }
    }

    private fun togglePlay() {
        val c = controller ?: return
        if (c.isPlaying) {
            c.pause()
        } else {
            if (c.playbackState == Player.STATE_IDLE) c.prepare()
            c.play()
        }
    }

    private fun refreshMini() {
        val c = controller
        if (c == null || c.mediaItemCount == 0) {
            miniBar.visibility = View.GONE
            return
        }
        miniBar.visibility = View.VISIBLE
        val m = c.mediaMetadata
        miniTitle.text = (m.artist ?: "").toString() + "  ·  " + (m.title ?: "").toString()
        miniPlay.text = if (c.isPlaying) "Pause" else "Play"
    }

    // ---------- helpers ----------

    private fun rowList(rows: List<Row>): ListView {
        val lv = ListView(this)
        lv.divider = null
        lv.adapter = object : BaseAdapter() {
            override fun getCount(): Int = rows.size
            override fun getItem(position: Int): Any = rows[position]
            override fun getItemId(position: Int): Long = position.toLong()
            override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
                val r = rows[position]
                if (r.onClick == null) {
                    return text(r.title, 20f, Color.WHITE, true).apply { setPadding(dp(16), dp(16), dp(16), dp(6)) }
                }
                val row = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(16), dp(8), dp(16), dp(8))
                }
                val img = ImageView(this@MainActivity).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    setBackgroundColor(cardColor)
                }
                val cover = r.cover
                if (!cover.isNullOrBlank()) img.load(cover)
                row.addView(img, LinearLayout.LayoutParams(dp(56), dp(80)))
                val col = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(12), 0, 0, 0)
                }
                col.addView(text(r.title, 16f, Color.WHITE, true).apply { maxLines = 2 })
                col.addView(text(r.subtitle, 13f, muted).apply { maxLines = 2 })
                row.addView(col, LinearLayout.LayoutParams(0, WRAP, 1f))
                return row
            }
        }
        lv.setOnItemClickListener { _, _, position, _ -> rows[position].onClick?.invoke() }
        lv.setOnItemLongClickListener { _, _, position, _ ->
            val held = rows[position].item
            if (held != null) bookMenu(held)
            held != null
        }
        return lv
    }

    private fun progressLabel(b: Book): String {
        val p = store.progress(b.id) ?: return b.author
        val total = store.chapterCount(b.id)
        val of = if (total > 0) " of " + total else ""
        return "Chapter " + (p.chapter + 1) + of + "  ·  " + fmt(p.positionMs) + "  ·  " + b.author
    }

    private fun full(top: Int): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(MATCH, dp(52)).apply { topMargin = dp(top) }

    private fun hideKeyboard(v: View) {
        (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(v.windowToken, 0)
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun pill(color: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(22).toFloat()
    }

    private fun text(s: String, size: Float, color: Int, bold: Boolean = false): TextView = TextView(this).apply {
        text = s
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun button(label: String, primary: Boolean = false, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 15f
        setTextColor(if (primary) Color.BLACK else Color.WHITE)
        background = pill(if (primary) accent else cardColor)
        setOnClickListener { onClick() }
    }

    private fun column(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(8), dp(16), dp(24))
    }

    private fun scroll(child: View): ScrollView = ScrollView(this).apply { addView(child) }

    private fun toast(s: String) {
        Toast.makeText(this, s, Toast.LENGTH_LONG).show()
    }

    private fun speedLabel(s: Float): String {
        val n = if (s % 1f == 0f) s.toInt().toString() else s.toString()
        return "Speed " + n + "x"
    }

    private fun sleepLabel(): String {
        val at = PlaybackService.sleepAtMs
        if (at == 0L) return "Sleep: off"
        val left = (at - System.currentTimeMillis()) / 60000L + 1
        return "Sleep: " + left + " min"
    }

    private fun fmt(ms: Long): String {
        val s = ms / 1000
        val h = s / 3600
        val m = (s % 3600) / 60
        val sec = s % 60
        val mm = if (h > 0 && m < 10) "0" + m else m.toString()
        val ss = if (sec < 10) "0" + sec else sec.toString()
        return if (h > 0) h.toString() + ":" + mm + ":" + ss else mm + ":" + ss
    }
}
