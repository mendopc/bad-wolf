// Finds the book first: one tidy list of real books from the catalogs (Apple Books and Open Library), each listed once,
// with its year, page count and series. Copies to download are looked up later, for the one book that's picked.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'data.dart';

const _stop = {'the', 'and', 'of', 'a', 'an', 'by', 'in', 'to'};

List<String> _tokens(String s) => s
    .toLowerCase()
    .replaceAll(RegExp("['\u2018\u2019`]"), '')
    .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
    .where((w) => w.isNotEmpty)
    .toList();

/// A title boiled down to the words that tell one book from another: edition notes, series notes in brackets and
/// "A Novel" subtitles don't count, but real subtitles ("Dune: House Atreides") and numbers do.
String titleKey(String title) {
  var t = editionless(title);
  t = t.replaceAll(RegExp(r'\s*[(\[][^)\]]*(#\s*\d+|\bbook\s+\w+|\bvol(ume)?\b|\bseries\b|\btrilogy\b|\bnovel\b)[^)\]]*[)\]]\s*$', caseSensitive: false), '');
  t = Series.withoutPrefix(t);
  t = t.replaceAll(
      RegExp(r'\s*[:\u2013\u2014-]\s*(a|an)\s+.*\b(novel|novella|memoir|litrpg|gamelit|adventure|story|thriller|romance|mystery|fantasy)\b.*$', caseSensitive: false), '');
  final all = _tokens(t);
  final w = all.where((x) => !_stop.contains(x)).toList();
  return (w.isEmpty ? all : w).join(' ');
}

/// "J.K. Rowling" and "J. K. Rowling", "Matt Dinniman" and "Matthew Dinniman" are one person; Frank and Brian Herbert aren't.
bool sameWriter(String a, String b) {
  final x = _tokens(a), y = _tokens(b);
  if (x.isEmpty || y.isEmpty) return true;
  final xs = x.where((w) => w.length > 1).toSet(), ys = y.where((w) => w.length > 1).toSet();
  if (xs.isNotEmpty && ys.isNotEmpty && (xs.containsAll(ys) || ys.containsAll(xs))) return true;
  return x.last == y.last && x.first[0] == y.first[0] && (x.first.startsWith(y.first) || y.first.startsWith(x.first) || x.first.length == 1 || y.first.length == 1 || x.first.substring(0, math.min(3, x.first.length)) == y.first.substring(0, math.min(3, y.first.length)));
}

/// One book in the results, put together from every catalog that knows it.
class CatBook {
  Ebook e;

  /// The same book in the audiobook catalog, when it's there.
  Ebook? audio;

  /// In a book catalog (not only the audiobook one).
  bool text;
  int year, pages, editions, ratings, sources;
  String series;
  int? number;
  final String key;
  CatBook(this.e, {this.audio, this.text = true, this.year = 0, this.pages = 0, this.editions = 0, this.ratings = 0, this.series = '', this.number})
      : sources = 1,
        key = '${titleKey(e.title)}|${_tokens(e.author).join(' ')}';

  String get title => e.title;
  String get author => e.author;
  bool get english => englishEdition(e);
}

class CatAuthor {
  final String name;
  String key; // Open Library's, for the photo
  int works; // books Open Library lists; 0 when unknown
  int here; // books by this author in these results
  CatAuthor(this.name, {this.key = '', this.works = 0, this.here = 0});
  String get photo => key.isEmpty ? '' : 'https://covers.openlibrary.org/a/olid/$key-M.jpg?default=false';
}

class CatSeries {
  final String name, author;
  final List<CatBook> books;
  const CatSeries(this.name, this.author, this.books);
}

final _aboutRe = RegExp(
    r'\b(unofficial|quiz|quizbook|trivia|study guide|summary|companion|workbook|analysis|movie|journal|notebook|coloring|colouring|cookbook|sparknotes|cliffsnotes|lesson plans?|book club|making of)\b',
    caseSensitive: false);
final _boxRe = RegExp(
    r"\b(collection|collector's|box(ed)? ?set|omnibus|complete series|trilogy|saga|\d+[- ]books?( set)?|four-book|three-book|bundle|books? \d+ ?(-|to|\u2013) ?\d+|novels of)\b",
    caseSensitive: false);

bool isBoxSet(String title) => _boxRe.hasMatch(title) || ','.allMatches(title).length >= 2;
bool isAboutBook(String title) => _aboutRe.hasMatch(title);

/// Puts a catalog entry into the list: into the book it already is, or as a new one.
void addTo(List<CatBook> list, CatBook n) {
  final k = titleKey(n.title);
  for (final b in list) {
    if (titleKey(b.title) != k || !sameWriter(b.author, n.author)) continue;
    b.sources++;
    // Apple's entry has the better cover, release date and description: use it once it's known.
    if (n.text && (!b.text || (n.e.url.startsWith('apple:') && !b.e.url.startsWith('apple:')))) b.e = n.e;
    b.text = b.text || n.text;
    b.audio ??= n.audio;
    if (b.year == 0 || (n.year > 0 && n.year < b.year)) b.year = n.year;
    if (b.pages == 0) b.pages = n.pages;
    b.editions = math.max(b.editions, n.editions);
    b.ratings = math.max(b.ratings, n.ratings);
    if (b.series.isEmpty) b.series = n.series;
    b.number ??= n.number;
    return;
  }
  list.add(n);
}

/// How well a book fits what was typed: 0 (not at all) to 1.
double fit(CatBook b, String q) {
  final want = _tokens(q).where((w) => !_stop.contains(w)).toSet();
  if (want.isEmpty) return titleKey(b.title) == titleKey(q) ? 1 : 0.6;
  final t = _tokens(b.title).toSet();
  final all = {...t, ..._tokens(b.author), ..._tokens(b.series)};
  bool has(Set<String> s, String w) => s.contains(w) || (w.length > 3 && s.any((x) => x.startsWith(w)));
  final hits = want.where((w) => has(all, w)).length / want.length;
  final inTitle = want.where((w) => has(t, w)).length / want.length;
  return math.min(1, hits * 0.7 + inTitle * 0.3);
}

double _score(CatBook b, String q) {
  double lg(int n) => math.log(n + 1) / math.ln2;
  var s = fit(b, q) * 100 + math.min(30, lg(b.ratings) * 2.2) + math.min(30, lg(b.editions) * 4) + math.min(20, 8.0 * (b.sources - 1));
  if (titleKey(b.title) == titleKey(q)) s += 45;
  if (b.title.toLowerCase().startsWith(q.toLowerCase().trim())) s += 10;
  if (isAboutBook(b.title)) s -= 70;
  if (isBoxSet(b.title)) s -= 40;
  if (!b.english) s -= 60;
  return s;
}

/// The order a person expects: the book you typed, the rest of its series in reading order, more by that author,
/// box sets, then everyone else, with quiz books and guides last.
List<CatBook> orderBooks(List<CatBook> all, String q, {SeriesInfo? info, String infoFor = ''}) {
  final wantsBox = isBoxSet(q), wantsAbout = isAboutBook(q);
  final inInfo = <String, int>{
    if (info != null)
      for (var i = 0; i < info.books.length; i++) titleKey(info.books[i].book.title): i
  };
  bool mine(CatBook b) => info != null && inInfo.containsKey(titleKey(b.title)) && sameWriter(b.author, infoFor);
  final list = all.where((b) => fit(b, q) >= 0.5 || mine(b)).toList();
  if (list.isEmpty) return list;
  final sc = {for (final b in list) b: _score(b, q)};
  list.sort((a, b) => sc[b]!.compareTo(sc[a]!));
  final first = list.first;
  final sk = _tokens(first.series).join(' ');
  int tier(CatBook b) {
    if (identical(b, first)) return 0;
    if (isAboutBook(b.title) && !wantsAbout) return 6;
    if (!b.english) return 5;
    final same = sameWriter(b.author, first.author) && first.author.isNotEmpty && b.author.isNotEmpty;
    if (isBoxSet(b.title) && !wantsBox) return same ? 3 : 4;
    if (same && (mine(b) || (sk.isNotEmpty && _tokens(b.series).join(' ') == sk))) return 1;
    return same ? 2 : 4;
  }

  final tiers = {for (final b in list) b: tier(b)};
  double place(CatBook b) => (inInfo[titleKey(b.title)] ?? (b.number != null ? b.number! - 1 : null))?.toDouble() ?? (b.year > 0 ? b.year.toDouble() : 9999);
  list.sort((a, b) {
    final c = tiers[a]!.compareTo(tiers[b]!);
    if (c != 0) return c;
    if (tiers[a] == 1) {
      final d = place(a).compareTo(place(b));
      if (d != 0) return d;
    }
    return sc[b]!.compareTo(sc[a]!);
  });
  return list.take(60).toList();
}

int _int(Object? v) => v is num ? v.round() : 0;
String _first(Object? v) => v is List ? (v.isEmpty ? '' : '${v.first}') : (v == null ? '' : '$v');

CatBook _apple(Ebook e) {
  final h = SeriesHint.parse(e.title);
  return CatBook(e, ratings: AppleBooks.ratings[e.url] ?? 0, series: h?.series ?? '', number: h?.number);
}

/// Open Library's books for a search, with year, printed pages and series.
Future<List<CatBook>> openLibraryBooks(Map<String, String> query) async {
  final u = Uri.https('openlibrary.org', '/search.json', {
    ...query,
    'limit': '50',
    'fields': 'key,title,author_name,author_key,cover_i,first_publish_year,number_of_pages_median,edition_count,series_name',
  });
  final j = jsonDecode(await Net.text(u.toString()));
  final out = <CatBook>[];
  for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) {
    if (d is! Map) continue;
    final key = '${d['key'] ?? ''}', title = '${d['title'] ?? ''}';
    final cover = _int(d['cover_i']), eds = _int(d['edition_count']);
    if (key.isEmpty || title.isEmpty || (cover <= 0 && eds < 3)) continue;
    final author = _first(d['author_name']);
    authorKeys[author.toLowerCase()] = _first(d['author_key']);
    final h = SeriesHint.parse(title);
    final series = _first(d['series_name']).replaceAll(RegExp(r'\s*[#(].*$'), '').trim();
    out.add(CatBook(Ebook(OL.idOf(key), title, author, cover > 0 ? OL.coverUrl(cover) : '', 'ol:$key'),
        year: _int(d['first_publish_year']), pages: _int(d['number_of_pages_median']), editions: eds, series: series.isNotEmpty ? series : (h?.series ?? ''), number: h?.number));
  }
  return out;
}

/// Open Library's key for each author seen in results (for their photo).
final Map<String, String> authorKeys = {};

/// One search. Results fill in as each catalog answers.
class CatalogSearch extends ChangeNotifier {
  final String q;
  final _all = <CatBook>[];
  final _found = <CatAuthor>[]; // authors whose name was typed
  final failed = <String>[];
  int pending = 0;
  SeriesInfo? _info;
  String _infoFor = '';
  List<CatBook> books = const [];
  bool _gone = false;

  CatalogSearch(this.q) {
    final core = <Future<void>>[
      _run('Apple Books', () async => [for (final e in await AppleBooks.search(q)) _apple(e)]),
      _run('Open Library', () => openLibraryBooks({'q': q})),
      _run('the audiobook catalog', () async => [for (final e in await AppleBooks.audiobooks(q)) CatBook(e, audio: e, text: false)]),
    ];
    _authors();
    Future.wait(core).then((_) => _series());
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  void _changed() {
    if (_gone) return;
    books = orderBooks(_all, q, info: _info, infoFor: _infoFor);
    notifyListeners();
  }

  Future<void> _run(String name, Future<List<CatBook>> Function() get) async {
    pending++;
    try {
      for (final b in await get().timeout(const Duration(seconds: 20))) {
        addTo(_all, b);
      }
    } catch (_) {
      failed.add(name);
    }
    pending--;
    _changed();
  }

  Future<void> _authors() async {
    try {
      final j = jsonDecode(await Net.text(Uri.https('openlibrary.org', '/search/authors.json', {'q': q, 'limit': '10'}).toString()).timeout(const Duration(seconds: 15)));
      final want = _tokens(q).toSet();
      for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) {
        if (d is! Map) continue;
        final name = '${d['name'] ?? ''}', works = _int(d['work_count']);
        if (works < 2 || !_tokens(name).toSet().containsAll(want) || _found.any((a) => sameWriter(a.name, name))) continue;
        _found.add(CatAuthor(name, key: '${d['key'] ?? ''}'.split('/').last, works: works));
      }
      _found.sort((a, b) => b.works.compareTo(a.works));
      _changed();
    } catch (_) {}
  }

  /// The top book's series: puts the results in reading order and adds the books of it the catalogs left out.
  Future<void> _series() async {
    if (books.isEmpty || _gone) return;
    final top = books.first;
    if (top.author.isEmpty) return;
    pending++;
    final info = await Series.of(top.title, top.author).timeout(const Duration(seconds: 25)).catchError((_) => null);
    pending--;
    if (info != null && !_gone) {
      _info = info;
      _infoFor = top.author;
      for (var i = 0; i < info.books.length && i < 30; i++) {
        final s = info.books[i];
        addTo(_all, CatBook(s.book, year: s.year < 9999 ? s.year : 0, series: info.name, number: i + 1));
      }
    }
    _changed();
  }

  /// Books for a "Search in" choice: 0 both, 1 ebooks, 2 audiobooks.
  List<CatBook> of(int mode) => switch (mode) {
        1 => books.where((b) => b.text).toList(),
        // The audiobook catalog doesn't have everything. If it didn't answer, every book is worth trying.
        2 => books.any((b) => b.audio != null) ? books.where((b) => b.audio != null).toList() : books,
        _ => books,
      };

  List<CatSeries> get series {
    final m = <String, List<CatBook>>{};
    final names = <String, String>{};
    for (final b in books) {
      if (b.series.isEmpty || isBoxSet(b.title) || !b.english) continue;
      final k = '${_tokens(b.series).join(' ')}|${_tokens(b.author).isEmpty ? '' : _tokens(b.author).last}';
      names.putIfAbsent(k, () => b.series);
      m.putIfAbsent(k, () => []).add(b);
    }
    final out = [for (final k in m.keys) CatSeries(names[k]!, m[k]!.first.author, m[k]!)]..sort((a, b) => b.books.length.compareTo(a.books.length));
    return out;
  }

  List<CatAuthor> get authors {
    final out = [for (final a in _found) CatAuthor(a.name, key: a.key, works: a.works)];
    for (final b in books) {
      if (b.author.isEmpty || !b.english || isAboutBook(b.title)) continue;
      final a = out.where((x) => sameWriter(x.name, b.author)).firstOrNull;
      if (a != null) {
        a.here++;
        if (a.key.isEmpty) a.key = authorKeys[b.author.toLowerCase()] ?? '';
      } else {
        out.add(CatAuthor(b.author, key: authorKeys[b.author.toLowerCase()] ?? '', here: 1));
      }
    }
    return out.take(24).toList();
  }
}

/// Everything by one author, best known first.
Future<List<CatBook>> booksBy(String author) async {
  final all = <CatBook>[];
  Future<void> add(Future<List<CatBook>> f) async {
    try {
      for (final b in await f.timeout(const Duration(seconds: 20))) {
        if (sameWriter(b.author, author)) addTo(all, b);
      }
    } catch (_) {}
  }

  await Future.wait([
    add(AppleBooks.byAuthor(author).then((l) => [for (final e in l) _apple(e)])),
    add(openLibraryBooks({'author': author})),
    add(AppleBooks.audiobooks(author).then((l) => [for (final e in l) CatBook(e, audio: e, text: false)])),
  ]);
  final out = all.where((b) => b.english && !isAboutBook(b.title)).toList();
  final sc = {for (final b in out) b: _score(b, b.title)};
  out.sort((a, b) => sc[b]!.compareTo(sc[a]!));
  return out;
}

/// The words after a copy's "Read by" or "Narrated by", only when its name says so.
String narratorOf(String release) {
  final m = RegExp(r"\b(?:read|narrated|narration)\s+by\s*:?\s+((?:[A-Z][\w.'\u2019-]*)(?:\s+(?:[A-Z][\w.'\u2019-]*)){0,2})").firstMatch(release.replaceAll('_', ' ').replaceAllMapped(RegExp(r'\b(READ|Read|NARRATED|Narrated|Narration)\s+(By|BY|by)\b'), (m) => '${m[1]!.toLowerCase()} by'));
  final n = (m?.group(1) ?? '').replaceAll(RegExp(r'\s+(M4B|MP3|AAC|Unabridged|Abridged|EPUB|Audiobook)\b.*$'), '').trim();
  return n.length < 3 || RegExp(r'^(The|Author|M4B|MP3|Unabridged)$').hasMatch(n) ? '' : n;
}

/// 'Unabridged', 'Abridged', or '' when the name doesn't say.
String abridgedOf(String release) {
  final t = release.toLowerCase();
  if (RegExp(r'\bunabridged\b').hasMatch(t)) return 'Unabridged';
  return RegExp(r'\babridged\b').hasMatch(t) ? 'Abridged' : '';
}
