import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'catalog.dart';
import 'data.dart';
import 'packs.dart';
import 'importer.dart';
import 'library.dart';
import 'player.dart';
import 'reader.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- sources from addons (ADDONS.md: sources/{type}/{id}.json) ----------
//
// Shown on a book's page. Nothing runs until the reader taps one:
//   epub          downloads to this device
//   html          reads online
//   audio         plays the addon's chapters
//   magnet/torrent sends it to TorBox, waits for TorBox, then downloads the book to this device

/// The id an addon expects for a book: its own id for its own items, otherwise the built-in kind.
String sourceIdFor(Addon a, Ebook e) {
  if (e.url.startsWith('addon:')) {
    final rest = e.url.substring(6);
    final i = rest.indexOf(':');
    if (i > 0 && rest.substring(0, i) == a.id) return rest.substring(i + 1);
    return e.url;
  }
  if (e.url.startsWith('ia:') || e.url.startsWith('ol:') || e.url.startsWith('apple:')) return e.url;
  return 'pg:${e.id}';
}

String _sourceNote(AddonSource s) => switch (s.kind) {
      'magnet' || 'torrent' => 'Sends to your TorBox, then downloads to this phone',
      'nzb' => 'Sends to your TorBox Usenet, then downloads to this phone',
      'epub' => 'Downloads to this phone',
      'html' => 'Read online',
      'audio' => 'Streams ${s.chapters.length} chapter${s.chapters.length == 1 ? '' : 's'}',
      _ => s.kind,
    };

// ---------- ranking: most likely to be on the phone soonest, first ----------

enum Speed { instant, owned, usenet, fast, ok, slow }

class RankedSource {
  final AddonSource src;
  final Speed speed;
  final double score;
  final int? ownedId; // already finished in the user's TorBox
  final List<String> from; // every place that listed this copy
  const RankedSource(this.src, this.speed, this.score, {this.ownedId, this.from = const []});
}

/// Below this many seeders a torrent that TorBox doesn't already have is usually slow or never finishes.
const minSeeders = 3;

double _formatPenalty(AddonSource s) {
  final f = s.format.isNotEmpty ? s.format : _guessFormat('${s.detail} ${s.name} ${s.release}');
  if (RegExp(r'\[pack\]|\b\d+\s*(books|epubs|novels)\b', caseSensitive: false).hasMatch('${s.detail} ${s.name}')) return 12.0;
  if (f == 'Kindle') return 10.0; // opens fine (converted to EPUB on the phone), but EPUB and PDF come first
  if ((s.size ?? 0) > 150e6 && f != 'M4B' && f != 'MP3') return 20.0; // packs
  return switch (f) { 'EPUB' || 'M4B' => 0.0, 'PDF' || 'MP3' => 6.0, 'Comic' => 18.0, _ => 12.0 };
}

String _guessFormat(String t) {
  final n = t.toLowerCase();
  if (RegExp(r'\bepubs?\b').hasMatch(n)) return 'EPUB';
  if (RegExp(r'\bpdfs?\b').hasMatch(n)) return 'PDF';
  if (RegExp(r'\b(azw3?|mobi|kfx)\b').hasMatch(n)) return 'Kindle';
  if (RegExp(r'\b(cbz|cbr)\b').hasMatch(n)) return 'Comic';
  if (RegExp(r'\bm4b\b').hasMatch(n)) return 'M4B';
  if (RegExp(r'\bmp3\b').hasMatch(n)) return 'MP3';
  if (RegExp(r'\b(flac|m4a|aac|ogg|opus)\b').hasMatch(n)) return 'Audio';
  return '';
}

/// Sorts sources by how soon they'll be readable: already in your TorBox, then cached in TorBox,
/// then direct files, then torrents by seeders and format. Slow torrents go in the second list.
(List<RankedSource>, List<RankedSource>) rankWith(List<AddonSource> list, Set<String> cached, Map<String, int> owned) {
  final good = <RankedSource>[], slow = <RankedSource>[];
  final places = <String, List<String>>{};
  for (final s in list) {
    // The same torrent from two indexers: keep the first (they're identical once in TorBox) and list both places.
    final k = s.infoHash.isNotEmpty ? s.infoHash : '${s.release}|${s.size}|${s.indexer}';
    final had = places[k];
    if (had != null) {
      if (!had.contains(s.indexer)) had.add(s.indexer);
      continue;
    }
    final from = places[k] = [s.indexer];
    final pen = _formatPenalty(s);
    if (s.usenet) {
      // Usenet doesn't depend on seeders and is usually quick: above any torrent TorBox still has to fetch,
      // below copies that are already in (or cached by) TorBox, which are ready right away.
      good.add(RankedSource(s, Speed.usenet, 90 - pen, from: from));
    } else if (!s.toTorBox) {
      good.add(RankedSource(s, Speed.instant, 100 - pen, from: from));
    } else if (owned.containsKey(s.infoHash)) {
      good.add(RankedSource(s, Speed.owned, 120 - pen, ownedId: owned[s.infoHash], from: from));
    } else if (cached.contains(s.infoHash)) {
      good.add(RankedSource(s, Speed.instant, 100 - pen, from: from));
    } else {
      final seeds = s.seeders;
      final score = s.score ?? ((math.log(math.min(seeds ?? 0, 30) + 1) / math.ln2) * 10 - pen);
      final speed = seeds == null ? Speed.ok : seeds >= 15 ? Speed.fast : seeds >= minSeeders ? Speed.ok : Speed.slow;
      (speed == Speed.slow ? slow : good).add(RankedSource(s, speed, score, from: from));
    }
  }
  int by(RankedSource a, RankedSource b) => b.score.compareTo(a.score);
  good.sort(by);
  slow.sort(by);
  return (good, slow);
}

/// Copies from every addon, filled in as each addon answers instead of waiting for the slowest one.
/// Each time copies arrive they're re-sorted; TorBox's "already have it" check runs for just the new ones.
class SourceFeed extends ChangeNotifier {
  final _all = <AddonSource>[];
  final _cached = <String>{};
  final _checked = <String>{};
  var _owned = <String, int>{};
  int pending = 0;
  int _asked = 0, _errors = 0;

  /// What the last search for this book found, until (and next to) what this one finds.
  final _past = <AddonSource>[];
  DateTime? pastAt;
  String _pastKey = '';

  /// A line about copies that come from an earlier search, or ''.
  String get pastNote {
    final at = pastAt;
    if (at == null || _past.isEmpty) return '';
    final age = Past.ago(at);
    if (pending > 0) return _all.isEmpty ? 'Showing what was found $age while it checks again.' : '';
    return _asked > 0 && _errors == _asked ? "Your PC didn't answer, so this is what was found $age. Usenet copies need the PC." : '';
  }


  /// No addon answered at all (the PC it runs on is off, or the phone is on another network).
  bool get unreachable => pending == 0 && _asked > 0 && _errors == _asked && _all.isEmpty && _past.isEmpty;
  List<Stream<List<AddonSource>>> Function()? _again;

  bool get canRetry => _again != null;

  /// The audiobook search has been started (or was part of this from the beginning).
  bool get audioAsked => _more == null;
  DateTime started = DateTime.now();

  /// Asks every addon once more.
  void retry() {
    final a = _again;
    if (a == null || pending > 0) return;
    _asked = _errors = 0;
    started = DateTime.now();
    a().forEach(_listen);
    notifyListeners();
  }

  List<Stream<List<AddonSource>>> Function(List<String> names)? _only;

  /// Asks only the places that failed or were too slow.
  void retryFailed() {
    final names = [...health.failed, ...health.slow];
    if (names.isEmpty || pending > 0) return;
    if (_only == null) return retry();
    started = DateTime.now();
    _only!(names).forEach(_listen);
    notifyListeners();
  }

  List<RankedSource> good = const [], slow = const [];

  /// True on an audiobook's page: copies that give no other clue are taken to be audiobooks.
  final bool audio;

  /// How the indexers are doing, when the addon says so.
  final SourceHealth health;

  /// The extra audiobook search, run once when it's first wanted.
  List<Stream<List<AddonSource>>> Function()? _more;

  SourceFeed(List<Stream<List<AddonSource>>> jobs, {this.audio = false, SourceHealth? health, List<Stream<List<AddonSource>>> Function()? audioJobs})
      : health = health ?? SourceHealth(),
        _more = audioJobs {
    final key = Store.apiKey;
    if (key.isNotEmpty) {
      TorBox.ownedReady(key).timeout(const Duration(seconds: 15)).then((o) {
        _owned = o;
        _rerank();
      }).catchError((_) {});
    }
    jobs.forEach(_listen);
  }

  /// Every copy of one book: the ebook search, and the audiobook search too ([audioToo] now, otherwise when it's asked for).
  factory SourceFeed.book(Ebook e, {bool audioToo = false}) {
    final health = SourceHealth();
    List<Stream<List<AddonSource>>> jobs(String type, [List<String> only = const []]) => Addons.sourceJobs(type, (a) => sourceIdFor(a, e), e.title, e.author, health: health, only: only);
    final f = SourceFeed([...jobs('ebook'), if (audioToo) ...jobs('audiobook')], health: health, audioJobs: audioToo ? null : () => jobs('audiobook'))
      .._again = (() => [...jobs('ebook'), ...jobs('audiobook')])
      .._only = (names) => [...jobs('ebook', names), ...jobs('audiobook', names)];
    f._recall('${titleKey(e.title)}|${Meta.words(e.author).lastOrNull ?? ''}');
    return f;
  }

  void _recall(String key) {
    _pastKey = key;
    final p = Past.of(key);
    if (p == null) return;
    pastAt = p.$1;
    _past.addAll(p.$2);
    _rerank();
    _checkCached(_past);
  }

  // Results of the last few books opened from Search, so closing and reopening one doesn't search again.
  static final _recent = <String, SourceFeed>{};
  static SourceFeed cachedFor(String key, Ebook e, {bool audioToo = false}) {
    var f = _recent.remove(key);
    // One that came back with nothing is worth asking again (the PC may have been off).
    if (f == null || (f.pending == 0 && f._all.isEmpty)) f = SourceFeed.book(e, audioToo: audioToo);
    _recent[key] = f;
    if (_recent.length > 12) _recent.remove(_recent.keys.first);
    if (audioToo) f.askAudio();
    return f;
  }

  void askAudio() {
    final m = _more;
    _more = null;
    if (m == null) return;
    if (pending == 0) started = DateTime.now();
    m().forEach(_listen);
    // Asked while a page is being drawn: tell it afterwards.
    scheduleMicrotask(notifyListeners);
  }

  void _listen(Stream<List<AddonSource>> j) {
    pending++;
    _asked++;
    var done = false;
    late final StreamSubscription<List<AddonSource>> sub;
    Timer? limit;
    void finish() {
      if (done) return;
      done = true;
      limit?.cancel();
      pending--;
      if (pending == 0 && _pastKey.isNotEmpty && _all.isNotEmpty) Past.save(_pastKey, [for (final r in [...good, ...slow]) r.src]);
      notifyListeners();
    }

    sub = j.listen((l) {
      if (l.isEmpty) return notifyListeners(); // only news about the indexers
      _all.addAll(l);
      _rerank();
      _checkCached(l);
    }, onError: (_) {
      _errors++;
      finish();
    }, onDone: finish, cancelOnError: true);
    _subs.add(sub);
    // Slow indexers get most of two minutes; whatever was sent by then stays.
    limit = Timer(const Duration(seconds: 110), () {
      sub.cancel();
      finish();
    });
  }

  final _subs = <StreamSubscription<List<AddonSource>>>[];

  /// Hangs up on everything still being asked.
  void stop() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    pending = 0;
  }

  void _checkCached(List<AddonSource> l) {
    final key = Store.apiKey;
    final hashes = l.where((s) => s.toTorBox && s.infoHash.isNotEmpty && _checked.add(s.infoHash)).map((s) => s.infoHash).toSet();
    if (key.isEmpty || hashes.isEmpty) return;
    TorBox.cached(key, hashes).timeout(const Duration(seconds: 25)).then((c) {
      if (c.isEmpty) return;
      _cached.addAll(c);
      _rerank();
    }).catchError((_) {});
  }

  void _rerank() {
    final r = rankWith([
      for (final s in [..._all, ..._past])
        // TorBox has said which files are inside: that beats what the release name does or doesn't say.
        switch (s.formats.isEmpty && s.infoHash.isNotEmpty ? formatsIn(TorBox.filesOf[s.infoHash] ?? const []) : const <String>[]) {
          final f when f.isNotEmpty => s.withFormats(f),
          _ => s,
        }
    ], _cached, _owned);
    good = r.$1;
    slow = r.$2;
    notifyListeners();
  }
}

/// What earlier searches found, kept on this phone: shown right away next time, and when the PC is off.
class Past {
  static File _file(String key) => File('${Store.docs}/past/${base64Url.encode(utf8.encode(key)).replaceAll('=', '')}.json');

  static String ago(DateTime at) {
    final m = DateTime.now().difference(at).inMinutes;
    if (m < 2) return 'just now';
    if (m < 60) return '$m minutes ago';
    if (m < 120) return 'an hour ago';
    if (m < 24 * 60) return '${m ~/ 60} hours ago';
    return m < 48 * 60 ? 'yesterday' : '${m ~/ (24 * 60)} days ago';
  }

  static (DateTime, List<AddonSource>)? of(String key) {
    try {
      final f = _file(key);
      if (!f.existsSync()) return null;
      final j = jsonDecode(f.readAsStringSync()) as Map;
      final at = DateTime.fromMillisecondsSinceEpoch(j['at'] as int);
      final age = DateTime.now().difference(at);
      if (age.inDays > 60) return null;
      final out = <AddonSource>[];
      for (final x in j['s'] as List) {
        final s = AddonSource.fromJson(x as Map);
        // The addon forgets its own links after a few hours; a torrent's hash works for good.
        if (age.inHours < 5 || s.kind == 'magnet') {
          out.add(s);
        } else if (s.kind == 'torrent' && s.infoHash.length == 40) {
          out.add(AddonSource.fromJson({...x, 'k': 'magnet', 'u': 'magnet:?xt=urn:btih:${s.infoHash}&dn=${Uri.encodeComponent(s.release)}'}));
        }
      }
      return out.isEmpty ? null : (at, out);
    } catch (_) {
      return null;
    }
  }

  static void save(String key, List<AddonSource> l) {
    () async {
      try {
        final f = _file(key);
        await f.parent.create(recursive: true);
        await f.writeAsString(jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 's': [for (final s in l.where((s) => s.toTorBox || s.usenet).take(60)) s.toJson()]}));
        // Keep the last few hundred books.
        final all = await f.parent.list().where((x) => x is File).cast<File>().toList();
        if (all.length > 300) {
          final when = {for (final x in all) x.path: await x.lastModified()};
          all.sort((a, b) => when[a.path]!.compareTo(when[b.path]!));
          for (final x in all.take(all.length - 250)) {
            await x.delete();
          }
        }
      } catch (_) {}
    }();
  }
}

/// A copy chosen for a book: the file itself, or a pack that has the book [inside].
class Copy {
  final RankedSource r;
  final bool inside;
  final int books; // in the pack
  const Copy(this.r, {this.inside = false, this.books = 0});
  bool get ready => r.speed == Speed.owned || r.speed == Speed.instant;

  /// How soon, what it is and how big: only what its source or its files say.
  String get why {
    final f = r.src.formats.isNotEmpty ? r.src.formats.first : _plainFormat(_kindOf(r.src, false).$2);
    return [_speedLabel(r).$1, f, if (inside) 'inside a $books-book pack' else copySize(r.src.size)].where((x) => x.isNotEmpty).join('  \u00b7  ');
  }

  Map<String, dynamic> toJson() => {'s': r.src.toJson(), 'sp': r.speed.name, 'o': r.ownedId, 'i': inside, 'b': books};
  static Copy fromJson(Map j) => Copy(RankedSource(AddonSource.fromJson(j['s'] as Map), Speed.values.byName('${j['sp']}'), 0, ownedId: j['o'] as int?), inside: j['i'] == true, books: (j['b'] ?? 0) as int);
}

/// The copies that are clearly this book in English, best first: ready ones, then packs that hold it, then the rest.
/// Shortened recordings, single parts, other languages and names that leave room for doubt are not in here.
List<Copy> copiesOf(SourceFeed f, {required String title, required String author, String series = '', bool audio = false, bool broken = false}) {
  final out = <(int, int, Copy)>[];
  var i = 0;
  for (final r in [...f.good, ...f.slow]) {
    i++;
    final s = r.src;
    if (!(s.toTorBox || s.usenet || (s.kind == 'epub' && !audio)) || _kindOf(s, f.audio).$1 != audio) continue;
    if (!const {'', 'English'}.contains(languageOf(s.release, given: s.language, known: '$title $author $series'))) continue;
    if (!broken && BadCopies.has(s)) continue; // it already failed in TorBox
    if (abridgedOf(s.release) == 'Abridged' || (partOf(s.release).isNotEmpty && partOf(title).isEmpty)) continue;
    final fit = fitOf(title, author, s.release, series: series, pack: s.pack || s.detail.startsWith('Series pack'));
    Copy? c;
    if (fit == CopyFit.exact) c = Copy(r);
    if (fit == CopyFit.pack) {
      final books = booksInside(s.files.isNotEmpty ? s.files : (TorBox.filesOf[s.infoHash] ?? const []));
      if (insidePack(title, author, books, series: series) != null) c = Copy(r, inside: true, books: books.length);
    }
    if (c == null) continue;
    final odd = audio && recordingOf(s.release) == 'Dramatized' ? 1 : 0;
    out.add(((c.ready ? 0 : (r.speed == Speed.slow ? 40 : 20)) + (c.inside ? 5 : 0) + odd, i, c));
  }
  out.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  return [for (final x in out.take(6)) x.$3];
}

/// Sends a copy to TorBox and says which download it became.
Future<(String, int)> sendCopy(AddonSource s, String title) async {
  final key = Store.apiKey;
  final kind = s.usenet ? 'usenet' : 'torrents';
  int? id;
  if (s.usenet) {
    final r = await Net.client.get(Uri.parse(s.url), headers: Net.ua).timeout(const Duration(seconds: 45));
    if (r.statusCode >= 400) {
      var why = 'HTTP ${r.statusCode}';
      try {
        why = (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['error']?.toString() ?? why;
      } catch (_) {}
      throw Exception("your indexer didn't give the file: $why");
    }
    id = await TorBox.addNzbFile(key, r.bodyBytes, title);
  } else {
    id = s.kind == 'magnet' ? await TorBox.addMagnet(key, s.url) : await TorBox.addTorrentFile(key, await Net.bytes(s.url), title);
  }
  id ??= await _findSent(kind, title);
  if (id == null) throw Exception("TorBox took it but didn't say where it is. Look in Downloads");
  return (kind, id);
}

/// The file in a download that is this book: the only book there, or in a pack the one whose name says so.
TbFile? bookFileFor(List<TbFile> files, Pick p, {bool inside = false}) {
  final books = files.where((f) => _isBook(f.name)).toList()..sort((a, b) => _bookRank(a.name).compareTo(_bookRank(b.name)));
  if (books.isEmpty) return null;
  final each = splitPack(books);
  final mine = each.where((x) => fitOf(p.title, p.author, x.file.name.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), ''), series: p.series) == CopyFit.exact).toList();
  if (mine.length == 1) return mine.first.file;
  if (inside || isPackDownload(books, books.first.downloadName)) return null;
  return each.isNotEmpty ? each.first.file : books.first;
}

Future<Ebook> importAny(List<int> bytes, String name) => _import(bytes, name);

/// Every copy found for a book. Hidden when no addon offers sources.
Widget addonSourcesSection(BuildContext context, SourceFeed? feed,
    {required String title, required String author, required String cover, DateTime? notOutUntil, bool audioOnly = false, bool startAudio = false, int pages = 0, Future<SeriesInfo?>? series, String inSeries = '', double? number}) {
  if (feed == null) return const SizedBox.shrink();
  return FutureBuilder<SeriesInfo?>(
    future: series,
    builder: (context, s) => CopiesPanel(feed,
        title: title, author: author, cover: cover, series: inSeries.isNotEmpty ? inSeries : (s.data?.name ?? ''), number: number ?? s.data?.books.where((b) => b.current).firstOrNull?.number, notOutUntil: notOutUntil, audioOnly: audioOnly, startAudio: startAudio, pages: pages),
  );
}

/// The copies of one book: the best ebook, the best audiobook and the best series pack, each with one button.
/// Everything else that was found waits behind "All copies", with filters.
class CopiesPanel extends StatefulWidget {
  final SourceFeed feed;
  final String title, author, cover;
  final String series; // '' when unknown
  final num? number;
  final String audioCover; // the audiobook's own cover, when it has one
  final DateTime? notOutUntil;

  /// Only audiobook copies ("Find the audiobook").
  final bool audioOnly;
  final bool startAudio;

  /// The kind was already picked before the book was opened: don't ask again, just offer the other kind as a link.
  final bool settled;
  final int pages; // of the printed book, 0 when unknown

  /// Only packs of the series, to choose several books from.
  final bool packsOnly;
  const CopiesPanel(this.feed,
      {super.key,
      required this.title,
      required this.author,
      required this.cover,
      this.series = '',
      this.number,
      this.audioCover = '',
      this.notOutUntil,
      this.audioOnly = false,
      this.startAudio = false,
      this.settled = false,
      this.packsOnly = false,
      this.pages = 0});
  @override
  State<CopiesPanel> createState() => _CopiesPanelState();
}

/// Copies with the same name, format and size (within a few percent) are one entry: the quickest stands for the rest.
List<List<RankedSource>> groupCopies(List<RankedSource> list) {
  final out = <List<RankedSource>>[];
  String name(RankedSource r) => (Meta.words(r.src.release).toList()..sort()).join(' ');
  for (final r in list) {
    final n = name(r), a = r.src.size ?? 0;
    final g = out.where((g) {
      final b = g.first.src.size ?? 0;
      return a > 0 && b > 0 && (a - b).abs() <= math.max(a, b) * 0.04 && g.first.src.format == r.src.format && name(g.first) == n;
    }).firstOrNull;
    g == null ? out.add([r]) : g.add(r);
  }
  return out;
}

/// What a pack holds, as far as its file names tell. [name] is the file that is this book.
class PackLook {
  final List<String> books;
  final String? name;
  const PackLook(this.books, this.name);
  bool get known => books.isNotEmpty;
}

class _CopiesPanelState extends State<CopiesPanel> {
  static const _step = 8;
  late bool audio = widget.audioOnly || widget.startAudio || widget.feed.audio;
  late bool all = widget.packsOnly; // the full list is open
  int via = 0; // 0 all, 1 torrents, 2 usenet
  String source = '', format = '', recording = '';
  bool ready = false, packs = false, others = false;
  int show = _step;

  /// Both kinds are shown, each with its best copy.
  bool get _both => !widget.audioOnly && !widget.settled && !widget.feed.audio;

  @override
  void initState() {
    super.initState();
    packs = widget.packsOnly;
    if (audio || _both) widget.feed.askAudio();
  }

  void _set(VoidCallback f) => setState(() {
        f();
        show = _step;
      });

  void _clear() => _set(() {
        via = 0;
        ready = false;
        source = format = '';
      });

  void _kind(bool a) {
    if (a) widget.feed.askAudio();
    _set(() {
      audio = a;
      source = format = '';
      others = false;
      packs = widget.packsOnly;
    });
  }

  static bool _isReady(RankedSource r) => r.speed == Speed.owned || r.speed == Speed.instant;

  List<String> _formats(RankedSource r) {
    if (r.src.formats.isNotEmpty) return r.src.formats;
    final f = _plainFormat(_kindOf(r.src, widget.feed.audio).$2);
    return f.isEmpty ? const [] : [f];
  }

  CopyFit _fit(RankedSource r) => fitOf(widget.title, widget.author, r.src.release, series: widget.series, pack: r.src.pack || r.src.detail.startsWith('Series pack'));

  final _looks = <String, PackLook>{};
  PackLook _look(RankedSource r) {
    final files = r.src.files.isNotEmpty ? r.src.files : (TorBox.filesOf[r.src.infoHash] ?? const <String>[]);
    if (files.isEmpty) return const PackLook([], null);
    return _looks['${r.src.infoHash}|${r.src.url}|${files.length}|${widget.series}'] ??= () {
      final books = booksInside(files);
      return PackLook(books, insidePack(widget.title, widget.author, books, series: widget.series));
    }();
  }

  String _lang(RankedSource r) => languageOf(r.src.release, given: r.src.language, known: '${widget.title} ${widget.author} ${widget.series}');

  /// The copy to offer first. The list is already in order of how soon each is ready; other languages, shortened
  /// recordings, single parts and copies that may never finish only win when there's nothing else.
  RankedSource? _bestOf(List<RankedSource> l) {
    int off(RankedSource r) =>
        (const {'', 'English'}.contains(_lang(r)) ? 0 : 8) + (abridgedOf(r.src.release) == 'Abridged' ? 4 : 0) + (partOf(r.src.release).isNotEmpty && partOf(widget.title).isEmpty ? 4 : 0) + (r.speed == Speed.slow ? 2 : 0) + (BadCopies.has(r.src) ? 16 : 0);
    RankedSource? best;
    for (final r in l) {
      if (best == null || off(r) < off(best)) best = r;
    }
    return best;
  }

  bool _passes(RankedSource r) =>
      !(via == 1 && !r.src.toTorBox) &&
      !(via == 2 && !r.src.usenet) &&
      !(ready && !_isReady(r)) &&
      !(source.isNotEmpty && !r.from.contains(source)) &&
      !(format.isNotEmpty && !_formats(r).contains(format));

  Widget _chip(String label, bool on, VoidCallback onTap, {IconData? icon, IconData? end}) => Semantics(
        button: true,
        selected: on,
        child: Material(
          color: on ? C.accentDim : C.bg,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: on ? C.accent : C.stroke)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 16, color: on ? C.accent : C.muted), const SizedBox(width: 6)],
                Text(label, style: TextStyle(color: on ? C.accent : C.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                if (end != null) ...[const SizedBox(width: 4), Icon(end, size: 16, color: on ? C.accent : C.muted)],
              ]),
            ),
          ),
        ),
      );

  /// Format, how it comes, and where it was found, with how many copies each choice leaves.
  Future<void> _filters(List<RankedSource> list) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(builder: (ctx, redraw) {
          int n(bool Function(RankedSource) f) => list.where(f).length;
          final sources = {for (final r in list) ...r.from}.toList()..sort((a, b) => n((r) => r.from.contains(b)).compareTo(n((r) => r.from.contains(a))));
          Widget part(String t, List<Widget> chips) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t, style: const TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: chips),
                ]),
              );
          void pick(VoidCallback f) {
            _set(f);
            redraw(() {});
          }

          final torrents = n((r) => r.src.toTorBox), usenet = n((r) => r.src.usenet);
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
              child: ListView(shrinkWrap: true, children: [
                sheetHead('Filters'),
                if (torrents > 0 && usenet > 0)
                  part('Comes as', [
                    pickChip('Any', via == 0, () => pick(() => via = 0)),
                    pickChip('Torrent ($torrents)', via == 1, () => pick(() => via = 1)),
                    pickChip('Usenet ($usenet)', via == 2, () => pick(() => via = 2)),
                  ]),
                part('Found on', [
                  pickChip('Anywhere', source.isEmpty, () => pick(() => source = '')),
                  for (final s in sources) pickChip('$s (${n((r) => r.from.contains(s))})', source == s, () => pick(() => source = s)),
                ]),
                Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                    child: PillButton('Show ${list.where(_passes).length} ${list.where(_passes).length == 1 ? 'copy' : 'copies'}', primary: true, onTap: () => Navigator.pop(ctx))),
              ]),
            ),
          );
        }),
      );

  Widget _group(List<RankedSource> g, {bool pack = false}) => _CopyGroup(g,
      key: ValueKey('${g.first.src.url}|${g.first.src.infoHash}'),
      builder: (r, first) => CopyCard(r,
          title: widget.title,
          author: widget.author,
          cover: widget.cover,
          audioPage: widget.feed.audio,
          pages: widget.pages,
          pack: pack,
          look: pack ? _look(r) : null,
          language: _lang(r),
          pick: _pick(r),
          next: () => _next(r),
          inside: pack && _look(r).name != null ? _asPick() : null));

  Pick _asPick([String part = '']) => Pick(part.isEmpty || partOf(widget.title).isNotEmpty ? widget.title : '${widget.title} ($part)', widget.author, widget.audioCover.isNotEmpty ? widget.audioCover : widget.cover,
      series: widget.series, number: widget.number == widget.number?.roundToDouble() ? widget.number?.round() : null);

  /// Only a copy of exactly this book takes over its name and cover.
  Pick? _pick(RankedSource r) => _fit(r) != CopyFit.exact || widget.author.isEmpty ? null : _asPick(partOf(r.src.release));

  void _get(RankedSource r, {Pick? inside, bool pack = false}) =>
      useSource(context, r.src, title: widget.title, author: widget.author, cover: widget.cover, ownedId: r.ownedId, pick: pack ? null : _pick(r), inside: inside, next: () => _next(r));

  /// If this copy fails in TorBox: the next best one, in a few words, and what gets it.
  (String, VoidCallback)? _next(RankedSource r) {
    final a = _kindOf(r.src, widget.feed.audio).$1, k = BadCopies.key(r.src);
    final c = copiesOf(widget.feed, title: widget.title, author: widget.author, series: widget.series, audio: a).where((c) => BadCopies.key(c.r.src) != k).firstOrNull;
    if (c == null) return null;
    return (c.why, () {
      if (mounted) _get(c.r, inside: c.inside ? _asPick() : null, pack: c.inside);
    });
  }

  void _details(RankedSource r, {bool pack = false}) => showSourceSheet(context, r, widget.title, widget.author, widget.cover, widget.feed.audio,
      pages: widget.pages, pack: pack, pick: pack ? null : _pick(r), look: pack ? _look(r) : null, language: _lang(r), inside: pack && _look(r).name != null ? _asPick() : null);

  /// Why this copy: how soon, what it is, how big. Only what its source or its files say.
  String _why(RankedSource r, bool a) => [
        _speedLabel(r).$1,
        ..._formats(r).take(2),
        _lang(r),
        editionOf(r.src.release, widget.title),
        if (a) ...[if (recordingOf(r.src.release) == 'Dramatized') 'Dramatized', abridgedOf(r.src.release), partOf(r.src.release)],
        copySize(r.src.size),
      ].where((x) => x.isNotEmpty).join('  \u00b7  ');

  /// One answer per kind: the best copy with a big button, or what to do when there isn't one.
  Widget _answer(bool a, List<RankedSource> exact, List<RankedSource> inPacks, Work? mine, bool waiting) {
    final kinds = [for (final k in const ['Regular', 'Dramatized', 'Anniversary']) if (a && exact.any((r) => recordingOf(r.src.release) == k)) k];
    final want = kinds.contains(recording) ? recording : '';
    final from = want.isEmpty ? exact : exact.where((r) => recordingOf(r.src.release) == want).toList();
    final best = _bestOf(from);
    final pack = best == null ? inPacks.firstOrNull : null;
    final r = best ?? pack;
    final have = mine == null ? null : (a ? (mine.b == null ? null : Item.a(mine.b!)) : (mine.e == null ? null : Item.e(mine.e!)));
    final tint = a ? C.purple : C.accent;
    final narrator = r == null || !a ? '' : narratorOf(r.src.release);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: r != null || have != null ? tint.withValues(alpha: 0.42) : C.stroke),
        gradient: LinearGradient(colors: [tint.withValues(alpha: r != null || have != null ? 0.15 : 0.03), C.bg], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(a ? Icons.headphones : Icons.menu_book, size: 20, color: tint),
          const SizedBox(width: 9),
          Expanded(
            child: Text(have != null ? 'You have the ${a ? 'audiobook' : 'ebook'}' : (best != null ? 'Best ${a ? 'audiobook' : 'ebook'}' : (a ? 'Audiobook' : 'Ebook')),
                style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
          ),
          if (r != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _details(r, pack: pack != null),
              child: const Padding(padding: EdgeInsets.fromLTRB(12, 2, 0, 2), child: Text('Details', style: TextStyle(color: C.muted, fontSize: 13.5, fontWeight: FontWeight.w600))),
            )
          else if (waiting && have == null)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
        if (kinds.length > 1) ...[
          const SizedBox(height: 11),
          Wrap(spacing: 7, runSpacing: 7, children: [
            for (final k in kinds) _chip(k, k == (want.isEmpty ? recordingOf(best!.src.release) : want), () => setState(() => recording = k)),
          ]),
        ],
        if (r != null) ...[
          const SizedBox(height: 8),
          if (pack != null) Text('Inside a ${_look(pack).books.length}-book pack. Only this book is added.', style: const TextStyle(color: C.amber, fontSize: 13.5, height: 1.35, fontWeight: FontWeight.w600)),
          Text(_why(r, a), style: const TextStyle(color: C.text, fontSize: 14, height: 1.4, fontWeight: FontWeight.w600)),
          if (narrator.isNotEmpty) Text('Read by $narrator', style: const TextStyle(color: C.muted, fontSize: 13.5, height: 1.4)),
          const SizedBox(height: 3),
          Text(r.src.release, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
        ] else if (have == null) ...[
          const SizedBox(height: 7),
          Text(waiting ? 'Looking for copies\u2026' : 'None found right now.', style: const TextStyle(color: C.muted, fontSize: 13.5)),
        ],
        if (have != null || r != null) const SizedBox(height: 12),
        if (have != null) PillButton(a ? 'Listen' : 'Read', primary: true, icon: a ? Icons.headphones : Icons.menu_book, onTap: () => resumeWork(context, have)),
        if (r != null && have != null) const SizedBox(height: 8),
        if (r != null)
          PillButton(
              r.src.kind == 'audio' ? 'Play' : r.src.kind == 'html' ? 'Read online' : (have != null ? 'Get another copy' : (pack != null ? 'Get this book' : 'Get ${a ? 'audiobook' : 'ebook'}')),
              primary: have == null,
              icon: r.src.kind == 'audio' ? Icons.play_arrow : Icons.download,
              onTap: () => _get(r, inside: pack == null ? null : _asPick(), pack: pack != null)),
      ]),
    );
  }

  /// The best pack of the series: you choose which of its books to add.
  Widget _series(bool a, RankedSource r) {
    final l = _look(r);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke), color: C.bg),
      child: Row(children: [
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _details(r, pack: true),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.library_books, size: 17, color: C.amber),
                const SizedBox(width: 8),
                Flexible(child: Text('Series pack, ${a ? 'audiobooks' : 'ebooks'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w700))),
              ]),
              const SizedBox(height: 4),
              Text([if (l.books.length > 1) '${l.books.length} books', if (l.name != null) 'has this one', _speedLabel(r).$1, copySize(r.src.size)].where((x) => x.isNotEmpty).join('  \u00b7  '),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
            ]),
          ),
        ),
        const SizedBox(width: 10),
        PillButton('Choose books', height: 42, icon: Icons.checklist, onTap: () => _get(r, pack: true)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.feed,
        builder: (context, _) {
          final f = widget.feed;
          final waiting = f.pending > 0;
          final copies = [...f.good, ...f.slow];
          final fits = {for (final r in copies) r: _fit(r)};
          bool isAudio(RankedSource r) => _kindOf(r.src, f.audio).$1;
          List<RankedSource> of(CopyFit fit, bool a) => copies.where((r) => fits[r] == fit && isAudio(r) == a).toList();
          final kinds = _both ? const [false, true] : [audio];
          final exactOf = {for (final a in const [false, true]) a: of(CopyFit.exact, a)}, packOf = {for (final a in const [false, true]) a: of(CopyFit.pack, a)};
          // Packs that turn out not to hold this book are only in the full list.
          List<RankedSource> useful(bool a) => packOf[a]!.where((r) => !_look(r).known || _look(r).name != null || widget.packsOnly).toList();
          List<RankedSource> holding(bool a) => packOf[a]!.where((r) => _look(r).name != null && r.speed != Speed.slow).toList();
          final exact = exactOf[audio]!, pack = packOf[audio]!, other = of(CopyFit.other, audio);
          final total = widget.packsOnly
              ? kinds.fold<int>(0, (n, a) => n + packOf[a]!.length)
              : kinds.fold<int>(0, (n, a) => n + exactOf[a]!.length + packOf[a]!.length);
          final key = titleKey(widget.title);
          final mine = shelfWorks(0).where((w) => titleKey(w.title) == key && sameWriter(w.author, widget.author)).firstOrNull;

          final cards = <Widget>[
            if (!widget.packsOnly)
              for (final a in kinds) _answer(a, exactOf[a]!, holding(a), mine, waiting),
            for (final a in kinds)
              // The one with the most books that's quick to get.
              if ((useful(a).toList()..sort((x, y) => (_isReady(y) ? 1 : 0) != (_isReady(x) ? 1 : 0) ? (_isReady(y) ? 1 : -1) : _look(y).books.length.compareTo(_look(x).books.length))).firstOrNull
                  case final r?)
                _series(a, r),
          ];
          final nothing = total == 0 && !waiting;
          final soon = widget.notOutUntil;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (waiting || f.health.total > 0 || total > 0) SearchStatus(f, title: widget.title, found: total),
            if (f.pastNote.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 2),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.history, size: 17, color: C.amber)),
                  const SizedBox(width: 9),
                  Expanded(child: Text(f.pastNote, style: const TextStyle(color: C.amber, fontSize: 13, height: 1.35))),
                ]),
              ),
            if (nothing) ...[
              if (mine != null) ...cards,
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      f.unreachable
                          ? "Couldn't reach your addon. Check that your PC is on, the addon is running, and this phone is on the same Wi-Fi."
                          : soon != null
                              ? "This book isn't out until ${AppleBooks.niceDate(soon)}, so there are no copies yet."
                              : widget.packsOnly
                                  ? 'No packs of this series right now. You can still get its books one at a time.'
                                  : 'Your sources don\'t have ${_both ? 'this book' : (audio ? 'an audiobook of this' : 'an ebook of this')} right now.',
                      style: const TextStyle(color: C.muted, height: 1.4)),
                  if (f.canRetry && soon == null) Padding(padding: const EdgeInsets.only(top: 12), child: PillButton('Try again', icon: Icons.refresh, onTap: f.retry)),
                ]),
              ),
            ] else
              ...cards,
            if (total > 1 || other.isNotEmpty) ...[
              const SizedBox(height: 6),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: all ? C.muted : C.accent, minimumSize: const Size(0, 46)),
                onPressed: () => _set(() => all = !all),
                icon: Icon(all ? Icons.expand_less : Icons.expand_more, size: 20),
                label: Text(all ? 'Hide the full list' : (total > 1 ? (widget.packsOnly ? 'All packs ($total)' : 'All copies ($total)') : 'Other matches (${other.length})'), style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
              ),
            ],
            if (all) ..._list(exact, pack, other, exactOf, waiting),
            if (widget.settled && !widget.audioOnly)
              TextButton(
                onPressed: () => _kind(!audio),
                child: Text(audio ? 'See ebooks instead' : 'See audiobooks instead'),
              ),
          ]);
        },
      );

  /// Everything that was found, with the filters.
  List<Widget> _list(List<RankedSource> exact, List<RankedSource> pack, List<RankedSource> other, Map<bool, List<RankedSource>> exactOf, bool waiting) {
    final base = packs ? pack : exact;
    final list = groupCopies(base.where(_passes).toList());
    final filtered = via != 0 || ready || source.isNotEmpty || format.isNotEmpty;
    final formats = <String, int>{};
    for (final r in base) {
      for (final x in _formats(r)) {
        formats[x] = (formats[x] ?? 0) + 1;
      }
    }
    final readyN = base.where(_isReady).length;
    final more = (via != 0 ? 1 : 0) + (source.isNotEmpty ? 1 : 0);
    final canFilter = {for (final r in base) ...r.from}.length > 1 || (base.any((r) => r.src.usenet) && base.any((r) => r.src.toTorBox));
    final chips = <Widget>[
      if (ready || (readyN > 0 && readyN < base.length)) _chip('Ready now', ready, () => _set(() => ready = !ready), icon: Icons.bolt),
      if (format.isNotEmpty || formats.length > 1)
        PopupMenuButton<String>(
          tooltip: 'Format',
          onSelected: (v) => _set(() => format = v),
          itemBuilder: (_) => [
            for (final (v, t) in [('', 'Any format'), for (final k in formats.keys) (k, '$k  (${formats[k]})')])
              PopupMenuItem(
                value: v,
                child: Row(children: [
                  Expanded(child: Text(t, style: TextStyle(color: v == format ? C.accent : C.text))),
                  if (v == format) const Icon(Icons.check, size: 18, color: C.accent),
                ]),
              ),
          ],
          child: IgnorePointer(child: _chip(format.isEmpty ? 'Format' : format, format.isNotEmpty, () {}, end: Icons.expand_more)),
        ),
      if (more > 0 || canFilter) _chip(more > 0 ? 'Filters ($more)' : 'Filters', more > 0, () => _filters(base), icon: Icons.tune),
      if (pack.isNotEmpty && !widget.packsOnly) _chip('Series packs (${pack.length})', packs, () => _set(() => packs = !packs), icon: Icons.library_books_outlined),
      if (filtered) _chip('Clear', false, _clear, icon: Icons.close),
    ];
    final e = exactOf[false]!.length, a = exactOf[true]!.length;
    return [
      if (_both) ...[
        Segments(widget.packsOnly ? const ['Ebooks', 'Audiobooks'] : ['Ebook  $e', 'Audiobook  $a'], audio ? 1 : 0, (i) => _kind(i == 1), icons: const [Icons.menu_book, Icons.headphones], busy: [waiting && e == 0, waiting && a == 0]),
        const SizedBox(height: 10),
      ],
      if (chips.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: chips),
      if (list.isEmpty)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
                filtered && base.isNotEmpty
                    ? 'No copies match these filters.'
                    : pack.isNotEmpty && !packs
                        ? 'No ${audio ? 'audiobook' : 'ebook'} of just this book, but there ${pack.length == 1 ? 'is a series pack' : 'are ${pack.length} series packs'}.'
                        : 'Nothing here${waiting ? ' yet' : ''}.',
                style: const TextStyle(color: C.muted))),
      for (final g in list.take(show)) _group(g, pack: packs),
      if (list.length > show) Padding(padding: const EdgeInsets.only(top: 10), child: PillButton('Show more (${list.length - show} remaining)', onTap: () => setState(() => show += 12))),
      if (other.isNotEmpty && !packs) ...[
        const SizedBox(height: 6),
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: C.muted),
          onPressed: () => setState(() => others = !others),
          icon: Icon(others ? Icons.expand_less : Icons.expand_more, size: 18),
          label: Text('Not sure about these (${other.length})'),
        ),
        if (others) ...[
          const Text("Their names don't make it clear they're this book, so check before you get one.", style: TextStyle(color: C.muted, fontSize: 13)),
          for (final g in groupCopies(other.take(30).toList())) _group(g),
        ],
      ],
    ];
  }
}

/// What the search is doing, in words: looking (with a clock, so it's plainly alive), then what it found.
/// Tapping it lists every source with how many copies it had, and a button to ask the ones that failed again.
class SearchStatus extends StatefulWidget {
  final SourceFeed feed;
  final String title;
  final int found;
  const SearchStatus(this.feed, {super.key, required this.title, required this.found});
  @override
  State<SearchStatus> createState() => _SearchStatusState();
}

class _SearchStatusState extends State<SearchStatus> {
  Timer? _tick;
  bool open = false;

  void _sync() {
    if (widget.feed.pending > 0) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Widget _line(String name, String what, Color c) => Padding(
        padding: const EdgeInsets.only(top: 7),
        child: Row(children: [
          Container(margin: const EdgeInsets.only(right: 9), width: 7, height: 7, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          Expanded(child: Text(name.replaceFirst(RegExp(r'^(Prowlarr|Jackett)( \u00b7)? '), ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13))),
          const SizedBox(width: 10),
          Text(what, style: TextStyle(color: c == C.accent ? C.accent : C.muted, fontSize: 12.5, fontWeight: FontWeight.w600)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    _sync();
    final f = widget.feed, h = f.health;
    final busy = f.pending > 0;
    final secs = DateTime.now().difference(f.started).inSeconds;
    final n = widget.found;
    final copies = '$n ${n == 1 ? 'copy' : 'copies'}';
    final String head, sub;
    if (busy) {
      head = n == 0 ? 'Searching for \u201c${widget.title}\u201d\u2026' : '$copies so far, still searching\u2026';
      sub = [
        if (h.total > 0) '${h.answered.length} of ${h.total} sources answered' else if (secs >= 15) 'Some sources are slow, still looking' else 'Asking your sources',
        '${secs}s',
      ].join('  \u00b7  ');
    } else {
      head = n == 0 ? 'No copies found' : '$copies found';
      sub = h.total > 0 ? '${h.total} sources${h.unavailable > 0 ? '  \u00b7  ${h.unavailable} unavailable' : ''}' : '';
    }
    final answered = h.answered.toList()..sort((a, b) => (h.foundBy(b) ?? 0).compareTo(h.foundBy(a) ?? 0));
    return Semantics(
      liveRegion: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: h.total > 0 ? () => setState(() => open = !open) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              SizedBox(
                width: 20,
                height: 20,
                child: busy
                    ? const Padding(padding: EdgeInsets.all(1.5), child: CircularProgressIndicator(strokeWidth: 2.2))
                    : Icon(n > 0 ? Icons.check_circle : Icons.info_outline, size: 20, color: n > 0 ? C.accent : C.muted),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(head, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                  if (sub.isNotEmpty) Text(sub, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                ]),
              ),
              if (h.total > 0) AnimatedRotation(turns: open ? 0.5 : 0, duration: const Duration(milliseconds: 160), child: const Icon(Icons.expand_more, size: 20, color: C.muted)),
            ]),
            if (open)
              Padding(
                padding: const EdgeInsets.only(left: 31, top: 2, bottom: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final x in answered)
                    _line(x, switch (h.foundBy(x)) { null => 'Answered', 0 => 'Nothing found', final k => '$k found' }, (h.foundBy(x) ?? 1) > 0 ? C.accent : const Color(0xFF4A5566)),
                  for (final x in h.waiting) _line(x, 'Still searching', C.blue),
                  for (final x in h.slow) _line(x, 'Too slow', C.amber),
                  for (final x in h.failed) _line(x, 'Not working', C.red),
                  if (!busy && h.unavailable > 0 && f.canRetry)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: PillButton('Try ${h.unavailable == 1 ? 'it' : 'those ${h.unavailable}'} again', height: 42, icon: Icons.refresh, onTap: f.retryFailed),
                    ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

/// One copy, with the ones just like it folded underneath.
class _CopyGroup extends StatefulWidget {
  final List<RankedSource> g;
  final Widget Function(RankedSource r, bool first) builder;
  const _CopyGroup(this.g, {super.key, required this.builder});
  @override
  State<_CopyGroup> createState() => _CopyGroupState();
}

class _CopyGroupState extends State<_CopyGroup> {
  bool open = false;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        widget.builder(widget.g.first, true),
        if (widget.g.length > 1)
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: C.muted),
            onPressed: () => setState(() => open = !open),
            icon: Icon(open ? Icons.expand_less : Icons.expand_more, size: 18),
            label: Text(open ? 'Hide the others' : '${widget.g.length - 1} more like this'),
          ),
        if (open)
          for (final r in widget.g.skip(1)) widget.builder(r, false),
      ]);
}

/// How soon a copy will be readable, in a word.
(String, Color, Color, IconData) _speedLabel(RankedSource r) => switch (r.speed) {
      Speed.owned => ('In your TorBox', C.accent, Colors.black, Icons.cloud_done),
      Speed.instant => ('Ready now', C.accent, Colors.black, Icons.bolt),
      Speed.usenet || Speed.fast => ('Quick', const Color(0xFF1D4A3A), const Color(0xFF7FE3BC), Icons.speed),
      Speed.ok => ('Medium', const Color(0xFF453512), C.amber, Icons.speed),
      Speed.slow => ('Slow', const Color(0xFF4A2226), C.red, Icons.hourglass_bottom),
    };

String _note(RankedSource r) => switch (r.speed) {
      Speed.owned => 'Already finished in your TorBox, downloads to this phone now',
      Speed.instant => r.src.toTorBox ? 'TorBox already has it, so it downloads to this phone right away' : _sourceNote(r.src),
      Speed.slow => 'TorBox may take a long time to get this, or never finish',
      Speed.usenet => 'Sends to your TorBox Usenet, then downloads to this phone',
      _ => _sourceNote(r.src),
    };

/// Audiobook or ebook, plus the file type when it can be told (e.g. M4B, EPUB, Pack).
/// Every copy gets one: with no clue in its name, its size decides, then what kind of book page this is.
(bool, String) _kindOf(AddonSource s, bool audioPage) {
  final text = '${s.detail} ${s.name} ${s.release}';
  final f = (s.format.isNotEmpty ? s.format : _guessFormat(text)).toUpperCase();
  final explicit = RegExp(r'\b(pack|box\s*set)\b|\b\d+\s*-\s*\d+\b|\bbooks?\s*\d+\s*(-|to)\s*\d+', caseSensitive: false).hasMatch(text);
  final tiny = !explicit && (s.size ?? 0) > 0 && (s.size ?? 0) < 1200000 && s.kind != 'audio'; // vague words ("collection") on a file too small to hold several books
  final pack = !tiny && RegExp(r'\b(pack|collection|complete|series|trilogy|saga|omnibus|box\s*set|books?\s*\d+\s*(-|to|–)\s*\d+|\d+\s*(books|epubs|novels|tomos))\b', caseSensitive: false).hasMatch(text);
  String label(String fmt) => [if (fmt.isNotEmpty) fmt, if (pack) 'Pack'].join('  ·  ');
  if (s.kind == 'audio' || const {'M4B', 'MP3', 'AUDIO', 'M4A', 'AAC', 'FLAC', 'OGG', 'OPUS'}.contains(f) ||
      RegExp(r'\b(audiobooks?|unabridged|narrated|read by)\b', caseSensitive: false).hasMatch(text)) {
    return (true, label(f == 'AUDIO' ? '' : f));
  }
  if (s.kind == 'epub' || s.kind == 'html' || const {'EPUB', 'PDF', 'KINDLE', 'COMIC'}.contains(f) ||
      RegExp(r'\b(ebooks?|e-books?|novel)\b', caseSensitive: false).hasMatch(text)) {
    final fmt = f == 'KINDLE' ? 'Kindle' : f == 'COMIC' ? 'Comic' : (s.kind == 'html' && f.isEmpty ? 'Web' : f);
    return (false, label(fmt));
  }
  // No clue in the name: book files are small, audiobooks are big.
  final size = s.size;
  if (size != null && size > 0) return (size > 120e6, label(''));
  return (audioPage, label(''));
}

String _plainFormat(String kind) => kind.replaceAll(RegExp(r'\s*·?\s*Pack\s*$'), '').replaceAll(RegExp(r'^Pack$'), '').trim();

String copySize(int? bytes) => bytes == null || bytes <= 0
    ? ''
    : bytes >= 1000000000
        ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
        : bytes >= 1000000
            ? '${(bytes / 1e6).toStringAsFixed(bytes >= 10000000 ? 0 : 1)} MB'
            : '${math.max(1, (bytes / 1e3).round())} KB';

/// The labels of a copy: how quick it is, its formats, and what kind of recording it is.
Widget _tags(RankedSource r, bool audioPage, {bool pack = false, String language = '', String title = '', PackLook? look}) {
  final s = r.src;
  final (isAudio, kind) = _kindOf(s, audioPage);
  final plain = _plainFormat(kind);
  final formats = s.formats.isNotEmpty ? s.formats.take(3).toList() : [if (plain.isNotEmpty) plain];
  final (speed, bg, fg, icon) = _speedLabel(r);
  // Kindle files go by several extensions: show the one the name gives.
  final ext = RegExp(r'\b(azw3|azw|mobi|kfx|prc)\b').firstMatch('${s.detail} ${s.name} ${s.release}'.toLowerCase())?.group(1)?.toUpperCase();
  Color color(String f) => switch (f) {
        'EPUB' => const Color(0xFF1F6B45),
        'PDF' => const Color(0xFF8A3B2E),
        'Kindle' => const Color(0xFF7A5C16),
        'Comic' => const Color(0xFF7A3A78),
        'Web' => const Color(0xFF2F5F7A),
        _ => const Color(0xFF4A3478),
      };
  final narrator = isAudio ? narratorOf(s.release) : '';
  final length = isAudio ? abridgedOf(s.release) : '';
  final part = partOf(s.release);
  return Wrap(spacing: 6, runSpacing: 6, children: [
    tag(speed, bg: bg, fg: fg, icon: icon),
    for (final f in formats) tag(f == 'Kindle' && ext != null ? 'Kindle · $ext' : f, bg: color(f), fg: Colors.white),
    if (pack) tag('Series pack', bg: const Color(0xFFE8A33D), fg: Colors.black, icon: Icons.library_books),
    if (look != null && look.books.length > 1) tag('${look.books.length} books', fg: C.amber),
    if (look?.name != null) tag('Has this book', bg: C.accentDim, fg: C.accent, icon: Icons.check),
    if (language.isNotEmpty) tag(language, fg: language == 'English' ? C.blue : C.amber, icon: Icons.translate),
    if (editionOf(s.release, title) case final e when e.isNotEmpty) tag(e),
    if (isAudio && recordingOf(s.release) == 'Dramatized') tag('Dramatized', fg: C.pink),
    if (BadCopies.has(s)) tag('Broken', bg: const Color(0xFF4A2226), fg: C.red, icon: Icons.error_outline),
    if (part.isNotEmpty) tag(part, fg: C.amber),
    if (length.isNotEmpty) tag(length, fg: length == 'Abridged' ? C.amber : C.muted),
    if (narrator.isNotEmpty) tag(narrator, fg: C.purple, icon: Icons.mic_none),
  ]);
}

String _via(AddonSource s) => s.usenet ? 'Usenet' : (s.toTorBox ? 'Torrent' : 'Direct');

/// A link to this copy that's safe to share: a magnet, never a link that holds the addon's secret address.
String copyLink(AddonSource s) => s.infoHash.isNotEmpty ? 'magnet:?xt=urn:btih:${s.infoHash}&dn=${Uri.encodeComponent(s.release)}' : (s.url.startsWith('magnet:') ? s.url : '');

class CopyCard extends StatelessWidget {
  final RankedSource r;
  final String title, author, cover;
  final bool audioPage, pack;
  final int pages;
  final Pick? pick, inside;
  final PackLook? look;
  final String language;
  final (String, VoidCallback)? Function()? next;
  const CopyCard(this.r, {super.key, required this.title, required this.author, required this.cover, this.audioPage = false, this.pages = 0, this.pack = false, this.pick, this.inside, this.look, this.language = '', this.next});

  @override
  Widget build(BuildContext context) {
    final s = r.src;
    final link = copyLink(s);
    final facts = [
      copySize(s.size),
      if (s.seeders != null) '${s.seeders} ${s.usenet ? (s.seeders == 1 ? 'grab' : 'grabs') : s.seeders == 1 ? 'seeder' : 'seeders'}',
      _via(s),
    ].where((x) => x.isNotEmpty).join('  \u00b7  ');
    void open() => showSourceSheet(context, r, title, author, cover, audioPage, pages: pages, pack: pack, pick: pick, look: look, language: language, inside: inside);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: C.bg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: const BorderSide(color: C.stroke)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 12, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.release, style: const TextStyle(color: C.text, fontSize: 15, height: 1.35, fontWeight: FontWeight.w600)),
              const SizedBox(height: 9),
              _tags(r, audioPage, pack: pack, language: language, title: title, look: look),
              const SizedBox(height: 9),
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.from.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.blue, fontSize: 13, fontWeight: FontWeight.w600)),
                    Text(facts, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  ]),
                ),
                if (link.isNotEmpty)
                  IconButton(
                    tooltip: 'Copy link',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy, size: 18, color: C.muted),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: link));
                      if (context.mounted) toast(context, 'Link copied');
                    },
                  ),
                const SizedBox(width: 4),
                PillButton(
                  s.kind == 'audio' ? 'Play' : s.kind == 'html' ? 'Read' : (pack ? 'Choose' : 'Get'),
                  height: 40,
                  icon: s.kind == 'audio' ? Icons.play_arrow : s.kind == 'html' ? Icons.menu_book : (pack ? Icons.checklist : Icons.download),
                  // One book: straight to the download. A series pack opens the details box first, so you pick the books.
                  onTap: pack ? open : () => useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId, pick: pick, next: next),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The box that opens when a copy is tapped: the full name and every detail, so you can tell if it's the right file
/// before anything downloads.
Future<void> showSourceSheet(BuildContext context, RankedSource r, String title, String author, String cover, bool audioPage, {int pages = 0, bool? pack, Pick? pick, PackLook? look, String language = '', Pick? inside}) {
  final s = r.src;
  final kind = _kindOf(s, audioPage);
  final isPack = pack ?? kind.$2.contains('Pack');
  final fmt = s.formats.isNotEmpty ? s.formats.join(', ') : _plainFormat(kind.$2);

  Widget row(String k, String v) => v.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 104, child: Text(k, style: const TextStyle(color: C.muted, fontSize: 14))),
            Expanded(child: Text(v, style: const TextStyle(color: C.text, fontSize: 14))),
          ]),
        );

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (c) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (c, scroll) => ListView(controller: scroll, padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.of(c).padding.bottom), children: [
        sheetHead(''),
        const SizedBox(height: 18),
        SelectableText(s.release, style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 12),
        _tags(r, audioPage, pack: isPack, language: language, title: title, look: look),
        const SizedBox(height: 14),
        Text(_note(r), style: const TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
        if (isPack)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                "This is a series pack. As soon as TorBox has its files, you'll get a list of the books inside and pick which ones to keep.",
                style: TextStyle(color: C.amber, fontSize: 14, height: 1.4)),
          ),
        if (isPack && look != null && look.known) ...[
          const SizedBox(height: 14),
          Text('Inside (${look.books.length})', style: const TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
          for (final b in look.books.take(40))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(Meta.clean(b), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: b == look.name ? C.accent : C.text, fontSize: 13.5, fontWeight: b == look.name ? FontWeight.w700 : FontWeight.w400)),
            ),
        ],
        const SizedBox(height: 16),
        if (inside != null) ...[
          PillButton('Get just this book', primary: true, icon: Icons.download, onTap: () {
            Navigator.pop(c);
            useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId, inside: inside);
          }),
          const SizedBox(height: 8),
        ],
        PillButton(isPack ? 'Choose books' : (s.kind == 'audio' ? 'Play' : s.kind == 'html' ? 'Read' : 'Get this copy'), primary: inside == null, onTap: () {
          Navigator.pop(c);
          useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId, pick: pick);
        }),
        const SizedBox(height: 14),
        const Divider(),
        row('Looking for', author.isEmpty ? title : '$title by $author'),
        row('Type', kind.$1 ? 'Audiobook' : 'Ebook'),
        if (fmt.isEmpty && s.check.isNotEmpty) _FormatCheck(s) else row('Format', fmt.isNotEmpty ? fmt : "Unknown, the name doesn't say"),
        row('Language', language),
        row('Edition', editionOf(s.release, title)),
        row('Size', copySize(s.size)),
        row(s.usenet ? 'Grabs' : 'Seeders', s.seeders == null ? '' : '${s.seeders}'),
        row('Pages', pages > 0 && !kind.$1 && !isPack ? 'About $pages in the printed book' : ''),
        row('Comes as', _via(s)),
        row('Found on', r.from.join(', ')),
        row('Addon', s.addon.name),
        if (s.detail.isNotEmpty) row('Details', s.detail),
      ]),
    ),
  );
}

/// A Usenet copy that doesn't say its format: look inside, on request. That uses one of the indexer's downloads for the
/// day; the addon keeps it, so getting the book afterwards doesn't use another.
class _FormatCheck extends StatefulWidget {
  final AddonSource s;
  const _FormatCheck(this.s);
  @override
  State<_FormatCheck> createState() => _FormatCheckState();
}

class _FormatCheckState extends State<_FormatCheck> {
  static final _known = <String, String>{};
  bool busy = false;

  Future<void> _go() async {
    setState(() => busy = true);
    var got = '';
    try {
      final j = jsonDecode(await Net.text(widget.s.check)) as Map;
      final l = [for (final f in (j['formats'] ?? []) as List) '$f'];
      got = l.isEmpty ? "Can't tell: its files are packed or have scrambled names" : l.join(', ');
      _known[widget.s.check] = got;
    } catch (_) {
      if (mounted) toast(context, "Couldn't look inside. The indexer's daily limit may be reached.");
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(width: 104, child: Text('Format', style: TextStyle(color: C.muted, fontSize: 14))),
          Expanded(
            child: _known[widget.s.check] != null
                ? Text(_known[widget.s.check]!, style: const TextStyle(color: C.text, fontSize: 14))
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text("The name doesn't say", style: TextStyle(color: C.text, fontSize: 14)),
                    const SizedBox(height: 8),
                    PillButton(busy ? 'Looking inside\u2026' : 'Check format', height: 40, icon: Icons.search, onTap: () {
                      if (!busy) _go();
                    }),
                    const SizedBox(height: 6),
                    const Text('Uses one of your indexer\u2019s downloads for today. Getting the book after that doesn\u2019t use another.', style: TextStyle(color: C.muted, fontSize: 12.5)),
                  ]),
          ),
        ]),
      );
}

int _stableId(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return 1700000000 + h % 300000000;
}

Future<void> useSource(BuildContext context, AddonSource s, {required String title, required String author, required String cover, int? ownedId, Pick? pick, Pick? inside, (String, VoidCallback)? Function()? next}) async {
  switch (s.kind) {
    case 'epub':
      return addAndOpen(context, () async {
        final got = await _import(await Net.bytes(s.url), '$title.epub');
        return pick == null ? got : (context.mounted ? await _checked(context, got, pick) : pick.use(got));
      }, 'Downloading…');
    case 'html':
      return openReader(context, Ebook(_stableId('html:${s.url}'), title, author, cover, s.url));
    case 'audio':
      if (s.chapters.isEmpty) return toast(context, 'That source has no chapters');
      final b = Book('addon:${s.addon.id}:${_stableId(s.url + s.chapters.first.url)}', title, author);
      await Audio.play(b, s.chapters, 0, 0);
      if (context.mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
      return;
    case 'magnet':
    case 'torrent':
      if (ownedId != null) {
        Pick.note(pick, 'torrents', ownedId);
        return _fromOwned(context, ownedId, inside);
      }
      return _viaTorBox(context, s, title, pick, inside, next);
    case 'nzb':
      return _viaTorBoxUsenet(context, s, title, pick, inside, next);
    default:
      toast(context, "Bad Wolf doesn't know how to open a '${s.kind}' source");
  }
}

// ---------- magnet / torrent: TorBox, then this phone ----------

Future<void> _viaTorBox(BuildContext context, AddonSource s, String title, Pick? pick, [Pick? inside, (String, VoidCallback)? Function()? next]) async {
  final key = Store.apiKey;
  if (key.isEmpty) return toast(context, 'Add your TorBox key first: open the menu, then TorBox');
  toast(context, 'Sending to TorBox…');
  int? id;
  try {
    id = s.kind == 'magnet' ? await TorBox.addMagnet(key, s.url) : await TorBox.addTorrentFile(key, await Net.bytes(s.url), title);
  } catch (x) {
    if (context.mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
    return;
  }
  if (id != null) Pick.note(pick, 'torrents', id);
  refreshApp();
  if (!context.mounted) return;
  if (id == null) {
    id = await _findSent('torrents', title);
    if (id != null) Pick.note(pick, 'torrents', id);
  }
  if (id == null) {
    if (context.mounted) toast(context, 'Sent. You can watch it in Downloads.');
    return;
  }
  if (!context.mounted) return;
  final files = await showDialog<List<TbFile>>(context: context, barrierDismissible: false, builder: (_) => _TorBoxWait(id!, src: s, next: next));
  if (files == null || !context.mounted) return; // still downloading; it stays in TorBox
  await _openFromTorBox(context, id, files, inside: inside);
}

// ---------- nzb: TorBox's Usenet downloader, then this phone ----------
// The addon fetches the NZB on the user's computer (so their indexer key never leaves it); TorBox does the downloading.

Future<void> _viaTorBoxUsenet(BuildContext context, AddonSource s, String title, Pick? pick, [Pick? inside, (String, VoidCallback)? Function()? next]) async {
  final key = Store.apiKey;
  if (key.isEmpty) return toast(context, 'Add your TorBox key first: open the menu, then TorBox');
  toast(context, 'Sending to TorBox Usenet…');
  int? id;
  try {
    final r = await Net.client.get(Uri.parse(s.url), headers: Net.ua).timeout(const Duration(seconds: 45));
    if (r.statusCode >= 400) {
      // The addon says why (indexer limit reached, wrong key...), so pass that on.
      var why = 'HTTP ${r.statusCode}';
      try {
        why = (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['error']?.toString() ?? why;
      } catch (_) {}
      throw Exception("Couldn't get the NZB from your indexer: $why");
    }
    final nzb = r.bodyBytes;
    id = await TorBox.addNzbFile(key, nzb, title);
  } catch (x) {
    final why = x.toString().replaceFirst('Exception: ', '');
    if (context.mounted) {
      toast(context, RegExp(r'plan|pro|upgrade|permission', caseSensitive: false).hasMatch(why)
          ? 'TorBox: Usenet needs a TorBox plan that includes it ($why)'
          : 'TorBox Usenet: $why');
    }
    return;
  }
  if (id != null) Pick.note(pick, 'usenet', id);
  refreshApp();
  if (!context.mounted) return;
  if (id == null) {
    id = await _findSent('usenet', title);
    if (id != null) Pick.note(pick, 'usenet', id);
  }
  if (id == null) {
    if (context.mounted) toast(context, 'Sent. You can watch it in Downloads.');
    return;
  }
  if (!context.mounted) return;
  final files = await showDialog<List<TbFile>>(context: context, barrierDismissible: false, builder: (_) => _TorBoxWait(id!, kind: 'usenet', src: s, next: next));
  if (files == null || !context.mounted) return; // still downloading; it stays in TorBox
  await _openFromTorBox(context, id, files, kind: 'usenet', inside: inside);
}

/// TorBox sometimes accepts a download without saying its id (it was queued, or already there). Find it in the list:
/// the newest one of that kind added in the last 15 minutes whose name shares the book's words.
Future<int?> _findSent(String kind, String title) async {
  final want = Meta.words(title).where((w) => w.length > 2).toSet();
  if (want.isEmpty) return null;
  for (var i = 0; i < 4; i++) {
    try {
      for (final d in await TorBox.downloads(Store.apiKey, refresh: true)) {
        if (d.kind != kind) continue;
        final at = DateTime.tryParse(d.created);
        if (at != null && DateTime.now().difference(at).inMinutes > 15) continue;
        final have = Meta.words(d.name).toSet();
        if (want.where(have.contains).length >= (want.length * 0.6).ceil()) return d.id;
      }
    } catch (_) {}
    await Future.delayed(const Duration(seconds: 3));
  }
  return null;
}

// Already finished in the user's TorBox: skip adding it again and go straight to the files.
Future<void> _fromOwned(BuildContext context, int id, [Pick? inside]) async {
  try {
    final t = await TorBox.torrent(Store.apiKey, id);
    if (!context.mounted) return;
    await _openFromTorBox(context, id, t.$4, inside: inside);
  } catch (x) {
    if (context.mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
  }
}

// ---------- is what came down any good? ----------

Future<Ebook> _import(List<int> bytes, String name) async {
  try {
    return await Importer.importBytes(bytes, name);
  } catch (x) {
    throw Exception("this file won't open (${x.toString().replaceFirst('Exception: ', '')}). Try another copy");
  }
}

/// The downloaded book under the name of the one you picked. When the file itself plainly says it's another book, asks first.
Future<Ebook> _checked(BuildContext context, Ebook got, Pick pick) async {
  if (!wrongBook(got.title, got.author, pick)) return pick.use(got);
  final keep = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Is this the right book?'),
      content: Text('You picked “${pick.title}”, but this file says it\'s “${got.title}” by ${got.author}.', style: const TextStyle(color: C.muted, height: 1.4)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('Remove it', style: TextStyle(color: C.red))),
        TextButton(onPressed: () => Navigator.pop(ctx, 1), child: const Text('Keep its own name')),
        TextButton(onPressed: () => Navigator.pop(ctx, 2), child: const Text('It\'s the right one')),
      ],
    ),
  );
  if (keep == 0) {
    Store.removeEbook(got);
    throw Exception('it was the wrong book, so it was removed. Try another copy');
  }
  return keep == 1 ? got : pick.use(got);
}

// ---------- a link you paste ----------

/// 'magnet', 'torrent', 'nzb' or 'file' (a book to download straight away) when the text is a link, else null.
String? linkKind(String text) {
  final t = text.trim();
  if (RegExp(r'^magnet:\?.*xt=urn:btih:', caseSensitive: false).hasMatch(t)) return 'magnet';
  final u = Uri.tryParse(t);
  if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty || t.contains(' ')) return null;
  final all = '${u.path}?${u.query}'.toLowerCase();
  if (RegExp(r'\.torrent\b').hasMatch(all)) return 'torrent';
  if (RegExp(r'\.nzb\b|[?&]t=get\b').hasMatch(all)) return 'nzb';
  return 'file';
}

String linkName(String link) {
  final u = Uri.tryParse(link.trim());
  var n = '';
  try {
    n = (u?.queryParameters['dn'] ?? (u != null && u.pathSegments.isNotEmpty ? u.pathSegments.last : '')).trim();
  } catch (_) {}
  return Meta.clean(n.replaceAll(RegExp(r'\.(torrent|nzb)$', caseSensitive: false), '').replaceAll('+', ' '));
}

/// What a pasted link is, and the button that uses it. Nothing happens until it's tapped.
class LinkCard extends StatelessWidget {
  final String link;
  final VoidCallback? onDone;
  const LinkCard(this.link, {super.key, this.onDone});

  Future<void> _go(BuildContext context, String kind) async {
    final url = link.trim(), name = linkName(link);
    onDone?.call();
    if (kind == 'file') {
      return addAndOpen(context, () async {
        final file = Uri.decodeComponent(url.split('?').first.split('/').last);
        return _import(await Net.bytes(url), file.isEmpty ? 'book' : file);
      }, 'Downloading…');
    }
    await useSource(context, AddonSource(const Addon('', 'link', 'Pasted link', '', '', [], false, true), name, kind, url, '', const []), title: name.isEmpty ? 'Pasted link' : name, author: '', cover: '');
  }

  @override
  Widget build(BuildContext context) {
    final kind = linkKind(link);
    if (kind == null) return const SizedBox.shrink();
    final name = linkName(link);
    final (what, icon) = switch (kind) {
      'magnet' => ('Magnet link', Icons.link),
      'torrent' => ('Torrent file', Icons.link),
      'nzb' => ('Usenet file', Icons.cloud_download_outlined),
      _ => ('Link to a book file', Icons.insert_drive_file_outlined),
    };
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 20, color: C.accent),
          const SizedBox(width: 10),
          Expanded(child: Text(what, style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w800))),
        ]),
        if (name.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(name, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, height: 1.35))),
        Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 14),
            child: Text(kind == 'file' ? 'Downloads to this phone and opens.' : 'TorBox downloads it, then it comes to this phone. If it holds several books, you choose which to add.', style: const TextStyle(color: C.muted, fontSize: 13, height: 1.4))),
        PillButton(kind == 'file' ? 'Download and add' : 'Send to TorBox', primary: true, icon: Icons.download, onTap: () => _go(context, kind)),
      ]),
    );
  }
}

bool _isBook(String name) => RegExp(r'\.(epub|pdf|cbz|mobi|azw3?|prc|txt|html?)$', caseSensitive: false).hasMatch(name);

int _bookRank(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.epub')) return 0;
  if (n.endsWith('.pdf')) return 1;
  if (RegExp(r'\.(azw3|mobi|azw|prc)$').hasMatch(n)) return 2;
  if (n.endsWith('.cbz')) return 3;
  return 4;
}

Future<void> _openFromTorBox(BuildContext context, int id, List<TbFile> files, {String kind = 'torrents', Pick? inside}) async {
  final key = Store.apiKey;
  final books = files.where((f) => _isBook(f.name)).toList()..sort((a, b) => _bookRank(a.name).compareTo(_bookRank(b.name)));
  final audio = files.where((f) => isAudio(f.name)).toList();

  if (books.isEmpty && audio.isNotEmpty) {
    final name = files.first.downloadName;
    // A download with several audiobooks in it: show them, let the user pick, and add each as its own audiobook.
    final groups = TorBox.groupAudio(audio);
    if (groups.length >= 2) {
      // Only one book of the pack was asked for: add that one, when it's clear which it is.
      final own = inside == null ? <int>[] : [for (var i = 0; i < groups.length; i++) if (fitOf(inside.title, inside.author, groups[i].name, series: inside.series) == CopyFit.exact) i];
      if (own.length == 1) {
        final b = Book('tbx:$kind:$id:f${own.first}', inside!.title, inside.author.isEmpty ? 'In your TorBox' : inside.author);
        if (!Store.library().any((x) => x.id == b.id)) Store.addBook(b);
        if (inside.cover.isNotEmpty) Store.p.setString('acover_${b.id}', inside.cover);
        fileAudioSeries(b, series: inside.series, number: inside.number);
        refreshApp();
        toast(context, 'Added ${b.title}');
        openItem(context, Item.a(b));
        return;
      }
      final have = {for (final b in Store.library()) b.id};
      final items = [
        for (var i = 0; i < groups.length; i++)
          PackBook(TbFile(kind, id, name, i, groups[i].name), groups[i].name, have.contains('tbx:$kind:$id:f$i')),
      ];
      final chosen = await pickPackBooks(context, items, name, audio: true);
      if (chosen == null || chosen.isEmpty || !context.mounted) return;
      for (final c in chosen) {
        Store.addBook(Book('tbx:$kind:$id:f${c.fileId}', c.name, 'In your TorBox'));
      }
      refreshApp();
      () async {
        for (final c in chosen) {
          await fillAudiobook(Book('tbx:$kind:$id:f${c.fileId}', c.name, 'In your TorBox'));
        }
        refreshApp();
      }();
      toast(context, 'Added ${chosen.length} audiobooks to your library');
      openItem(context, Item.a(Book('tbx:$kind:$id:f${chosen.first.fileId}', chosen.first.name, 'In your TorBox')));
      return;
    }
    openItem(context, Item.a(Book('tbx:$kind:$id', name, 'In your TorBox')));
    return;
  }
  if (books.isEmpty) {
    final archive = files.any((f) => RegExp(r'\.(zip|rar|7z|tar|gz)$', caseSensitive: false).hasMatch(f.name));
    if (archive) {
      toast(context, "The books are inside a .zip or .rar archive, which Bad Wolf can't unpack yet. Pick another source.");
      return;
    }
    final kfx = files.any((f) => RegExp(r'\.kfx$', caseSensitive: false).hasMatch(f.name));
    toast(context, kfx ? "TorBox has it, but only as a Kindle KFX file, which Bad Wolf can't open. Pick another source." : 'TorBox has it, but there is no book file inside.');
    return;
  }

  // Anything that holds more than one book (separate files, versions, or whole-series files): one picker, split properly.
  final own = inside == null
      ? <PackBook>[]
      : splitPack(books).where((x) => fitOf(inside.title, inside.author, x.file.name.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), ''), series: inside.series) == CopyFit.exact).toList();
  if (own.length == 1) {
    await addAndOpen(context, () async {
      final got = await _import(await Net.bytes(TorBox.fileUrl(key, kind, id, own.first.file.fileId)), own.first.file.name);
      return context.mounted ? await _checked(context, got, inside!) : inside!.use(got);
    }, 'Downloading from TorBox…');
    return;
  }
  if (isPackDownload(books, files.first.downloadName)) {
    await addSmartPack(context, kind, id, books, files.first.downloadName);
    return;
  }
  final pick = splitPack(books).isNotEmpty ? splitPack(books).first.file : books.first;
  if (!context.mounted) return;
  await addAndOpen(context, () async {
    final got = await _import(await Net.bytes(TorBox.fileUrl(key, kind, id, pick.fileId)), pick.name);
    final p = Pick.of(kind, id);
    return p == null ? got : (context.mounted ? await _checked(context, got, p) : p.use(got)); // under the name and series of the book you picked, not what the file says
  },
      'Downloading from TorBox…');
}

/// Watches one torrent in TorBox. Closes with its files when it's ready, or with null if the reader stops waiting.
class _TorBoxWait extends StatefulWidget {
  final int id;
  final String kind; // 'torrents' or 'usenet'
  final AddonSource? src;
  final (String, VoidCallback)? Function()? next;
  const _TorBoxWait(this.id, {this.kind = 'torrents', this.src, this.next});
  @override
  State<_TorBoxWait> createState() => _TorBoxWaitState();
}

class _TorBoxWaitState extends State<_TorBoxWait> {
  Timer? timer;
  double progress = 0;
  String name = '';
  String? error;
  int checks = 0;
  int emptyChecks = 0;
  String? dead; // it failed for good
  (String, VoidCallback)? other;

  @override
  void initState() {
    super.initState();
    _check();
    timer = Timer.periodic(const Duration(seconds: 4), (_) => _check());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  bool _busy = false;

  Future<void> _check() async {
    if (_busy) return;
    _busy = true;
    try {
      final t = await TorBox.torrent(Store.apiKey, widget.id, kind: widget.kind);
      if (!mounted) return;
      checks++;
      if (t.$1 && t.$4.isNotEmpty) {
        timer?.cancel();
        Navigator.of(context).pop(t.$4);
        return;
      }
      // Finished but TorBox lists no files (it can take a moment): after a few looks, say so instead of waiting forever.
      if (t.$1 && ++emptyChecks >= 4) {
        timer?.cancel();
        Navigator.of(context).pop(<TbFile>[]);
        return;
      }
      setState(() {
        progress = t.$2;
        name = t.$3;
        error = null;
      });
    } on TorBoxFailed catch (x) {
      // It will never finish: stop looking, say so, and don't offer this copy first again.
      timer?.cancel();
      if (widget.src != null) BadCopies.add(widget.src!);
      other = widget.next?.call();
      if (mounted) setState(() => dead = other == null ? '$x. There is no other copy it\u2019s sure about right now, but you can look through All copies.' : '$x.\n\nNext best: ${other!.$1}');
    } catch (x) {
      // TorBox can take a moment to list a torrent it just accepted.
      if (mounted && ++checks > 3) setState(() => error = x.toString().replaceFirst('Exception: ', ''));
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: C.panel,
        title: Text(dead == null ? 'Getting it from TorBox' : 'This copy didn\u2019t work', style: const TextStyle(color: Colors.white)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (name.isNotEmpty) Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted)),
          const SizedBox(height: 12),
          if (dead != null) Text(dead!, style: const TextStyle(color: C.text, height: 1.4)) else ...[
          LinearProgressIndicator(value: progress > 0 ? progress.clamp(0.0, 1.0).toDouble() : null),
          const SizedBox(height: 8),
          Text(progress >= 0.995 ? 'TorBox is finishing it up\u2026' : progress > 0 ? '${(progress * 100).round()}%' : 'Waiting for TorBox…', style: const TextStyle(color: Colors.white)),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.red))),
          const SizedBox(height: 8),
          const Text('Most books are ready in seconds. If not, you can leave this; it keeps going in TorBox and shows in Downloads.',
              style: TextStyle(color: C.muted, fontSize: 12)),
          ],
        ]),
        actions: [
          if (dead != null) ...[
            TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(other == null ? 'OK' : 'Not now', style: const TextStyle(color: C.muted))),
            if (other != null)
              TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    other!.$2();
                  },
                  child: const Text('Try another copy')),
          ] else
          TextButton(
            onPressed: () {
              timer?.cancel();
              toast(context, 'Still downloading in TorBox. You can watch it in Downloads.');
              Navigator.of(context).pop();
            },
            child: const Text('Leave it in TorBox'),
          ),
        ],
      );
}
