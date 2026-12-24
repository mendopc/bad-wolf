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
  /// 'Graphic novel' or 'Adaptation' when it's a different work made from the book; '' for the book itself.
  final String kind;
  int year, pages, editions, ratings, sources;
  String series;
  int? number;
  final String key;
  CatBook(this.e, {this.audio, this.text = true, String? kind, this.year = 0, this.pages = 0, this.editions = 0, this.ratings = 0, this.series = '', this.number})
      : sources = 1,
        kind = kind ?? adaptationOf(e.title, e.author, AppleBooks.about[e.url] ?? ''),
        key = '${titleKey(e.title)}|${_tokens(e.author).join(' ')}|${kind ?? adaptationOf(e.title, e.author, AppleBooks.about[e.url] ?? '')}';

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

int _writers(String author) => author.split(RegExp(r'\s*(?:,|&|\band\b)\s*')).where((x) => x.trim().isNotEmpty).length;

/// What kind of adaptation a listing is, or '' for the book itself. A title can say so on its own; a description only
/// counts when somebody besides the author is credited, because plenty of novels mention their own graphic novel.
String adaptationOf(String title, String author, String about) {
  final t = title.toLowerCase();
  if (RegExp(r'\bgraphic (novel|adaptation)\b|\bmanga\b|\bcomics?\b').hasMatch(t)) return 'Graphic novel';
  if (RegExp(r"\b(young readers?'?s? edition|adapted for (young|children)|screenplay|stage play|dramati[sz]ed adaptation)\b").hasMatch(t)) return 'Adaptation';
  if (_writers(author) < 2 || about.isEmpty) return '';
  final d = about.toLowerCase();
  if (RegExp(r'\bgraphic (novel|adaptation)\b|\bmanga\b|\bcomic book\b').hasMatch(d)) return 'Graphic novel';
  return RegExp(r'\b(adapted (and illustrated )?(by|for|from)|adaptation of)\b').hasMatch(d) ? 'Adaptation' : '';
}

/// Puts a catalog entry into the list: into the book it already is, or as a new one.
void addTo(List<CatBook> list, CatBook n) {
  final k = titleKey(n.title);
  for (final b in list) {
    if (b.kind != n.kind || titleKey(b.title) != k || !sameWriter(b.author, n.author)) continue;
    b.sources++;
    // Apple's entry has the better cover, release date and description: use it once it's known. An entry that credits
    // someone extra may be another version of the book, so it never takes over from the plain one.
    final better = n.e.url.startsWith('apple:') && !b.e.url.startsWith('apple:') && _writers(n.author) <= _writers(b.author);
    final plainer = n.e.url.startsWith('apple:') && _writers(n.author) < _writers(b.author);
    if (n.text && (!b.text || better || plainer)) b.e = n.e;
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

/// Series the catalogs don't name, read from the titles: when a book's whole title starts two or more others by the same
/// author ("The Last Kids on Earth", "The Last Kids on Earth and the Zombie Parade"), they belong together.
/// Only the name is taken from this, never a number. Also drops page counts that can't be right (a boxed set's).
void nameFamilies(List<CatBook> all) {
  final real = all.where((b) => b.author.isNotEmpty && b.kind.isEmpty && !isBoxSet(b.title) && !isAboutBook(b.title)).toList();
  for (final b in real) {
    final start = _tokens(editionless(b.title));
    if (start.length < 3) continue; // "Dune" starts too many unrelated titles
    final kin = [
      for (final x in real)
        if (!identical(x, b) && sameWriter(mainAuthor(x.author), mainAuthor(b.author)))
          if (_tokens(x.title) case final t when t.length > start.length && listEquals(t.sublist(0, start.length), start)) x,
    ];
    if (kin.length < 2) continue;
    final known = [b, ...kin].map((x) => x.series).where((s) => s.isNotEmpty).firstOrNull;
    for (final x in [b, ...kin]) {
      if (x.series.isEmpty) x.series = known ?? editionless(b.title);
    }
  }
  final groups = <String, List<CatBook>>{};
  for (final b in real) {
    if (b.series.isNotEmpty && b.pages > 0) groups.putIfAbsent(_tokens(b.series).join(' '), () => []).add(b);
  }
  for (final g in groups.values.where((g) => g.length >= 4)) {
    for (final b in g.toList()) {
      final rest = [for (final x in g) if (!identical(x, b) && x.pages > 0) x.pages]..sort();
      if (rest.length >= 3 && b.pages > rest[rest.length ~/ 2] * 2.5) b.pages = 0;
    }
  }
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
  if (b.kind.isNotEmpty) s -= 45;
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
    if (isBoxSet(b.title) && !wantsBox || b.kind.isNotEmpty) return same ? 3 : 4;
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
    out.add(CatBook(Ebook(OL.idOf(key), title, author, cover > 0 ? OL.coverUrl(cover, title, author) : '', 'ol:$key'),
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
    nameFamilies(_all);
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
    SeriesInfo? info;
    try {
      info = await Series.of(top.title, top.author).timeout(const Duration(seconds: 25));
    } catch (_) {}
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
      if (b.series.isEmpty || isBoxSet(b.title) || !b.english || b.kind.isNotEmpty) continue;
      final k = '${_tokens(b.series).join(' ')}|${_tokens(b.author).isEmpty ? '' : _tokens(b.author).last}';
      names.putIfAbsent(k, () => b.series);
      m.putIfAbsent(k, () => []).add(b);
    }
    final out = [for (final k in m.keys) CatSeries(names[k]!, m[k]!.first.author, m[k]!)]..sort((a, b) => b.books.length.compareTo(a.books.length));
    return out;
  }

  /// The author of the top book first, then whoever wrote most of the results, then people who only share the name typed.
  /// When it's an author who was searched for, they come first.
  List<CatAuthor> get authors => orderAuthors(q, books, _found);
}

List<CatAuthor> orderAuthors(String q, List<CatBook> books, List<CatAuthor> named) {
  final out = <CatAuthor>[];
  final close = books.where((b) => b.author.isNotEmpty && b.english && !isAboutBook(b.title)).toList();
  for (final b in close) {
    // One name per author: "Matt Haig & Fred Fordham" is listed as Matt Haig.
    final name = b.author.split(RegExp(r'\s*(?:&|,(?! ?jr)|\band\b)\s*', caseSensitive: false)).first.trim();
    if (name.isEmpty) continue;
    final a = out.where((x) => sameWriter(x.name, name)).firstOrNull;
    if (a != null) {
      a.here++;
    } else {
      out.add(CatAuthor(name, key: authorKeys[name.toLowerCase()] ?? authorKeys[b.author.toLowerCase()] ?? '', here: 1));
    }
  }
  final top = out.firstOrNull;
  // Somebody with one loosely related book isn't what was searched for.
  final titleHit = {for (final b in close) if (titleKey(b.title) == titleKey(q)) b.author};
  out.removeWhere((a) => a != top && a.here < 2 && !titleHit.any((n) => sameWriter(n, a.name)));
  final rest = out.skip(1).toList()..sort((a, b) => b.here.compareTo(a.here));
  final list = [if (top != null) top, ...rest];
  for (final n in named) {
    final a = list.where((x) => sameWriter(x.name, n.name)).firstOrNull;
    if (a != null) {
      a.works = math.max(a.works, n.works);
      if (a.key.isEmpty) a.key = n.key;
    } else {
      list.add(CatAuthor(n.name, key: n.key, works: n.works));
    }
  }
  // An author's full name was typed, and no book is called that.
  final want = _tokens(q);
  if (want.length >= 2 && titleHit.isEmpty) {
    final i = list.indexWhere((a) => _tokens(a.name).toSet().containsAll(want));
    if (i > 0) list.insert(0, list.removeAt(i));
  }
  return list.take(12).toList();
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

const _languages = {
  'German': ['german', 'deutsch', 'ger', 'deu', 'de'], 'French': ['french', 'francais', 'français', 'fre', 'fra', 'fr'], 'Spanish': ['spanish', 'espanol', 'español', 'castellano', 'spa', 'esp', 'es'], //
  'Italian': ['italian', 'italiano', 'ita', 'it'], 'Portuguese': ['portuguese', 'portugues', 'português', 'por', 'pt', 'ptbr'], 'Dutch': ['dutch', 'nederlands', 'nld', 'nl'], 'Polish': ['polish', 'polski', 'pol', 'pl'],
  'Russian': ['russian', 'rus', 'ru'], 'Swedish': ['swedish', 'swe', 'sv'], 'Danish': ['danish', 'dan', 'dk'], 'Norwegian': ['norwegian', 'nor'], 'Finnish': ['finnish', 'fin', 'fi'], 'Czech': ['czech', 'cze', 'cz'],
  'Hungarian': ['hungarian', 'magyar', 'hun', 'hu'], 'Turkish': ['turkish', 'tur', 'tr'], 'Greek': ['greek', 'gre'], 'Romanian': ['romanian', 'rom', 'ro'], 'Ukrainian': ['ukrainian', 'ukr'], 'Hindi': ['hindi', 'hin'],
  'Japanese': ['japanese', 'jpn'], 'Chinese': ['chinese', 'chi'], 'Korean': ['korean', 'kor'], 'Arabic': ['arabic', 'ara'], 'English': ['english', 'eng', 'en'],
};

/// The language a copy says it's in: what the source gives, else a word or a code in brackets in its name. '' when nothing
/// says. [known] is the book's own title, author and series, so "The Spanish Love Deception" isn't Spanish.
String languageOf(String release, {String given = '', String known = ''}) {
  String? find(String w, bool codes) {
    for (final e in _languages.entries) {
      final i = e.value.indexOf(w);
      if (i >= 0 && (codes || w.length > 4)) return e.key;
    }
    return null;
  }

  final g = given.trim().toLowerCase().split(RegExp(r'[^a-zà-ÿ]+')).where((x) => x.isNotEmpty).firstOrNull;
  if (g != null) return find(g, true) ?? '';
  final own = _tokens(known).toSet();
  for (final m in RegExp(r'[\[(]([^\])]{2,24})[\])]').allMatches(release)) {
    for (final w in m[1]!.toLowerCase().split(RegExp(r'[^a-zà-ÿ]+'))) {
      final l = own.contains(w) ? null : find(w, RegExp('^[A-Z]{2,4}\$').hasMatch(m[1]!.trim()) || w.length > 4);
      if (l != null) return l;
    }
  }
  for (final w in release.toLowerCase().split(RegExp(r'[^a-zà-ÿ]+'))) {
    final l = own.contains(w) ? null : find(w, false);
    if (l != null) return l;
  }
  return '';
}

/// 'Illustrated', '10th anniversary', 'Deluxe'… when the copy's name says so and the book's own title doesn't.
String editionOf(String release, String title) {
  final m = RegExp(r"\b(\d+(?:st|nd|rd|th)[\s._-]+anniversary|anniversary|illustrated|deluxe|collector'?s|revised|expanded|annotated|special[\s._-]+edition|\d+(?:st|nd|rd|th)[\s._-]+edition)\b", caseSensitive: false).firstMatch(release);
  if (m == null || title.toLowerCase().contains(m[1]!.toLowerCase())) return '';
  final t = m[1]!.toLowerCase().replaceAll(RegExp(r'[\s._-]+'), ' ').replaceAll('collectors', "collector's");
  return t[0].toUpperCase() + t.substring(1);
}

/// Which recording an audiobook copy is, from its name.
String recordingOf(String release) {
  final t = release.toLowerCase().replaceAll(RegExp(r'[_.]+'), ' ');
  if (RegExp(r'graphic ?audio|dramati[sz]|full[ -]cast').hasMatch(t)) return 'Dramatized';
  return RegExp(r'\banniversary\b').hasMatch(t) ? 'Anniversary' : 'Regular';
}

final _bookRe = RegExp(r'\.(epub|pdf|mobi|azw3?|kfx|cbz|cbr)$', caseSensitive: false);
final _soundRe = RegExp(r'\.(m4b|mp3|m4a|aac|flac|ogg|opus)$', caseSensitive: false);

/// The books in a pack, by the names of its files: one per ebook, one per .m4b or folder of audio.
List<String> booksInside(List<String> files) {
  String base(String f) => f.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), '');
  final text = {for (final f in files) if (_bookRe.hasMatch(f)) base(f)};
  if (text.isNotEmpty) {
    // The same book as EPUB and MOBI has the same name; "… (retail)" and "… v5" don't matter for counting.
    final by = <String, String>{};
    for (final t in text) {
      by.putIfAbsent((_tokens(t).where((w) => !_noise.contains(w)).toList()..sort()).join(' '), () => t);
    }
    return by.values.toList();
  }
  final sound = files.where(_soundRe.hasMatch).toList();
  final whole = sound.where((f) => f.toLowerCase().endsWith('.m4b')).map(base).toSet();
  if (whole.length > 1) return whole.toList();
  return {
    for (final f in sound)
      if (f.split('/') case final p when p.length > 1)
        RegExp(r'^(cd|disc|disk|part)\s*\d+$', caseSensitive: false).hasMatch(p[p.length - 2]) && p.length > 2 ? p[p.length - 3] : p[p.length - 2],
  }.toList();
}

/// The name in a pack that is this book, or null.
String? insidePack(String title, String author, List<String> names, {String series = ''}) =>
    names.where((n) => fitOf(title, author, n, series: series) == CopyFit.exact).firstOrNull;

final _partRe = RegExp(r'\b(?:part|pt)s?[\s._]*(\d{1,2})(?:[\s._]*(-|&|of)[\s._]*\d{1,2})?\b', caseSensitive: false);

/// 'Part 1' when the name says it's one part of a longer recording; '' for whole books and for "Part 1-2".
String partOf(String release) {
  final m = _partRe.firstMatch(release);
  return m == null || m[2] == '-' || m[2] == '&' ? '' : 'Part ${int.parse(m[1]!)}';
}

// ---------- which book is this audiobook? ----------

/// The ways to read a download's name as "title", each with the words it may also hold (series, brackets).
List<(String, Set<String>)> audioNames(String name) {
  final extra = <String>{};
  var s = stripAsin(Meta.decode(name));
  final open = s.replaceAllMapped(RegExp(r'[(\[{]([^)\]}]*)([)\]}]|$)'), (m) {
    extra.addAll(Meta.words(m[1]!));
    return ' ';
  });
  if (Meta.words(open).isNotEmpty) s = open;
  s = s
      .replaceAll(RegExp(r'\bgraphic[\s._-]*audio\b', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'\b(read|narrated|performed)[\s._]+by[\s._]+[^-\[\]()]+', caseSensitive: false), ' ');
  final noPart = s.replaceAll(_partRe, ' ');
  if (Meta.words(noPart).isNotEmpty) s = noPart;
  s = Meta.clean(s.trim().replaceAll(RegExp(r'(?<=\w)[._]+(?=\w)'), ' '));
  final out = <(String, Set<String>)>[];
  // "Dungeon Crawler Carl 02 - Carl's Doomsday Scenario": the title is what follows the number.
  final n = RegExp(r'^(.*?)\b\d{1,2}\s*[-:\u2013]\s*(\S.{2,})$').firstMatch(s);
  if (n != null) out.add((n[2]!, {...extra, ...Meta.words(n[1]!)}));
  final colon = s.indexOf(':');
  if (colon > 2) out.add((s.substring(0, colon), {...extra, ...Meta.words(s.substring(colon))}));
  out.add((s, extra));
  return out;
}

/// The one of [hits] that this name is clearly about, with its proper title. Every word of the hit's title has to be in the
/// name, and every other word of the name has to be the author, the series, a narrator at the end or a format. Null if unsure.
BookMatch? matchAudio(String name, String author, List<Ebook> hits) {
  if (author == 'In your TorBox') author = '';
  bool near(Set<String> s, String x) => s.contains(x) || s.contains('${x}s') || (x.endsWith('s') && s.contains(x.substring(0, x.length - 1)));
  final odd = RegExp(r'dramati[sz]ed|\bpart \d|\babridged', caseSensitive: false);
  for (final (text, extra) in audioNames(name)) {
    final parts = [for (final x in text.split(RegExp(r'\s+[-\u2013]\s+'))) Meta.words(x)];
    BookMatch? best;
    var top = 0.0;
    for (final h in hits) {
      if (Covers.notTheBook.hasMatch(h.title) && !Covers.notTheBook.hasMatch(name)) continue;
      if (author.trim().isNotEmpty && !Meta.words(author).any((w) => w.length > 2 && Meta.words(h.author).contains(w))) continue;
      final title = Series.shortTitle(editionless(h.title));
      final want = Meta.words(title), by = Meta.words(h.author);
      if (want.isEmpty) continue;
      final known = {...want, ...by, ...extra, ...Meta.words(h.title), ...Meta.words(author)};
      // "Title - Author - Someone": what comes after the author is a narrator or a note.
      final have = <String>{};
      for (final p in parts) {
        final whole = want.every((w) => near(have, w));
        have.addAll(p);
        if (whole && by.any((w) => w.length > 2 && p.contains(w))) break;
      }
      if (!want.every((w) => near(have, w))) continue;
      if (have.any((w) => !near(known, w) && !_noise.contains(w) && !RegExp(r'^\d+(kbps|kbs|k|khz|bit|mb|gb)?$').hasMatch(w))) continue;
      final score = want.length.toDouble() + (by.any(have.contains) ? 1 : 0) - (odd.hasMatch(h.title) && !odd.hasMatch(name) ? 0.5 : 0);
      if (score > top) {
        top = score;
        best = BookMatch(title, h.author, h.cover);
      }
    }
    if (best != null) return best;
  }
  return null;
}

// ---------- is this file the book that was picked? ----------

enum CopyFit { exact, pack, other }

const _noise = {
  'epub', 'pdf', 'mobi', 'azw', 'azw3', 'kfx', 'prc', 'fb2', 'djvu', 'cbz', 'cbr', 'm4b', 'mp3', 'm4a', 'aac', 'flac', 'ogg', 'opus', 'kbps', 'kbs', 'vbr', //
  'retail', 'ebook', 'ebooks', 'audiobook', 'audiobooks', 'audio', 'en', 'eng', 'english', 'us', 'uk', 'abridged', 'unabridged', 'web', 'scan', 'ocr', 'hq',
  'repack', 'proper', 'revised', 'expanded', 'updated', 'reissue', 'paperback', 'hardcover', 'kindle', 'mp', 'read', 'narrated', 'pack', 'multi', 'format',
  'formats', 'fiction', 'nonfiction', 'vo', 'trilogy', 'series', 'saga', 'collection', 'complete', 'box', 'set', 'boxed', 'books', 'book', 'omnibus', 'vol',
  'volume', 'edition', 'novel', 'novels', 'full', 'cast', 'dramatization', 'dramatized', 'illustrated', 'anniversary', 'deluxe', 'special', 'original',
  'chapterised', 'chapterized', 'adaptation', 'dramatised', 'or', 'on', 'for', 'with', 'de', 'la', 'le',
};

final _manyRe = RegExp(
    r'\b(\d+\s*(books|epubs|novels|tomos|audiobooks)|(books?|vols?|volumes?|t|tomes?|#)\s*\d{1,2}\s*(-|\u2013|to|&)\s*#?\d{1,2}|(?<![\d-])0?1\s*(-|\u2013|to)\s*\d{1,2}(?![\d-])|box(ed)?\s*set|omnibus|trilogy|duology|saga|collection|bundle|complete(?!\s*(and|&|\+)?\s*unabridged)|series pack|pack)\b',
    caseSensitive: false);

/// Whether a copy is the book that was picked, a pack of several books, or something else (or too unclear to tell).
/// The same rules the addon uses: every word of the title is there, and every other word is the author, a format,
/// a year, a narrator, or the series (anywhere when [series] is known, otherwise only in front of a book number).
CopyFit fitOf(String title, String author, String release, {bool pack = false, String series = ''}) {
  // "(Graphic Audio)" and "Part 1-2" describe the recording, unless the part is in the book's own name ("Henry IV, Part 1").
  release = release.replaceAll(RegExp(r'\bgraphic[\s._-]*audio\b', caseSensitive: false), ' ');
  if (!_partRe.hasMatch(title)) release = release.replaceAll(_partRe, ' ');
  final tight = release.replaceAllMapped(RegExp(r"([a-z])[_.]s\b", caseSensitive: false), (m) => '${m[1]}s');
  // The book's own title may say "Collection" or "Trilogy": that doesn't make it a pack.
  var rest = ' ${tight.replaceAll(RegExp(r'[_.]+'), ' ')} ';
  for (final w in _tokens(title)) {
    rest = rest.replaceFirst(RegExp('\\b${RegExp.escape(w)}\\b', caseSensitive: false), ' ');
  }
  final many = pack || _manyRe.hasMatch(rest);
  if (many && !isBoxSet(title)) return CopyFit.pack;
  List<String> w(String s) => _tokens(s).where((x) => !_stop.contains(x)).toList();
  final want = w(Series.shortTitle(title));
  if (want.isEmpty) return CopyFit.exact;
  final cleaned = tight
      .replaceAll(RegExp(r'[(\[][^)\]]*\b(read|narrated|performed)\s+by\b[^)\]]*[)\]]', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'\b(read|narrated|performed)\s+by\s+[^-\[\]()]+', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'[(\[][^)\]]*\d[^)\]]*[)\]]'), ' ')
      // a name cut off in the middle of its brackets: "A Court of Mist and Fury (A Court of Thorns and"
      .replaceFirst(RegExp(r'(?<=\S.*)[(\[][^)\]]*$'), ' ');
  final got = w(cleaned);
  bool near(Set<String> s, String x) => s.contains(x) || s.contains('${x}s') || (x.endsWith('s') && s.contains(x.substring(0, x.length - 1)));
  if (!want.every((x) => near(got.toSet(), x))) return CopyFit.other;
  final a = w(author);
  final names = {...a, a.where((x) => x.length == 1).join(), for (final x in a) x[0]}..remove(''); // "M. Brallier" too
  final own = {...w(title), ...w(series)};
  bool extra(String x) => !near(own, x) && !near(names, x) && !_noise.contains(x) && !RegExp(r'^\d+(st|nd|rd|th|kbps|kbs|k|khz|bit|mb|gb)?$').hasMatch(x);
  if (!got.any(extra)) return CopyFit.exact;
  for (var at = 1; at + want.length <= got.length; at++) {
    if (![for (var k = 0; k < want.length; k++) near({got[at + k]}, want[k])].every((x) => x)) continue;
    final before = got.take(at).where((x) => !near(names, x) && !_noise.contains(x)).toList();
    if (before.isNotEmpty && RegExp(r'^\d{1,2}$').hasMatch(before.last) && !got.skip(at + want.length).any(extra)) return CopyFit.exact;
  }
  return CopyFit.other;
}
