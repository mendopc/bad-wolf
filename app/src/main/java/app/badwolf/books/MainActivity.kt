package app.badwolf.books

import android.Manifest
import android.content.ComponentName
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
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
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val MATCH = -1
private const val WRAP = -2

class MainActivity : ComponentActivity() {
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
    private var lastQuery = ""
    private var lastResults: List<Book>? = null
    private var sleepMinutes = 0

    private val importLauncher = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) importBook(uri)
    }

    private val bg = Color.parseColor("#121212")
    private val card = Color.parseColor("#262626")
    private val accent = Color.parseColor("#1DB954")
    private val muted = Color.parseColor("#A0A0A0")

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
        listOf("Listen", "Read", "Library", "Settings").forEachIndexed { i, name ->
            val b = Button(this).apply {
                text = name
                isAllCaps = false
                textSize = 15f
                setOnClickListener { selectTab(i) }
            }
            header.addView(b, LinearLayout.LayoutParams(0, dp(44), 1f).apply { setMargins(dp(4), 0, dp(4), 0) })
            tabs.add(b)
        }
        root.addView(header)

        content = FrameLayout(this)
        root.addView(content, LinearLayout.LayoutParams(MATCH, 0, 1f))

        miniBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(8), dp(8))
            setBackgroundColor(card)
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

        selectTab(if (store.library().isEmpty() && Shelf.list(this).isEmpty()) 0 else 2)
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
            b.background = pill(if (j == i) accent else card)
            b.setTextColor(if (j == i) Color.BLACK else Color.WHITE)
        }
        val screen: () -> View = when (i) {
            0 -> { { searchScreen() } }
            1 -> { { readSearchScreen() } }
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

    private fun render() {
        ticker = null
        content.removeAllViews()
        val screen: () -> View = stack[stack.size - 1]
        content.addView(screen())
    }

    // ---------- screens ----------

    private fun searchScreen(): View {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        val input = EditText(this).apply {
            hint = "Search LibriVox audiobooks"
            setText(lastQuery)
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
        }
        bar.addView(input, LinearLayout.LayoutParams(0, WRAP, 1f))
        val status = text("", 13f, muted).apply { setPadding(dp(16), 0, dp(16), dp(4)) }
        val listHolder = FrameLayout(this)

        fun show(books: List<Book>) {
            listHolder.removeAllViews()
            listHolder.addView(bookList(books, { it.author }) { openBook(it) })
        }

        fun label(count: Int): String =
            if (lastQuery.isBlank()) "Most popular on LibriVox" else count.toString() + " results"

        fun doSearch() {
            lastQuery = input.text.toString()
            status.text = "Searching…"
            (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(input.windowToken, 0)
            lifecycleScope.launch {
                try {
                    val r = Archive.search(lastQuery)
                    lastResults = r
                    status.text = label(r.size)
                    show(r)
                } catch (e: Exception) {
                    status.text = "Search failed: " + e.message
                }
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
            status.text = label(cached.size)
            show(cached)
        } else {
            doSearch()
        }
        return col
    }

    private fun libraryScreen(): View {
        val ebooks = Shelf.list(this)
        val audio = store.library()
        if (ebooks.isEmpty() && audio.isEmpty()) {
            val col = column()
            col.addView(text("Nothing here yet.", 18f, Color.WHITE, true))
            col.addView(text("Find an audiobook in Listen or an ebook in Read. They will show up here with your place saved.", 15f, muted).apply { setPadding(0, dp(8), 0, 0) })
            return col
        }
        val rows = ArrayList<Row>()
        if (ebooks.isNotEmpty()) {
            rows.add(Row("Continue reading", "", null, null))
            ebooks.forEach { e ->
                val pct = (Shelf.progress(this, e.id) * 100).toInt()
                rows.add(Row(e.title, pct.toString() + "% read  ·  " + e.author, e.cover) { openReader(e) })
            }
        }
        if (audio.isNotEmpty()) {
            rows.add(Row("Continue listening", "", null, null))
            audio.forEach { b -> rows.add(Row(b.title, progressLabel(b), b.cover) { openBook(b) }) }
        }
        return rowList(rows)
    }

    private fun settingsScreen(): View {
        val col = column()
        col.addView(text("TorBox", 20f, Color.WHITE, true))
        col.addView(text("Paste your TorBox API key (torbox.app, Settings, API). It is only stored on this phone.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val key = EditText(this).apply {
            setText(store.apiKey)
            hint = "API key"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        col.addView(key)
        val sw = Switch(this).apply {
            text = "Stream through TorBox"
            setTextColor(Color.WHITE)
            isChecked = store.useTorBox
            setPadding(0, dp(12), 0, dp(12))
        }
        col.addView(sw)
        col.addView(button("Save", true) {
            store.apiKey = key.text.toString()
            store.useTorBox = sw.isChecked
            chapterCache.clear()
            toast("Saved")
        }, LinearLayout.LayoutParams(MATCH, dp(48)))
        col.addView(text("Add from a link", 20f, Color.WHITE, true).apply { setPadding(0, dp(28), 0, 0) })
        col.addView(text("Paste a magnet or .torrent link you have. Bad Wolf sends it to TorBox, then plays the audio or opens the EPUB.", 14f, muted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val link = EditText(this).apply {
            hint = "magnet:?xt=... or https://...torrent"
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
        }
        col.addView(link)
        col.addView(button("Send to TorBox", true) { addLink(link.text.toString().trim()) }, LinearLayout.LayoutParams(MATCH, dp(48)).apply { topMargin = dp(8) })
        col.addView(text("Without a key, Bad Wolf streams straight from the Internet Archive.", 13f, muted).apply { setPadding(0, dp(16), 0, 0) })
        col.addView(text("Books come from LibriVox: free public-domain audiobooks read by volunteers.", 13f, muted).apply { setPadding(0, dp(8), 0, 0) })
        return scroll(col)
    }

    private fun openBook(b: Book) {
        push { bookScreen(b) }
    }

    private fun bookScreen(b: Book): View {
        val col = column()
        val img = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
        img.load(b.cover)
        col.addView(img, LinearLayout.LayoutParams(MATCH, dp(220)))
        col.addView(text(b.title, 22f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, 0)
        })
        col.addView(text(b.author, 15f, muted).apply { gravity = Gravity.CENTER })
        val status = text("", 13f, muted).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, dp(8))
        }
        col.addView(status)
        val prog = store.progress(b.id)
        val playBtn = button(if (prog != null) "Resume" else "Play", true) {}
        playBtn.isEnabled = false
        col.addView(playBtn, LinearLayout.LayoutParams(MATCH, dp(52)))
        val chapterBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(12), 0, 0)
        }
        col.addView(chapterBox)

        fun showChapters(chs: List<Chapter>) {
            chapterBox.removeAllViews()
            chs.forEachIndexed { i, c ->
                val color = if (prog != null && prog.chapter == i) accent else Color.WHITE
                val row = text((i + 1).toString() + ".  " + c.title, 15f, color).apply {
                    setPadding(0, dp(10), 0, dp(10))
                    setOnClickListener { play(b, chs, i, 0L) }
                }
                chapterBox.addView(row)
            }
            playBtn.isEnabled = true
            playBtn.setOnClickListener {
                val p = store.progress(b.id)
                if (p != null && p.chapter < chs.size) play(b, chs, p.chapter, p.positionMs) else play(b, chs, 0, 0L)
            }
        }

        val cached = chapterCache[b.id]
        if (cached != null) {
            status.text = "Ready"
            showChapters(cached)
        } else {
            lifecycleScope.launch {
                try {
                    val chs = resolver.chapters(b) { s -> status.text = s }
                    chapterCache[b.id] = chs
                    store.setChapterCount(b.id, chs.size)
                    showChapters(chs)
                } catch (e: Exception) {
                    status.text = "Could not load this book: " + e.message
                }
            }
        }
        return scroll(col)
    }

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

    // ---------- reading ----------

    private class Row(val title: String, val subtitle: String, val cover: String?, val onClick: (() -> Unit)?)

    private var lastReadQuery = ""
    private var lastReadResults: List<Ebook>? = null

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
                    setBackgroundColor(card)
                }
                if (!r.cover.isNullOrBlank()) img.load(r.cover)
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
        return lv
    }

    private fun readSearchScreen(): View {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        val input = EditText(this).apply {
            hint = "Search free ebooks"
            setText(lastReadQuery)
            setTextColor(Color.WHITE)
            setHintTextColor(muted)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
        }
        bar.addView(input, LinearLayout.LayoutParams(0, WRAP, 1f))
        val status = text("", 13f, muted).apply { setPadding(dp(16), 0, dp(16), dp(4)) }
        val listHolder = FrameLayout(this)

        fun show(books: List<Ebook>) {
            listHolder.removeAllViews()
            val rows = ArrayList<Row>()
            books.filter { !it.url.startsWith("ia:") }.forEach { e -> rows.add(Row(e.title, e.author, e.cover) { openReader(e) }) }
            val ia = books.filter { it.url.startsWith("ia:") }
            if (ia.isNotEmpty()) {
                rows.add(Row("From the Internet Archive", "", null, null))
                ia.forEach { e -> rows.add(Row(e.title, e.author + "  ·  scanned book", e.cover) { openReader(e) }) }
            }
            listHolder.addView(rowList(rows))
        }

        fun label(count: Int): String =
            if (lastReadQuery.isBlank()) "Most popular on Project Gutenberg" else count.toString() + " results"

        fun doSearch() {
            lastReadQuery = input.text.toString()
            status.text = "Searching…"
            (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(input.windowToken, 0)
            lifecycleScope.launch {
                try {
                    val r = Gutenberg.search(lastReadQuery) + (try { Archive.searchTexts(lastReadQuery) } catch (x: Exception) { emptyList() })
                    lastReadResults = r
                    status.text = label(r.size)
                    show(r)
                } catch (e: Exception) {
                    status.text = "Search failed: " + e.message
                }
            }
        }

        bar.addView(button("Go", true) { doSearch() }, LinearLayout.LayoutParams(dp(64), dp(44)).apply { setMargins(dp(8), 0, 0, 0) })
        input.setOnEditorActionListener { _, _, _ ->
            doSearch()
            true
        }
        col.addView(bar)
        col.addView(button("Import your own EPUB") { importLauncher.launch(arrayOf("*/*")) }, LinearLayout.LayoutParams(MATCH, dp(44)).apply { setMargins(dp(16), 0, dp(16), dp(8)) })
        col.addView(status)
        col.addView(listHolder, LinearLayout.LayoutParams(MATCH, 0, 1f))

        val cached = lastReadResults
        if (cached != null) {
            status.text = label(cached.size)
            show(cached)
        } else {
            doSearch()
        }
        return col
    }

    private fun importBook(uri: Uri) {
        toast("Importing…")
        lifecycleScope.launch {
            try {
                val book = withContext(Dispatchers.IO) { Importer.importEpub(this@MainActivity, uri) }
                Shelf.add(this@MainActivity, book)
                toast("Added " + book.title)
                openReader(book)
            } catch (e: Exception) {
                toast("Couldn't import: " + (e.message ?: "unknown error"))
            }
        }
    }

    private fun openReader(e: Ebook) {
        if (e.url.startsWith("ia:")) {
            fetchArchiveEpub(e)
            return
        }
        push { readerScreen(e) }
    }

    private fun fetchArchiveEpub(e: Ebook) {
        toast("Downloading " + e.title + "…")
        lifecycleScope.launch {
            try {
                val book = withContext(Dispatchers.IO) {
                    val file = Archive.downloadEpub(this@MainActivity, e.url.removePrefix("ia:"))
                    Importer.importEpub(this@MainActivity, Uri.fromFile(file))
                }
                Shelf.add(this@MainActivity, book)
                push { readerScreen(book) }
            } catch (ex: Exception) {
                toast("Couldn't open: " + (ex.message ?: "unknown error"))
            }
        }
    }

    private fun addLink(link: String) {
        val key = store.apiKey
        if (key.isBlank()) {
            toast("Save your TorBox key first")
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
            val b = Book("tb_" + tid, s.name.ifBlank { "TorBox download" }, "From TorBox")
            store.addToLibrary(b)
            openBook(b)
        } else if (epub != null) {
            toast("Opening " + epub.key)
            val book = withContext(Dispatchers.IO) {
                val f = File(cacheDir, "tb_" + tid + ".epub")
                f.writeBytes(Net.bytes(TorBox.streamUrl(key, tid, epub.value)))
                Importer.importEpub(this@MainActivity, Uri.fromFile(f))
            }
            Shelf.add(this, book)
            push { readerScreen(book) }
        } else {
            toast("No audio or EPUB files found in that download")
        }
    }

    private fun readerScreen(e: Ebook): View {
        Shelf.add(this, e)
        val themes = listOf(
            Triple("Dark", "#121212", "#E6E6E6"),
            Triple("Sepia", "#F4ECD8", "#3B2F2F"),
            Triple("Light", "#FFFFFF", "#111111")
        )
        val frame = FrameLayout(this)
        val web = WebView(this)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.settings.allowFileAccess = true
        web.setBackgroundColor(Color.parseColor(themes[Shelf.theme(this) % themes.size].second))
        frame.addView(web, FrameLayout.LayoutParams(MATCH, MATCH))

        val barColor = Color.parseColor("#EE1E1E1E")
        val top = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(barColor)
            setPadding(dp(8), dp(6), dp(8), dp(6))
        }
        top.addView(button("Back") { onBackPressedDispatcher.onBackPressed() }, LinearLayout.LayoutParams(dp(80), dp(40)))
        top.addView(text(e.title, 15f, Color.WHITE, true).apply {
            maxLines = 1
            setPadding(dp(12), 0, 0, 0)
        }, LinearLayout.LayoutParams(0, WRAP, 1f))
        frame.addView(top, FrameLayout.LayoutParams(MATCH, WRAP, Gravity.TOP))

        val bottom = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(barColor)
            setPadding(dp(12), dp(8), dp(12), dp(12))
        }
        val pageLabel = text("Loading…", 13f, muted).apply { gravity = Gravity.CENTER }
        bottom.addView(pageLabel, LinearLayout.LayoutParams(MATCH, WRAP))
        val seek = SeekBar(this).apply { max = 1000 }
        bottom.addView(seek, LinearLayout.LayoutParams(MATCH, dp(40)))
        val controls = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        bottom.addView(controls, LinearLayout.LayoutParams(MATCH, WRAP))
        frame.addView(bottom, FrameLayout.LayoutParams(MATCH, WRAP, Gravity.BOTTOM))

        var total = 1
        var dragging = false

        fun restyle() {
            val t = themes[Shelf.theme(this) % themes.size]
            web.setBackgroundColor(Color.parseColor(t.second))
            val js = "window.bwSetup && window.bwSetup(" + Shelf.fontSize(this) + ",'" + t.second + "','" + t.third + "'," + Shelf.progress(this, e.id) + ")"
            web.evaluateJavascript(js, null)
        }

        fun addCtl(v: View, width: Int) {
            controls.addView(v, LinearLayout.LayoutParams(dp(width), dp(44)).apply { setMargins(dp(4), 0, dp(4), 0) })
        }
        val themeBtn = button(themes[Shelf.theme(this) % themes.size].first) {}
        themeBtn.setOnClickListener {
            val next = (Shelf.theme(this) + 1) % themes.size
            Shelf.setTheme(this, next)
            themeBtn.text = themes[next].first
            restyle()
        }
        addCtl(button("A-") {
            Shelf.setFontSize(this, maxOf(12, Shelf.fontSize(this) - 2))
            restyle()
        }, 64)
        addCtl(button("A+") {
            Shelf.setFontSize(this, minOf(36, Shelf.fontSize(this) + 2))
            restyle()
        }, 64)
        addCtl(themeBtn, 100)

        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar?, progress: Int, fromUser: Boolean) {
                if (fromUser && total > 1) pageLabel.text = "Page " + (progress * (total - 1) / 1000 + 1) + " of " + total
            }
            override fun onStartTrackingTouch(s: SeekBar?) {
                dragging = true
            }
            override fun onStopTrackingTouch(s: SeekBar?) {
                dragging = false
                val p = if (total > 1) seek.progress * (total - 1) / 1000 else 0
                web.evaluateJavascript("window.bwGo && window.bwGo(" + p + ")", null)
            }
        })

        web.addJavascriptInterface(object {
            @JavascriptInterface
            fun onPage(p: Int, t: Int) {
                runOnUiThread {
                    total = t
                    pageLabel.text = "Page " + (p + 1) + " of " + t
                    if (!dragging) seek.progress = if (t > 1) p * 1000 / (t - 1) else 0
                    Shelf.setProgress(this@MainActivity, e.id, if (t > 1) p.toFloat() / (t - 1) else 0f)
                }
            }

            @JavascriptInterface
            fun toggle() {
                runOnUiThread {
                    val vis = if (top.visibility == View.VISIBLE) View.GONE else View.VISIBLE
                    top.visibility = vis
                    bottom.visibility = vis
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

    // ---------- playback ----------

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

    private fun bookList(books: List<Book>, subtitle: (Book) -> String, onClick: (Book) -> Unit): ListView {
        val lv = ListView(this)
        lv.divider = null
        lv.adapter = object : BaseAdapter() {
            override fun getCount(): Int = books.size
            override fun getItem(position: Int): Any = books[position]
            override fun getItemId(position: Int): Long = position.toLong()
            override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
                val b = books[position]
                val row = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(16), dp(8), dp(16), dp(8))
                }
                val img = ImageView(this@MainActivity).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    setBackgroundColor(card)
                }
                img.load(b.cover)
                row.addView(img, LinearLayout.LayoutParams(dp(64), dp(64)))
                val col = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(12), 0, 0, 0)
                }
                col.addView(text(b.title, 16f, Color.WHITE, true).apply { maxLines = 2 })
                col.addView(text(subtitle(b), 13f, muted).apply { maxLines = 2 })
                row.addView(col, LinearLayout.LayoutParams(0, WRAP, 1f))
                return row
            }
        }
        lv.setOnItemClickListener { _, _, position, _ -> onClick(books[position]) }
        return lv
    }

    private fun progressLabel(b: Book): String {
        val p = store.progress(b.id) ?: return b.author
        val total = store.chapterCount(b.id)
        val of = if (total > 0) " of " + total else ""
        return "Chapter " + (p.chapter + 1) + of + "  ·  " + fmt(p.positionMs) + "  ·  " + b.author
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
        background = pill(if (primary) accent else card)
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
