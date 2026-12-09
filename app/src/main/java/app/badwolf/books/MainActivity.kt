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
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import coil.load
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.launch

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
        listOf("Search", "Library", "Settings").forEachIndexed { i, name ->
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

        selectTab(if (store.library().isEmpty()) 0 else 1)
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
            1 -> { { libraryScreen() } }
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
        val books = store.library()
        if (books.isEmpty()) {
            val col = column()
            col.addView(text("Nothing here yet.", 18f, Color.WHITE, true))
            col.addView(text("Find a book in Search and press play. It will show up here with your place saved.", 15f, muted).apply { setPadding(0, dp(8), 0, 0) })
            return col
        }
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(text("Continue listening", 20f, Color.WHITE, true).apply { setPadding(dp(16), dp(8), dp(16), dp(8)) })
        col.addView(bookList(books, { b -> progressLabel(b) }) { openBook(it) }, LinearLayout.LayoutParams(MATCH, 0, 1f))
        return col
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
