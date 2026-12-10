import 'dart:async';

import 'package:flutter/material.dart';

import 'data.dart';
import 'pages.dart';
import 'reader.dart';
import 'ui.dart';

// Something shown on a shelf: an ebook or an audiobook.
class Item {
  final Ebook? ebook;
  final Book? audio;
  const Item.e(Ebook e)
      : ebook = e,
        audio = null;
  const Item.a(Book b)
      : audio = b,
        ebook = null;

  String get title => ebook?.title ?? audio!.title;
  String get author => ebook?.author ?? audio!.author;
  String get cover => ebook?.cover ?? audio!.cover;
}


// ---------- shared pieces ----------

List<Item> recentItems() {
  final out = <(int, Item)>[];
  for (final e in Store.ebooks()) {
    final t = Store.lastRead(e.id);
    if (t > 0 || Store.progress(e.id) > 0) out.add((t, Item.e(e)));
  }
  for (final b in Store.library()) {
    final t = Store.lastPlayed(b.id);
    if (t > 0 || Store.audioProgress(b.id) != null) out.add((t, Item.a(b)));
  }
  out.sort((a, b) => b.$1.compareTo(a.$1));
  return out.map((x) => x.$2).toList();
}

String readLabel(Item i) {
  final e = i.ebook;
  if (e != null) {
    final pct = (Store.progress(e.id) * 100).round();
    return pct >= 99 ? 'Finished' : '$pct% read';
  }
  final pr = Store.audioProgress(i.audio!.id);
  return pr == null ? 'Audiobook' : 'Chapter ${pr.chapter + 1}  ·  ${fmtMs(pr.positionMs)}';
}

void openItem(BuildContext context, Item i) {
  final e = i.ebook;
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => e != null ? EbookDetail(e) : AudioDetail(i.audio!)));
}

Widget coverCard(BuildContext context, Item i, {String? note}) {
  final tag = note ?? (i.audio != null ? 'Audiobook' : 'Ebook');
  return GestureDetector(
    onTap: () => openItem(context, i),
    onLongPress: () => bookMenu(context, i),
    child: Container(
      width: 122,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Cover(i.cover),
        const SizedBox(height: 6),
        Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
        Text(tag, maxLines: 1, style: TextStyle(color: note != null ? C.accent : C.muted, fontSize: 11)),
      ]),
    ),
  );
}

Widget coverRow(BuildContext context, List<Item> items, {String Function(Item)? note}) => SizedBox(
      height: 222,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [for (final i in items) coverCard(context, i, note: note?.call(i))],
      ),
    );

Widget listEntry(BuildContext context, Item i, String subtitle) => InkWell(
      onTap: () => openItem(context, i),
      onLongPress: () => bookMenu(context, i),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          Cover(i.cover, width: 56, height: 80, radius: 8),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
              Text(subtitle, maxLines: 2, style: const TextStyle(color: C.muted, fontSize: 13)),
            ]),
          ),
        ]),
      ),
    );

// ---------- long-press menu ----------

Future<void> bookMenu(BuildContext context, Item i) async {
  final opts = <(String, IconData, FutureOr<void> Function())>[];
  final e = i.ebook;
  final b = i.audio;
  if (e != null) {
    final pct = (Store.progress(e.id) * 100).round();
    final readable = e.isLocal || e.url.startsWith('http');
    opts.add((pct > 0 ? 'Resume ($pct%)' : 'Open', Icons.menu_book, () async {
      if (readable) {
        await openReader(context, e);
      } else {
        openItem(context, i);
      }
    }));
    if (readable) {
      opts.add(('Start from the beginning', Icons.restart_alt, () {
        Store.setProgress(e.id, 0);
        return openReader(context, e);
      }));
      opts.add(('Mark as finished', Icons.check_circle_outline, () {
        Store.setProgress(e.id, 1);
        refreshApp();
      }));
    }
    opts.add(('Book details', Icons.info_outline, () => openItem(context, i)));
    if (Store.ebooks().any((x) => x.id == e.id)) {
      opts.add(('Fix name and cover', Icons.auto_fix_high, () => offerCleanup(context, e, quiet: false)));
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, e.title, e.author, (t, a) => Store.updateEbook(e.copyWith(title: t, author: a)))));
      opts.add((e.isLocal ? 'Delete from this device' : 'Remove from Library', Icons.delete_outline, () async {
        if (await confirm(context, '${e.isLocal ? 'Delete' : 'Remove'} “${e.title}”?',
            e.isLocal ? "This deletes the book's file from this phone. You can't undo this." : 'Your place in it will be forgotten.')) {
          Store.removeEbook(e);
          refreshApp();
        }
      }));
    }
  } else if (b != null) {
    final pr = Store.audioProgress(b.id);
    opts.add((pr != null ? 'Resume' : 'Play', Icons.play_arrow, () => openItem(context, i)));
    if (pr != null) {
      opts.add(('Start from the beginning', Icons.restart_alt, () {
        Store.clearAudioProgress(b.id);
        refreshApp();
      }));
    }
    if (Store.library().any((x) => x.id == b.id)) {
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, b.title, b.author, (t, a) => Store.addBook(Book(b.id, t, a)))));
      opts.add(('Remove from Library', Icons.delete_outline, () async {
        if (await confirm(context, 'Remove “${b.title}”?', 'Your place in it will be forgotten.')) {
          Store.removeBook(b.id);
          refreshApp();
        }
      }));
    }
  }
  final pick = await showModalBottomSheet<int>(
    context: context,
    backgroundColor: C.panel,
    builder: (ctx) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(i.title, maxLines: 2, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
        ),
        for (var k = 0; k < opts.length; k++)
          ListTile(
            leading: Icon(opts[k].$2, color: C.accent),
            title: Text(opts[k].$1, style: const TextStyle(color: Colors.white)),
            onTap: () => Navigator.pop(ctx, k),
          ),
      ]),
    ),
  );
  if (pick != null && context.mounted) await opts[pick].$3();
}

Future<bool> confirm(BuildContext context, String title, String msg) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes')),
        ],
      ),
    ) ??
    false;

Future<void> renameDialog(BuildContext context, String title, String author, void Function(String, String) save) async {
  final t = TextEditingController(text: title), a = TextEditingController(text: author);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Edit name'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: t, decoration: const InputDecoration(labelText: 'Title')),
        TextField(controller: a, decoration: const InputDecoration(labelText: 'Author')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true && t.text.trim().isNotEmpty) {
    save(t.text.trim(), a.text.trim());
    refreshApp();
  }
}

// Looks the book up in Open Library and asks before using the cleaner name.
Future<Ebook> offerCleanup(BuildContext context, Ebook e, {bool quiet = true}) async {
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (!context.mounted) return e;
  // A PDF or comic cover is just its first page, which is often a blank page or a spine scan: use the real cover when Open Library has one.
  final weakCover = e.cover.isEmpty || e.url.startsWith('pdf:') || e.url.startsWith('cbz:');
  if (m != null && !Meta.differs(e.title, e.author, m) && weakCover && m.cover.isNotEmpty) {
    final u = e.copyWith(cover: m.cover);
    Store.updateEbook(u);
    refreshApp();
    if (!quiet) toast(context, 'Cover updated');
    return u;
  }
  if (m == null || !Meta.differs(e.title, e.author, m)) {
    if (!quiet) toast(context, m == null ? 'No match found in Open Library' : 'The name already matches Open Library');
    return e;
  }
  final found = m;
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Tidy up the name?'),
      content: Text('Open Library has this book as:\n\n${found.title}${found.author.isNotEmpty ? '\nby ${found.author}' : ''}'
          '\n\nYours is called:\n\n${e.title}${e.author.isNotEmpty ? '\nby ${e.author}' : ''}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep mine')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Use the clean name')),
      ],
    ),
  );
  if (yes != true) return e;
  final u = e.copyWith(title: found.title, author: found.author.isNotEmpty ? found.author : e.author, cover: (weakCover && found.cover.isNotEmpty) ? found.cover : e.cover);
  Store.updateEbook(u);
  refreshApp();
  return u;
}

// Runs an import or download, adds the book, offers a clean name, then opens it.
Future<void> addAndOpen(BuildContext context, Future<Ebook> Function() make, String busy) async {
  toast(context, busy);
  try {
    final book = await make();
    Store.addEbook(book);
    refreshApp();
    if (!context.mounted) return;
    toast(context, 'Added ${book.title}');
    final b = await offerCleanup(context, book);
    // Books without a cover of their own (or one Open Library couldn't find) get one from Apple's book search.
    Covers.fill(b).then((changed) {
      if (changed) refreshApp();
    }).catchError((_) {});
    if (context.mounted) await openReader(context, b);
  } catch (x) {
    if (context.mounted) toast(context, "Couldn't add it: ${x.toString().replaceFirst('Exception: ', '')}");
  }
}

// ---------- Home ----------

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class RowSpec {
  final String title, key;
  final Future<List<Item>> Function()? load;
  const RowSpec(this.title, this.key, [this.load]);
}

final Map<String, Future<List<Item>>> rowCache = {};

List<RowSpec> homeRows() {
  final rows = <RowSpec>[const RowSpec('Continue reading', 'c:'), const RowSpec('Recently added', 'r:')];
  if (Store.apiKey.isNotEmpty) rows.add(const RowSpec('TorBox downloads', 'd:'));
  final authors = recentItems().map((i) => i.author).where((a) => a.isNotEmpty).toSet().take(2);
  for (final a in authors) {
    rows.add(RowSpec('Because you read $a', 'e:author:', () async => (await OL.byAuthor(a)).map(Item.e).toList()));
  }
  // Rows from addons you installed, in the order they are listed in Settings, Addons.
  for (final a in Addons.enabled()) {
    for (final c in a.catalogs) {
      rows.add(RowSpec(c.name, 'x:${a.id}:${c.type}:${c.id}', () async => (await Addons.catalog(a, c)).map((x) => Item.e(x.$2)).toList()));
    }
  }
  rows.add(RowSpec('Trending today', 'o:trending', () async => (await OL.trending('daily')).map(Item.e).toList()));
  rows.add(RowSpec('Popular this month', 'o:monthly', () async => (await OL.trending('monthly')).map(Item.e).toList()));
  const subjects = [
    ('Fantasy', 'fantasy'),
    ('Science fiction', 'science_fiction'),
    ('Mystery & detective', 'mystery_and_detective_stories'),
    ('Thrillers', 'thrillers'),
    ('Romance', 'romance'),
    ('Horror', 'horror'),
    ('Historical fiction', 'historical_fiction'),
    ('Young adult', 'young_adult_fiction'),
    ('Biography', 'biography'),
    ('Self-help', 'self-help'),
    ('Classics', 'classic_literature'),
  ];
  for (final t in subjects) {
    rows.add(RowSpec(t.$1, 'o:subject:${t.$2}', () async => (await OL.subject(t.$2)).map(Item.e).toList()));
  }
  rows.add(RowSpec('Free audiobooks (LibriVox)', 'a:', () async => (await IA.search('')).map(Item.a).toList()));
  rows.add(RowSpec('Mystery audiobooks', 'a:subject:mystery', () async => (await IA.search('', subject: 'mystery')).map(Item.a).toList()));
  rows.add(RowSpec('Sci-fi audiobooks', 'a:subject:science fiction', () async => (await IA.search('', subject: 'science fiction')).map(Item.a).toList()));
  if (Store.apiKey.isNotEmpty) {
    rows.add(RowSpec('In your TorBox', 't:', () async => torboxItems()));
  }
  return rows;
}

Future<List<Item>> torboxItems() async {
  final key = Store.apiKey;
  final files = await TorBox.files(key, refresh: true);
  final items = <Item>[];
  final seen = <String>{};
  for (final f in files) {
    if (isAudio(f.name)) {
      final id = 'tbx:${f.kind}:${f.downloadId}';
      if (seen.add(id)) items.add(Item.a(Book(id, f.downloadName, 'In your TorBox')));
    } else {
      items.add(Item.e(Ebook(f.fileId + 1500000000, f.name.replaceAll(RegExp(r'\.[^.]+$'), ''), 'In your TorBox', '',
          'tbx:${f.kind}:${f.downloadId}:${f.fileId}')));
    }
  }
  // Look up covers for the first few.
  final withCovers = await Future.wait(items.take(12).map((i) async {
    final e = i.ebook;
    if (e == null) return i;
    try {
      final m = await Meta.lookup(e.title, maxQueries: 2).timeout(const Duration(seconds: 12));
      if (m != null && m.cover.isNotEmpty) return Item.e(e.copyWith(cover: m.cover));
    } catch (_) {}
    return i;
  }));
  return [...withCovers, ...items.skip(12)];
}

class _HomeScreenState extends State<HomeScreen> {
  Future<List<TbDownload>>? tb;

  @override
  void initState() {
    super.initState();
    if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
  }

  Future<void> _reload() async {
    rowCache.clear();
    setState(() {
      if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final hidden = Store.hiddenRows();
    final children = <Widget>[_header(), _tiles()];
    for (final r in homeRows()) {
      if (hidden.contains(r.key)) continue;
      if (r.key == 'c:') {
        final items = recentItems().where((i) => i.ebook == null || Store.progress(i.ebook!.id) < 0.99).take(15).toList();
        if (items.isNotEmpty) children.addAll([sectionTitle(r.title), coverRow(context, items, note: readLabel)]);
      } else if (r.key == 'r:') {
        final list = Store.ebooks()..sort((a, b) => Store.added(b.id).compareTo(Store.added(a.id)));
        if (list.isNotEmpty) children.addAll([sectionTitle(r.title), coverRow(context, list.take(15).map(Item.e).toList())]);
      } else if (r.key == 'd:') {
        children.add(_torboxCards());
      } else {
        children.add(_asyncRow(r));
      }
    }
    return RefreshIndicator(onRefresh: _reload, child: ListView(padding: const EdgeInsets.only(bottom: 24), children: children));
  }

  Widget _asyncRow(RowSpec r) {
    final f = rowCache.putIfAbsent(r.title, () => r.load!());
    return FutureBuilder<List<Item>>(
      future: f,
      builder: (context, s) {
        if (s.hasError) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            sectionTitle(r.title),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: GestureDetector(
                onTap: () => setState(() => rowCache.remove(r.title)),
                child: const Text("Couldn't load this row. Tap to try again.", style: TextStyle(color: C.muted)),
              ),
            ),
          ]);
        }
        if (!s.hasData) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            sectionTitle(r.title),
            const Padding(padding: EdgeInsets.fromLTRB(16, 20, 16, 20), child: Text('Loading…', style: TextStyle(color: C.muted))),
          ]);
        }
        if (s.data!.isEmpty) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [sectionTitle(r.title), coverRow(context, s.data!)]);
      },
    );
  }

  Widget _header() {
    final h = DateTime.now().hour;
    final greet = h < 5 ? 'Up late?' : (h < 12 ? 'Good morning' : (h < 17 ? 'Good afternoon' : 'Good evening'));
    final reading = recentItems().where((i) => i.ebook == null || Store.progress(i.ebook!.id) < 0.99).length;
    final base = reading == 0 ? 'Nothing in progress yet. Pick something below.' : '$reading ${reading == 1 ? 'book' : 'books'} in progress.';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: C.stroke),
        gradient: const LinearGradient(colors: [Color(0xFF17324A), C.panel, Color(0xFF1A1F33)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$greet,', style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
        const Text('ready to read?', style: TextStyle(color: C.accent, fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        FutureBuilder<List<TbDownload>>(
          future: tb,
          builder: (_, s) {
            final active = s.data?.where((d) => !d.finished && !d.failed).length ?? 0;
            return Text(active > 0 ? '$base $active downloading in TorBox.' : base, style: const TextStyle(color: C.muted, fontSize: 14));
          },
        ),
      ]),
    );
  }

  Widget _tile(String label, String big, String small, Color color) => Container(
        width: 150,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(big, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
          Text(small, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
        ]),
      );

  Widget _tiles() {
    final ebooks = Store.ebooks();
    final started = ebooks.where((e) => Store.progress(e.id) > 0).toList();
    final finished = Stats.finished;
    final reading = started.where((e) => Store.progress(e.id) < 0.99).length;
    final audio = Store.library();
    final marks = ebooks.fold<int>(0, (n, e) => n + Store.bookmarks(e.id).length);
    return SizedBox(
      height: 110,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(8, 12, 8, 0), children: [
        _tile('On this device', '${ebooks.where((e) => e.isLocal).length}', 'ebooks', C.accent),
        _tile('Reading', '$reading', 'in progress', C.blue),
        _tile('Time reading', fmtDuration(Stats.readMs + Stats.listenMs), Stats.streak > 0 ? '${Stats.streak}-day streak' : 'read today to start a streak', C.pink),
        _tile('Books finished', '$finished', finished == 1 ? 'book read' : 'books read', const Color(0xFF2DD4BF)),
        _tile('Audiobooks', '${audio.length}', '${audio.where((b) => Store.audioProgress(b.id) != null).length} started', C.amber),
        _tile('Bookmarks', '$marks', 'saved pages', C.purple),
        if (tb != null)
          FutureBuilder<List<TbDownload>>(
            future: tb,
            builder: (_, s) {
              if (s.hasError) return _tile('TorBox', '–', "couldn't reach TorBox", C.pink);
              final d = s.data;
              if (d == null) return _tile('TorBox', '…', 'checking', C.pink);
              final ready = d.where((x) => x.finished).length;
              final going = d.where((x) => !x.finished && !x.failed).length;
              return _tile('TorBox', '${d.length}', '$ready ready · $going downloading', C.pink);
            },
          ),
      ]),
    );
  }

  Widget _torboxCards() {
    return FutureBuilder<List<TbDownload>>(
      future: tb,
      builder: (context, s) {
        final head = Row(children: [
          const Expanded(child: Text('Downloading now', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold))),
          GestureDetector(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen())),
            child: const Text('Add a link  ›', style: TextStyle(color: C.blue, fontSize: 13)),
          ),
        ]);
        if (s.hasError) {
          return Panel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            head,
            const SizedBox(height: 10),
            const Text("Couldn't reach TorBox. Check your key in Settings.", style: TextStyle(color: C.muted)),
          ]));
        }
        final d = s.data;
        if (d == null) {
          return Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [head, const SizedBox(height: 10), const Text('Loading…', style: TextStyle(color: C.muted))]));
        }
        final active = d.where((x) => !x.finished).take(8).toList();
        final ready = d.where((x) => x.finished).take(6).toList();
        return Column(children: [
          Panel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              head,
              if (active.isEmpty) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Nothing downloading right now.', style: TextStyle(color: C.muted))),
              for (final x in active)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                          child: Text(x.name.isEmpty ? 'Untitled download' : x.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: x.failed ? const Color(0xFF3A1E24) : const Color(0xFF1E2B45), borderRadius: BorderRadius.circular(8)),
                        child: Text(x.failed ? 'Failed' : (x.state.isEmpty ? 'downloading' : x.state.split(' ').first),
                            style: TextStyle(color: x.failed ? C.red : C.blue, fontSize: 11)),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    if (!x.failed)
                      Row(children: [
                        Expanded(child: bar(x.progress, C.blue)),
                        const SizedBox(width: 10),
                        Text('${(x.progress * 100).round()}%  ·  ${sizeLabel(x.size)}', style: const TextStyle(color: C.muted, fontSize: 12)),
                      ]),
                  ]),
                ),
            ]),
          ),
          if (ready.isNotEmpty)
            Panel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Recently downloaded', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                for (final x in ready)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(children: [
                      Container(
                        width: 34,
                        height: 34,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: const Color(0xFF163A2E), borderRadius: BorderRadius.circular(10)),
                        child: const Icon(Icons.check, color: C.accent, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(x.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                          Text(sizeLabel(x.size), style: const TextStyle(color: C.muted, fontSize: 12)),
                        ]),
                      ),
                    ]),
                  ),
              ]),
            ),
        ]);
      },
    );
  }
}

