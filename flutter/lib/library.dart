import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'catalog.dart';
import 'data.dart';
import 'find.dart';
import 'packs.dart';
import 'pages.dart';
import 'player.dart';
import 'reader.dart';
import 'readlog.dart';
import 'screens.dart';
import 'sync.dart';
import 'ui.dart';
import 'whole.dart';

// ---------- one book on the shelf: its ebook, its audiobook, or both ----------

class Work {
  final Ebook? e;
  final Book? b;
  final bool finished, started;
  final double along; // 0 to 1, of the version used last
  final int last;

  /// null = not looked up yet, '' = not in a series.
  final String? series;
  final int? number;

  /// The number when it's one like 2.5.
  final double? exact;
  const Work(this.e, this.b, {required this.finished, required this.started, required this.along, required this.last, this.series, this.number, this.exact});

  factory Work.of(Ebook? e, Book? b, Set<String> done) {
    final ep = e == null ? 0.0 : Store.progress(e.id), bp = b == null ? 0.0 : (alongOf(Item.a(b)) ?? 0);
    final el = e == null ? 0 : Store.lastRead(e.id), bl = b == null ? 0 : Store.lastPlayed(b.id);
    final own = (e == null ? null : Store.ownSeries(e.id)) ?? (b == null ? null : Store.ownAudioSeries(b.id));
    final known = [own?.$1, if (e != null) Store.seriesOf(e.title, e.author), if (b != null) Store.audioSeries(b)];
    return Work(
      e,
      b,
      finished: (e != null && (ep >= 0.99 || done.contains('e${e.id}'))) || (b != null && done.contains('a${b.id}')),
      started: ep > 0 || bl > 0 || (b != null && Store.audioProgress(b.id) != null),
      along: b != null && (e == null || bl > el) ? bp : ep,
      last: math.max(el, bl),
      series: known.where((s) => s != null && s.isNotEmpty).firstOrNull ?? (known.contains('') ? '' : null),
      number: own?.$2,
      exact: e == null ? null : Store.ownNumber(e.id),
    );
  }

  String get key => e != null ? 'e${e!.id}' : 'a${b!.id}';
  bool get both => e != null && b != null;
  String get title => e?.title ?? b!.title;
  String get author {
    final a = [e?.author ?? '', b?.author ?? ''].where((x) => x.isNotEmpty && x != 'In your TorBox').firstOrNull;
    return a ?? '';
  }

  String get cover => (e?.cover ?? '').isNotEmpty ? e!.cover : (b?.cover ?? '');
  int get added => e == null ? 0 : Store.added(e!.id);

  /// The version used last (or the only one).
  Item get item => b != null && (e == null || Store.lastPlayed(b!.id) > Store.lastRead(e!.id)) ? Item.a(b!) : Item.e(e!);
  bool get onPhone => (e?.isLocal ?? false) || (b != null && Offline.isComplete(b!.id));

  /// Its place in the series, for sorting.
  num? get place => exact != null ? exact! - 1 : (number != null ? number! - 1 : Series.position(title));

  String get status => finished ? 'Finished' : (!started ? 'Not started' : readLabel(item));
}

String _sortTitle(String t) => t.toLowerCase().replaceFirst(RegExp(r'^(the|a|an)\s+'), '');
String _lastName(String a) => a.trim().split(RegExp(r'\s+')).last.toLowerCase();

/// Everything in the library. [kind]: 0 both, with the ebook and audiobook of one book as one entry; 1 ebooks; 2 audiobooks.
List<Work> shelfWorks(int kind) {
  final done = Stats.finishedKeys().toSet();
  final ebooks = kind == 2 ? <Ebook>[] : Store.ebooks(), audio = kind == 1 ? <Book>[] : Store.library();
  final byTitle = <String, List<Book>>{};
  if (ebooks.isNotEmpty) {
    for (final b in audio) {
      byTitle.putIfAbsent(titleKey(b.title), () => []).add(b);
    }
  }
  final used = <String>{};
  return [
    for (final e in ebooks)
      () {
        // Only clearly the same book: the same title and the same writer.
        final b = (byTitle[titleKey(e.title)] ?? const <Book>[]).where((b) {
          final noName = b.author.isEmpty || b.author == 'In your TorBox';
          return !used.contains(b.id) && (noName || sameWriter(e.author, b.author));
        }).firstOrNull;
        if (b != null) used.add(b.id);
        return Work.of(e, b, done);
      }(),
    for (final b in audio)
      if (!used.contains(b.id)) Work.of(null, b, done),
  ];
}

// ---------- is this one yours? ----------

int _ownAt = -1, _ownN = -1;
Map<String, List<Work>> _ownBy = {};
Map<String, Work> _ownById = {};

String _bareTitle(String t) => t.replaceFirst(RegExp(r'\s*[:(\[]\s*[^:]*\b(book club|pick|bestseller|bestselling|movie tie-in|tv tie-in|tie-in|edition)\b.*$', caseSensitive: false), '').trim();

/// The book of yours that a cover anywhere in the app stands for: the very same entry, or the same title by the same writer.
/// When a writer is missing only a title of two words or more is enough: better to miss one than to mark one you don't have.
Work? mineOf(Item i) {
  final n = (Store.p.getString('ebooks')?.length ?? 0) * 10007 + (Store.p.getString('library')?.length ?? 0);
  if (_ownAt != appChanged.value || _ownN != n) {
    _ownAt = appChanged.value;
    _ownN = n;
    _ownBy = {};
    _ownById = {};
    for (final w in shelfWorks(0)) {
      if (w.e != null) _ownById['e${w.e!.id}'] = w;
      if (w.b != null) _ownById['a${w.b!.id}'] = w;
      for (final k in {titleKey(w.title), titleKey(_bareTitle(w.title)), if (w.both) titleKey(w.b!.title)}) {
        (_ownBy[k] ??= []).add(w);
      }
    }
  }
  final same = _ownById[i.audio != null ? 'a${i.audio!.id}' : 'e${i.ebook!.id}'];
  if (same != null) return same;
  final who = i.author == 'In your TorBox' ? '' : i.author, kind = adaptationOf(i.title, who, '');
  for (final k in {titleKey(i.title), titleKey(_bareTitle(i.title))}) {
    if (k.isEmpty) continue;
    for (final w in _ownBy[k] ?? const <Work>[]) {
      if (adaptationOf(w.title, w.author, '') != kind) continue;
      if (who.trim().isEmpty || w.author.trim().isEmpty ? k.contains(' ') : sameWriter(w.author, who)) return w;
    }
  }
  return null;
}

/// Opens a book of yours; one you have both ways asks whether to read or listen.
void openWork(BuildContext context, Work w) => w.both ? _choose(context, w) : openItem(context, w.item);

// ---------- series ----------

/// The books of a series as the catalogs list them, remembered on the phone.
class SeriesLists {
  static final _mem = <String, List<SeriesBook>>{};
  static final _asked = <String>{};
  static bool _busy = false;

  static List<SeriesBook> of(String series) {
    final k = seriesKey(series);
    return _mem[k] ??= () {
      try {
        final j = jsonDecode(Store.p.getString('serlist_$k') ?? '[]') as List;
        return [
          for (final x in j) SeriesBook(Ebook.fromJson((x['b'] as Map).cast<String, dynamic>()), x['y'] as int, false, number: (x['n'] as num?)?.toDouble()),
        ];
      } catch (_) {
        return <SeriesBook>[];
      }
    }();
  }

  /// Keeps the list of a series that no book in the library is in. False when it's another series, or known already.
  static Future<bool> learn(String series, SeriesInfo info) async {
    if (of(series).isNotEmpty || !_sameSeries(info.name, series)) return false;
    save(series, await _dress(info));
    return true;
  }

  static void save(String series, List<SeriesBook> books) {
    final k = seriesKey(series);
    _mem[k] = books;
    Store.p.setString('serlist_$k', jsonEncode([for (final x in books) {'b': x.book.toJson(), 'y': x.year, 'n': x.number}]));
    Store.p.setInt('serwhen2_$k', DateTime.now().millisecondsSinceEpoch);
  }

  /// Finds, one at a time in the background, which series each book is in and which books those series have.
  /// Each question is asked once per app start.
  static Future<void> lookUp(List<Work> works) async {
    if (_busy) return;
    final names = [for (final w in works) if (w.series == null && w.author.isNotEmpty && _asked.add('n${w.title}|${w.author}')) w].take(40).toList();
    final lists = <Work>[];
    for (final w in works) {
      final s = w.series ?? '';
      if (s.isEmpty || w.author.isEmpty) continue;
      final k = seriesKey(s), when = Store.p.getInt('serwhen2_$k') ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - when < 14 * 24 * 3600 * 1000) continue;
      if (_asked.add('l$k|${w.title}')) lists.add(w);
    }
    _busy = true;
    if (await _englishCovers()) refreshApp();
    if (fixNumbered()) refreshApp();
    final got = <String>{};
    for (final w in names) {
      try {
        final b = w.b;
        if (b != null && w.e == null) {
          await fileAudioSeries(b);
        } else {
          await Series.nameOf(w.title, w.author);
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    for (final w in lists) {
      if (got.contains(seriesKey(w.series!))) continue;
      try {
        final info = await Series.of(w.title, w.author, background: true).timeout(const Duration(seconds: 60));
        // The catalogs may file this book under another series than the one it's in here: then their list doesn't apply.
        if (info != null && info.books.length > 1 && _sameSeries(info.name, w.series!)) {
          save(w.series!, await _dress(info));
          got.add(seriesKey(w.series!));
          refreshApp();
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    _busy = false;
    if (names.isNotEmpty) refreshApp();
  }

  /// Fills in what the catalogs leave out, from Apple's US store: book numbers, and English covers.
  static Future<List<SeriesBook>> _dress(SeriesInfo info) async {
    final author = info.books.first.book.author;
    final hints = <String, int>{}, covers = <String, String>{};
    for (final q in [() => AppleBooks.search('${info.name} $author'), () => AppleBooks.byAuthor(author)]) {
      try {
        for (final h in await q().timeout(const Duration(seconds: 12))) {
          if (!sameWriter(author, h.author) || !englishEdition(h) || isBoxSet(h.title) || Covers.notTheBook.hasMatch(h.title)) continue;
          final s = SeriesHint.parse(h.title);
          if (s?.number != null && _sameSeries(s!.series, info.name)) hints.putIfAbsent(Series.posKey(s.title), () => s.number!);
          if (h.cover.isNotEmpty) covers.putIfAbsent(bookKey(h.title, info.name), () => h.cover);
        }
      } catch (_) {}
    }
    return [
      for (final b in numberBooks(info.books, hints)) SeriesBook(b.book.copyWith(cover: covers[bookKey(b.book.title, info.name)] ?? b.book.cover), b.year, b.current, number: b.number),
    ];
  }

  /// Open Library's cover for a book can be from any country's edition: swap those for the English one, once per book.
  /// The old cover is kept, so "Put the original covers back" on the series still works. Covers you picked stay.
  static Future<bool> _englishCovers() async {
    var changed = false;
    final l = [
      for (final e in Store.ebooks())
        if (e.cover.contains('covers.openlibrary.org') && !Store.p.containsKey('covhand_${e.id}') && _asked.add('c${e.id}|${e.cover}')) e,
    ];
    for (final e in l.take(40)) {
      final c = await editionCover(e.title, e.author);
      if (c.isNotEmpty) {
        final cur = Store.ebooks().where((x) => x.id == e.id).firstOrNull;
        if (cur != null && cur.cover == e.cover) {
          if (!Store.p.containsKey('origcover_e${e.id}')) Store.p.setString('origcover_e${e.id}', cur.cover);
          Store.updateEbook(cur.copyWith(cover: c));
          changed = true;
        }
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return changed;
  }

  static bool _sameSeries(String a, String b) => seriesKey(a) == seriesKey(b) || Meta.similar(a, b) && Meta.similar(b, a);
}

/// The words that tell the books of a series apart, without the series' own name: "Percy Jackson and the Olympians: The
/// Chalice of the Gods" and "The Chalice of the Gods" are one book.
String bookKey(String title, String series) {
  final own = Meta.words(series);
  for (final p in title.split(RegExp(r'[:;()\[\]]|\s[-\u2013\u2014]\s'))) {
    final w = Meta.words(p.replaceAll(RegExp(r'\b(book|vol(ume)?|part|#)\s*\w+\b|#\s*\d+', caseSensitive: false), ' '));
    if (w.isNotEmpty && !own.containsAll(w)) return Series.posKey(p.trim());
  }
  return Series.posKey(title);
}

/// Numbers for a series that came without any. [hints] are numbers from store listings, by [Series.posKey] of the title.
/// Without those it's counted by release, but only when that can't be wrong: every book out in a year of its own.
List<SeriesBook> numberBooks(List<SeriesBook> l, Map<String, int> hints) {
  SeriesBook at(SeriesBook b, double? n) => SeriesBook(b.book, b.year, b.current, number: n);
  final out = <SeriesBook>[];
  final used = {for (final b in l) if (b.number != null) b.number!};
  for (final b in l) {
    final h = b.number == null ? hints[Series.posKey(b.book.title)]?.toDouble() : null;
    out.add(h != null && used.add(h) ? at(b, h) : b);
  }
  if (out.every((b) => b.number != null) || l.any((b) => b.number != null)) return out;
  final side = RegExp(r'\b(collection|stories|novella|prequel|companion|guide|box|set|omnibus|bundle)\b', caseSensitive: false);
  final clear = l.length > 1 && {for (final b in l) b.year}.length == l.length && l.every((b) => b.year > 0 && b.year < 9999 && !side.hasMatch(b.book.title) && !isBoxSet(b.book.title));
  if (!clear) return out;
  final order = l.toList()..sort((a, b) => a.year.compareTo(b.year));
  // What the listings do say has to agree with the count.
  for (final b in out) {
    if (b.number != null && b.number != order.indexWhere((x) => x.book.title == b.book.title) + 1) return out;
  }
  return [for (final (i, b) in order.indexed) at(b, i + 1)];
}

/// One place in a series: a book you have, or one you don't.
class Slot {
  final Work? work;
  final SeriesBook? listed;
  final String series;
  Slot(this.work, this.listed, [this.series = '']);

  double? get number => work?.exact ?? work?.number?.toDouble() ?? listed?.number;
  String get title => work?.title ?? listed!.book.title;
  /// Finished here, or on your shelf of books read (somewhere else, or deleted since).
  late final bool finished = (work?.finished ?? false) || Log.has(title, work?.author ?? listed!.book.author, series);

  /// "#2" or "#3.5", only when a catalog or you gave the number.
  String get label => number == null ? '' : '#${number! == number!.roundToDouble() ? number!.round() : number}';
}

class Shelf {
  final String name;
  final List<Work> works;
  final List<Slot> slots; // in reading order, the ones you don't have included when the series is known
  final bool complete; // whether [slots] is the whole series
  const Shelf(this.name, this.works, this.slots, this.complete);

  factory Shelf.of(String name, List<Work> works) {
    int order(Work a, Work b) {
      final pa = a.place, pb = b.place;
      if (pa != null && pb != null && pa != pb) return pa.compareTo(pb);
      if ((pa == null) != (pb == null)) return pa == null ? 1 : -1;
      return _sortTitle(a.title).compareTo(_sortTitle(b.title));
    }

    final left = works.toList()..sort(order);
    final known = SeriesLists.of(name);
    final slots = <Slot>[];
    final keys = {for (final x in known) bookKey(x.book.title, name)};
    for (final x in known) {
      final k = bookKey(x.book.title, name);
      var mine = left.where((w) => bookKey(w.title, name) == k).toList();
      // Another name for it, but the same number: it's that book, unless its title says it's a different one of these.
      if (mine.isEmpty && x.number != null) mine = left.where((w) => (w.exact ?? w.number?.toDouble()) == x.number && !keys.contains(bookKey(w.title, name))).toList();
      left.removeWhere(mine.contains);
      if (mine.isEmpty && isBoxSet(x.book.title)) continue;
      slots.addAll(mine.isEmpty ? [Slot(null, x, name)] : [for (final w in mine) Slot(w, x, name)]);
    }
    slots.addAll([for (final w in left) Slot(w, null, name)]);
    // With stories like #2.5 among them, the ones nobody numbered go last instead of keeping everything unsorted.
    if (slots.every((s) => s.number != null) || works.any((w) => w.exact != null && w.exact != w.exact!.roundToDouble())) {
      final at = {for (var i = 0; i < slots.length; i++) slots[i]: i};
      slots.sort((a, b) => a.number != b.number ? (a.number ?? 9999).compareTo(b.number ?? 9999) : at[a]!.compareTo(at[b]!));
    }
    return Shelf(name, works, slots, known.isNotEmpty);
  }

  int get finished => slots.where((s) => s.finished).length;
  int get last => works.fold<int>(0, (m, w) => math.max(m, w.last));
  String get author => works.map((w) => w.author).where((a) => a.isNotEmpty).firstOrNull ?? '';

  /// The book to go on with: the one you're in, else the one after the last you finished.
  Slot? get next {
    final open = slots.where((s) => s.work != null && s.work!.started && !s.finished).toList()..sort((a, b) => b.work!.last.compareTo(a.work!.last));
    if (open.isNotEmpty) return open.first;
    final after = slots.lastIndexWhere((s) => s.finished) + 1;
    return after < slots.length ? slots[after] : slots.where((s) => !s.finished).firstOrNull;
  }

  String get progress => complete
      ? '$finished of ${slots.length} finished${works.length < slots.length ? '  ·  you have ${slots.where((s) => s.work != null).length}' : ''}'
      : '${works.length} ${works.length == 1 ? 'book' : 'books'}${finished > 0 ? '  ·  $finished finished' : ''}';
}

/// The series these books are in, and the books that aren't in one. A book filed under nothing, or alone under some other
/// name, joins a series that is missing exactly that book by that author.
(List<Shelf>, List<Work>) shelvesOf(List<Work> works) {
  final groups = <String, List<Work>>{}, names = <String, String>{};
  var rest = <Work>[];
  for (final w in works) {
    final s = w.series ?? '';
    if (s.isEmpty) {
      rest.add(w);
    } else {
      final k = seriesKey(s);
      names.putIfAbsent(k, () => s);
      groups.putIfAbsent(k, () => []).add(w);
    }
  }
  final shelves = {for (final k in groups.keys) k: Shelf.of(names[k]!, groups[k]!)};
  final gaps = <String, List<(String, String)>>{}; // book -> the series missing it, and by whom
  for (final e in shelves.entries) {
    if (e.value.works.length < 2) continue;
    for (final x in e.value.slots) {
      if (x.work == null) (gaps[bookKey(x.title, e.value.name)] ??= []).add((e.key, x.listed!.book.author));
    }
  }
  if (gaps.isEmpty) return (shelves.values.toList(), rest);
  final alone = [for (final k in groups.keys) if (groups[k]!.length == 1) (k, groups[k]!.first)];
  final moved = <Work>{};
  for (final (from, w) in [for (final w in rest) ('', w), ...alone]) {
    if (w.author.isEmpty) continue;
    for (final g in gaps.entries) {
      final to = g.value.where((x) => x.$1 != from && bookKey(w.title, names[x.$1]!) == g.key && sameWriter(x.$2, w.author)).firstOrNull;
      if (to == null) continue;
      groups[to.$1]!.add(w);
      moved.add(w);
      if (from.isNotEmpty) {
        groups.remove(from);
        shelves.remove(from);
      }
      break;
    }
  }
  if (moved.isEmpty) return (shelves.values.toList(), rest);
  rest = [for (final w in rest) if (!moved.contains(w)) w];
  return ([for (final k in shelves.keys) Shelf.of(names[k]!, groups[k]!)], rest);
}

// ---------- what the Library shows ----------

/// Bumped when the view, a filter or the selection changes.
final libraryView = ValueNotifier<int>(0);

class LibView {
  static bool searching = false;
  static int status = 0; // 0 all, 1 not started, 2 in progress, 3 finished
  static bool phone = false;

  /// Keys of the picked books; null when not selecting.
  static Set<String>? picked;

  static int get filters => (status > 0 ? 1 : 0) + (phone ? 1 : 0);
  static void changed() => libraryView.value++;
  static void clear() {
    status = 0;
    phone = false;
    changed();
  }

  static void select(Work? w) {
    HapticFeedback.selectionClick();
    picked = {...?picked, if (w != null) w.key};
    changed();
  }

  static void toggle(Work w) {
    HapticFeedback.selectionClick();
    final p = picked!;
    p.contains(w.key) ? p.remove(w.key) : p.add(w.key);
    changed();
  }
}

const _sorts = ['Recent', 'Title', 'Author', 'Added', 'Progress'];
int get _sort => Store.librarySort > 4 ? 0 : Store.librarySort;

int _byOrder(Work a, Work b) {
  final t = _sortTitle(a.title).compareTo(_sortTitle(b.title));
  final c = switch (_sort) {
    1 => t,
    2 => _lastName(a.author).compareTo(_lastName(b.author)),
    3 => b.added.compareTo(a.added),
    4 => (b.finished ? 1.0 : b.along).compareTo(a.finished ? 1.0 : a.along),
    _ => b.last.compareTo(a.last),
  };
  return c != 0 ? c : t;
}

int _byShelf(Shelf a, Shelf b) {
  final t = _sortTitle(a.name).compareTo(_sortTitle(b.name));
  final c = switch (_sort) {
    2 => _lastName(a.author).compareTo(_lastName(b.author)),
    3 => b.works.fold<int>(0, (m, w) => math.max(m, w.added)).compareTo(a.works.fold<int>(0, (m, w) => math.max(m, w.added))),
    4 => (b.finished / b.slots.length).compareTo(a.finished / a.slots.length),
    0 => b.last.compareTo(a.last),
    _ => t,
  };
  return c != 0 ? c : t;
}

/// The panel behind the Library's filter button: everything about how it's shown, in one place.
Future<void> showLibraryView(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => ValueListenableBuilder<int>(
        valueListenable: libraryView,
        builder: (ctx, _, __) {
          void set(VoidCallback f) {
            f();
            LibView.changed();
          }

          Widget head(String t) =>
              Padding(padding: const EdgeInsets.fromLTRB(20, 18, 20, 9), child: Text(t, style: const TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w700)));
          Widget chips(List<Widget> l) => Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Wrap(spacing: 8, runSpacing: 8, children: l));
          Widget toggle(String t, String sub, bool v, ValueChanged<bool> f) => SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                title: Text(t, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                subtitle: Text(sub, style: const TextStyle(color: C.muted, fontSize: 13)),
                value: v,
                onChanged: f,
              );
          Widget link(IconData i, String t, VoidCallback f) => ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: Icon(i, color: C.muted, size: 22),
                title: Text(t, style: const TextStyle(color: C.text, fontSize: 15.5)),
                trailing: const Icon(Icons.chevron_right, color: C.muted),
                onTap: () {
                  Navigator.pop(ctx);
                  f();
                },
              );
          final fix = needFixing().length;
          const wide = EdgeInsets.symmetric(horizontal: 20);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.86),
            child: SafeArea(
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  sheetHead('Library view'),
                  head('Show'),
                  chips([
                    for (final (i, n) in const ['Everything', 'Not started', 'In progress', 'Finished'].indexed) pickChip(n, LibView.status == i, () => set(() => LibView.status = i)),
                  ]),
                  const SizedBox(height: 8),
                  chips([pickChip('Only on this phone', LibView.phone, () => set(() => LibView.phone = !LibView.phone), icon: Icons.phone_iphone)]),
                  head('Sort by'),
                  chips([
                    for (final (i, n) in _sorts.indexed) pickChip(n, _sort == i, () => set(() => Store.librarySort = i)),
                  ]),
                  head('Layout'),
                  Padding(
                    padding: wide,
                    child: Segments(const ['Covers', 'List'], Store.libraryGrid ? 0 : 1, (i) => set(() => Store.libraryGrid = i == 0), icons: const [Icons.grid_view, Icons.view_list_outlined]),
                  ),
                  const SizedBox(height: 10),
                  toggle('Series in rows', 'Each series gets its own row, in reading order', Store.librarySeries, (v) => set(() => Store.librarySeries = v)),
                  if (Store.librarySeries) toggle('Show missing books', "Books of a series you don't have yet, faded", Store.libraryMissing, (v) => set(() => Store.libraryMissing = v)),
                  const Divider(),
                  link(Icons.checklist, 'Select books', () => LibView.select(null)),
                  link(Icons.bookmark_border, 'Bookmarks', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BookListPage(ListKind.bookmarks)))),
                  link(Icons.auto_fix_high, fix == 0 ? 'Names, covers and series' : 'Needs fixing ($fix)', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FixPage()))),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: Row(children: [
                      if (LibView.filters > 0) ...[Expanded(child: PillButton('Clear filters', onTap: LibView.clear)), const SizedBox(width: 10)],
                      Expanded(child: PillButton('Done', primary: true, onTap: () => Navigator.pop(ctx))),
                    ]),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );

// ---------- covers ----------

/// A library cover: how far you are along its bottom edge, a check when finished, and small marks for audio and saved.
class WorkCover extends StatelessWidget {
  final Work w;
  final double width;
  final String number;
  final double radius;
  const WorkCover(this.w, {super.key, required this.width, this.number = '', this.radius = 12});

  @override
  Widget build(BuildContext context) {
    final picked = LibView.picked;
    final on = picked?.contains(w.key) ?? false;
    final small = width < 80;
    Widget mark(List<IconData> icons, {Color color = C.text}) => Container(
          padding: EdgeInsets.symmetric(horizontal: small ? 4 : 5, vertical: small ? 3 : 4),
          decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(8)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (i, x) in icons.indexed) ...[if (i > 0) const SizedBox(width: 4), Icon(x, size: small ? 11 : 13, color: color)],
          ]),
        );
    final bottom = !w.finished && w.along > 0 ? 12.0 : 6.0;
    return Semantics(
      label: [w.title, if (number.isNotEmpty) number, w.status, if (w.both) 'Ebook and audiobook' else if (w.b != null) 'Audiobook', if (w.onPhone) 'On this phone'].join(', '),
      selected: picked != null && on,
      image: true,
      child: ExcludeSemantics(
        child: Stack(children: [
          AnimatedOpacity(
            opacity: picked != null && !on ? 0.55 : 1,
            duration: const Duration(milliseconds: 150),
            child: Cover(w.cover, width: width, height: width * 1.5, radius: radius),
          ),
          if (!w.finished && w.along > 0) Positioned(left: 6, right: 6, bottom: 5, child: bar(w.along, C.accent, height: small ? 3 : 4)),
          if (number.isNotEmpty && picked == null)
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(8)),
                child: Text(number, textScaler: TextScaler.noScaling, style: const TextStyle(color: C.text, fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ),
          if (picked != null)
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(color: on ? C.accent : const Color(0xB30A0D12), shape: BoxShape.circle, border: Border.all(color: on ? C.accent : C.text, width: 1.5)),
                child: on ? const Icon(Icons.check, size: 16, color: Colors.black) : null,
              ),
            ),
          if (w.finished)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                width: small ? 17 : 21,
                height: small ? 17 : 21,
                decoration: const BoxDecoration(color: C.amber, shape: BoxShape.circle),
                child: Icon(finishedIcon, size: small ? 12 : 15, color: Colors.black),
              ),
            ),
          if (w.b != null) Positioned(left: 6, bottom: bottom, child: mark([if (w.both) Icons.menu_book, Icons.headphones], color: C.accent)),
          if (w.onPhone && !small) Positioned(right: 6, bottom: bottom, child: mark([Icons.download_done])),
        ]),
      ),
    );
  }
}

const _grey = ColorFilter.matrix([0.21, 0.72, 0.07, 0, 0, 0.21, 0.72, 0.07, 0, 0, 0.21, 0.72, 0.07, 0, 0, 0, 0, 0, 1, 0]);

/// A book of the series you don't have: faded, with a plus.
Widget missingCover(Slot s, double width, {double radius = 12}) => Semantics(
      label: '${s.title}, not in your library',
      image: true,
      child: ExcludeSemantics(
        child: Stack(children: [
          Opacity(opacity: 0.34, child: ColorFiltered(colorFilter: _grey, child: Cover(s.listed!.book.cover, width: width, height: width * 1.5, radius: radius))),
          Positioned.fill(
            child: Center(
              child: Container(
                width: width < 80 ? 24 : 34,
                height: width < 80 ? 24 : 34,
                decoration: BoxDecoration(color: const Color(0xCC0A0D12), shape: BoxShape.circle, border: Border.all(color: const Color(0x33FFFFFF))),
                child: Icon(Icons.add, size: width < 80 ? 15 : 20, color: C.text),
              ),
            ),
          ),
          if (s.label.isNotEmpty && width >= 80)
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(8)),
                child: Text(s.label, textScaler: TextScaler.noScaling, style: const TextStyle(color: C.muted, fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ),
        ]),
      ),
    );

// ---------- opening ----------

/// Straight back to your place: the reader, or the player already playing.
Future<void> resumeWork(BuildContext context, Item i) async {
  final e = i.ebook;
  if (e != null) return e.isLocal || e.url.startsWith('http') ? openReader(context, e) : openItem(context, i);
  final b = i.audio!;
  void player() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
  if (Audio.current.value?.id == b.id) {
    if (!Audio.player.playing) Audio.player.play();
    return player();
  }
  toast(context, 'Opening ${b.title}…');
  try {
    final chs = await Sync.chaptersOf(b).timeout(const Duration(seconds: 20));
    if (!context.mounted) return;
    if (chs.isEmpty) return openItem(context, i);
    final pr = Store.audioProgress(b.id);
    unawaited(Audio.play(b, chs, math.min(pr?.chapter ?? 0, chs.length - 1), pr?.positionMs ?? 0));
    player();
  } catch (_) {
    if (context.mounted) openItem(context, i); // its page says what's wrong
  }
}

void _tap(BuildContext context, Work w) {
  if (LibView.picked != null) return LibView.toggle(w);
  w.both ? _choose(context, w) : openItem(context, w.item);
}

void _hold(BuildContext context, Work w, {bool select = true}) {
  if (LibView.picked != null) return LibView.toggle(w);
  HapticFeedback.mediumImpact();
  w.both ? _choose(context, w, select: select) : bookMenu(context, w.item, onSelect: select ? () => LibView.select(w) : null);
}

/// A book you have both ways: read it or listen to it.
Future<void> _choose(BuildContext context, Work w, {bool select = true}) async {
  final e = Item.e(w.e!), b = Item.a(w.b!);
  final pick = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      Widget way(int i, IconData icon, String name, Item x) => Expanded(
            child: Pressable(
              onTap: () => Navigator.pop(ctx, i),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
                decoration: BoxDecoration(
                  color: C.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: identical(x, w.item.audio != null ? b : e) && w.started ? C.accent : C.stroke),
                ),
                child: Column(children: [
                  Icon(icon, color: C.accent, size: 28),
                  const SizedBox(height: 8),
                  Text(name, style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(alongOf(x) == null && x.audio == null ? 'Not started' : (x.audio != null && Store.audioProgress(x.audio!.id) == null ? 'Not started' : readLabel(x)),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  const SizedBox(height: 9),
                  bar(alongOf(x) ?? 0, C.accent, height: 4),
                ]),
              ),
            ),
          );
      Widget row(int i, IconData icon, String t) => ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Icon(icon, color: C.muted),
            title: Text(t, style: const TextStyle(color: C.text, fontSize: 15.5)),
            onTap: () => Navigator.pop(ctx, i),
          );
      return SafeArea(
        child: ListView(shrinkWrap: true, children: [
          sheetHead(''),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Row(children: [
              Cover(w.cover, width: 60, height: 90, radius: 10),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 18, height: 1.2, fontWeight: FontWeight.w700)),
                  if (w.author.isNotEmpty) Text(w.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 14)),
                ]),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Row(children: [way(0, Icons.menu_book, 'Read', e), const SizedBox(width: 12), way(1, Icons.headphones, 'Listen', b)]),
          ),
          row(2, Icons.info_outline, 'Ebook details'),
          row(3, Icons.info_outline, 'Audiobook details'),
          row(4, Icons.more_horiz, 'Ebook options'),
          row(5, Icons.more_horiz, 'Audiobook options'),
          if (select) row(6, Icons.checklist, 'Select'),
        ]),
      );
    },
  );
  if (pick == null || !context.mounted) return;
  switch (pick) {
    case 0:
      await resumeWork(context, e);
    case 1:
      await resumeWork(context, b);
    case 2:
      openItem(context, e);
    case 3:
      openItem(context, b);
    case 4:
      await bookMenu(context, e);
    case 5:
      await bookMenu(context, b);
    case 6:
      LibView.select(w);
  }
}

/// The page of a book you don't have. It knows which series and number it's for, so the copy you get lands right here.
void _openMissing(BuildContext context, Slot s, String series) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => EbookDetail(s.listed!.book, series: series, number: s.listed!.number)));

// ---------- the page ----------

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _find = TextEditingController();
  String find = '';
  bool _filling = false;

  // Everything on the page, put together again only when a book or your progress changes.
  (int, int)? _madeAt;
  List<Work> _works = [];
  List<Shelf> _shelves = [];
  List<Work> _rest = [];
  int _fix = 0;

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!LibView.searching && find.isNotEmpty) {
        find = '';
        _find.clear();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    appChanged.addListener(_changed);
    libraryKind.addListener(_changed);
    libraryView.addListener(_changed);
  }

  @override
  void dispose() {
    appChanged.removeListener(_changed);
    libraryKind.removeListener(_changed);
    libraryView.removeListener(_changed);
    _find.dispose();
    super.dispose();
  }

  void _make() {
    final at = (appChanged.value, libraryKind.value);
    if (_madeAt == at) return;
    _madeAt = at;
    _works = shelfWorks(libraryKind.value);
    final (s, r) = shelvesOf(_works);
    _shelves = s;
    _rest = r;
    _fix = needFixing().length;
    // Books that are gone, or not shown in this tab, can't stay picked.
    final keys = {for (final w in _works) w.key};
    LibView.picked?.removeWhere((k) => !keys.contains(k));
    SeriesLists.lookUp(_works);
    // Audiobooks from TorBox come without a cover or author: find them once in the background.
    final bare = _filling ? const <Book>[] : Store.library().where(needsFill).take(8).toList();
    if (bare.isNotEmpty) {
      _filling = true;
      () async {
        var changed = false;
        for (final b in bare) {
          try {
            if (await fillAudiobook(b)) changed = true;
          } catch (_) {}
          await Future.delayed(const Duration(milliseconds: 600));
        }
        if (changed) refreshApp();
      }();
    }
  }

  bool _fits(Work w) {
    final q = find.trim().toLowerCase();
    if (q.isNotEmpty && !'${w.title} ${w.b?.title ?? ''} ${w.author} ${w.series ?? ''}'.toLowerCase().contains(q)) return false;
    if (LibView.phone && !w.onPhone) return false;
    return switch (LibView.status) { 1 => !w.started && !w.finished, 2 => w.started && !w.finished, 3 => w.finished, _ => true };
  }

  @override
  Widget build(BuildContext context) {
    _make();
    final kind = libraryKind.value;
    final flat = find.trim().isNotEmpty || LibView.filters > 0; // looking for something: one plain list of what fits
    final series = !flat && Store.librarySeries ? (_shelves.toList()..sort(_byShelf)) : const <Shelf>[];
    final rest = (flat ? _works.where(_fits).toList() : (Store.librarySeries ? _rest.toList() : _works.toList()))..sort(_byOrder);
    final going = flat || LibView.picked != null ? const <Work>[] : (_works.where((w) => w.started && !w.finished).toList()..sort((a, b) => b.last.compareTo(a.last))).take(12).toList();
    final name = kind == 2 ? 'audiobooks' : 'books';
    final under = MediaQuery.paddingOf(context).bottom;

    return Stack(children: [
      CustomScrollView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            child: Column(children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: !LibView.searching
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: SizedBox(
                          height: 46,
                          child: TextField(
                            controller: _find,
                            autofocus: true,
                            autocorrect: false,
                            onChanged: (v) => setState(() => find = v),
                            style: const TextStyle(fontSize: 15),
                            decoration: InputDecoration(
                              hintText: 'Title, author or series',
                              contentPadding: EdgeInsets.zero,
                              prefixIcon: const Icon(Icons.search, size: 20, color: C.muted),
                              suffixIcon: IconButton(
                                tooltip: 'Close search',
                                icon: const Icon(Icons.close, size: 18, color: C.muted),
                                onPressed: () {
                                  LibView.searching = false;
                                  LibView.changed();
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
              Segments(const ['All', 'Books', 'Audiobooks'], kind, (i) => libraryKind.value = i, icons: const [Icons.auto_stories, Icons.menu_book, Icons.headphones]),
            ]),
          ),
        ),
        if (LibView.filters > 0)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: chipRow([
                if (LibView.status > 0)
                  pickChip(const ['', 'Not started', 'In progress', 'Finished'][LibView.status], true, () {
                    LibView.status = 0;
                    LibView.changed();
                  }, icon: Icons.close),
                if (LibView.phone)
                  pickChip('On this phone', true, () {
                    LibView.phone = false;
                    LibView.changed();
                  }, icon: Icons.close),
              ]),
            ),
          ),
        if (_works.isEmpty)
          SliverToBoxAdapter(
            child: EmptyNote(kind == 2 ? Icons.headphones_outlined : Icons.menu_book_outlined, kind == 2 ? 'No audiobooks yet' : 'Your library is empty', 'Find a book in Search, or add your own files.',
                action: Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 10, children: [
                  PillButton('Search', primary: true, icon: Icons.search, onTap: () => shellTab.value = 1),
                  PillButton('Add files', icon: Icons.add, onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()))),
                ])),
          )
        else if (rest.isEmpty && series.isEmpty)
          SliverToBoxAdapter(
            child: find.trim().isNotEmpty
                ? EmptyNote(Icons.search_off, 'No match', 'Nothing in your library fits \u201c$find\u201d.', action: PillButton('Search for it instead', primary: true, onTap: () => shellTab.value = 1))
                : EmptyNote(Icons.filter_alt_off_outlined, 'Nothing fits', 'None of your $name fit these filters.', action: const PillButton('Clear filters', primary: true, onTap: LibView.clear)),
          ),
        if (going.isNotEmpty) ...[
          SliverToBoxAdapter(child: sectionTitle('Continue')),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 122,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                itemCount: going.length,
                itemBuilder: (context, i) => _ContinueCard(going[i]),
              ),
            ),
          ),
        ],
        if (!flat && _fix > 0 && LibView.picked == null) SliverToBoxAdapter(child: _fixNote(context)),
        SliverList.builder(itemCount: series.length, itemBuilder: (context, i) => _SeriesRow(series[i], key: ValueKey(seriesKey(series[i].name)))),
        if (rest.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: sectionTitle(flat
                ? '${rest.length} ${rest.length == 1 ? name.substring(0, name.length - 1) : name}'
                : series.isNotEmpty
                    ? 'Everything else'
                    : 'All $name'),
          ),
          if (Store.libraryGrid)
            _grid(context, rest)
          else
            SliverList.builder(itemCount: rest.length, itemBuilder: (context, i) => WorkRow(rest[i])),
        ],
        SliverToBoxAdapter(child: SizedBox(height: (LibView.picked != null ? 160 : 28) + under)),
      ]),
      if (LibView.picked != null) Positioned(left: 12, right: 12, bottom: under + 10, child: _PickBar(_works, flat ? rest : _works)),
    ]);
  }

  Widget _fixNote(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
        child: Pressable(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FixPage())),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
            decoration: BoxDecoration(color: const Color(0xFF1D1810), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF3B2F14))),
            child: Row(children: [
              const Icon(Icons.auto_fix_high, size: 19, color: C.amber),
              const SizedBox(width: 11),
              Expanded(
                  child: Text('$_fix ${_fix == 1 ? 'book needs' : 'books need'} a cover, name or author', style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600))),
              const Icon(Icons.chevron_right, color: C.muted, size: 20),
            ]),
          ),
        ),
      );
}

Widget _grid(BuildContext context, List<Work> l) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverLayoutBuilder(builder: (context, box) {
        final n = (box.crossAxisExtent / 112).floor().clamp(2, 7).toInt();
        final w = (box.crossAxisExtent - 12 * (n - 1)) / n;
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: n, crossAxisSpacing: 12, mainAxisSpacing: 16, mainAxisExtent: w * 1.5 + 11 + MediaQuery.textScalerOf(context).scale(13) * 1.25 * 2),
          itemCount: l.length,
          itemBuilder: (context, i) => Pressable(
            onTap: () => _tap(context, l[i]),
            onLongPress: () => _hold(context, l[i]),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              WorkCover(l[i], width: w),
              const SizedBox(height: 7),
              Text(l[i].title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13, height: 1.25, fontWeight: FontWeight.w600)),
            ]),
          ),
        );
      }),
    );

class _ContinueCard extends StatelessWidget {
  final Work w;
  const _ContinueCard(this.w);

  @override
  Widget build(BuildContext context) {
    final i = w.item;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Pressable(
        onTap: () => resumeWork(context, i),
        onLongPress: () => _hold(context, w),
        child: Container(
          width: math.min(310, MediaQuery.sizeOf(context).width * 0.8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(20), border: Border.all(color: C.stroke)),
          child: Row(children: [
            Cover(w.cover, width: 64, height: 96, radius: 10),
            const SizedBox(width: 13),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15, height: 1.2, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(readLabel(i), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5, height: 1.25)),
                const SizedBox(height: 8),
                bar(w.along, C.accent, height: 4),
              ]),
            ),
            const SizedBox(width: 11),
            Container(
              width: 40,
              height: 40,
              decoration: const BoxDecoration(gradient: C.go, shape: BoxShape.circle),
              child: Icon(i.audio != null ? Icons.play_arrow : Icons.menu_book, size: i.audio != null ? 24 : 19, color: const Color(0xFF04130D)),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A series as a row you swipe, in reading order.
class _SeriesRow extends StatefulWidget {
  final Shelf s;
  const _SeriesRow(this.s, {super.key});
  @override
  State<_SeriesRow> createState() => _SeriesRowState();
}

class _SeriesRowState extends State<_SeriesRow> {
  static const _w = 104.0;
  late final ScrollController _scroll;

  List<Slot> get _slots => Store.libraryMissing && LibView.picked == null ? widget.s.slots : [for (final x in widget.s.slots) if (x.work != null) x];

  @override
  void initState() {
    super.initState();
    // Deep into a long series: start near the book you're at, not at the first.
    final next = widget.s.next;
    final at = next == null ? 0 : _slots.indexOf(next);
    _scroll = ScrollController(initialScrollOffset: at > 2 ? (at - 1) * (_w + 12) : 0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s, l = _slots;
    final text = MediaQuery.textScalerOf(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final p = LibView.picked;
          if (p == null) return openShelf(context, s.name);
          // While selecting, a tap on the heading picks or drops the whole series.
          final keys = [for (final w in s.works) w.key];
          p.containsAll(keys) ? p.removeAll(keys) : p.addAll(keys);
          LibView.changed();
        },
        onLongPress: LibView.picked != null ? null : () => seriesMenu(context, s.name),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 26, 12, 11),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                const SizedBox(height: 2),
                Text(s.progress, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
              ]),
            ),
            const Icon(Icons.chevron_right, color: C.muted),
          ]),
        ),
      ),
      SizedBox(
        height: _w * 1.5 + 11 + text.scale(13) * 1.25 + text.scale(12) * 1.25,
        child: ListView.builder(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          itemCount: l.length,
          itemBuilder: (context, i) {
            final x = l[i], w = x.work;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Pressable(
                onTap: () => w == null ? _openMissing(context, x, s.name) : _tap(context, w),
                onLongPress: w == null ? null : () => _hold(context, w),
                child: SizedBox(
                  width: _w,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    w == null ? missingCover(x, _w) : WorkCover(w, width: _w, number: x.label),
                    const SizedBox(height: 7),
                    Text(x.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: w == null ? C.muted : C.text, fontSize: 13, height: 1.25, fontWeight: FontWeight.w600)),
                    Text(w?.status ?? slotNote(x), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12, height: 1.25)),
                  ]),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}

String slotNote(Slot s) => s.finished ? 'Read' : (s.listed?.year ?? 0) > DateTime.now().year && s.listed!.year < 9999 ? 'Out in ${s.listed!.year}' : 'Get it';

/// A book as a line in a list.
class WorkRow extends StatelessWidget {
  final Work w;
  final String number;
  final bool select;
  const WorkRow(this.w, {super.key, this.number = '', this.select = true});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => _tap(context, w),
        onLongPress: () => _hold(context, w, select: select),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: [
            WorkCover(w, width: 54, radius: 9),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(number.isEmpty ? w.title : '$number  ${w.title}',
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, height: 1.25, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text([if (number.isEmpty && w.author.isNotEmpty) w.author, w.status, if (w.onPhone) 'On this phone'].join('  ·  '),
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
              ]),
            ),
          ]),
        ),
      );
}

// ---------- several at once ----------

/// What you can do with the books you picked. It floats over the page.
class _PickBar extends StatelessWidget {
  final List<Work> works, shown; // "All" picks only what's on the page
  const _PickBar(this.works, this.shown);

  void _stop() {
    LibView.picked = null;
    LibView.changed();
  }

  @override
  Widget build(BuildContext context) {
    final l = [for (final w in works) if (LibView.picked!.contains(w.key)) w];
    final n = l.length, all = n > 0 && shown.every((w) => LibView.picked!.contains(w.key));
    Widget act(IconData i, String t, Color c, VoidCallback f) => Expanded(
          child: Opacity(
            opacity: n == 0 ? 0.4 : 1,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: n == 0 ? null : f,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(i, color: c, size: 22),
                  const SizedBox(height: 3),
                  Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        );
    return Material(
      color: const Color(0xFF171E28),
      elevation: 12,
      shadowColor: Colors.black,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: const BorderSide(color: Color(0x33FFFFFF))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const SizedBox(width: 8),
            Expanded(child: Text(n == 0 ? 'Tap books to pick them' : '$n picked', style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700))),
            TextButton(
                onPressed: () {
                  LibView.picked = all ? {} : {...LibView.picked!, for (final w in shown) w.key};
                  LibView.changed();
                },
                child: Text(all ? 'None' : 'All')),
            IconButton(tooltip: 'Stop selecting', icon: const Icon(Icons.close, color: C.muted), onPressed: _stop),
          ]),
          Row(children: [
            act(Icons.check_circle_outline, 'Finished', C.text, () {
              for (final w in l) {
                final e = w.e, b = w.b;
                if (e != null) Store.setProgress(e.id, 1);
                if (e != null) Stats.finish('e${e.id}');
                if (b != null) Stats.finish('a${b.id}');
              }
              _stop();
              refreshApp();
              toast(context, 'Marked $n ${n == 1 ? 'book' : 'books'} as finished');
            }),
            act(Icons.format_list_numbered, 'Set series', C.text, () => _series(context, l)),
            act(Icons.delete_outline, 'Delete', C.red, () => _delete(context, l)),
          ]),
        ]),
      ),
    );
  }

  Future<void> _series(BuildContext context, List<Work> l) async {
    final known = {for (final w in l) w.series ?? ''};
    final name = TextEditingController(text: known.length == 1 ? known.first : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Series for ${l.length} ${l.length == 1 ? 'book' : 'books'}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Series name')),
          const SizedBox(height: 10),
          const Text('Their numbers stay as they are. To change one, press and hold the book and pick Set series.', style: TextStyle(color: C.muted, fontSize: 13)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    for (final w in l) {
      final e = w.e, b = w.b;
      if (e != null) Store.setOwnSeries(e.id, name.text, Store.ownSeries(e.id)?.$2);
      if (b != null) Store.setOwnAudioSeries(b.id, name.text, Store.ownAudioSeries(b.id)?.$2);
    }
    _stop();
    refreshApp();
  }

  Future<void> _delete(BuildContext context, List<Work> l) async {
    if (await deleteWorks(context, l, 'Delete ${l.length} ${l.length == 1 ? 'book' : 'books'}?')) _stop();
  }
}

/// Asks, then removes these books with their files on this phone and your place in them.
Future<bool> deleteWorks(BuildContext context, List<Work> l, String question) async {
  final ebooks = [for (final w in l) if (w.e != null) w.e!], audio = [for (final w in l) if (w.b != null) w.b!];
  final parts = [
    if (ebooks.isNotEmpty) '${ebooks.length} ${ebooks.length == 1 ? 'ebook' : 'ebooks'}',
    if (audio.isNotEmpty) '${audio.length} ${audio.length == 1 ? 'audiobook' : 'audiobooks'}',
  ];
  if (!await confirm(context, question, "This removes ${parts.join(' and ')}, their files on this phone, and your place in each. Finished books stay on your Books read shelf, with their stats. You can't undo this.")) return false;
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
  if (context.mounted) toast(context, 'Deleted ${parts.join(' and ')}');
  return true;
}

// ---------- one series ----------

void openShelf(BuildContext context, String name) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ShelfPage(name)));

Shelf? _shelf(String name) {
  final k = seriesKey(name);
  return shelvesOf(shelfWorks(0)).$1.where((s) => seriesKey(s.name) == k).firstOrNull;
}

/// What you can do with a whole series.
Future<void> seriesMenu(BuildContext context, String name) async {
  final s = _shelf(name);
  if (s == null) return;
  final ebooks = [for (final w in s.works) if (w.e != null) w.e!], audio = [for (final w in s.works) if (w.b != null) w.b!];
  final pick = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        sheetHead(s.name),
        ListTile(
          leading: const Icon(Icons.collections_bookmark_outlined, color: C.muted),
          title: const Text('Match covers', style: TextStyle(color: C.text)),
          subtitle: const Text('Give every book in the series the same style of cover', style: TextStyle(color: C.muted)),
          onTap: () => Navigator.pop(ctx, 0),
        ),
        if (hasOriginalCovers(ebooks, audio))
          ListTile(leading: const Icon(Icons.undo, color: C.muted), title: const Text('Put the original covers back', style: TextStyle(color: C.text)), onTap: () => Navigator.pop(ctx, 1)),
        ListTile(leading: const Icon(Icons.delete_outline, color: C.red), title: const Text('Delete whole series', style: TextStyle(color: C.red)), onTap: () => Navigator.pop(ctx, 2)),
      ]),
    ),
  );
  if (pick == null || !context.mounted) return;
  if (pick == 0) return matchSeriesCovers(context, s.name, ebooks, audio);
  if (pick == 1) {
    resetSeriesCovers(ebooks, audio);
    return toast(context, 'Original covers are back');
  }
  await deleteWorks(context, s.works, 'Delete the whole “${s.name}” series?');
}

/// A series from your library, ready to look for the ebooks and audiobooks you don't have.
SeriesGet missingOf(Shelf s) => SeriesGet.of(s.name, [
      for (final x in s.slots)
        if (x.listed != null || x.work != null)
          (
            book: Ebook(0, x.listed?.book.title ?? x.title, x.listed?.book.author.isNotEmpty ?? false ? x.listed!.book.author : (x.work?.author ?? s.author), x.work?.cover ?? x.listed?.book.cover ?? '', ''),
            number: x.number,
            year: x.listed?.year ?? 0,
            ebook: x.work?.e != null,
            audio: x.work?.b != null,
          ),
    ]);

/// A series in your library: how far you are, what's next, and every book in order.
class ShelfPage extends StatelessWidget {
  final String name;
  const ShelfPage(this.name, {super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: appChanged,
        builder: (context, _, __) {
          final s = _shelf(name);
          if (s == null) return Scaffold(appBar: AppBar(), body: const EmptyNote(Icons.library_books_outlined, 'Nothing left here', 'No book in your library is in this series any more.'));
          final next = s.next, nw = next?.work;
          return Scaffold(
            extendBodyBehindAppBar: true,
            appBar: AppBar(backgroundColor: overPicture, actions: [
              IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () => seriesMenu(context, name)),
            ]),
            body: ListView(padding: EdgeInsets.only(bottom: 32 + MediaQuery.paddingOf(context).bottom), children: [
              Stack(children: [
                Backdrop(nw?.cover ?? s.works.first.cover, height: 330),
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 52, 24, 0),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Center(child: coverFan([for (final w in s.works) if (w.cover.isNotEmpty) w.cover], height: 132)),
                      const SizedBox(height: 18),
                      Text(s.name, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 25, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
                      if (s.author.isNotEmpty)
                        Center(child: TextButton(onPressed: () => openAuthor(context, s.author), child: Text(s.author, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)))),
                      const SizedBox(height: 6),
                      bar(s.finished / s.slots.length, C.accent, height: 6),
                      const SizedBox(height: 8),
                      Text(s.progress, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 13.5)),
                    ]),
                  ),
                ),
              ]),
              if (next != null)
                Pressable(
                  onTap: () => nw != null ? resumeWork(context, nw.item) : _openMissing(context, next, s.name),
                  child: Panel(
                    margin: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      nw != null ? WorkCover(nw, width: 62, radius: 10) : missingCover(next, 62, radius: 10),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(nw == null ? 'NEXT TO GET' : (nw.started ? 'KEEP GOING' : 'UP NEXT'), style: const TextStyle(color: C.accent, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1.3)),
                          const SizedBox(height: 5),
                          Text(next.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16.5, height: 1.2, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text(nw?.status ?? 'Not in your library', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
                        ]),
                      ),
                      const SizedBox(width: 10),
                      Icon(nw == null ? Icons.search : (nw.item.audio != null ? Icons.play_circle_fill : Icons.menu_book), color: C.accent, size: 30),
                    ]),
                  ),
                )
              else
                const Padding(padding: EdgeInsets.fromLTRB(24, 20, 24, 0), child: Text("You've finished every book here.", textAlign: TextAlign.center, style: TextStyle(color: C.accent, fontSize: 15, fontWeight: FontWeight.w600))),
              if (s.complete && Addons.enabled().any((a) => a.sources))
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: PillButton('Find missing books', icon: Icons.playlist_add, onTap: () => openSeriesGet(context, missingOf(s))),
                ),
              sectionTitle(s.complete ? 'All ${s.slots.length} books in order' : 'In your library'),
              for (final x in s.slots)
                if (x.work case final w?)
                  WorkRow(w, number: x.label, select: false)
                else
                  InkWell(
                    onTap: () => _openMissing(context, x, s.name),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Row(children: [
                        missingCover(x, 54, radius: 9),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(x.label.isEmpty ? x.title : '${x.label}  ${x.title}',
                                maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 15.5, height: 1.25, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 3),
                            Text(x.finished ? 'Read  ·  not in your library' : slotNote(x) == 'Get it' ? 'Not in your library  ·  tap to find it' : slotNote(x), style: const TextStyle(color: C.muted, fontSize: 13)),
                          ]),
                        ),
                      ]),
                    ),
                  ),
              if (!s.complete)
                const Padding(padding: EdgeInsets.fromLTRB(16, 14, 16, 0), child: Text("The book catalogs haven't listed the rest of this series yet.", style: TextStyle(color: C.muted, fontSize: 13))),
            ]),
          );
        },
      );
}

// ---------- needs fixing ----------

/// What's missing or wrong about an entry; empty when it's fine or you said it is.
List<String> problemsOf(Work w) {
  if (Store.p.getBool('fixok_${w.key}') ?? false) return const [];
  final e = w.e, b = w.b;
  final author = e?.author ?? b!.author, title = e?.title ?? b!.title;
  return [
    if ((e?.cover ?? b!.cover).isEmpty) 'No cover',
    if (author.isEmpty || author == 'In your TorBox') 'No author',
    if (b != null ? !Store.namedByHand(b.id) && messyAudioName(title) : !looksClean(title, 'x')) 'Untidy name',
  ];
}

/// Each ebook and audiobook on its own: one can be fine while the other isn't.
List<(Work, List<String>)> needFixing() => [
      for (final w in [...shelfWorks(1), ...shelfWorks(2)])
        if (problemsOf(w) case final p when p.isNotEmpty) (w, p),
    ];

class FixPage extends StatefulWidget {
  const FixPage({super.key});
  @override
  State<FixPage> createState() => _FixPageState();
}

class _FixPageState extends State<FixPage> {
  int _at = 0, _of = 0; // while fixing them all

  Future<void> _all(List<Work> l) async {
    final before = l.length;
    setState(() => _of = l.length);
    for (var i = 0; i < l.length && mounted; i++) {
      setState(() => _at = i + 1);
      final e = l[i].e, b = l[i].b;
      try {
        if (b != null) {
          Store.p.remove('atried2_${b.id}');
          await fillAudiobook(b);
        } else if (e != null) {
          await Covers.fill(await tidyEbook(e));
        }
      } catch (_) {}
      refreshApp();
    }
    if (!mounted) return;
    setState(() => _of = 0);
    final left = needFixing().length;
    toast(context, left == 0 ? 'All fixed' : 'Fixed ${math.max(0, before - left)}. For the rest, tap Fix or type the name yourself.');
  }

  Widget _line(Work w, String sub, Color c, String action, VoidCallback f, {bool ok = false}) => InkWell(
        onTap: () => openItem(context, w.item),
        onLongPress: () => bookMenu(context, w.item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            WorkCover(w, width: 50, radius: 8),
            const SizedBox(width: 13),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15, height: 1.25, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(sub, style: TextStyle(color: c, fontSize: 13)),
              ]),
            ),
            TextButton(onPressed: f, child: Text(action, style: const TextStyle(fontWeight: FontWeight.w700))),
            if (ok)
              IconButton(
                tooltip: "It's fine as it is",
                icon: const Icon(Icons.close, size: 18, color: C.muted),
                onPressed: () {
                  Store.p.setBool('fixok_${w.key}', true);
                  refreshApp();
                },
              ),
          ]),
        ),
      );

  void _setSeries(Work w) {
    final e = w.e, b = w.b;
    seriesDialog(context, '', null, (s, n) {
      if (e != null) Store.setOwnSeries(e.id, s, n);
      if (b != null) Store.setOwnAudioSeries(b.id, s, n);
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: appChanged,
        builder: (context, _, __) {
          final l = needFixing();
          final alone = [for (final w in shelfWorks(0)) if ((w.series ?? '').isEmpty) w]..sort((a, b) => _sortTitle(a.title).compareTo(_sortTitle(b.title)));
          return Scaffold(
            appBar: AppBar(title: const Text('Needs fixing')),
            body: ListView(padding: EdgeInsets.only(bottom: 32 + MediaQuery.paddingOf(context).bottom), children: [
              if (l.isEmpty)
                const EmptyNote(Icons.check_circle_outline, 'All tidy', 'Every book has a cover, a proper name and an author.')
              else ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: _of > 0
                      ? Column(children: [bar(_at / _of, C.accent), const SizedBox(height: 8), Text('Looking up $_at of $_of…', style: const TextStyle(color: C.muted, fontSize: 13.5))])
                      : PillButton('Fix all automatically', primary: true, icon: Icons.auto_fix_high, onTap: () => _all([for (final (w, _) in l) w])),
                ),
                for (final (w, p) in l)
                  _line(w, p.join('  ·  '), C.amber, 'Fix', () {
                    final e = w.e, b = w.b;
                    b != null ? fixAudiobook(context, b) : offerCleanup(context, e!, quiet: false);
                  }, ok: true),
              ],
              if (alone.isNotEmpty) ...[
                sectionTitle('Not in a series'),
                const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 6), child: Text('Most of these are probably books on their own. If one belongs to a series, set it here.', style: TextStyle(color: C.muted, fontSize: 13.5, height: 1.4))),
                for (final w in alone) _line(w, w.author.isEmpty ? 'No author' : w.author, C.muted, 'Set series', () => _setSeries(w)),
              ],
            ]),
          );
        },
      );
}
