import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

import 'catalog.dart';
import 'data.dart';
import 'importer.dart';
import 'reader.dart';
import 'screens.dart';
import 'ui.dart';

// Series packs: one download that holds several books. Each book is split out, named, given its cover, put in its
// series, and remembered as added, so the pack shows which ones you already have.

/// One distinct book found in a pack (its best file format when it comes in several).
class PackBook {
  final TbFile file;
  final String guess; // a readable name made from the file name
  final bool have; // already on this phone
  const PackBook(this.file, this.guess, this.have);
}

const _noise = {
  'epub', 'pdf', 'mobi', 'azw', 'azw3', 'prc', 'cbz', 'txt', 'html', 'htm', 'retail', 'ebook', 'ebooks', 'kindle', 'repack', 'proper',
  'ocr', 'scan', 'web', 'fixed', 'convert', 'converted', 'calibre', 'zlib', 'anna', 'archive',
};

int _rank(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.epub')) return 0;
  if (n.endsWith('.pdf')) return 1;
  if (RegExp(r'\.(azw3|mobi|azw|prc)$').hasMatch(n)) return 2;
  if (n.endsWith('.cbz')) return 3;
  return 4;
}

String _fileBase(String path) => path.split('/').last.replaceAll(RegExp(r'\.[A-Za-z0-9]{2,5}$'), '');

final _verRe = RegExp(r'\bv(\d+(?:\.\d+)*)\b', caseSensitive: false);

String _key(String path) =>
    (Meta.words(Meta.clean(_fileBase(path).replaceAll(_verRe, ' '))).where((w) => !_noise.contains(w)).toList()..sort()).join(' ');

/// A version number in a file name ("(v5.0)") as a comparable number; 0 when it has none.
double _version(String path) {
  final m = _verRe.firstMatch(_fileBase(path));
  if (m == null) return 0;
  final parts = m.group(1)!.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  return parts[0] * 1000.0 + (parts.length > 1 ? parts[1] : 0);
}

int _natural(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList(), y = re.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final nx = int.tryParse(x[i]), ny = int.tryParse(y[i]);
    final c = nx != null && ny != null ? nx.compareTo(ny) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// Is a book with this file name already on the phone?
bool _have(String guess) {
  final g = Meta.words(guess);
  for (final e in Store.ebooks()) {
    final t = Meta.words(e.title.split(RegExp(r'[:;(]')).first);
    if (t.isNotEmpty && g.containsAll(t)) return true;
  }
  return false;
}

/// The distinct books in a download's files. One entry per book, even when it comes as EPUB, MOBI and PDF.
/// Fewer than two entries means it isn't a pack.
List<PackBook> splitPack(List<TbFile> books) {
  final real = books.where((f) => !RegExp(r'\.(txt|html?)$', caseSensitive: false).hasMatch(f.name)).toList();
  final use = real.isNotEmpty ? real : books;
  final byKey = <String, TbFile>{};
  for (final f in use) {
    var k = _key(f.name);
    if (k.isEmpty) k = f.name.toLowerCase(); // a name like "01.epub" still counts as a book of its own
    final old = byKey[k];
    if (old == null) {
      byKey[k] = f;
    } else if (_rank(f.name) == _rank(old.name) && (_version(f.name) > 0 || _version(old.name) > 0)) {
      if (_version(f.name) > _version(old.name)) byKey[k] = f; // two versions of one book: keep the newer
    } else if (_rank(f.name) == _rank(old.name)) {
      byKey['$k#${f.fileId}'] = f; // two files of the same kind with the same name are two books, not two formats
    } else if (_rank(f.name) < _rank(old.name)) {
      byKey[k] = f;
    }
  }
  final files = byKey.values.toList()..sort((a, b) => _natural(a.name, b.name));
  return [
    for (final f in files)
      PackBook(f, Meta.clean(_fileBase(f.name)), _have(Meta.clean(_fileBase(f.name)))),
  ];
}

/// "This download is a pack": choose which books to add. Books already on the phone start unticked.
Future<List<TbFile>?> pickPackBooks(BuildContext context, List<PackBook> items, String packName, {bool audio = false}) {
  final on = <int>{for (var i = 0; i < items.length; i++) if (!items[i].have) i};
  return showModalBottomSheet<List<TbFile>>(
    context: context,
    backgroundColor: C.panel,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('This is a pack of ${items.length} books',
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(audio ? 'Each one is added as its own audiobook, with its own chapters.' : 'Each one is added as its own book, with its own cover, and put in its series.', style: const TextStyle(color: C.muted)),
              ),
            ),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (var i = 0; i < items.length; i++)
                  CheckboxListTile(
                    value: on.contains(i),
                    activeColor: C.accent,
                    onChanged: (v) => set(() => v == true ? on.add(i) : on.remove(i)),
                    title: Text(items[i].guess, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white)),
                    subtitle: items[i].have ? const Text('Already on this phone', style: TextStyle(color: C.accent)) : null,
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: PillButton(on.isEmpty ? 'Nothing selected' : 'Add ${on.length} ${on.length == 1 ? 'book' : 'books'}', primary: true, onTap: () {
                  if (on.isEmpty) return;
                  final order = on.toList()..sort();
                  Navigator.pop(ctx, [for (final i in order) items[i].file]);
                }),
              ),
            ),
          ]),
        ),
      ),
    ),
  );
}

/// Gives every book of a series one consistent cover style: the most-rated English edition of each book from Apple.
/// A book with no match keeps the cover it has. The covers it had are kept so they can be put back.
Future<void> matchSeriesCovers(BuildContext context, String series, List<Ebook> ebooks, List<Book> audio) async {
  toast(context, 'Matching covers…');
  final skipped = <String>[];
  var done = 0;
  for (final e in ebooks) {
    final c = await editionCover(e.title, e.author);
    if (c.isEmpty) {
      skipped.add(e.title);
      continue;
    }
    final k = 'origcover_e${e.id}';
    if (!Store.p.containsKey(k)) Store.p.setString(k, e.cover);
    final cur = Store.ebooks().where((x) => x.id == e.id).firstOrNull ?? e;
    Store.updateEbook(cur.copyWith(cover: c));
    done++;
  }
  for (final b in audio) {
    final c = await editionCover(stripAsin(b.title), b.author);
    if (c.isEmpty) {
      skipped.add(b.title);
      continue;
    }
    final k = 'origcover_a${b.id}';
    if (!Store.p.containsKey(k)) Store.p.setString(k, Store.p.getString('acover_${b.id}') ?? '');
    Store.p.setString('acover_${b.id}', c);
    done++;
  }
  refreshApp();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('$series covers'),
      content: Text(done == 0
          ? "Couldn't find matching covers. Every book kept its own."
          : 'Matched $done ${done == 1 ? 'cover' : 'covers'}.${skipped.isEmpty ? '' : '\n\nKept the current cover for: ${skipped.join(', ')}.'}'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
}

/// Puts back the covers a series had before "Match covers".
bool hasOriginalCovers(List<Ebook> ebooks, List<Book> audio) =>
    ebooks.any((e) => Store.p.containsKey('origcover_e${e.id}')) || audio.any((b) => Store.p.containsKey('origcover_a${b.id}'));

void resetSeriesCovers(List<Ebook> ebooks, List<Book> audio) {
  for (final e in ebooks) {
    final k = 'origcover_e${e.id}';
    final o = Store.p.getString(k);
    if (o == null) continue;
    final cur = Store.ebooks().where((x) => x.id == e.id).firstOrNull ?? e;
    Store.updateEbook(cur.copyWith(cover: o));
    Store.p.remove(k);
  }
  for (final b in audio) {
    final k = 'origcover_a${b.id}';
    final o = Store.p.getString(k);
    if (o == null) continue;
    if (o.isEmpty) {
      Store.p.remove('acover_${b.id}');
    } else {
      Store.p.setString('acover_${b.id}', o);
    }
    Store.p.remove(k);
  }
  refreshApp();
}

/// One cover per book from Apple's most-rated English edition of it (same author, same title, not a study guide),
/// so every book of a pack gets the same style. '' if nothing fits.
Future<String> editionCover(String title, String author) async {
  final t = Meta.clean(title).split(RegExp(r'[:;(\[]')).first.trim();
  if (t.isEmpty) return '';
  try {
    final hits = await AppleBooks.search('$t $author'.trim()).timeout(const Duration(seconds: 10));
    final want = Meta.words(t);
    for (final h in hits) {
      if (Covers.notTheBook.hasMatch(h.title) && !Covers.notTheBook.hasMatch(title)) continue;
      if (!englishEdition(h)) continue;
      if (author.trim().isNotEmpty && !sameAuthor(author, h.author)) continue;
      final hw = Meta.words(editionless(h.title).split(RegExp(r'[:;(\[]')).first);
      if (hw.length != want.length || !hw.containsAll(want)) continue;
      if (h.cover.isNotEmpty) return h.cover;
    }
  } catch (_) {}
  return '';
}

/// The book an audiobook was downloaded as, when its copy was picked for one exact book.
class Pick {
  final String title, author, cover, series;
  final int? number;
  const Pick(this.title, this.author, this.cover, {this.series = '', this.number});

  /// Remembers which book a TorBox download was picked as, for when it's ready. A copy that wasn't exactly one book
  /// ([p] is null) clears what an earlier pick left.
  static void note(Pick? p, String kind, int download) {
    final k = 'pick_$kind:$download';
    if (p == null) {
      Store.p.remove(k);
      return;
    }
    Store.p.setString(k, jsonEncode([p.title, p.author, p.cover, p.series, p.number]));
    p.remember(kind, download);
  }

  static Pick? of(String kind, int download) {
    try {
      final l = jsonDecode(Store.p.getString('pick_$kind:$download') ?? 'null') as List?;
      return l == null ? null : Pick(l[0] as String, l[1] as String, l[2] as String, series: l[3] as String, number: l[4] as int?);
    } catch (_) {
      return null;
    }
  }

  /// The ebook that came out of the download, as the book it was picked for: its name, author, series and number.
  Ebook use(Ebook e) {
    if (series.isNotEmpty) Store.setOwnSeries(e.id, series, number ?? Store.ownSeries(e.id)?.$2);
    return e.copyWith(title: title, author: author.isNotEmpty ? author : e.author, cover: e.cover.isEmpty ? cover : e.cover);
  }

  /// Names the download straight away, so it never shows up under its file name.
  void remember(String kind, int download) {
    final id = 'tbx:$kind:$download';
    if (title.trim().isEmpty || author.trim().isEmpty || Store.namedByHand(id)) return;
    Store.nameBook(id, title, author);
    if (cover.isNotEmpty) Store.p.setString('acover_$id', cover);
    fileAudioSeries(Book(id, title, author), series: series, number: number);
  }
}

const _small = {'the', 'and', 'of', 'a', 'an', 'by', 'in', 'to', 'for', 'or', 'book', 'novel', 'part', 'volume', 'vol', 'series', 'edition'};

/// True when a file's own title plainly names another book: most of the picked title is missing from it, and it has
/// words that belong to neither the title, the series nor the author. A file that doesn't say is never held against it.
bool wrongBook(String title, String author, Pick pick) {
  Set<String> w(String s) => Meta.words(s).where((x) => x.length > 1 && !_small.contains(x) && int.tryParse(x) == null).toSet();
  if (author.trim().isEmpty || author == 'In your TorBox' || !looksClean(title, author)) return false;
  final got = w(title), want = w(Series.shortTitle(pick.title));
  if (got.isEmpty || want.isEmpty) return false;
  final own = {...want, ...w(pick.title), ...w(pick.series), ...w(pick.author)};
  return want.where(got.contains).length < want.length * 0.5 && got.any((x) => !own.contains(x));
}

String _squareCover(String c) => c.replaceFirst(RegExp(r'/\d+x\d+bb\.'), '/400x400bb.');

/// Files an audiobook under its series, with its place in the order. What isn't given is looked up.
Future<void> fileAudioSeries(Book b, {String series = '', int? number}) async {
  if (series.isNotEmpty) {
    if (number != null) {
      Store.setOwnAudioSeries(b.id, series, number);
      return refreshApp();
    }
    Store.setSeriesOf(b.title, b.author, series);
  }
  try {
    final base = Series.shortTitle(editionless(b.title));
    final info = await Series.of(base, b.author, background: true).timeout(const Duration(seconds: 60));
    // '' is remembered too: the book isn't in a series. Null means nobody answered, so it's asked again later.
    if (series.isEmpty && info == null) await Series.nameOf(base, b.author);
    final name = series.isNotEmpty ? series : (info?.name ?? Store.seriesOf(base, b.author));
    if (name != null) Store.setSeriesOf(b.title, b.author, name);
  } catch (_) {}
  refreshApp();
}

/// True when an audiobook's title still looks like the name of a download.
bool messyAudioName(String t) =>
    stripAsin(t) != t || Meta.clean(t) != t.trim() || !looksClean(t, 'x') || RegExp(r'[(\[][^)\]]*$').hasMatch(t) || RegExp(r'\bby [A-Z]').hasMatch(t);

bool _noAuthor(Book b) => b.author.isEmpty || b.author == 'In your TorBox';

/// An audiobook from TorBox that still lacks its cover, author or proper name. A miss is tried again after a day.
bool needsFill(Book b) {
  if (!b.id.startsWith('tbx:')) return false;
  if (b.cover.isNotEmpty && !_noAuthor(b) && (Store.namedByHand(b.id) || !messyAudioName(b.title))) return false;
  final when = Store.p.getInt('atried2_${b.id}');
  return when == null || DateTime.now().millisecondsSinceEpoch - when >= 24 * 3600 * 1000;
}

/// Finds the book an audiobook's name stands for: Apple's audiobooks first, then Open Library. Throws when neither answers.
Future<BookMatch?> findAudiobook(String name, String author) async {
  if (author == 'In your TorBox') author = '';
  Object? failed;
  for (final q in {for (final (t, _) in audioNames(name)) t.replaceAll(' - ', ' ')}.take(2)) {
    try {
      final has = author.isEmpty || Meta.words(author).every(Meta.words(q).contains);
      final m = matchAudio(name, author, await AppleBooks.audiobooks(has ? q : '$q $author').timeout(const Duration(seconds: 12)));
      if (m != null) return BookMatch(_withPart(m.title, name), m.author, _squareCover(m.cover));
    } catch (x) {
      failed = x;
    }
  }
  final o = await Meta.lookup(name, author: author).timeout(const Duration(seconds: 30));
  final m = o == null ? null : matchAudio(name, author, [Ebook(0, o.title, o.author, o.cover, '')]);
  if (m != null) return BookMatch(_withPart(m.title, name), m.author, m.cover);
  if (failed != null) throw failed;
  return null;
}

/// Half a book keeps saying so: "A Court of Mist and Fury (Part 1)".
String _withPart(String title, String name) {
  final p = partOf(name);
  return p.isEmpty || partOf(title).isNotEmpty ? title : '$title ($p)';
}

/// Gives an audiobook from TorBox (which has no cover or author of its own) the cover, name, author and series of the
/// matching book, only when it clearly matches. A name you typed yourself is never changed.
Future<bool> fillAudiobook(Book book) async {
  final b = Store.named(book);
  if (!needsFill(b)) return false;
  BookMatch? m;
  try {
    m = await findAudiobook(b.title, b.author);
  } catch (_) {
    return false; // a network hiccup is tried again next time
  }
  Store.p.setInt('atried2_${b.id}', DateTime.now().millisecondsSinceEpoch);
  if (m == null) {
    if (stripAsin(b.title) == b.title) return false;
    Store.nameBook(b.id, stripAsin(b.title), b.author);
    return true;
  }
  _useMatch(b, m, name: !Store.namedByHand(b.id) && (_noAuthor(b) || messyAudioName(b.title)), cover: b.cover.isEmpty);
  return true;
}

void _useMatch(Book b, BookMatch m, {bool name = true, bool cover = true}) {
  final n = name ? Book(b.id, m.title, m.author.isNotEmpty ? m.author : b.author) : b;
  if (name) Store.nameBook(n.id, n.title, n.author);
  if (cover && m.cover.isNotEmpty) Store.p.setString('acover_${b.id}', m.cover);
  if (Store.ownAudioSeries(b.id) == null) fileAudioSeries(n);
}

/// "Fix name and cover" on an audiobook: shows what was found and asks before using it.
Future<void> fixAudiobook(BuildContext context, Book b) async {
  toast(context, 'Looking up ${b.title}…');
  BookMatch? m;
  try {
    m = await findAudiobook(b.title, b.author);
  } catch (_) {
    if (context.mounted) toast(context, "Couldn't reach the book catalogs. Try again in a moment.");
    return;
  }
  if (!context.mounted) return;
  if (m == null) return toast(context, 'No clear match. Use Edit name to type the title and author, and it will be looked up again.');
  final found = m;
  if (found.title != b.title || found.author != b.author) {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Is this the book?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          if (found.cover.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 14), child: SizedBox(width: 130, height: 130, child: Cover(found.cover))),
          Text('${found.title}${found.author.isNotEmpty ? '\nby ${found.author}' : ''}', textAlign: TextAlign.center),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep mine')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Use this')),
        ],
      ),
    );
    if (yes != true) return;
  }
  _useMatch(b, found);
  refreshApp();
  if (context.mounted) toast(context, 'Fixed: ${found.title}');
}

/// After you rename an audiobook yourself: find its cover, author and series right away. Your title stays as you typed it.
Future<void> matchAudioAfterRename(BuildContext context, Book b) async {
  Store.p.remove('atried2_${b.id}');
  toast(context, 'Looking up ${b.title}…');
  BookMatch? m;
  try {
    m = await findAudiobook(b.title, b.author);
  } catch (_) {}
  if (!context.mounted) return;
  if (m == null) return toast(context, 'Saved your name. No matching book found for a cover.');
  if (_noAuthor(b)) Store.nameBook(b.id, b.title, m.author, byHand: true);
  _useMatch(Store.named(b), m, name: false);
  refreshApp();
  toast(context, 'Matched: ${m.title}${m.author.isNotEmpty ? ' by ${m.author}' : ''}');
}

/// Adds a book to the shelf without asking anything: uses Open Library's exact title, author and cover only
/// when it's clearly the same book (same author, matching title).
Future<Ebook> tidyEbook(Ebook e) async {
  final weak = e.cover.isEmpty || e.url.startsWith('pdf:') || e.url.startsWith('cbz:');
  final clean = looksClean(e.title, e.author);
  if (clean && !weak) return e;
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (m == null) return e;
  final found = m;
  if (e.author.trim().isNotEmpty && !sameAuthor(e.author, found.author)) return e;
  final short = found.title.split(RegExp(r'[:;(]')).first;
  if (!Meta.similar(short, e.title) || !Meta.similar(e.title, short)) return e;
  final u = e.copyWith(
    title: clean ? e.title : found.title,
    author: e.author.trim().isNotEmpty ? e.author : found.author,
    cover: (weak && found.cover.isNotEmpty) ? found.cover : e.cover,
  );
  Store.updateEbook(u);
  return u;
}

/// "Expanse 02.5 - Gods of Risk" -> (Expanse, 2.5, Gods of Risk). Null when a name isn't built like that. One such name
/// proves little ("Catch 22 - ..."): only [groupNumbered] acts on them, when several books share the same series.
(String, double, String)? numberedName(String raw, {String author = ''}) {
  final s = raw.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  final m = RegExp(r'^(.+?)[\s,]+(?:(?:book|bk|vol|volume|no)\.?\s*)?#?(\d{1,2}(?:\.\d{1,2})?)\s*(?:[-\u2013\u2014]\s+|:\s*)(\S.*)$', caseSensitive: false).firstMatch(s);
  if (m == null) return null;
  // "James S. A. Corey - Expanse 02 - Caliban's War": the series is what stands right before the number.
  final series = m[1]!.split(RegExp(r'\s[-\u2013\u2014]\s')).last.replaceAll(RegExp(r'^[\[(]+|[\s,\-]+$'), '').trim();
  var title = m[3]!.trim();
  final parts = title.split(RegExp(r'\s[-\u2013\u2014]\s'));
  final by = Meta.words(author);
  if (parts.length > 1 && by.isNotEmpty && Meta.words(parts.last).isNotEmpty && by.containsAll(Meta.words(parts.last))) title = parts.sublist(0, parts.length - 1).join(' - ');
  if (!RegExp(r'[A-Za-z]{2}').hasMatch(series) || Meta.words(series).isEmpty || Meta.words(title).isEmpty) return null;
  return (series, double.parse(m[2]!), title);
}

/// Books named after their place in a series ("Expanse 02 - Caliban's War") get their own title, the series and the number,
/// when at least two by the same author share it. Others by that author that call themselves "An Expanse Novella" join them.
/// [files] are the names of the files they came from, for books whose own title doesn't say. Gives back the books as they are now.
List<Ebook> groupNumbered(List<Ebook> books, {Map<int, String> files = const {}, bool Function(Ebook)? skip}) {
  String by(Ebook e) => (Meta.words(mainAuthor(e.author)).toList()..sort()).join(' ');
  final found = <int, (String, double, String?)>{};
  final groups = <String, Set<double>>{}, names = <String, String>{};
  for (final e in books) {
    if (e.author.trim().isEmpty) continue;
    final own = numberedName(e.title, author: e.author), file = own == null ? numberedName(files[e.id] ?? '', author: e.author) : null;
    final h = own ?? file;
    if (h == null) continue;
    found[e.id] = (h.$1, h.$2, own?.$3);
    final k = '${seriesKey(h.$1)}|${by(e)}';
    (groups[k] ??= {}).add(h.$2);
    names.putIfAbsent(k, () => h.$1);
  }
  groups.removeWhere((_, n) => n.length < 2);
  if (groups.isEmpty) return books;
  // The name the library already uses for it ("The Expanse").
  for (final k in groups.keys) {
    final used = Store.ebooks().map((e) => Store.ownSeries(e.id)?.$1 ?? Store.seriesOf(e.title, e.author) ?? '').where((s) => s.isNotEmpty && seriesKey(s) == k.split('|').first).firstOrNull;
    if (used != null) names[k] = used;
  }
  return [
    for (final e in books)
      () {
        if (skip != null && skip(e)) return e;
        final h = found[e.id];
        final k = h == null ? '' : '${seriesKey(h.$1)}|${by(e)}';
        if (h != null && groups.containsKey(k)) {
          Store.setOwnSeries(e.id, Store.ownSeries(e.id)?.$1 ?? names[k]!, null, exact: h.$2);
          if (h.$3 == null) return e;
          final u = e.copyWith(title: h.$3);
          Store.updateEbook(u);
          return u;
        }
        if (Store.ownSeries(e.id) != null) return e;
        final cut = e.title.indexOf(RegExp(r'[:(]'));
        final tail = cut < 0 ? '' : e.title.substring(cut);
        if (!RegExp(r'\b(novella|novelette|short story|story|prequel)\b', caseSensitive: false).hasMatch(tail)) return e;
        for (final g in groups.keys) {
          final p = g.split('|');
          if (p.last == by(e) && Meta.words(tail).containsAll(Meta.words(p.first))) {
            Store.setOwnSeries(e.id, names[g]!, null);
            break;
          }
        }
        return e;
      }(),
  ];
}

/// The same for books that were added before the app understood such names. Each book is looked at once, so a name you
/// give it afterwards stays. True when anything changed.
bool fixNumbered() {
  final done = (Store.p.getStringList('numbered_done') ?? const <String>[]).toSet();
  final tidied = _tidySeries();
  final all = Store.ebooks();
  if (all.every((e) => done.contains('${e.id}'))) return tidied;
  String state() => [for (final e in Store.ebooks()) '${e.title}|${Store.p.getString('ownser_${e.id}')}'].join('\n');
  final before = state();
  groupNumbered(all, skip: (e) => done.contains('${e.id}'));
  Store.p.setStringList('numbered_done', [for (final e in all) '${e.id}']);
  _tidySeries();
  return tidied || state() != before;
}

/// In a series: "Strange Dogs (Expanse)" is "Strange Dogs", and "Corey, James S.A." is written like on the other books.
bool _tidySeries() {
  var changed = false;
  String who(Ebook e) => (Meta.words(e.author).toList()..sort()).join(' ');
  final by = <String, List<Ebook>>{};
  for (final e in Store.ebooks()) {
    final s = Store.ownSeries(e.id)?.$1;
    if (s != null && who(e).isNotEmpty) (by['${seriesKey(s)}|${who(e)}'] ??= []).add(e);
  }
  for (final g in by.entries) {
    final n = <String, int>{};
    for (final e in g.value) {
      if (!e.author.contains(',')) n[e.author] = (n[e.author] ?? 0) + 1;
    }
    final author = n.isEmpty ? null : (n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!))).first;
    for (final e in g.value) {
      final m = RegExp(r'^(.+?)\s*\(([^()]+)\)$').firstMatch(e.title.trim());
      final title = m != null && seriesKey(m[2]!) == g.key.split('|').first ? m[1]! : e.title;
      final a = author != null && e.author.contains(',') ? author : e.author;
      if (title == e.title && a == e.author) continue;
      Store.updateEbook(e.copyWith(title: title, author: a));
      changed = true;
    }
  }
  return changed;
}

/// Two editions of one book, not two books that only start alike ("The Expanse: Drive", "The Expanse: The Churn").
bool sameEdition(Ebook a, Ebook b) {
  if (!sameAuthor(a.author, b.author)) return false;
  final x = editionless(a.title), y = editionless(b.title);
  if (Meta.words(x).isNotEmpty && setEquals(Meta.words(x), Meta.words(y))) {
    // Numbers of one digit aren't words: "Expanse 1" and "Expanse 2" are different books.
    String digits(String s) => RegExp(r'\d+').allMatches(s).map((m) => int.parse(m[0]!)).join(',');
    return digits(x) == digits(y);
  }
  final p = Series.posKey(x);
  if (p.isEmpty || p != Series.posKey(y)) return false;
  bool sub(String s) => RegExp(r'[:;(]').hasMatch(s);
  return !(sub(x) && sub(y));
}

/// Downloads the chosen books from TorBox one by one and adds each as its own book.
const _partBase = 1 << 30;

Future<void> addPack(BuildContext context, String kind, int id, List<TbFile> files,
    {List<Ebook> parts = const [], String hint = '', String hintAuthor = ''}) async {
  final key = Store.apiKey;
  final status = ValueNotifier<String>('Adding 1 of ${files.length}…');
  _showProgress(context, status);
  var added = <Ebook>[];
  final failed = <String>[], had = <String>[];
  final from = <int, String>{};
  for (var i = 0; i < files.length; i++) {
    final f = files[i];
    status.value = 'Adding ${i + 1} of ${files.length}: ${Meta.clean(_fileBase(f.name))}';
    try {
      final isPart = f.fileId >= _partBase;
      var b = isPart ? parts[f.fileId - _partBase] : await fetchBook(key, kind, id, f);
      // The same book twice (another format of it) is only added once.
      final dupe = added.any((x) => Meta.words(x.title).join(' ') == Meta.words(b.title).join(' ') && x.author == b.author && x.url == b.url);
      if (dupe) {
        had.add(b.title);
        continue;
      }
      // Already in the library (another edition of the same book): keep the one that's there.
      final have = Store.ebooks().where((x) => x.id != b.id && sameEdition(x, b)).firstOrNull;
      if (have != null) {
        had.add(have.title);
        if (!isPart) Store.removeEbook(b); // a part shares its folder with the other parts
        continue;
      }
      Store.addEbook(b);
      from[b.id] = _fileBase(f.name);
      if (numberedName(b.title, author: b.author) == null) b = await tidyEbook(b);
      added.add(b);
    } catch (x) {
      final name = Meta.clean(_fileBase(f.name)), why = plainWhy(x);
      Problems.add('Pack', "Couldn't add $name: $x");
      failed.add('$name\n$why');
    }
  }
  if (parts.isEmpty) {
    added = groupNumbered(added, files: from);
    _tidySeries();
    final now = {for (final e in Store.ebooks()) e.id: e};
    added = [for (final e in added) now[e.id] ?? e];
  }
  await _finishPack(context, status, added, failed, hint: hint, hintAuthor: hintAuthor, had: had);
}

/// One book of a pack. A file that won't download or open gets one more try, then the pack's other formats of that book.
Future<Ebook> fetchBook(String key, String kind, int id, TbFile f) async {
  Future<Ebook> get(TbFile x) async => Importer.importBytes(await Net.bytes(TorBox.fileUrl(key, kind, id, x.fileId)), x.name.split('/').last);
  try {
    return await get(f);
  } catch (first) {
    await Future<void>.delayed(const Duration(seconds: 2));
    try {
      return await get(f);
    } catch (_) {}
    final all = await TorBox.files(key).catchError((_) => <TbFile>[]);
    final rest = all.where((x) => x.kind == kind && x.downloadId == id && x.fileId != f.fileId && _rank(x.name) < 4 && _key(x.name) == _key(f.name)).toList()..sort((a, b) => _rank(a.name).compareTo(_rank(b.name)));
    for (final x in rest) {
      try {
        final b = await get(x);
        Problems.add('Pack', "${f.name} wouldn't open ($first), so ${x.name} was used");
        return b;
      } catch (_) {}
    }
    rethrow;
  }
}

/// What went wrong with a file, in a few plain words.
String plainWhy(Object x) {
  final s = '$x'.replaceFirst('Exception: ', '');
  if (x is TimeoutException) return 'The download took too long';
  if (x is TorBoxFailed) return s;
  if (RegExp(r'^HTTP \d+').hasMatch(s)) return 'TorBox answered with an error ($s)';
  if (RegExp(r'SocketException|ClientException|HandshakeException|Connection').hasMatch('${x.runtimeType} $s')) return 'The connection dropped';
  final short = s.split('\n').first;
  return "The file won't open: ${short.length > 90 ? '${short.substring(0, 90)}\u2026' : short}";
}

/// Series, covers and the summary sheet for books just added from a pack.
Future<void> _finishPack(BuildContext context, ValueNotifier<String> status, List<Ebook> added, List<String> failed,
    {String hint = '', String hintAuthor = '', List<String> had = const []}) async {
  // Which series are they in? Ask once per book, and let one answer cover the books it lists.
  status.value = 'Finding the series…';
  String? seriesName;
  int? hintPos; // where the omnibus' own title sits in its series: its parts all belong at that spot
  if (hint.isNotEmpty && hintAuthor.isNotEmpty) {
    try {
      final info = await Series.of(hint, hintAuthor).timeout(const Duration(seconds: 25));
      if (info != null) {
        seriesName = info.name;
        hintPos = Series.position(hint);
      }
    } catch (_) {}
  }
  // The names said it themselves: use the catalogs' way of writing it when it's the same series.
  final own = added.map((b) => Store.ownSeries(b.id)?.$1).whereType<String>().toSet();
  if (seriesName == null && own.length == 1) {
    seriesName = own.first;
    for (final b in added.take(3)) {
      try {
        final info = await Series.of(b.title, b.author).timeout(const Duration(seconds: 20));
        if (info == null || seriesKey(info.name) != seriesKey(own.first)) continue;
        seriesName = info.name;
        for (final x in added) {
          if (Store.ownSeries(x.id) != null) Store.setOwnSeries(x.id, info.name, Store.ownSeries(x.id)!.$2);
        }
        break;
      } catch (_) {}
    }
  }
  for (final b in (seriesName == null ? added : <Ebook>[])) {
    if (Store.seriesOf(b.title, b.author)?.isNotEmpty == true) {
      seriesName ??= Store.seriesOf(b.title, b.author);
      break;
    }
    try {
      final info = await Series.of(b.title, b.author).timeout(const Duration(seconds: 20));
      if (info == null) continue;
      seriesName ??= info.name;
      for (final x in added) {
        if (Series.position(x.title) != null) Store.setSeriesOf(x.title, x.author, info.name);
      }
      break;
    } catch (_) {}
  }
  // A pack is one series: every book in it goes under that series, and the ones the series data doesn't number
  // (companion stories and the like) come after the numbered books, as extras.
  if (seriesName != null && seriesName.isNotEmpty) {
    var extra = 0;
    for (final x in added) {
      if (Store.seriesOf(x.title, x.author)?.isNotEmpty != true) Store.setSeriesOf(x.title, x.author, seriesName);
      if (Series.position(x.title) == null) Store.p.setInt('spos_${Series.posKey(x.title)}', hintPos ?? (1000 + extra++));
    }
  }
  // Order: every book of the pack gets its place in the series (alternate titles count); the rest are extras.
  if (seriesName != null && seriesName.isNotEmpty) {
    for (final x in added) {
      if (Series.position(x.title) != null) continue;
      try {
        await Series.of(x.title, x.author).timeout(const Duration(seconds: 20));
      } catch (_) {}
    }
    var extra = 0;
    for (final x in added) {
      if (Series.position(x.title) == null) Store.p.setInt('spos_${Series.posKey(x.title)}', hintPos ?? (1000 + extra++));
    }
  }
  // Covers: one consistent edition for the whole pack; a book with no match there keeps its own or gets a found one.
  status.value = 'Getting covers…';
  for (final b in added) {
    try {
      final c = await editionCover(b.title, b.author);
      if (c.isNotEmpty) {
        final cur = Store.ebooks().where((x) => x.id == b.id).firstOrNull ?? b;
        Store.updateEbook(cur.copyWith(cover: c));
      } else {
        await Covers.fill(b).timeout(const Duration(seconds: 15));
      }
    } catch (_) {}
  }
  refreshApp();
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop(); // the progress box
  await showModalBottomSheet(
    context: context,
    backgroundColor: C.panel,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                  added.isEmpty ? (had.isNotEmpty ? 'You already have these' : "Couldn't add any books") : 'Added ${added.length} ${added.length == 1 ? 'book' : 'books'}${seriesName != null && seriesName.isNotEmpty ? ' to $seriesName' : ''}',
                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            ),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final b in added)
                ListTile(
                  leading: coverWithCheck(Item.e(b), width: 40, height: 58, radius: 6),
                  title: Text(b.title, style: const TextStyle(color: Colors.white)),
                  subtitle: Text(Store.ownNumber(b.id) == null && (Series.position(b.title) ?? 0) >= 1000 ? 'Extra  ·  ${b.author}' : [if (Store.ownNumber(b.id) case final n?) '#${n == n.roundToDouble() ? n.round() : n}', b.author].join('  ·  '), style: const TextStyle(color: C.muted)),
                  onTap: () {
                    Navigator.pop(ctx);
                    openReader(context, b);
                  },
                ),
              for (final n in had)
                ListTile(
                    leading: const Icon(Icons.check_circle_outline, color: C.muted),
                    title: Text(n, style: const TextStyle(color: C.muted)),
                    subtitle: const Text('Skipped: already in your library', style: TextStyle(color: C.muted))),
              for (final n in failed) ListTile(leading: const Icon(Icons.error_outline, color: C.red), title: Text("Couldn't add ${n.split('\n').first}", style: const TextStyle(color: C.red)), subtitle: Text(n.split('\n').skip(1).join(), style: const TextStyle(color: C.muted))),
            ]),
          ),
        ]),
      ),
    ),
  );
}


void _showProgress(BuildContext context, ValueNotifier<String> status) {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Adding the pack'),
        content: ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (_, s, __) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s),
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ]),
        ),
      ),
    ),
  );
}

/// The books of the series this omnibus belongs to, found by looking up the titles in its own table of contents.
Future<List<String>> _seriesTitles(Ebook whole) async {
  final path = Store.path(whole.url.substring(6));
  final refs = Chapters.read(path.substring(0, path.lastIndexOf('/'))).$1;
  final skip = RegExp(r'^(chapter|contents|table|copyright|title|cover|dedication|acknowledg|about|also|praise|epigraph|prologue|epilogue|map|glossary|preview|excerpt)\b', caseSensitive: false);
  final tried = <String>{};
  final clock = Stopwatch()..start();
  for (final r in refs) {
    final l = r.label.trim();
    if (l.isEmpty || l.length > 60 || skip.hasMatch(l) || !tried.add(l.toLowerCase())) continue;
    if (tried.length > 8 || clock.elapsedMilliseconds > 45000 || whole.author.trim().isEmpty) break;
    try {
      final info = await Series.of(l, whole.author).timeout(const Duration(seconds: 20));
      if (info != null) return [for (final b in info.books) b.book.title];
    } catch (_) {}
  }
  return const [];
}

final _omniRe = RegExp(r'omnibus|collection|complete|box\s*set|boxed|trilogy|saga|anthology|bundle|compendium|\b\d{1,2}\s*[-\u2013]\s*\d{1,2}\b', caseSensitive: false);
final _packWordRe = RegExp(r'\b(pack|series|collection|complete|omnibus|box\s*set|\d+\s*-\s*\d+)\b', caseSensitive: false);

/// Could this one file hold several books? By its own name, or (when it is the only file) the download's name.
bool looksOmnibus(TbFile f, String downloadName, {required bool only}) =>
    _omniRe.hasMatch(_fileBase(f.name)) || (only && _packWordRe.hasMatch(downloadName));

/// Does this download need the pack treatment (a picker, splitting)? More than one book in it, or a file that is
/// probably a whole series.
bool isPackDownload(List<TbFile> books, String downloadName) {
  final u = splitPack(books);
  return u.length >= 2 || (u.isNotEmpty && looksOmnibus(u.first.file, downloadName, only: u.length == 1));
}

String _stripPackWords(String s) => s
    .replaceAll(RegExp(r'\b(omnibus|edition|collection|complete|series|box\s*set|boxed|trilogy|saga|anthology|bundle|compendium|retail|epub|the|books?|\d{1,2}\s*[-\u2013]\s*\d{1,2})\b', caseSensitive: false), ' ')
    .replaceAll(RegExp(r'[\[\]()]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Handles every download that holds more than one book, however it is packed: separate files, one file per book
/// in several formats or versions, or whole-series files (omnibus) that get opened and split by their own contents.
/// Shows one picker with all the books found, then adds them with covers and series.
Future<void> addSmartPack(BuildContext context, String kind, int id, List<TbFile> books, String downloadName) async {
  final status = ValueNotifier<String>('Looking inside the pack…');
  _showProgress(context, status);
  final uniq = [for (final p in splitPack(books)) p.file]; // one file per book/version
  final plain = <TbFile>[];
  final parts = <Ebook>[];
  final items = <PackBook>[];
  Ebook? firstWhole;
  for (final f in uniq) {
    // "Red Rising Trilogy [02] Golden Son" is one book of the set, however much its name looks like all of them.
    final one = uniq.length > 1 && RegExp(r'[\[(#]\s?\d{1,2}(?:\.\d)?\s?[\])]\s*[-_.]?\s*[A-Za-z]').hasMatch(f.name.split('/').last);
    if (one || !looksOmnibus(f, downloadName, only: uniq.length == 1)) {
      plain.add(f);
      continue;
    }
    Ebook? whole;
    List<Ebook>? got;
    try {
      status.value = 'Opening ${Meta.clean(_fileBase(f.name))}…';
      whole = await Importer.importBytes(await Net.bytes(TorBox.fileUrl(Store.apiKey, kind, id, f.fileId)), f.name.split('/').last);
      if (whole.url.startsWith('local:')) {
        got = await splitNumbered(whole, '$downloadName ${f.name}');
        if (got == null || got.length < 2) {
          status.value = 'Looking up the series…';
          final titles = await _seriesTitles(whole);
          if (titles.isNotEmpty) got = await splitOmnibus(whole, titles);
        }
      }
    } catch (x) {
      Problems.add('Split', "Couldn't open ${f.name}: $x");
    }
    if (got != null && got.length >= 2) {
      firstWhole ??= whole;
      for (final b in got) {
        items.add(PackBook(TbFile(kind, id, whole!.title, _partBase + parts.length, b.title), b.title, _have(b.title)));
        parts.add(b);
      }
    } else {
      if (whole != null) {
        Problems.add('Split', '${f.name} could not be split. ${tocSummary(whole)}');
        Store.removeEbook(whole); // not split: it stays a single file in the list
      }
      plain.add(f);
    }
  }
  items.addAll(splitPack(plain));
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  if (items.isEmpty) {
    toast(context, 'TorBox has it, but there is no book file inside.');
    return;
  }
  // One file that couldn't be split: say so plainly instead of guessing.
  if (items.length == 1 && parts.isEmpty) {
    final f = items.first.file;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.panel,
        title: const Text("Couldn't split this file"),
        content: Text(
            '"${items.first.guess}" looks like several books in one file, but its contents list doesn\'t show where each one starts. I don\'t guess, so I can\'t split it. Add it as one book?',
            style: const TextStyle(color: C.muted)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add as one book')),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    await addAndOpen(context, () async => Importer.importBytes(await Net.bytes(TorBox.fileUrl(Store.apiKey, kind, id, f.fileId)), f.name.split('/').last),
        'Downloading from TorBox…');
    return;
  }
  final chosen = await pickPackBooks(context, items, downloadName);
  if (chosen == null || chosen.isEmpty || !context.mounted) return;
  final author = firstWhole?.author ?? '';
  await addPack(context, kind, id, chosen,
      parts: parts, hint: firstWhole == null ? '' : _stripPackWords(firstWhole.title.isNotEmpty ? firstWhole.title : downloadName), hintAuthor: author);
}

/// A single file that holds a whole series: split it into one book each when its table of contents allows it
/// (picker, names, covers, series). Otherwise it is added as the one book it is.
Future<void> addOmnibus(BuildContext context, String kind, int id, TbFile f) async {
  final status = ValueNotifier<String>('Downloading…');
  _showProgress(context, status);
  Ebook? whole;
  List<Ebook>? parts;
  try {
    whole = await Importer.importBytes(await Net.bytes(TorBox.fileUrl(Store.apiKey, kind, id, f.fileId)), f.name.split('/').last);
    if (whole.url.startsWith('local:')) {
      status.value = 'Looking for the books inside…';
      // 1. The book's own contents list numbers its books ("Wool 1"... "Wool 5"): reliable, and needs no lookup.
      parts = await splitNumbered(whole, '${f.downloadName} ${f.name}');
      // 2. Otherwise the series' book titles, found online, matched against its contents.
      if (parts == null || parts.length < 2) {
        final titles = await _seriesTitles(whole);
        if (titles.isNotEmpty) parts = await splitOmnibus(whole, titles);
      }
    }
  } catch (x) {
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      toast(context, "Couldn't add it: ${x.toString().replaceFirst('Exception: ', '')}");
    }
    return;
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  if (parts == null || parts.length < 2) {
    if (whole != null) Problems.add('Split', '${whole.title} could not be split. ${tocSummary(whole)}');
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.panel,
        title: const Text("Couldn't split this file"),
        content: Text(
            '"${whole!.title}" is one file, and its contents list doesn\'t show where each book starts. I don\'t guess, so I can\'t split it into separate books. Add it as one book?',
            style: const TextStyle(color: C.muted)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add as one book')),
        ],
      ),
    );
    if (go != true || !context.mounted) {
      if (whole != null) Store.removeEbook(whole);
      return;
    }
    Store.addEbook(whole!);
    refreshApp();
    await openReader(context, whole);
    return;
  }
  final items = [
    for (var i = 0; i < parts.length; i++) PackBook(TbFile(kind, id, whole.title, i, parts[i].title), parts[i].title, _have(parts[i].title)),
  ];
  final chosen = await pickPackBooks(context, items, whole.title);
  if (chosen == null || chosen.isEmpty || !context.mounted) return;
  final s2 = ValueNotifier<String>('Adding the books…');
  _showProgress(context, s2);
  final added = <Ebook>[];
  for (final c in chosen) {
    var b = parts[c.fileId];
    Store.addEbook(b);
    s2.value = 'Finding the cover for ${b.title}…';
    b = await tidyEbook(b);
    added.add(b);
  }
  await _finishPack(context, s2, added, <String>[]);
}
