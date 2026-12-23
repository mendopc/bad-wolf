import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'catalog.dart';
import 'data.dart';
import 'find.dart';
import 'importer.dart';
import 'packs.dart';
import 'player.dart';
import 'reader.dart';
import 'screens.dart';
import 'sources.dart';
import 'sync.dart';
import 'ui.dart';

// ---------- Library ----------

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _find = TextEditingController();
  String find = '';

  // Redraw whenever anything in the app changes (a download finishes, a series is found, a sort is picked).
  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    appChanged.addListener(_changed);
    libraryKind.addListener(_changed);
  }

  @override
  void dispose() {
    appChanged.removeListener(_changed);
    libraryKind.removeListener(_changed);
    _find.dispose();
    super.dispose();
  }

  String _ebookLabel(Ebook e) => '${(Store.progress(e.id) * 100).round()}% read${e.author.isNotEmpty ? '  ·  ${e.author}' : ''}${Sync.sameFormatNote(e)}';

  String _audioLabel(Book b) {
    final pr = Store.audioProgress(b.id);
    final off = Offline.isComplete(b.id) ? '  ·  Saved on this phone' : '';
    if (pr == null) return '${b.author}$off';
    final total = Store.chapterCount(b.id);
    return 'Chapter ${pr.chapter + 1}${total > 0 ? ' of $total' : ''}  ·  ${fmtMs(pr.positionMs)}$off';
  }

  static const sorts = ['Recent', 'Title', 'Author', 'Added', 'Progress', 'Series'];

  static String _sortTitle(String t) => t.toLowerCase().replaceFirst(RegExp(r'^(the|a|an)\s+'), '');
  static String _lastName(String a) => a.trim().split(RegExp(r'\s+')).last.toLowerCase();

  List<Ebook> _sorted(List<Ebook> l) {
    final out = l.toList();
    switch (Store.librarySort) {
      case 1:
        out.sort((a, b) => _sortTitle(a.title).compareTo(_sortTitle(b.title)));
      case 2:
        out.sort((a, b) {
          final c = _lastName(a.author).compareTo(_lastName(b.author));
          return c != 0 ? c : _sortTitle(a.title).compareTo(_sortTitle(b.title));
        });
      case 3:
        out.sort((a, b) => Store.added(b.id).compareTo(Store.added(a.id)));
      case 4:
        out.sort((a, b) => Store.progress(b.id).compareTo(Store.progress(a.id)));
      default:
        out.sort((a, b) => Store.lastRead(b.id).compareTo(Store.lastRead(a.id)));
    }
    return out;
  }

  // Series view: books grouped under their series (looked up once on Open Library and remembered).
  static bool _looking = false;
  static final Set<String> _ordered = {};
  List<Widget> _bySeries(BuildContext context, List<Ebook> books) {
    final groups = <String, List<Ebook>>{};
    final unknown = <Ebook>[];
    final canon = <String, String>{}; // "The Prison Healer" and "the prison healer" are one series
    for (final e in books) {
      // A series the book carries itself (file name, metadata, or set by hand) beats the online lookups.
      final own = Store.ownSeries(e.id);
      final s = own?.$1 ?? Store.seriesOf(e.title, e.author);
      if (s == null) unknown.add(e);
      final name = s == null || s.isEmpty ? '' : canon.putIfAbsent(seriesKey(s), () => s);
      groups.putIfAbsent(name, () => []).add(e);
    }
    if (unknown.isNotEmpty && !_looking) {
      _looking = true;
      () async {
        for (final e in unknown.where((e) => e.author.isNotEmpty).take(40)) {
          try {
            await Series.nameOf(e.title, e.author);
          } catch (_) {}
          await Future.delayed(const Duration(milliseconds: 500));
        }
        _looking = false;
        refreshApp();
      }();
    }
    final names = groups.keys.where((k) => k.isNotEmpty).toList()..sort((a, b) => _sortTitle(a).compareTo(_sortTitle(b)));
    // Learn the reading order of each series once (any book of it will do), then list its books in that order.
    for (final n in names) {
      final g = groups[n]!;
      if (g.length > 1 && g.any((e) => Store.ownSeries(e.id) == null && Series.position(e.title) == null) && _ordered.add(n)) {
        final e = g.firstWhere((e) => e.author.isNotEmpty, orElse: () => g.first);
        Series.of(e.title, e.author, background: true).then((_) => refreshApp()).catchError((_) {});
      }
    }
    int? posOf(Ebook e) {
      final o = Store.ownSeries(e.id);
      return o?.$2 != null ? o!.$2! - 1 : Series.position(e.title);
    }

    int order(Ebook a, Ebook b) {
      final pa = posOf(a), pb = posOf(b);
      if (pa != null && pb != null && pa != pb) return pa.compareTo(pb);
      if (pa != null && pb == null) return -1;
      if (pa == null && pb != null) return 1;
      return _sortTitle(a.title).compareTo(_sortTitle(b.title));
    }

    return [
      for (final n in names) ...[
        _seriesHeader(context, n, n),
        for (final e in groups[n]!..sort(order)) listEntry(context, Item.e(e), _ebookLabel(e)),
      ],
      if (groups[''] != null) ...[
        sectionTitle(unknown.isNotEmpty && _looking ? 'Looking up series…' : 'Not in a series'),
        for (final e in _sorted(groups['']!)) listEntry(context, Item.e(e), _ebookLabel(e)),
      ],
    ];
  }

  // ---- a series: long-press its heading for Match covers and Delete whole series ----

  /// Every ebook and audiobook in the library that belongs to this series (same name, any capitalisation).
  (List<Ebook>, List<Book>) _seriesMembers(String name) {
    final key = seriesKey(name);
    final ebooks = [
      for (final e in Store.ebooks())
        if (seriesKey(Store.ownSeries(e.id)?.$1 ?? Store.seriesOf(e.title, e.author) ?? '') == key) e,
    ];
    final audio = [
      for (final b in Store.library())
        if (seriesKey(Store.audioSeries(b) ?? '') == key) b,
    ];
    return (ebooks, audio);
  }

  Widget _seriesHeader(BuildContext context, String title, String series) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () => _seriesMenu(context, series),
        child: Row(children: [
          Expanded(child: sectionTitle(title)),
          IconButton(icon: const Icon(Icons.more_horiz, color: C.muted), onPressed: () => _seriesMenu(context, series)),
        ]),
      );

  Future<void> _seriesMenu(BuildContext context, String series) async {
    final (ebooks, audio) = _seriesMembers(series);
    final n = ebooks.length + audio.length;
    final pick = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: C.panel,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('$series  ·  $n ${n == 1 ? 'book' : 'books'}', style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.collections_bookmark_outlined, color: C.muted),
            title: const Text('Match covers', style: TextStyle(color: C.text)),
            subtitle: const Text('Give every book in the series the same style of cover', style: TextStyle(color: C.muted)),
            onTap: () => Navigator.pop(ctx, 0),
          ),
          if (hasOriginalCovers(ebooks, audio))
            ListTile(
              leading: const Icon(Icons.undo, color: C.muted),
              title: const Text('Put the original covers back', style: TextStyle(color: C.text)),
              onTap: () => Navigator.pop(ctx, 1),
            ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: C.red),
            title: const Text('Delete whole series', style: TextStyle(color: C.red)),
            onTap: () => Navigator.pop(ctx, 2),
          ),
        ]),
      ),
    );
    if (pick == null || !context.mounted) return;
    if (pick == 0) return matchSeriesCovers(context, series, ebooks, audio);
    if (pick == 1) {
      resetSeriesCovers(ebooks, audio);
      if (context.mounted) toast(context, 'Original covers are back');
      return;
    }
    final parts = [
      if (ebooks.isNotEmpty) '${ebooks.length} ${ebooks.length == 1 ? 'ebook' : 'ebooks'}',
      if (audio.isNotEmpty) '${audio.length} ${audio.length == 1 ? 'audiobook' : 'audiobooks'}',
    ];
    final ok = await confirm(context, 'Delete the whole “$series” series?',
        'This removes ${parts.join(' and ')}, their files on this phone, and your place in each. You can\'t undo this.');
    if (!ok) return;
    for (final e in ebooks) {
      Store.removeEbook(e);
      Store.p.remove('ownser_${e.id}');
      Store.p.remove('origcover_e${e.id}');
    }
    for (final b in audio) {
      await Offline.remove(b.id);
      Store.removeBook(b.id);
      Store.p.remove('acover_${b.id}');
      Store.p.remove('origcover_a${b.id}');
    }
    refreshApp();
    if (context.mounted) toast(context, 'Deleted $series');
  }

  bool _fillingAudio = false;
  static bool _lookingAudio = false;

  List<Widget> _audioBySeries(BuildContext context, List<Book> books) {
    final groups = <String, List<Book>>{};
    final unknown = <Book>[];
    final canon = <String, String>{};
    for (final b in books) {
      final s = Store.audioSeries(b);
      if (s == null && b.author.isNotEmpty && b.author != 'In your TorBox') unknown.add(b);
      groups.putIfAbsent(s == null || s.isEmpty ? '' : canon.putIfAbsent(seriesKey(s), () => s), () => []).add(b);
    }
    if (unknown.isNotEmpty && !_lookingAudio) {
      _lookingAudio = true;
      () async {
        for (final b in unknown.take(20)) {
          await fileAudioSeries(b);
          await Future.delayed(const Duration(milliseconds: 500));
        }
        _lookingAudio = false;
      }();
    }
    int? place(Book b) {
      final o = Store.ownAudioSeries(b.id)?.$2;
      return o != null ? o - 1 : Series.position(b.title);
    }

    final names = groups.keys.where((k) => k.isNotEmpty).toList()..sort((a, b) => _sortTitle(a).compareTo(_sortTitle(b)));
    int order(Book a, Book b) {
      final pa = place(a), pb = place(b);
      if (pa != null && pb != null && pa != pb) return pa.compareTo(pb);
      if (pa != null && pb == null) return -1;
      if (pa == null && pb != null) return 1;
      return _sortTitle(a.title).compareTo(_sortTitle(b.title));
    }

    return [
      for (final n in names) ...[
        _seriesHeader(context, '$n  ·  audiobooks', n),
        for (final b in groups[n]!..sort(order)) listEntry(context, Item.a(b), _audioLabel(b)),
      ],
      if (groups[''] != null) ...[
        sectionTitle(unknown.isNotEmpty ? 'Audiobooks  ·  looking up series…' : 'Audiobooks not in a series'),
        for (final b in groups['']!) listEntry(context, Item.a(b), _audioLabel(b)),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ebooks = Store.ebooks();
    // Audiobooks from TorBox come without a cover or author: find them once in the background.
    if (!_fillingAudio && Store.library().any(needsFill)) {
      _fillingAudio = true;
      () async {
        var changed = false;
        for (final b in Store.library().where(needsFill).take(8).toList()) {
          try {
            if (await fillAudiobook(b)) changed = true;
          } catch (_) {}
          await Future.delayed(const Duration(milliseconds: 600));
        }
        if (changed) refreshApp();
      }();
    }
    final kind = libraryKind.value;
    bool hit(String title, String author) => find.trim().isEmpty || '$title $author'.toLowerCase().contains(find.trim().toLowerCase());
    final books = kind == 2 ? <Ebook>[] : ebooks.where((e) => hit(e.title, e.author)).toList();
    final audio = kind == 1 ? <Book>[] : Store.library().where((b) => hit(b.title, b.author)).toList();
    final local = _sorted(books.where((e) => e.isLocal).toList());
    final online = _sorted(books.where((e) => !e.isLocal).toList());
    if (Store.librarySort == 1) audio.sort((a, b) => _sortTitle(a.title).compareTo(_sortTitle(b.title)));
    if (Store.librarySort == 2) audio.sort((a, b) => _lastName(a.author).compareTo(_lastName(b.author)));
    if (Store.librarySort == 0) audio.sort((a, b) => Store.lastPlayed(b.id).compareTo(Store.lastPlayed(a.id)));
    if (Store.librarySort == 4) audio.sort((a, b) => _heard(b).compareTo(_heard(a)));
    final seriesView = Store.librarySort == 5;
    final grid = Store.libraryGrid && !seriesView;
    final empty = books.isEmpty && audio.isEmpty;
    void list(ListKind k) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BookListPage(k)));

    List<Widget> section(String title, List<(Item, String)> l) => l.isEmpty
        ? const []
        : [
            SliverToBoxAdapter(child: sectionTitle(title)),
            if (grid)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverLayoutBuilder(builder: (context, box) {
                  final n = (box.crossAxisExtent / 125).floor().clamp(2, 6).toInt();
                  final w = (box.crossAxisExtent - 12 * (n - 1)) / n;
                  return SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: n, crossAxisSpacing: 12, mainAxisSpacing: 16, mainAxisExtent: w * 1.5 + 60),
                    itemCount: l.length,
                    itemBuilder: (context, i) => gridCover(context, l[i].$1, w),
                  );
                }),
              )
            else
              SliverList.builder(itemCount: l.length, itemBuilder: (context, i) => listEntry(context, l[i].$1, l[i].$2)),
          ];

    return CustomScrollView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Segments(const ['All', 'Books', 'Audiobooks'], kind, (i) => libraryKind.value = i, icons: const [Icons.auto_stories, Icons.menu_book, Icons.headphones]),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: TextField(
                  controller: _find,
                  autocorrect: false,
                  onChanged: (v) => setState(() => find = v),
                  style: const TextStyle(fontSize: 15),
                  decoration: InputDecoration(
                    hintText: 'Find in your library',
                    contentPadding: EdgeInsets.zero,
                    prefixIcon: const Icon(Icons.search, size: 20, color: C.muted),
                    suffixIcon: find.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear',
                            icon: const Icon(Icons.close, size: 18, color: C.muted),
                            onPressed: () => setState(() {
                                  find = '';
                                  _find.clear();
                                })),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<int>(
              tooltip: 'Sort',
              onSelected: (i) => setState(() => Store.librarySort = i),
              itemBuilder: (_) => [
                for (var i = 0; i < sorts.length; i++)
                  PopupMenuItem(
                    value: i,
                    child: Row(children: [
                      Expanded(child: Text(sorts[i], style: TextStyle(color: i == Store.librarySort ? C.accent : C.text))),
                      if (i == Store.librarySort) const Icon(Icons.check, size: 18, color: C.accent),
                    ]),
                  ),
              ],
              child: const IgnorePointer(child: IconBox(Icons.sort, tip: 'Sort')),
            ),
            const SizedBox(width: 8),
            IconBox(Store.libraryGrid ? Icons.view_list_outlined : Icons.grid_view, tip: Store.libraryGrid ? 'Show as a list' : 'Show as covers', onTap: () => setState(() => Store.libraryGrid = !Store.libraryGrid)),
          ]),
        ),
      ),
      if (find.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: chipRow([
              pickChip('In progress', false, () => list(ListKind.reading), icon: Icons.timelapse),
              pickChip('On this phone', false, () => list(ListKind.device), icon: Icons.phone_iphone),
              pickChip('Finished', false, () => list(ListKind.finished), icon: Icons.check_circle_outline),
              pickChip('Bookmarks', false, () => list(ListKind.bookmarks), icon: Icons.bookmark_border),
            ]),
          ),
        ),
      if (empty)
        SliverToBoxAdapter(
          child: find.isNotEmpty
              ? EmptyNote(Icons.search_off, 'No match', 'Nothing in your library is called \u201c$find\u201d.', action: PillButton('Search for it instead', primary: true, onTap: () => shellTab.value = 1))
              : EmptyNote(kind == 2 ? Icons.headphones_outlined : Icons.menu_book_outlined, kind == 2 ? 'No audiobooks yet' : 'Your library is empty', 'Find a book in Search, or add your own files.',
                  action: Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 10, children: [
                    PillButton('Search', primary: true, icon: Icons.search, onTap: () => shellTab.value = 1),
                    PillButton('Add files', icon: Icons.add, onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()))),
                  ])),
        ),
      if (seriesView) ...[
        if (books.isNotEmpty) SliverList.list(children: _bySeries(context, books)),
        if (audio.isNotEmpty) SliverList.list(children: _audioBySeries(context, audio)),
      ] else ...[
        ...section('On this phone', [for (final e in local) (Item.e(e), _ebookLabel(e))]),
        ...section('Saved, not downloaded', [for (final e in online) (Item.e(e), _ebookLabel(e))]),
        ...section('Audiobooks', [for (final b in audio) (Item.a(b), _audioLabel(b))]),
      ],
      SliverToBoxAdapter(child: SizedBox(height: 28 + MediaQuery.paddingOf(context).bottom)),
    ]);
  }

  static double _heard(Book b) {
    final p = Store.audioProgress(b.id), n = Store.chapterCount(b.id);
    return p == null ? 0 : (n > 0 ? (p.chapter + 1) / n : 0.01);
  }
}

// ---------- Add books ----------

class AddBooksScreen extends StatefulWidget {
  const AddBooksScreen({super.key});
  @override
  State<AddBooksScreen> createState() => _AddBooksScreenState();
}

class _AddBooksScreenState extends State<AddBooksScreen> {
  final fileLink = TextEditingController();
  final torLink = TextEditingController();

  Future<void> _import() async {
    final f = await openFile();
    if (f == null || !mounted) return;
    await addAndOpen(context, () async => Importer.importBytes(await f.readAsBytes(), f.name), 'Importing…');
  }

  Future<void> _download() async {
    final url = fileLink.text.trim();
    if (!url.startsWith('http')) {
      toast(context, 'Paste a link that starts with http');
      return;
    }
    await addAndOpen(context, () async {
      final dir = await Directory.systemTemp.createTemp('dl');
      try {
        final name = Uri.decodeComponent(url.split('?').first.split('/').last);
        final f = File(p.join(dir.path, name.isEmpty ? 'book' : name.replaceAll('/', '_')));
        await Net.download(url, f);
        return await Importer.importFile(f.path);
      } finally {
        dir.delete(recursive: true);
      }
    }, 'Downloading…');
  }

  Future<void> _sendToTorBox() async {
    final link = torLink.text.trim();
    if (Store.apiKey.isEmpty) {
      toast(context, 'Add your TorBox key first: open the menu, then TorBox');
      return;
    }
    if (link.isEmpty) return;
    toast(context, 'Sending to TorBox…');
    try {
      if (link.startsWith('magnet:')) {
        await TorBox.addMagnet(Store.apiKey, link);
      } else {
        final name = link.split('/').last.split('?').first.replaceAll('.torrent', '');
        await TorBox.addTorrentFile(Store.apiKey, await Net.bytes(link), name.isEmpty ? 'link' : name);
      }
      if (mounted) toast(context, 'Sent. You can watch it in Downloads.');
      torLink.clear();
      refreshApp();
    } catch (x) {
      if (mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
    }
  }

  @override
  Widget build(BuildContext context) {
    const h = TextStyle(color: C.text, fontSize: 20, fontWeight: FontWeight.bold);
    const m = TextStyle(color: C.muted, fontSize: 14);
    return Scaffold(
      appBar: AppBar(title: const Text('Add books')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Import from this phone', style: h),
        const Text('Pick an EPUB, Kindle (MOBI/AZW3), PDF, CBZ, TXT or HTML file you own.', style: m),
        const SizedBox(height: 8),
        PillButton('Import book', primary: true, onTap: _import),
        const SizedBox(height: 28),
        const Text('Download from a link', style: h),
        const Text('Paste a direct link to an EPUB, Kindle, PDF, CBZ, TXT or HTML file.', style: m),
        TextField(controller: fileLink, decoration: const InputDecoration(hintText: 'https://.../book.pdf')),
        const SizedBox(height: 8),
        PillButton('Download and import', primary: true, onTap: _download),
        const SizedBox(height: 28),
        const Text('Send a link to TorBox', style: h),
        const Text('Paste a magnet or .torrent link you have. It downloads in your TorBox account and shows up in Downloads.', style: m),
        TextField(controller: torLink, decoration: const InputDecoration(hintText: 'magnet:?xt=... or https://...torrent')),
        const SizedBox(height: 8),
        PillButton('Send to TorBox', primary: true, onTap: _sendToTorBox),
      ]),
    );
  }
}

// ---------- settings pages (opened from the side menu) ----------

const appVersion = '0.5.4';

Widget _head(String t, [String sub = '']) => Padding(
      padding: const EdgeInsets.fromLTRB(2, 26, 2, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(t, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.2)),
        if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: Text(sub, style: const TextStyle(color: C.muted, fontSize: 13.5, height: 1.4))),
      ]),
    );

/// A setting that's on or off, in its own card.
Widget _toggle(String title, String sub, bool value, ValueChanged<bool> onChanged) => Container(
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: SwitchListTile(
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          title: Text(title, style: const TextStyle(color: C.text, fontWeight: FontWeight.w600)),
          subtitle: sub.isEmpty ? null : Padding(padding: const EdgeInsets.only(top: 3), child: Text(sub, style: const TextStyle(color: C.muted, fontSize: 13, height: 1.35))),
          value: value,
          onChanged: onChanged,
        ),
      ),
    );

// A row of choices where one is picked.
Widget _choices(List<String> names, int picked, ValueChanged<int> onPick) =>
    Wrap(spacing: 8, runSpacing: 8, children: [for (var i = 0; i < names.length; i++) pickChip(names[i], i == picked, () => onPick(i))]);

Scaffold _page(String title, List<Widget> children) => Scaffold(
      appBar: AppBar(),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
        Text(title, style: const TextStyle(color: C.text, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.8)),
        ...children,
      ]),
    );

// ---------- Reading ----------

class ReadingSettings extends StatefulWidget {
  const ReadingSettings({super.key});
  @override
  State<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ReadingSettingsState extends State<ReadingSettings> {
  @override
  Widget build(BuildContext context) {
    final th = readerThemes[Store.theme % readerThemes.length];
    Color hex(String h) => Color(int.parse('FF${h.substring(1)}', radix: 16));
    return _page('Reading', [
      _head('Preview'),
      Container(
        padding: EdgeInsets.symmetric(horizontal: readerMargins[Store.margin % readerMargins.length].$2.toDouble(), vertical: 16),
        decoration: BoxDecoration(color: hex(th.$2), borderRadius: BorderRadius.circular(14), border: Border.all(color: C.stroke)),
        child: Text(
          'It was a bright cold day in April, and the wolf had read three chapters before breakfast. Turn the page and the next one snaps into place.',
          style: TextStyle(
            color: hex(th.$3),
            fontSize: Store.fontSize.toDouble() * 0.85,
            height: double.parse(readerSpacings[Store.spacing % readerSpacings.length].$2),
            fontFamily: Store.font == 0 ? 'Georgia' : null,
            fontFamilyFallback: Store.font == 0 ? const ['Times New Roman', 'serif'] : null,
          ),
        ),
      ),
      _head('Text size', '${Store.fontSize}'),
      Slider(
        value: Store.fontSize.toDouble(),
        min: 12,
        max: 36,
        divisions: 12,
        onChanged: (v) => setState(() => Store.fontSize = v.round()),
      ),
      _head('Font'),
      _choices([for (final f in readerFonts) f.$1], Store.font % readerFonts.length, (i) => setState(() => Store.font = i)),
      _head('Line spacing'),
      _choices([for (final f in readerSpacings) f.$1], Store.spacing % readerSpacings.length, (i) => setState(() => Store.spacing = i)),
      _head('Margins'),
      _choices([for (final f in readerMargins) f.$1], Store.margin % readerMargins.length, (i) => setState(() => Store.margin = i)),
      _head('Page numbers', 'How pages are counted in ebooks'),
      _choices(pageModes, Store.pageMode % pageModes.length, (i) => setState(() => Store.pageMode = i)),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          const [
            'Counts the pages as they fit on this screen. Bigger text means more pages.',
            "Shows the printed book's page numbers when the publisher included them, so page 212 is page 212 of the hardcover. Books without them show screen pages.",
            "Sets the text size so the book has the same number of pages as the printed copy, using the book's own page numbers or Open Library's page count. Text size buttons are off while this is on.",
          ][Store.pageMode % 3],
          style: const TextStyle(color: C.muted, fontSize: 13),
        ),
      ),
      _head('Turning pages'),
      const Text('Swipe, or tap the right side for the next page and the left side to go back. Tap the top or middle for the menu.',
          style: TextStyle(color: C.muted, fontSize: 13)),
    ]);
  }
}

// ---------- Display ----------

class DisplaySettings extends StatefulWidget {
  const DisplaySettings({super.key});
  @override
  State<DisplaySettings> createState() => _DisplaySettingsState();
}

class _DisplaySettingsState extends State<DisplaySettings> {
  @override
  Widget build(BuildContext context) {
    final b = Store.brightness;
    return _page('Display', [
      _head('Reading theme', 'Page colors for ebooks. PDFs and comics use Dark or Light.'),
      Wrap(spacing: 10, runSpacing: 10, children: [
        for (var i = 0; i < readerThemes.length; i++)
          GestureDetector(
            onTap: () => setState(() => Store.theme = i),
            child: Container(
              width: 74,
              height: 92,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Color(int.parse('FF${readerThemes[i].$2.substring(1)}', radix: 16)),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: i == Store.theme % readerThemes.length ? C.accent : C.stroke, width: i == Store.theme % readerThemes.length ? 3 : 1),
              ),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('Aa', style: TextStyle(color: Color(int.parse('FF${readerThemes[i].$3.substring(1)}', radix: 16)), fontSize: 22, fontFamily: 'Georgia')),
                Text(readerThemes[i].$1, style: TextStyle(color: Color(int.parse('FF${readerThemes[i].$3.substring(1)}', radix: 16)), fontSize: 12)),
              ]),
            ),
          ),
      ]),
      _head('Brightness while reading', b < 0 ? 'Auto (follows your phone)' : '${(b * 100).round()}%'),
      Row(children: [
        Expanded(
          child: Slider(
            value: b < 0 ? 0.5 : b,
            min: 0.02,
            onChanged: (v) => setState(() => Store.brightness = v),
          ),
        ),
        TextButton(
          onPressed: () => setState(() => Store.brightness = -1),
          child: Text(b < 0 ? 'Auto ✓' : 'Auto', style: const TextStyle(color: C.text)),
        ),
      ]),
      _toggle('Keep the screen on while reading', "Your phone won't lock while a book is open.", Store.keepAwake, (v) => setState(() => Store.keepAwake = v)),
      _toggle('Battery saver reading', 'Instant page turns, the screen sleeps after 2 idle minutes, and the Black theme (pure black pixels use no power on an OLED screen).', Store.batterySaver, (v) => setState(() {
          if (v) {
            Store.p.setInt('bs_prev_theme', Store.theme);
            Store.theme = 3;
          } else {
            final prev = Store.p.getInt('bs_prev_theme');
            if (prev != null) Store.theme = prev;
            Store.p.remove('bs_prev_theme');
          }
          Store.batterySaver = v;
        })),
    ]);
  }
}

// ---------- Audio ----------

class AudioSettings extends StatefulWidget {
  const AudioSettings({super.key});
  @override
  State<AudioSettings> createState() => _AudioSettingsState();
}

class _AudioSettingsState extends State<AudioSettings> {
  static const speeds = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  static const skips = [5, 10, 15, 30, 45, 60];
  static const sleeps = [0, 15, 30, 45, 60];

  @override
  Widget build(BuildContext context) {
    return _page('Audio', [
      _head('Playback speed'),
      _choices([for (final s in speeds) '${s}x'], speeds.indexOf(Store.speed).clamp(0, speeds.length - 1).toInt(), (i) {
        setState(() => Store.speed = speeds[i]);
        Audio.player.setSpeed(speeds[i]);
      }),
      _head('Skip back and ahead'),
      _choices([for (final s in skips) '${s}s'], skips.indexOf(Store.skipSeconds).clamp(0, skips.length - 1).toInt(),
          (i) => setState(() => Store.skipSeconds = skips[i])),
      _head('Sleep timer', 'Starts on its own whenever you press play'),
      _choices([for (final s in sleeps) s == 0 ? 'Off' : '$s min'], sleeps.indexOf(Store.sleepDefault).clamp(0, sleeps.length - 1).toInt(),
          (i) => setState(() => Store.sleepDefault = sleeps[i])),
      _toggle('Delete saved audio when finished', 'When you finish an audiobook that is saved on this phone, its audio file is deleted to free space. The book stays in your Library.', Store.autoClean, (v) => setState(() => Store.autoClean = v)),
      const SizedBox(height: 8),
      const Text('When you press play after a break, the audio starts a few seconds before where you stopped, so you never lose the thread.',
          style: TextStyle(color: C.muted, fontSize: 13)),
    ]);
  }
}

// ---------- Stats ----------

Widget statsSummary() {
  final streak = Stats.streak;
  return Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: C.stroke),
      gradient: const LinearGradient(colors: [Color(0xFF12352B), Color(0xFF16213A)], begin: Alignment.topLeft, end: Alignment.bottomRight),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Text('Your reading', style: TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.bold)),
        const Spacer(),
        Text(streak > 0 ? '$streak-day streak' : 'No streak yet', style: const TextStyle(color: C.amber, fontWeight: FontWeight.bold)),
      ]),
      const SizedBox(height: 12),
      Row(children: [
        _mini(fmtDuration(Stats.readMs + Stats.listenMs), 'total time'),
        _mini('${Stats.pages}', 'pages'),
        _mini('${Stats.finished}', 'finished'),
      ]),
      const SizedBox(height: 12),
      weekBars(),
    ]),
  );
}

/// Home's small version: this week at a glance.
Widget homeStats() {
  final week = Stats.lastDays(7).fold<int>(0, (n, d) => n + d.$2);
  final streak = Stats.streak;
  return Panel(
    margin: EdgeInsets.zero,
    padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
    child: Row(children: [
      Expanded(
        flex: 4,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('This week', style: TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(fmtDuration(week * 1000), style: const TextStyle(color: C.text, fontSize: 25, fontWeight: FontWeight.w800, letterSpacing: -0.6)),
          const SizedBox(height: 2),
          Text(streak > 0 ? '$streak-day streak' : 'Read today to start a streak', style: const TextStyle(color: C.amber, fontSize: 12.5, fontWeight: FontWeight.w600)),
        ]),
      ),
      const SizedBox(width: 10),
      Expanded(flex: 6, child: weekBars()),
    ]),
  );
}

Widget _mini(String big, String small) => Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(big, style: const TextStyle(color: C.text, fontSize: 22, fontWeight: FontWeight.bold)),
        Text(small, style: const TextStyle(color: C.muted, fontSize: 12)),
      ]),
    );

// Minutes read or listened on each of the last 7 days.
Widget weekBars() {
  final days = Stats.lastDays(7);
  final most = days.fold<int>(60, (m, d) => d.$2 > m ? d.$2 : m);
  return SizedBox(
    height: 74,
    child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (var i = 0; i < days.length; i++)
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.end, mainAxisSize: MainAxisSize.max, children: [
            if (days[i].$2 >= 60) Text('${days[i].$2 ~/ 60}', style: const TextStyle(color: C.muted, fontSize: 10)),
            Container(
              height: 4 + 36 * days[i].$2 / most,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(color: i == days.length - 1 ? C.accent : C.blue.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(4)),
            ),
            const SizedBox(height: 4),
            Text(days[i].$1, style: TextStyle(color: i == days.length - 1 ? Colors.white : C.muted, fontSize: 11)),
          ]),
        ),
    ]),
  );
}

class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});
  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  Widget _stat(String label, String big, String small, Color color) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(label, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(big, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 22, fontWeight: FontWeight.bold)),
          Text(small, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final week = Stats.lastDays(7).fold<int>(0, (n, d) => n + d.$2);
    final month = Stats.lastDays(30).fold<int>(0, (n, d) => n + d.$2);
    final fav = Stats.favoriteAuthor();
    final tiles = [
      _stat('Reading time', fmtDuration(Stats.readMs), 'with ebooks', C.accent),
      _stat('Listening time', fmtDuration(Stats.listenMs), 'with audiobooks', C.purple),
      _stat('Pages read', '${Stats.pages}', 'new pages turned', C.blue),
      _stat('Books finished', '${Stats.finished}', '${Stats.finishedEbooks} ebooks · ${Stats.finishedAudio} audio', const Color(0xFF2DD4BF)),
      _stat('Current streak', '${Stats.streak} days', 'a minute a day counts', C.amber),
      _stat('Longest streak', '${Stats.longestStreak} days', 'your best run', C.pink),
      _stat('This week', fmtDuration(week * 1000), 'last 7 days', C.accent),
      _stat('Daily average', fmtDuration(month * 1000 ~/ 30), 'over the last 30 days', C.blue),
      _stat('Finished this year', '${Stats.finishedThisYear}', 'books in ${DateTime.now().year}', C.purple),
      _stat('Favorite author', fav.isEmpty ? '—' : fav, 'most books started', C.pink),
    ];
    return _page('Stats', [
      const SizedBox(height: 8),
      statsSummary(),
      const SizedBox(height: 12),
      GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 10, crossAxisSpacing: 10, mainAxisExtent: 122),
        children: tiles,
      ),
      const SizedBox(height: 16),
      const Text(
          'Time counts only while you turn pages or audio plays, so a book left open doesn\'t add up. Each page counts once. Stats are kept on this phone.',
          style: TextStyle(color: C.muted, fontSize: 13)),
      const SizedBox(height: 12),
      TextButton(
        onPressed: () async {
          if (await confirm(context, 'Reset your stats?', "Time, pages and streaks go back to zero. Your books and places in them stay. You can't undo this.")) {
            Stats.reset();
            setState(() {});
          }
        },
        child: const Text('Reset stats', style: TextStyle(color: C.red)),
      ),
    ]);
  }
}

// ---------- Home rows ----------

class HomeRowSettings extends StatefulWidget {
  const HomeRowSettings({super.key});
  @override
  State<HomeRowSettings> createState() => _HomeRowSettingsState();
}

class _HomeRowSettingsState extends State<HomeRowSettings> {
  @override
  Widget build(BuildContext context) {
    final hidden = Store.hiddenRows();
    final seen = <String>{};
    return _page('Home screen', [
      _head('Rows', 'Choose which rows show on Home.'),
      for (final r in homeRows())
        if (seen.add(r.key))
          _toggle(r.key == 'e:author:' ? 'Because you read…' : r.title, '', !hidden.contains(r.key), (v) {
            setState(() => Store.setRowHidden(r.key, !v));
            refreshApp();
          }),
    ]);
  }
}

// ---------- Addons ----------

class AddonSettings extends StatefulWidget {
  const AddonSettings({super.key});
  @override
  State<AddonSettings> createState() => _AddonSettingsState();
}

class _AddonSettingsState extends State<AddonSettings> {
  final link = TextEditingController();
  bool busy = false;

  void _changed() {
    rowCache.clear();
    refreshApp();
    setState(() {});
  }

  Future<void> _install() async {
    final url = link.text.trim();
    if (url.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    try {
      final a = await Addons.install(url);
      link.clear();
      if (mounted) toast(context, a.catalogs.isEmpty ? 'Installed ${a.name}.' : 'Installed ${a.name}. Its rows are on Home now.');
      _changed();
    } catch (x) {
      if (mounted) toast(context, x.toString().replaceFirst('Exception: ', ''));
    }
    if (mounted) setState(() => busy = false);
  }

  Widget _card(Addon a, int i, int count) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: a.on ? C.accent.withValues(alpha: 0.5) : C.stroke)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.extension, color: C.purple, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${a.name}${a.version.isEmpty ? '' : '  v${a.version}'}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            Switch(
              value: a.on,
              onChanged: (v) {
                Addons.setOn(a.id, v);
                _changed();
              },
            ),
          ]),
          if (a.description.isNotEmpty) Text(a.description, style: const TextStyle(color: C.muted, fontSize: 13)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final c in a.catalogs)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(8)),
                child: Text('${c.name}  ·  ${c.type == 'audiobook' ? 'audio' : 'books'}', style: const TextStyle(color: C.text, fontSize: 12)),
              ),
            if (a.search)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(8)),
                child: const Text('Search', style: TextStyle(color: C.text, fontSize: 12)),
              ),
            if (a.sources)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(8)),
                child: const Text('Sources', style: TextStyle(color: C.text, fontSize: 12)),
              ),
          ]),
          Row(children: [
            IconButton(
                tooltip: 'Move up',
                icon: const Icon(Icons.arrow_upward, color: C.muted, size: 20),
                onPressed: i == 0
                    ? null
                    : () {
                        Addons.move(a.id, -1);
                        _changed();
                      }),
            IconButton(
                tooltip: 'Move down',
                icon: const Icon(Icons.arrow_downward, color: C.muted, size: 20),
                onPressed: i == count - 1
                    ? null
                    : () {
                        Addons.move(a.id, 1);
                        _changed();
                      }),
            const Spacer(),
            TextButton(
              onPressed: () async {
                if (await confirm(context, 'Remove ${a.name}?', 'Its rows leave Home. You can add it again with its link.')) {
                  Addons.remove(a.id);
                  _changed();
                }
              },
              child: const Text('Remove', style: TextStyle(color: C.red)),
            ),
          ]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final list = Addons.all();
    return _page('Addons', [
      _head('Add an addon', "Paste the addon's link (its manifest.json, or the folder it's in). Each catalog becomes a row on Home, and addons with search show up in Search."),
      TextField(
        controller: link,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: const InputDecoration(hintText: 'https://…/manifest.json'),
        onSubmitted: (_) => _install(),
      ),
      const SizedBox(height: 10),
      PillButton(busy ? 'Installing…' : 'Install', primary: true, onTap: () {
        if (!busy) _install();
      }),
      _head('Installed', list.isEmpty ? 'Nothing yet.' : 'Turn addons on or off, and move them to change the order of their rows on Home.'),
      for (var i = 0; i < list.length; i++) _card(list[i], i, list.length),
      const SizedBox(height: 8),
      const Text('Addons add catalogs, search results and sources. Addons with sources list extra copies on every book\'s page; nothing downloads until you tap one.',
          style: TextStyle(color: C.muted, fontSize: 13)),
    ]);
  }
}

// ---------- TorBox ----------

class TorBoxSettings extends StatefulWidget {
  const TorBoxSettings({super.key});
  @override
  State<TorBoxSettings> createState() => _TorBoxSettingsState();
}

class _TorBoxSettingsState extends State<TorBoxSettings> {
  final keyCtl = TextEditingController(text: Store.apiKey);

  @override
  Widget build(BuildContext context) {
    return _page('TorBox', [
      _head('API key', 'Paste your TorBox API key (torbox.app, Settings, API). It is only stored on this phone and is never put in backups.'),
      TextField(controller: keyCtl, obscureText: true, decoration: const InputDecoration(hintText: 'API key')),
      const SizedBox(height: 10),
      PillButton('Save', primary: true, onTap: () {
        Store.apiKey = keyCtl.text.trim();
        FocusScope.of(context).unfocus();
        rowCache.clear();
        toast(context, 'Saved');
        refreshApp();
      }),
    ]);
  }
}

// ---------- Library & storage ----------

class StorageSettings extends StatefulWidget {
  const StorageSettings({super.key});
  @override
  State<StorageSettings> createState() => _StorageSettingsState();
}

class _StorageSettingsState extends State<StorageSettings> {
  late Future<int> used = _used();
  late Future<List<(String, String, int)>> saved = _savedAudio();

  /// Every audiobook with audio saved on the phone: id, title, bytes. Includes audio left behind by books removed from the Library.
  Future<List<(String, String, int)>> _savedAudio() async {
    final titles = {for (final b in Store.library()) b.id: b.title};
    final out = <(String, String, int)>[];
    for (final k in Store.p.getKeys().where((k) => k.startsWith('off_')).toList()) {
      final id = k.substring(4);
      var n = 0;
      for (final f in Offline.files(id).where((f) => f.isNotEmpty).toSet()) {
        final x = File(Store.path(f));
        if (await x.exists()) n += await x.length();
      }
      if (n > 0) out.add((id, titles[id] ?? 'Not in your Library any more', n));
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return out;
  }

  Future<int> _used() async {
    final d = Directory(Store.path('imports'));
    if (!await d.exists()) return 0;
    var n = 0;
    await for (final f in d.list(recursive: true, followLinks: false)) {
      if (f is File) n += await f.length();
    }
    return n;
  }

  @override
  Widget build(BuildContext context) {
    final onDevice = Store.ebooks().where((e) => e.isLocal).length;
    return _page('Library & storage', [
      _head('Books on this phone'),
      FutureBuilder<int>(
        future: used,
        builder: (_, s) => Text(
            '$onDevice ${onDevice == 1 ? 'book uses' : 'books use'} ${s.hasData ? sizeLabel(s.data!) : '…'}. Delete a book by holding it in Library.',
            style: const TextStyle(color: C.muted)),
      ),
      _head('Audiobooks saved on this phone', 'Tap the bin to delete a book\'s saved audio. The book stays in your Library and streams from TorBox.'),
      FutureBuilder<List<(String, String, int)>>(
        future: saved,
        builder: (_, s) {
          if (!s.hasData) return const Padding(padding: EdgeInsets.all(8), child: Text('Checking…', style: TextStyle(color: C.muted)));
          final l = s.data!;
          if (l.isEmpty) return const Text('No audiobooks are saved on this phone.', style: TextStyle(color: C.muted));
          final total = l.fold<int>(0, (a, x) => a + x.$3);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${l.length} ${l.length == 1 ? 'audiobook uses' : 'audiobooks use'} ${sizeLabel(total)}.', style: const TextStyle(color: C.muted)),
            for (final x in l)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(x.$2, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text)),
                subtitle: Text(sizeLabel(x.$3), style: const TextStyle(color: C.muted)),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: C.muted),
                  onPressed: () async {
                    if (!await confirm(context, 'Delete the saved audio?', '${x.$2}\n\nFrees ${sizeLabel(x.$3)}. You can save it again later.')) return;
                    await Offline.remove(x.$1);
                    if (mounted) setState(() => saved = _savedAudio());
                  },
                ),
              ),
          ]);
        },
      ),
      _head('Reading history', 'Forgets where you are in every book. Your books, bookmarks and stats stay.'),
      PillButton('Clear reading history', onTap: () async {
        if (await confirm(context, 'Clear reading history?', "Every book goes back to the start and Continue reading empties. You can't undo this.")) {
          Store.clearHistory();
          refreshApp();
          if (mounted) toast(context, 'Reading history cleared');
        }
      }),
    ]);
  }
}

// ---------- Back up & restore ----------

class BackupSettings extends StatelessWidget {
  const BackupSettings({super.key});

  Future<void> _backup(BuildContext context) async {
    try {
      final d = DateTime.now();
      final name = 'BadWolf-backup-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.json';
      final f = File(Store.path(name));
      await f.writeAsString(Store.backup());
      final box = context.findRenderObject() as RenderBox?;
      await Share.shareXFiles([XFile(f.path, mimeType: 'application/json')],
          subject: 'Bad Wolf backup', sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size);
    } catch (x) {
      if (context.mounted) toast(context, "Couldn't make the backup: $x");
    }
  }

  Future<void> _restore(BuildContext context) async {
    final f = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'Bad Wolf backup', extensions: ['json'], mimeTypes: ['application/json', 'text/plain'], uniformTypeIdentifiers: ['public.json', 'public.text']),
    ]);
    if (f == null || !context.mounted) return;
    if (!await confirm(context, 'Restore this backup?', 'Stats, progress, bookmarks and settings are replaced with the ones in the backup.')) return;
    try {
      final n = await Store.restore(await f.readAsString());
      refreshApp();
      if (context.mounted) toast(context, 'Restored $n saved items');
    } catch (x) {
      if (context.mounted) toast(context, "Couldn't restore: $x");
    }
  }

  @override
  Widget build(BuildContext context) => _page('Back up & restore', [
        _head('Back up', 'Saves your stats, places in books, bookmarks, library list and settings to one small file. Save it to Files, iCloud Drive or Google Drive.'),
        Builder(builder: (c) => PillButton('Back up now', primary: true, onTap: () => _backup(c))),
        _head('Restore', 'Pick a backup file to bring everything back, for example after reinstalling the app or on a new phone.'),
        PillButton('Restore from a backup', onTap: () => _restore(context)),
        const SizedBox(height: 16),
        const Text('Book files themselves are not in the backup, and neither is your TorBox key. Re-add books from Library afterwards.',
            style: TextStyle(color: C.muted, fontSize: 13)),
      ]);
}

// ---------- Find the audiobook that matches an ebook ----------

class FindAudiobookPage extends StatefulWidget {
  final Ebook book;
  const FindAudiobookPage(this.book, {super.key});
  @override
  State<FindAudiobookPage> createState() => _FindAudiobookPageState();
}

class _FindAudiobookPageState extends State<FindAudiobookPage> {
  late final SourceFeed feed;

  @override
  void initState() {
    super.initState();
    final e = widget.book;
    // The book page's own search and the audiobook search together (each finds names the other misses); the page keeps
    // only the audiobooks. Copies that show up in both are listed once.
    feed = SourceFeed.book(e, audioToo: true);
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.book;
    return Scaffold(
      appBar: AppBar(title: const Text('Find the audiobook')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          Cover(e.cover, width: 56, height: 80, radius: 8),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.bold)),
              if (e.author.isNotEmpty) Text(e.author, style: const TextStyle(color: C.muted)),
            ]),
          ),
        ]),
        const SizedBox(height: 8),
        const Text('Every copy your addons find for this book, with the ebooks left out. Tap one to see its full name before you download.',
            style: TextStyle(color: C.muted, fontSize: 13)),
        addonSourcesSection(context, feed, title: e.title, author: e.author, cover: e.cover, audioOnly: true, series: Series.of(e.title, e.author)),
      ]),
    );
  }
}

// ---------- What went wrong ----------

class ProblemsPage extends StatefulWidget {
  const ProblemsPage({super.key});
  @override
  State<ProblemsPage> createState() => _ProblemsPageState();
}

class _ProblemsPageState extends State<ProblemsPage> {
  @override
  Widget build(BuildContext context) {
    final l = Problems.all();
    return _page('What went wrong', [
      _head('Recent problems', 'Playback, downloads, chapters and splitting. Keys are blanked out, so you can copy this and send it.'),
      if (l.isEmpty) const Text('Nothing has gone wrong lately.', style: TextStyle(color: C.muted)),
      for (final x in l)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: SelectableText(x, style: const TextStyle(color: C.text, fontSize: 12.5, height: 1.35)),
        ),
      if (l.isNotEmpty) ...[
        const SizedBox(height: 14),
        PillButton('Copy all', primary: true, onTap: () async {
          await Clipboard.setData(ClipboardData(text: l.join('\n')));
          if (context.mounted) toast(context, 'Copied');
        }),
        const SizedBox(height: 8),
        PillButton('Clear', onTap: () {
          Problems.clear();
          setState(() {});
        }),
      ],
    ]);
  }
}

// ---------- About ----------

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) => _page('About', [
        const SizedBox(height: 16),
        const Text('Bad Wolf', style: TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.bold)),
        const Text('Version $appVersion', style: TextStyle(color: C.muted)),
        _head('Where books come from'),
        const Text(
            'Book details, covers and page counts: Open Library\nFree ebooks: Project Gutenberg\nFree audiobooks: LibriVox (Internet Archive)\nYour own files: this phone and your TorBox',
            style: TextStyle(color: C.muted, height: 1.6)),
      ]);
}

// ---------- book pages ----------

class EbookDetail extends StatefulWidget {
  final Ebook book;
  const EbookDetail(this.book, {super.key});
  @override
  State<EbookDetail> createState() => _EbookDetailState();
}

Widget _heading(String t) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 12), child: Text(t, style: const TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.3)));

Widget _listCard(List<Widget> rows) => Container(
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
      clipBehavior: Clip.antiAlias,
      child: Material(type: MaterialType.transparency, child: Column(children: rows)),
    );

/// The top of a book's page: its cover over a soft blur of itself, then its title, author and a few facts.
Widget detailTop(BuildContext context, String cover, String title, String author, List<Widget> facts, {bool audio = false}) => Stack(children: [
      Positioned.fill(child: Backdrop(cover)),
      Padding(
        padding: EdgeInsets.fromLTRB(20, MediaQuery.paddingOf(context).top + kToolbarHeight, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(
            child: DecoratedBox(
              decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(16)), boxShadow: [BoxShadow(color: Color(0x99000000), blurRadius: 34, offset: Offset(0, 16))]),
              child: Cover(cover, width: 164, height: audio && cover.contains('archive.org') ? 164 : 244, radius: 16, audio: audio),
            ),
          ),
          const SizedBox(height: 20),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 24, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
          if (author.isNotEmpty)
            Center(
              child: TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), minimumSize: const Size(0, 36)),
                onPressed: author == 'In your TorBox' ? null : () => openAuthor(context, author),
                child: Text(author, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
          const SizedBox(height: 8),
          Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: facts),
        ]),
      ),
    ]);

class _EbookDetailState extends State<EbookDetail> {
  Future<List<TbFile>>? matches;
  Future<String>? about;
  Future<SeriesInfo?>? series;
  Future<List<Ebook>>? freeCopies;
  Future<List<Book>>? freeAudio;
  Future<List<Book>>? audioMatches;
  SourceFeed? addonSources;
  // What's been found so far (null = still looking), filled in as each lookup finishes.
  List<Ebook>? _free;
  List<Book>? _freeAudio;
  List<TbFile>? _mine;
  List<Book>? _mineAudio;
  DateTime? notOutUntil; // a pre-order: the book isn't released yet
  int pages = 0; // of the printed book, 0 when Open Library doesn't say
  String released = ''; // "Released Mar 9, 2021" or "First published 1965", shown under the title

  Ebook get e => widget.book;
  bool get catalog => e.url.startsWith('ol:') || e.url.startsWith('addon:') || e.url.startsWith('apple:');

  // Other books in the same series, oldest first, with the next one marked.
  Widget _seriesRow() => FutureBuilder<SeriesInfo?>(
        future: series,
        builder: (context, s) {
          final info = s.data;
          if (info == null) return const SizedBox.shrink();
          final next = info.next;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            sectionTitle(info.name, action: 'See all', onAction: () {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => SeriesPage(CatSeries(info.name, e.author, [for (final b in info.books) CatBook(b.book, year: b.year < 9999 ? b.year : 0, series: info.name)]))));
            }),
            if (next != null)
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text('Next: ${next.book.title}', style: const TextStyle(color: C.muted))),
            coverRow(context, [for (final b in info.books) Item.e(b.book)], note: (i) {
              final sb = info.books.firstWhere((b) => identical(b.book, i.ebook));
              return sb.current ? 'This book' : identical(sb, next) ? 'Next' : (sb.year < 9999 ? '${sb.year}' : '');
            }),
          ]);
        },
      );

  @override
  void initState() {
    super.initState();
    if (!e.url.startsWith('tbx:')) {
      series = Series.of(e.title, e.author);
      OL.printedPages(e.title.split(RegExp(r'[:;(]')).first.trim(), e.author).then((n) {
        if (n > 0 && mounted) setState(() => pages = n);
      }).catchError((_) {});
    }
    about = Blurb.find(e.title, e.author, apple: AppleBooks.about[e.url] ?? '', olWork: e.url.startsWith('ol:') ? e.url.substring(3) : null);
    if (e.url.startsWith('apple:')) {
      AppleBooks.releaseDate(e.url).then((d) {
        if (d == null || !mounted) return;
        setState(() {
          if (d.isAfter(DateTime.now())) {
            notOutUntil = d;
          } else {
            released = 'Released ${AppleBooks.niceDate(d)}';
          }
        });
      });
    } else if (e.url.startsWith('ol:')) {
      final key = e.url.substring(3);
      OL.firstPublished(key.startsWith('/') ? key : '/works/$key').then((t) {
        if (t.isNotEmpty && mounted) setState(() => released = 'First published $t');
      });
    }
    if (!e.isLocal && !e.url.startsWith('tbx:') && Addons.enabled().any((a) => a.sources)) {
      final type = Addons.typeOf(e); // 'ebook' unless the book is known to be an audiobook
      addonSources = SourceFeed.cachedFor(CatBook(e).key, e, audioToo: type == 'audiobook');
    }
    if (Store.apiKey.isNotEmpty && !e.isLocal && !e.url.startsWith('tbx:')) {
      matches = TorBox.files(Store.apiKey).then((fs) =>
          fs.where((f) => !isAudio(f.name) && (TorBox.matches(e.title, f.name) || TorBox.matches(e.title, f.downloadName))).toList());
    }
    if (Store.apiKey.isNotEmpty && catalog) {
      audioMatches = TorBox.files(Store.apiKey).then((fs) {
        final seen = <String>{};
        return [
          for (final f in fs)
            if (isAudio(f.name) && TorBox.matches(e.title, f.downloadName) && seen.add('${f.kind}:${f.downloadId}'))
              Store.named(Book('tbx:${f.kind}:${f.downloadId}', f.downloadName, 'In your TorBox'))
        ];
      }).catchError((_) => <Book>[]);
      matches = matches?.catchError((_) => <TbFile>[]);
    }
    if (catalog) {
      // A catalog book (Open Library or an addon): look for copies the user can read or listen to.
      // Titles differ ("Moby Dick" vs "Moby Dick; or, The Whale"), so a match in either direction counts,
      // but the author has to match too, or "Twist" by Alice Feeney would turn up Oliver Twist.
      bool same(String a, String by) {
        final close = Meta.similar(a, e.title) && Meta.similar(e.title, a);
        if (!(close || Meta.similar(a, e.title) || Meta.similar(e.title, a))) return false;
        final mine = Meta.words(e.author).where((w) => w.length > 2).toSet();
        final theirs = Meta.words(by).where((w) => w.length > 2).toSet();
        if (mine.isEmpty) return close;
        if (theirs.isEmpty) return close;
        return mine.any(theirs.contains);
      }
      final short = e.title.split(RegExp(r'[:;(]')).first.trim();
      freeCopies = OL
          .gutenbergCopies(e.url.startsWith('ol:') ? e.url.substring(3) : '', e.title, e.author)
          .timeout(const Duration(seconds: 25))
          .catchError((_) => <Ebook>[])
          .then((l) => l.where((x) => same(x.title, x.author)).toList())
          .then((l) async => l.isNotEmpty
              ? l
              : (await Gutenberg.search('$short ${e.author}'.trim()).timeout(const Duration(seconds: 25)).catchError((_) => <Ebook>[]))
                  .where((x) => same(x.title, x.author))
                  .take(3)
                  .toList());
      freeAudio = IA
          .search('$short ${e.author}'.trim())
          .then((l) async => l.isNotEmpty ? l : await IA.search(short))
          .then((l) => l.where((x) => same(x.title, x.author)).take(6).toList())
          .timeout(const Duration(seconds: 30))
          .catchError((_) => <Book>[]);
      void fill<T>(Future<List<T>>? f, void Function(List<T>) set) {
        if (f == null) {
          set(<T>[]);
          return;
        }
        f.catchError((_) => <T>[]).then((l) {
          if (mounted) setState(() => set(l));
        });
      }
      fill<Ebook>(freeCopies, (l) => _free = l);
      fill<Book>(freeAudio, (l) => _freeAudio = l);
      fill<TbFile>(matches, (l) => _mine = l);
      fill<Book>(audioMatches, (l) => _mineAudio = l);
    }
  }

  Future<Ebook> _fromTorBox(String kind, int dl, int file, String name) async {
    final bytes = await Net.bytes(TorBox.fileUrl(Store.apiKey, kind, dl, file));
    return Importer.importBytes(bytes, name);
  }

  @override
  Widget build(BuildContext context) {
    final pct = (Store.progress(e.id) * 100).round();
    final buttons = <Widget>[];
    if (e.isLocal) {
      buttons.add(PillButton(pct > 0 && pct < 99 ? 'Resume ($pct%)' : 'Read', icon: Icons.menu_book, primary: true, onTap: () => openReader(context, e)));
      final pair = Sync.audioFor(e);
      if (pair != null) buttons.add(PillButton('Listen: ${pair.title}', icon: Icons.headphones, onTap: () => openItem(context, Item.a(pair))));
    } else if (e.url.startsWith('ia:')) {
      buttons.add(PillButton('Download from Internet Archive', icon: Icons.download, primary: true, onTap: () {
        addAndOpen(context, () async => Importer.importBytes(await IA.epubBytes(e.url.substring(3)), '${e.title}.epub'), 'Downloading…');
      }));
    } else if (e.url.startsWith('tbx:')) {
      final parts = e.url.split(':');
      buttons.add(PillButton('Download from your TorBox', icon: Icons.download, primary: true, onTap: () {
        addAndOpen(context, () => _fromTorBox(parts[1], int.parse(parts[2]), int.parse(parts[3]), e.title), 'Downloading from TorBox…');
      }));
    } else if (catalog) {
      // Copies are listed below as they are found.
    } else {
      buttons.add(PillButton('Read online (Project Gutenberg)', icon: Icons.menu_book, primary: true, onTap: () => openReader(context, e)));
      buttons.add(PillButton('Download to this phone', icon: Icons.download, onTap: () {
        addAndOpen(context, () async => Importer.importBytes(await Net.bytes(Gutenberg.epubUrl(e.id)), '${e.title}.epub'), 'Downloading…');
      }));
    }
    if (addonSources == null && !e.url.startsWith('tbx:') && Addons.enabled().any((a) => a.sources)) {
      buttons.add(PillButton('Find the audiobook', icon: Icons.headphones, onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FindAudiobookPage(e)))));
    }
    final onIt = e.isLocal;
    final audioBook = Addons.typeOf(e) == 'audiobook';
    final year = AppleBooks.released[e.url]?.year;
    final facts = <Widget>[
      tag(audioBook ? 'Audiobook' : 'Ebook', icon: audioBook ? Icons.headphones : Icons.menu_book, fg: audioBook ? C.purple : C.blue),
      if (onIt) tag('On this phone', icon: Icons.check_circle, bg: C.accentDim, fg: C.accent),
      if (e.url.startsWith('tbx:')) tag('In your TorBox', icon: Icons.cloud_done_outlined, bg: C.accentDim, fg: C.accent),
      if (released.isNotEmpty) tag(released) else if (year != null && notOutUntil == null) tag('$year'),
      if (pages > 0 && !audioBook) tag('About $pages pages'),
      if (notOutUntil != null) tag('Not out until ${AppleBooks.niceDate(notOutUntil!)}', icon: Icons.event, bg: const Color(0xFF3B2F14), fg: C.amber),
    ];
    final free = _ebookOptions(_free ?? const [], _mine ?? const []);
    final freeAudioOpts = _audioOptions(_freeAudio ?? const [], _mineAudio ?? const []);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(backgroundColor: Colors.transparent, actions: [
        IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () => bookMenu(context, Item.e(e))),
      ]),
      body: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
        detailTop(context, e.cover, e.title, e.author, facts, audio: audioBook),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (pct > 0) ...[
              bar(pct / 100, C.accent),
              Padding(padding: const EdgeInsets.only(top: 6, bottom: 14), child: Text(pct >= 99 ? 'Finished' : '$pct% read', style: const TextStyle(color: C.muted, fontSize: 13))),
            ],
            for (final b in buttons) Padding(padding: const EdgeInsets.only(bottom: 10), child: b),
            if (about != null)
              FutureBuilder<String>(
                future: about,
                builder: (_, s) => (s.data ?? '').isEmpty ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(top: 6, bottom: 6), child: _ExpandText(s.data!)),
              ),
            if (addonSources != null) ...[
              _heading('Copies'),
              addonSourcesSection(context, addonSources, title: e.title, author: e.author, cover: e.cover, notOutUntil: notOutUntil, startAudio: audioBook, pages: pages, series: series),
            ],
            if (catalog) ...[
              // Each kind of copy shows the moment it's found: your own TorBox copies don't wait for the free libraries.
              if (free.isNotEmpty || addonSources == null)
                _optionSection(_mine?.isNotEmpty ?? false ? 'Yours and free ebooks' : 'Free ebooks', free, 'No free ebook found. You can add your own copy from Library.', pending: _free == null || _mine == null),
              if (freeAudioOpts.isNotEmpty || addonSources == null)
                _optionSection(_mineAudio?.isNotEmpty ?? false ? 'Yours and free audiobooks' : 'Free audiobooks', freeAudioOpts, 'No free audiobook found.', pending: _freeAudio == null || _mineAudio == null),
            ],
            if (matches != null && !catalog)
              FutureBuilder<List<TbFile>>(
                future: matches,
                builder: (_, s) {
                  final list = s.data ?? [];
                  if (list.isEmpty) return const SizedBox.shrink();
                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _heading('Also in your TorBox'),
                    for (final f in list.take(5))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: PillButton(f.name, icon: Icons.cloud_download_outlined, onTap: () {
                          addAndOpen(context, () => _fromTorBox(f.kind, f.downloadId, f.fileId, f.name), 'Downloading from TorBox…');
                        }),
                      ),
                  ]);
                },
              ),
          ]),
        ),
        _seriesRow(),
      ]),
    );
  }

  // ---------- where each copy comes from, best first ----------

  static String _ext(String name) => (RegExp(r'\.([A-Za-z0-9]+)$').firstMatch(name)?.group(1) ?? '').toUpperCase();

  List<_Opt> _ebookOptions(List<Ebook> free, List<TbFile> mine) {
    final out = <(int, _Opt)>[];
    for (final f in mine) {
      final ext = _ext(f.name);
      final rank = switch (ext) { 'EPUB' => 0, 'PDF' => 1, _ => 2 };
      out.add((rank, _Opt('In your TorBox', '$ext  ·  ${f.name}', 'Your own copy, downloads to this phone', () {
        addAndOpen(context, () => _fromTorBox(f.kind, f.downloadId, f.fileId, f.name), 'Downloading from TorBox…');
      })));
    }
    final byId = free.toList()..sort((a, b) => a.id.compareTo(b.id));
    for (final x in byId) {
      out.add((10, _Opt('Project Gutenberg', 'Free EPUB with pictures  ·  edition #${x.id}', 'Public domain, read online or download', () {
        openItem(context, Item.e(x));
      })));
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out.map((x) => x.$2).toList();
  }

  List<_Opt> _audioOptions(List<Book> free, List<Book> mine) {
    final out = <(int, _Opt)>[];
    for (final b in mine) {
      out.add((0, _Opt('In your TorBox', b.title, 'Your own copy, streams from TorBox', () => openItem(context, Item.a(b)))));
    }
    var i = 0;
    for (final b in free) {
      final t = b.title.toLowerCase();
      var rank = 10;
      var kind = i == 0 ? 'Most listened' : 'Another reading';
      if (RegExp(r'dramati[cz]').hasMatch(t)) {
        rank += 3;
        kind = 'Dramatic reading, several voices';
      }
      final v = RegExp(r'version\s*(\d+)').firstMatch(t);
      if (v != null) {
        rank += 1;
        kind = 'Reading #${v.group(1)}';
      }
      if (RegExp(r'abridged|excerpt|selection|chapter').hasMatch(t)) {
        rank += 2;
        kind = 'Shortened or partial';
      }
      if (RegExp(r'\b(german|deutsch|french|fran[cç]ais|spanish|espa[nñ]ol|italian|dutch|portuguese|russian|chinese|japanese|polish|multilingual)\b').hasMatch(t)) {
        rank += 5;
        kind = 'Not in English';
      }
      out.add((rank, _Opt('LibriVox', '$kind  ·  ${b.title}', 'Free, read by volunteers', () => openItem(context, Item.a(b)))));
      i++;
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out.map((x) => x.$2).toList();
  }

  Widget _optionSection(String title, List<_Opt> opts, String none, {bool pending = false}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _heading(title),
        if (opts.isEmpty) Text(pending ? 'Looking for copies…' : none, style: const TextStyle(color: C.muted)),
        if (opts.isNotEmpty)
          _listCard([
            for (final o in opts.take(6))
              ListTile(
                contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
                title: Text(o.detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                subtitle: Text('${o.source}  ·  ${o.note}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
                trailing: const Icon(Icons.chevron_right, color: C.muted),
                onTap: o.onTap,
              ),
          ]),
        if (pending && opts.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Still looking for more…', style: TextStyle(color: C.muted, fontSize: 12.5))),
      ]);
}

class _Opt {
  final String source, detail, note;
  final VoidCallback onTap;
  const _Opt(this.source, this.detail, this.note, this.onTap);
}

class AudioDetail extends StatefulWidget {
  final Book book;
  const AudioDetail(this.book, {super.key});
  @override
  State<AudioDetail> createState() => _AudioDetailState();
}

class _AudioDetailState extends State<AudioDetail> {
  late Future<List<Chapter>> chapters;
  SourceFeed? addonSources;
  List<AudioGroup>? packGroups; // set when this download holds several audiobooks

  // The library's copy has the cleaned title and author once they're found.
  Book get b => Store.library().firstWhere((x) => x.id == widget.book.id, orElse: () => Store.named(widget.book));

  @override
  void initState() {
    super.initState();
    chapters = _load();
    if (b.id.startsWith('tbx:')) {
      // No cover, author or clean title yet (TorBox sends none): look them up and show them as soon as they arrive.
      fillAudiobook(b).then((changed) {
        if (changed) {
          refreshApp();
          if (mounted) setState(() {});
        }
      }).catchError((_) {});
    }
    if (!b.id.startsWith('tbx:') && !b.id.startsWith('addon:') && Addons.enabled().any((a) => a.sources)) {
      addonSources = SourceFeed(Addons.sourceJobs('audiobook', (_) => 'lv:${b.id}', b.title, b.author), audio: true);
    }
  }

  Future<List<Chapter>> _load() async {
    if (b.id.startsWith('tbx:')) {
      final parts = b.id.split(':');
      final dl = int.parse(parts[2]);
      if (parts.length < 4) {
        final gs = TorBox.groupAudio((await TorBox.files(Store.apiKey)).where((f) => f.kind == parts[1] && f.downloadId == dl).toList());
        if (gs.length >= 2) {
          packGroups = gs;
          return <Chapter>[];
        }
      }
      return TorBox.audioChapters(Store.apiKey, parts[1], dl, group: parts.length > 3 ? int.parse(parts[3].substring(1)) : null);
    }
    return IA.chapters(b.id);
  }

  @override
  Widget build(BuildContext context) {
    final pr = Store.audioProgress(b.id);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(backgroundColor: Colors.transparent, actions: [
        IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () => bookMenu(context, Item.a(b))),
      ]),
      body: FutureBuilder<List<Chapter>>(
        future: chapters,
        builder: (context, s) {
          final chs = s.data ?? [];
          final parts = b.id.split(':');
          return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            detailTop(context, b.cover, b.title, b.author == 'In your TorBox' ? '' : b.author, [
              tag('Audiobook', icon: Icons.headphones, fg: C.purple),
              if (b.id.startsWith('tbx:')) tag('In your TorBox', icon: Icons.cloud_done_outlined, bg: C.accentDim, fg: C.accent) else if (!b.id.startsWith('addon:')) tag('LibriVox'),
              if (Offline.isComplete(b.id)) tag('On this phone', icon: Icons.check_circle, bg: C.accentDim, fg: C.accent),
              if (chs.length > 1) tag('${chs.length} chapters'),
            ], audio: true),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (s.hasError)
                  Panel(margin: EdgeInsets.zero, child: Text("Couldn't load chapters: ${s.error.toString().replaceFirst('Exception: ', '')}", style: const TextStyle(color: C.red))),
                if (!s.hasData && !s.hasError) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
                if (packGroups != null) ...[
                  _heading('This download holds ${packGroups!.length} audiobooks'),
                  PillButton('Add all ${packGroups!.length} to my library', primary: true, onTap: () {
                    for (var i = 0; i < packGroups!.length; i++) {
                      Store.addBook(Book('tbx:${parts[1]}:${parts[2]}:f$i', packGroups![i].name, 'In your TorBox'));
                    }
                    refreshApp();
                    toast(context, 'Added ${packGroups!.length} audiobooks');
                  }),
                  const SizedBox(height: 10),
                  _listCard([
                    for (var i = 0; i < packGroups!.length; i++)
                      ListTile(
                        title: Text(packGroups![i].name, style: const TextStyle(color: C.text)),
                        subtitle: Text('${packGroups![i].files.length} ${packGroups![i].files.length == 1 ? 'file' : 'chapters'}', style: const TextStyle(color: C.muted)),
                        trailing: const Icon(Icons.chevron_right, color: C.muted),
                        onTap: () => openItem(context, Item.a(Book('tbx:${parts[1]}:${parts[2]}:f$i', packGroups![i].name, 'In your TorBox'))),
                      ),
                  ]),
                ],
                if (chs.isNotEmpty) ...[
                  PillButton(pr != null ? 'Resume chapter ${pr.chapter + 1}' : 'Play', icon: Icons.play_arrow, primary: true, onTap: () {
                    Audio.play(b, chs, pr?.chapter ?? 0, pr?.positionMs ?? 0);
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
                  }),
                  const SizedBox(height: 10),
                  OfflineButton(b, chs),
                  if (Sync.bookFor(b) != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: PillButton('Read the ebook instead', icon: Icons.menu_book, onTap: () => openReader(context, Sync.bookFor(b)!)),
                    ),
                  _heading('Chapters'),
                  _listCard([
                    for (var i = 0; i < chs.length; i++)
                      ListTile(
                        dense: true,
                        minLeadingWidth: 26,
                        leading: Text('${i + 1}', style: TextStyle(color: pr?.chapter == i ? C.accent : C.muted, fontWeight: FontWeight.w600)),
                        title: Text(chs[i].title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: pr?.chapter == i ? C.accent : C.text, fontSize: 14.5)),
                        trailing: pr?.chapter == i ? const Icon(Icons.equalizer, color: C.accent, size: 18) : null,
                        onTap: () {
                          Audio.play(b, chs, i, 0);
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
                        },
                      ),
                  ]),
                ],
                if (addonSources != null) ...[
                  _heading('Other copies'),
                  addonSourcesSection(context, addonSources, title: b.title, author: b.author, cover: b.cover, startAudio: true, series: Series.of(b.title, b.author)),
                ],
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

/// A description that shows the first lines and opens fully when tapped.
class _ExpandText extends StatefulWidget {
  final String text;
  const _ExpandText(this.text);
  @override
  State<_ExpandText> createState() => _ExpandTextState();
}

class _ExpandTextState extends State<_ExpandText> {
  bool open = false;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => setState(() => open = !open),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.text, maxLines: open ? null : 7, overflow: open ? TextOverflow.visible : TextOverflow.ellipsis, style: const TextStyle(color: C.muted, height: 1.4)),
          if (widget.text.length > 260) Padding(padding: const EdgeInsets.only(top: 4), child: Text(open ? 'Show less' : 'More', style: const TextStyle(color: C.accent))),
        ]),
      );
}
