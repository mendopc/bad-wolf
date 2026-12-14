import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'data.dart';
import 'pages.dart';
import 'player.dart';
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

// ---------- "already on this phone" check marks ----------

int _indexAt = -1;
Set<String> _localIndex = {};

String _bookKey(String title, String author) {
  final t = (Meta.words(title.split(RegExp(r'[:;(]')).first).toList()..sort()).join(' ');
  final a = Meta.words(author).where((w) => w.length > 2).toList();
  return '$t|${a.isEmpty ? '' : a.last}';
}

/// True when this book is saved on the phone: an imported or downloaded ebook (matched by title and author, so
/// the same book from Home, Search or a series row counts too), or an audiobook saved for offline.
bool onDevice(Item i) {
  if (i.audio != null) return Offline.isComplete(i.audio!.id);
  final e = i.ebook!;
  if (e.isLocal) return true;
  if (_indexAt != appChanged.value) {
    _indexAt = appChanged.value;
    _localIndex = {
      for (final x in Store.ebooks().where((x) => x.isLocal)) ...[_bookKey(x.title, x.author), _bookKey(x.title, '')]
    };
  }
  return _localIndex.contains(_bookKey(e.title, e.author)) || (e.author.isEmpty && _localIndex.contains(_bookKey(e.title, '')));
}

/// A cover with a small green check in the corner when the book is already on the phone.
Widget coverWithCheck(Item i, {double width = 110, double height = 160, double radius = 12}) {
  final cover = Cover(i.cover, width: width, height: height, radius: radius, audio: i.audio != null);
  if (!onDevice(i)) return cover;
  final size = width < 80 ? 18.0 : 24.0;
  return Stack(children: [
    cover,
    Positioned(
      top: 4,
      right: 4,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: C.accent, shape: BoxShape.circle, border: Border.all(color: Colors.black, width: 1.5)),
        child: Icon(Icons.check, size: size * 0.65, color: Colors.black),
      ),
    ),
  ]);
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
        coverWithCheck(i),
        const SizedBox(height: 6),
        Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
        Text(tag, maxLines: 1, style: TextStyle(color: note != null ? C.accent : C.muted, fontSize: 11)),
      ]),
    ),
  );
}

// Grey cover-shaped boxes, the same size as a loaded row.
Widget placeholderRow() => SizedBox(
      height: 222,
      child: ListView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [
          for (var k = 0; k < 6; k++)
            Container(
              width: 122,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Cover(''),
                const SizedBox(height: 8),
                Container(height: 10, width: 90, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(4))),
              ]),
            ),
        ],
      ),
    );

Widget coverRow(BuildContext context, List<Item> items, {String Function(Item)? note}) => SizedBox(
      height: 222,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [for (final i in items) coverCard(context, i, note: note?.call(i))],
      ),
    );

/// Whether an item is an audiobook (addon items say which in their own listing).
bool isAudiobook(Item i) => i.audio != null || Addons.typeOf(i.ebook!) == 'audiobook';

/// A small "Audiobook" / "Ebook" tag, so it's obvious at a glance which one a result is.
Widget kindTag(bool audio) => Container(
      margin: const EdgeInsets.only(bottom: 3),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: audio ? const Color(0xFF3B2A5C) : const Color(0xFF1E3A5F),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(audio ? Icons.headphones : Icons.menu_book, size: 12, color: Colors.white),
        const SizedBox(width: 4),
        Text(audio ? 'Audiobook' : 'Ebook', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
      ]),
    );

Widget listEntry(BuildContext context, Item i, String subtitle, {bool showKind = false}) => InkWell(
      onTap: () => openItem(context, i),
      onLongPress: () => bookMenu(context, i),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          coverWithCheck(i, width: 56, height: 80, radius: 8),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (showKind) kindTag(isAudiobook(i)),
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
        refreshApp(); // the Reading tile must not keep counting it
        return openReader(context, e);
      }));
    }
    if (pct > 0) {
      opts.add(('Clear progress', Icons.clear_all, () {
        Store.setProgress(e.id, 0);
        Stats.unfinish('e${e.id}');
        refreshApp();
      }));
    }
    if (Stats.isFinished('e${e.id}')) {
      opts.add(('Mark as unread', Icons.remove_done, () {
        Stats.unfinish('e${e.id}');
        Store.setProgress(e.id, 0);
        refreshApp();
      }));
    } else {
      opts.add(('Mark as finished', Icons.check_circle_outline, () {
        Store.setProgress(e.id, 1);
        Stats.finish('e${e.id}');
        refreshApp();
      }));
    }
    opts.add(('Book details', Icons.info_outline, () => openItem(context, i)));
    if (Store.ebooks().any((x) => x.id == e.id)) {
      opts.add(('Change cover', Icons.image_outlined, () => changeCover(context, e)));
      opts.add(('Set series', Icons.format_list_numbered, () => seriesDialog(context, e)));
      opts.add(('Fix name and cover', Icons.auto_fix_high, () => offerCleanup(context, e, quiet: false)));
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, e.title, e.author, (t, a) {
            final renamed = e.copyWith(title: t, author: a);
            Store.updateEbook(renamed);
            matchAfterRename(context, renamed);
          })));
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
    final inLibrary = Store.library().any((x) => x.id == b.id);
    // Listening first, then the book's status, then its details, then what you can change, then removing it.
    opts.add((pr != null ? 'Resume' : 'Play', Icons.play_arrow, () => openItem(context, i)));
    if (pr != null) {
      opts.add(('Start from the beginning', Icons.restart_alt, () {
        Store.clearAudioProgress(b.id);
        refreshApp();
      }));
    }
    if (Stats.isFinished('a${b.id}')) {
      opts.add(('Mark as unlistened', Icons.remove_done, () {
        Stats.unfinish('a${b.id}');
        Store.clearAudioProgress(b.id);
        refreshApp();
      }));
    } else {
      opts.add(('Mark as finished', Icons.check_circle_outline, () {
        Stats.finish('a${b.id}');
        refreshApp();
      }));
    }
    opts.add(('Book details', Icons.info_outline, () => openItem(context, i)));
    if (inLibrary) {
      opts.add(('Change cover', Icons.image_outlined, () => changeAudioCover(context, b)));
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, b.title, b.author, (t, a) => Store.addBook(Book(b.id, t, a)))));
      opts.add(('Remove from Library', Icons.delete_outline, () async {
        final saved = Offline.files(b.id).any((f) => f.isNotEmpty);
        if (!saved) {
          if (await confirm(context, 'Remove “${b.title}”?', 'Your place in it will be forgotten.')) {
            Store.removeBook(b.id);
            refreshApp();
          }
          return;
        }
        // 0 = cancel, 1 = Library only (the saved audio stays on the phone), 2 = also delete the saved audio.
        final pick = await showDialog<int>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Remove “${b.title}”?'),
            content: const Text('Your place in it will be forgotten. This book is also saved on this phone for offline listening.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(ctx, 1), child: const Text('Keep the audio')),
              TextButton(onPressed: () => Navigator.pop(ctx, 2), child: const Text('Delete the audio too')),
            ],
          ),
        );
        if (pick == null || pick == 0) return;
        if (pick == 2) await Offline.remove(b.id);
        Store.removeBook(b.id);
        refreshApp();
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

/// Lets the user name a book's series and its number by hand, for books the online sources don't know.
/// Leave the series empty to forget it.
Future<void> seriesDialog(BuildContext context, Ebook e) async {
  final own = Store.ownSeries(e.id);
  final known = own?.$1 ?? Store.seriesOf(e.title, e.author) ?? '';
  final name = TextEditingController(text: known);
  final numField = TextEditingController(text: own?.$2?.toString() ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Set series'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Series (empty to clear)')),
        TextField(controller: numField, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Book number (1, 2, 3...)')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true) {
    Store.setOwnSeries(e.id, name.text, int.tryParse(numField.text.trim()));
    refreshApp();
  }
}

/// True when a name already looks like a real title and author, not a file name:
/// no underscores, file extensions, [tags], (retail)/(epub) notes, "Author - Title" dashes or site names.
bool looksClean(String title, String author) {
  if (author.trim().isEmpty || title.trim().isEmpty) return false;
  final t = title.trim();
  if (t.contains('_') || t.contains('[') || t.contains(']')) return false;
  if (RegExp(r'\.(epub|pdf|mobi|azw3?|cbz|cbr|txt|fb2)$', caseSensitive: false).hasMatch(t)) return false;
  if (RegExp(r'\((retail|epub|pdf|mobi|azw3?|kindle|ebook|z-?lib[^)]*|anna[^)]*)\)', caseSensitive: false).hasMatch(t)) return false;
  if (t.contains(' - ') || RegExp(r'\w\.\w+\.\w').hasMatch(t)) return false; // "Author - Title", "Dots.For.Spaces"
  return true;
}

/// Two author names share a surname-sized word ("J.K. Rowling" and "Rowling, J. K." do; Hugh Howey and Tami Hoag don't).
bool sameAuthor(String a, String b) {
  final x = Meta.words(a).where((w) => w.length > 2).toSet();
  final y = Meta.words(b).where((w) => w.length > 2).toSet();
  return x.isEmpty || y.isEmpty || x.any(y.contains);
}

/// After you rename a book yourself: find that book on Open Library and use its exact title, author and cover.
/// Your name is the guide, so no question is asked; it only changes when the match is clearly that book.
Future<void> matchAfterRename(BuildContext context, Ebook e) async {
  toast(context, 'Looking up ${e.title}…');
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (!context.mounted) return;
  final ok = m != null &&
      (e.author.trim().isEmpty || sameAuthor(e.author, m.author)) &&
      Meta.similar(m.title.split(RegExp(r'[:;(]')).first, e.title);
  if (!ok) {
    toast(context, 'Saved your name. No matching book found to tidy it up.');
    return;
  }
  final found = m!;
  final u = e.copyWith(
    title: found.title,
    author: found.author.isNotEmpty ? found.author : e.author,
    cover: found.cover.isNotEmpty ? found.cover : e.cover,
  );
  Store.updateEbook(u);
  refreshApp();
  toast(context, 'Matched: ${u.title}${u.author.isNotEmpty ? ' by ${u.author}' : ''}');
}

// Looks the book up in Open Library and asks before using the cleaner name.
// quiet (after a download or import): only for names that look like file names, never for one that's already clean.
Future<Ebook> offerCleanup(BuildContext context, Ebook e, {bool quiet = true}) async {
  // A PDF or comic cover is just its first page, which is often a blank page or a spine scan: use the real cover when Open Library has one.
  final weakCover = e.cover.isEmpty || e.url.startsWith('pdf:') || e.url.startsWith('cbz:');
  final clean = quiet && looksClean(e.title, e.author);
  if (clean && !weakCover) return e;
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (!context.mounted) return e;
  // A different author means a different book ("Dust" by Hugh Howey isn't "Dust to Dust" by Tami Hoag).
  if (m != null && e.author.trim().isNotEmpty && !sameAuthor(e.author, m.author)) m = null;
  // Clean name, weak cover: take Open Library's cover if it's the same book, but never rename.
  if (clean) {
    final mm = m;
    if (mm != null && mm.cover.isNotEmpty && Meta.similar(mm.title, e.title) && Meta.similar(e.title, mm.title)) {
      final u = e.copyWith(cover: mm.cover);
      Store.updateEbook(u);
      refreshApp();
      return u;
    }
    return e;
  }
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
  if (yes != true) {
    // Kept their own name: still take the real cover for a PDF or comic when it's clearly the same book.
    if (weakCover && found.cover.isNotEmpty && Meta.similar(found.title, e.title) && Meta.similar(e.title, found.title)) {
      final u = e.copyWith(cover: found.cover);
      Store.updateEbook(u);
      refreshApp();
      return u;
    }
    return e;
  }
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

// Rows remembered on the phone: Home shows the last books it loaded right away, then refreshes quietly.
class RowStore {
  static List<Item>? get(String key) {
    final s = Store.p.getString('row_$key');
    if (s == null) return null;
    try {
      return [
        for (final o in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
          if (o['a'] == true) Item.a(Book.fromJson((o['v'] as Map).cast<String, dynamic>())) else Item.e(Ebook.fromJson((o['v'] as Map).cast<String, dynamic>()))
      ];
    } catch (_) {
      return null;
    }
  }

  static void put(String key, List<Item> items) => Store.p.setString(
      'row_$key',
      jsonEncode([
        for (final i in items.take(30)) i.audio != null ? {'a': true, 'v': i.audio!.toJson()} : {'a': false, 'v': i.ebook!.toJson()}
      ]));
}

// Rows that failed or came back empty this session. They're left in place (so nothing jumps while you scroll)
// and only dropped the next time Home is opened or pulled to refresh.
final Set<String> deadRows = {};

List<RowSpec> homeRows() {
  final rows = <RowSpec>[const RowSpec('Continue reading', 'c:'), const RowSpec('Recently added', 'r:')];
  if (Store.apiKey.isNotEmpty) rows.add(const RowSpec('TorBox downloads', 'd:'));
  // Seeds are real authors only: books from TorBox carry the placeholder "In your TorBox" until their real author is found.
  final authors = recentItems()
      .map((i) => i.author.trim())
      .where((a) => a.isNotEmpty && a != 'In your TorBox' && a.toLowerCase() != 'unknown')
      .toSet()
      .take(2);
  for (final a in authors) {
    rows.add(RowSpec('Because you read $a', 'e:author:', () async => (await appleFirst(() => AppleBooks.byAuthor(a), () => OL.byAuthor(a))).where(englishEdition).map(Item.e).toList()));
  }
  // Rows from addons you installed, in the order they are listed in Settings, Addons.
  for (final a in Addons.enabled()) {
    for (final c in a.catalogs) {
      rows.add(RowSpec(c.name, 'x:${a.id}:${c.type}:${c.id}', () async => (await Addons.catalog(a, c)).map((x) => Item.e(x.$2)).toList()));
    }
  }
  // Charts and genres come from Apple Books (fast, reliable); Open Library is only a backup.
  rows.add(RowSpec('Trending today', 'o:trending', () async => (await appleFirst(() => AppleBooks.chart(), () => OL.trending('daily'))).where(englishEdition).map(Item.e).toList()));
  rows.add(RowSpec('Top free books', 'o:monthly', () async => (await appleFirst(() => AppleBooks.chart(free: true), () => OL.trending('monthly'))).where(englishEdition).map(Item.e).toList()));
  const genres = [
    ('Fantasy', 10044, 'fantasy'),
    ('Science fiction', 10063, 'science_fiction'),
    ('Mysteries & thrillers', 9032, 'mystery_and_detective_stories'),
    ('Romance', 9003, 'romance'),
    ('Horror', 10048, 'horror'),
    ('Fiction & literature', 9031, 'fiction'),
    ('Kids & teens', 9010, 'young_adult_fiction'),
    ('Biography', 9008, 'biography'),
    ('Self-improvement', 10119, 'self-help'),
    ('Classics', 10042, 'classic_literature'),
    ('History', 9015, 'history'),
  ];
  for (final g in genres) {
    rows.add(RowSpec(g.$1, 'o:subject:${g.$3}', () async => (await appleFirst(() => AppleBooks.chart(genre: g.$2), () => OL.subject(g.$3))).where(englishEdition).map(Item.e).toList()));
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
  Set<String> hide = {};

  @override
  void initState() {
    super.initState();
    hide = {...deadRows};
    if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
  }

  Future<void> _reload() async {
    rowCache.clear();
    deadRows.clear();
    setState(() {
      hide = {};
      if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final hidden = Store.hiddenRows();
    final children = <Widget>[_header(), _tiles()];
    for (final r in homeRows()) {
      if (hidden.contains(r.key) || hide.contains(r.title)) continue;
      if (r.key == 'c:') {
        final items = recentItems().where((i) => i.ebook == null || Store.progress(i.ebook!.id) < 0.99).take(15).toList();
        if (items.isNotEmpty) children.addAll([sectionTitle(r.title), coverRow(context, items, note: readLabel)]);
      } else if (r.key == 'r:') {
        final list = Store.ebooks()..sort((a, b) => Store.added(b.id).compareTo(Store.added(a.id)));
        if (list.isNotEmpty) children.addAll([sectionTitle(r.title), coverRow(context, list.take(15).map(Item.e).toList())]);
      } else if (r.key == 'd:') {
        children.add(_torboxCards());
      } else {
        children.add(KeyedSubtree(key: ValueKey('row:${r.title}'), child: _asyncRow(r)));
      }
    }
    // A big cache keeps rows that were built around, so scrolling back up doesn't rebuild and re-measure them.
    return RefreshIndicator(
        onRefresh: _reload, child: ListView(padding: const EdgeInsets.only(bottom: 24), cacheExtent: 4000, children: children));
  }

  Widget _asyncRow(RowSpec r) {
    final memo = '${r.key}|${r.title}'; // both author rows share a key, so include the title
    final cached = RowStore.get(memo);
    final f = rowCache.putIfAbsent(r.title, () => r.load!().timeout(const Duration(seconds: 12)).then((l) {
          if (l.isNotEmpty) RowStore.put(memo, l);
          return l;
        }));
    return FutureBuilder<List<Item>>(
      future: f,
      builder: (context, s) {
        final fresh = s.data;
        final items = (fresh != null && fresh.isNotEmpty) ? fresh : cached;
        if (items != null && items.isNotEmpty) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [sectionTitle(r.title), coverRow(context, items)]);
        }
        final done = s.connectionState == ConnectionState.done;
        if (done) deadRows.add(r.title);
        // Same height as a full row whether loading or not, so the page never shifts under you.
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          sectionTitle(r.title),
          done
              ? SizedBox(
                  height: 222,
                  child: Center(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        rowCache.remove(r.title);
                        deadRows.remove(r.title);
                      }),
                      child: const Text("Couldn't load this row right now. Tap to try again.", style: TextStyle(color: C.muted)),
                    ),
                  ),
                )
              : placeholderRow(),
        ]);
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

  void _list(ListKind k) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BookListPage(k)));

  Widget _tile(String label, String big, String small, Color color, {VoidCallback? open}) => GestureDetector(
        onTap: open,
        child: Container(
          width: 150,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold))),
              if (open != null) Icon(Icons.chevron_right, color: color, size: 16),
            ]),
            const SizedBox(height: 6),
            Text(big, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
            Text(small, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
          ]),
        ),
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
        _tile('On this device', '${ebooks.where((e) => e.isLocal).length}', 'ebooks', C.accent, open: () => _list(ListKind.device)),
        _tile('Reading', '$reading', 'in progress', C.blue, open: () => _list(ListKind.reading)),
        _tile('Time reading', fmtDuration(Stats.readMs + Stats.listenMs), Stats.streak > 0 ? '${Stats.streak}-day streak' : 'read today to start a streak', C.pink,
            open: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StatsScreen()))),
        _tile('Books finished', '$finished', finished == 1 ? 'book read' : 'books read', const Color(0xFF2DD4BF), open: () => _list(ListKind.finished)),
        _tile('Audiobooks', '${audio.length}', '${audio.where((b) => Store.audioProgress(b.id) != null).length} started', C.amber, open: () => _list(ListKind.audio)),
        _tile('Bookmarks', '$marks', 'saved pages', C.purple, open: () => _list(ListKind.bookmarks)),
        if (tb != null)
          FutureBuilder<List<TbDownload>>(
            future: tb,
            builder: (_, s) {
              if (s.hasError) return _tile('TorBox', '–', "couldn't reach TorBox", C.pink);
              final d = s.data;
              if (d == null) return _tile('TorBox', '…', 'checking', C.pink);
              final ready = d.where((x) => x.finished).length;
              final going = d.where((x) => !x.finished && !x.failed).length;
              return _tile('TorBox', '${d.length}', '$ready ready · $going downloading', C.pink, open: () => _list(ListKind.torbox));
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



// ---------- pick a different cover ----------

/// Finds cover choices and lets the person pick one; null if none found or nothing picked.
Future<String?> _pickCover(BuildContext context, String title, String author, {bool audio = false}) async {
  toast(context, 'Finding covers…');
  final options = await Covers.options(title, author, audio: audio);
  if (!context.mounted) return null;
  if (options.isEmpty) {
    toast(context, 'No other covers found for this book');
    return null;
  }
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.panel,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Pick a cover', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: GridView.count(
              crossAxisCount: 3,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 110 / 160,
              children: [
                for (final u in options) GestureDetector(onTap: () => Navigator.pop(ctx, u), child: Cover(u)),
              ],
            ),
          ),
        ]),
      ),
    ),
  );
}

Future<void> changeCover(BuildContext context, Ebook e) async {
  final pick = await _pickCover(context, e.title, e.author);
  if (pick == null) return;
  final cur = Store.ebooks().where((x) => x.id == e.id).firstOrNull ?? e;
  Store.updateEbook(cur.copyWith(cover: pick));
  refreshApp();
  if (context.mounted) toast(context, 'Cover changed');
}

Future<void> changeAudioCover(BuildContext context, Book b) async {
  final pick = await _pickCover(context, b.title, b.author, audio: true);
  if (pick == null) return;
  Store.p.setString('acover_${b.id}', pick);
  refreshApp();
  if (context.mounted) toast(context, 'Cover changed');
}

// ---------- pages behind the Home tiles ----------

enum ListKind { device, reading, finished, audio, bookmarks, torbox }

class BookListPage extends StatelessWidget {
  final ListKind kind;
  const BookListPage(this.kind, {super.key});

  String get title => switch (kind) {
        ListKind.device => 'On this device',
        ListKind.reading => 'Reading',
        ListKind.finished => 'Books finished',
        ListKind.audio => 'Audiobooks',
        ListKind.bookmarks => 'Bookmarks',
        ListKind.torbox => 'TorBox',
      };

  String get empty => switch (kind) {
        ListKind.device => 'No ebooks on this phone yet.',
        ListKind.reading => "You're not partway through anything right now.",
        ListKind.finished => 'Nothing finished yet. Long-press a book and pick Mark as finished.',
        ListKind.audio => 'No audiobooks yet.',
        ListKind.bookmarks => 'No bookmarks yet. In a book, tap Bookmark at the top to save a page.',
        ListKind.torbox => 'Nothing from Bad Wolf in your TorBox yet.',
      };

  Future<List<(Item, String)>> _load() async {
    final ebooks = Store.ebooks();
    String pct(Ebook e) => '${(Store.progress(e.id) * 100).round()}% read';
    switch (kind) {
      case ListKind.device:
        return [for (final e in ebooks.where((e) => e.isLocal)) (Item.e(e), e.author.isEmpty ? pct(e) : '${e.author}  ·  ${pct(e)}')];
      case ListKind.reading:
        final l = ebooks.where((e) => Store.progress(e.id) > 0 && Store.progress(e.id) < 0.99).toList()
          ..sort((a, b) => Store.lastRead(b.id).compareTo(Store.lastRead(a.id)));
        return [for (final e in l) (Item.e(e), pct(e))];
      case ListKind.finished:
        final out = <(Item, String)>[];
        final lib = Store.library();
        for (final k in Stats.finishedKeys()) {
          if (k.startsWith('e')) {
            final e = ebooks.where((x) => '${x.id}' == k.substring(1)).firstOrNull;
            if (e != null) out.add((Item.e(e), e.author.isEmpty ? 'Ebook' : e.author));
          } else if (k.startsWith('a')) {
            final b = lib.where((x) => x.id == k.substring(1)).firstOrNull;
            if (b != null) out.add((Item.a(b), b.author.isEmpty ? 'Audiobook' : '${b.author}  ·  Audiobook'));
          }
        }
        return out;
      case ListKind.audio:
        return [
          for (final b in Store.library())
            (Item.a(b), Store.audioProgress(b.id) == null ? 'Not started' : 'Chapter ${Store.audioProgress(b.id)!.chapter + 1}  ·  ${fmtMs(Store.audioProgress(b.id)!.positionMs)}')
        ];
      case ListKind.bookmarks:
        return [
          for (final e in ebooks)
            if (Store.bookmarks(e.id).isNotEmpty)
              (Item.e(e), '${Store.bookmarks(e.id).length} bookmark${Store.bookmarks(e.id).length == 1 ? '' : 's'}  ·  tap to see them')
        ];
      case ListKind.torbox:
        return [for (final i in await torboxItems()) (i, i.audio != null ? 'Audiobook in your TorBox' : 'Ebook in your TorBox')];
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ValueListenableBuilder<int>(
          valueListenable: appChanged,
          builder: (context, _, __) => FutureBuilder<List<(Item, String)>>(
            future: _load(),
            builder: (context, s) {
              if (s.hasError) return Center(child: Text("Couldn't load this list: ${s.error}", style: const TextStyle(color: C.muted)));
              final l = s.data;
              if (l == null) return const Center(child: CircularProgressIndicator());
              if (l.isEmpty) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(empty, textAlign: TextAlign.center, style: const TextStyle(color: C.muted))));
              return ListView(children: [
                for (final (i, sub) in l)
                  kind == ListKind.bookmarks && i.ebook != null
                      ? InkWell(
                          onTap: () => openReader(context, i.ebook!, showBookmarks: true),
                          onLongPress: () => bookMenu(context, i),
                          child: IgnorePointer(child: listEntry(context, i, sub)),
                        )
                      : listEntry(context, i, sub),
              ]);
            },
          ),
        ),
      );
}
