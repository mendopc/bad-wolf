import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'data.dart';
import 'music.dart';
import 'music_check.dart';
import 'player.dart' show Offline;
import 'storage.dart' show PhoneSpace;

// ---------- finding a song's best copy, by itself ----------
//
// Fastest first: the phone, your own TorBox, copies seen before, then the sources on your PC. The moment one that TorBox
// already has cached turns up it's used; anything slower is only fetched when there is no such copy.

class Cand {
  final String kind, url, hash, title, fit, format;
  final int seeders, size;
  final double score;
  const Cand(this.kind, this.url, this.hash, this.title, this.fit, this.format, this.seeders, this.size, this.score);
  factory Cand.fromJson(Map j) {
    num n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;
    return Cand('${j['kind']}', '${j['url'] ?? ''}', '${j['infoHash'] ?? ''}'.toLowerCase(), '${j['title'] ?? ''}', '${j['fit'] ?? ''}', '${j['format'] ?? ''}', n(j['seeders']).toInt(), n(j['size']).toInt(), n(j['score']).toDouble());
  }
  String get key => hash.isNotEmpty ? hash : '$kind|$title|$size'.toLowerCase();
  bool get nzb => kind == 'nzb';

  /// Everything by an artist, or anything that size: only when there's nothing smaller.
  bool get huge => fit == 'disco' || size > 2000000000;
}

/// A song waiting for TorBox to fetch its copy.
class Wait {
  final String kind;
  final int dl, at;
  final List<String> tried;
  final int more; // how many other small copies there are
  double last;
  int moved, slept = 0;
  Wait(this.kind, this.dl, this.at, this.tried, {this.last = 0, this.more = 0}) : moved = Mu.now;
  factory Wait.fromJson(List j) => Wait('${j[0]}', (j[1] as num).toInt(), (j[2] as num).toInt(), [for (final x in j[3] as List) '$x'], more: j.length > 4 ? (j[4] as num).toInt() : 0);
  List toJson() => [kind, dl, at, tried, more];
}

class NoSignal implements Exception {}

/// Looking once more for a playlist's missing songs, because you asked.
class Hunt {
  final int of;
  int done = 0, found = 0;
  bool over = false, cut = false; // cut: the connection or the PC was gone
  Hunt(this.of);
}

/// The PC stopped answering halfway: that says nothing about whether the song is out there.
class CutShort implements Exception {}

/// TorBox has no free spot, or wants a short break: the same copy again later.
class Full implements Exception {}

/// Something went wrong that says nothing about the copy (a timeout, "try again later").
class Hiccup implements Exception {}

/// TorBox won't take this copy right now: on to the next one.
class Refused implements Exception {}

/// The file turned out to be another song.
class WrongSong implements Exception {
  final String what;
  const WrongSong(this.what);
  @override
  String toString() => 'it was another song ($what)';
}

class Finder {
  static String get key => Store.apiKey;

  /// The last thing that kept songs from being found, for a line at the top of the music pages ('' when all is well).
  static String trouble = '';
  static void _trouble(String t) {
    if (trouble == t) return;
    trouble = t;
    Mu.poke();
  }

  static List<Addon> get _addons => Addons.enabled().where((a) => a.music).toList();

  // ---- your own TorBox ----

  static final _shelf = <String, List<(Copy, String)>>{}; // a word of the file's name -> files
  static final _onShelf = <String>{};
  static final _mine = <String, int>{}; // finished torrents by their hash
  static int _shelfAt = 0;
  static Future<void>? _filling;

  static void _put(String kind, int dl, String name, String hash, List files) {
    if (kind == 'torrents' && hash.isNotEmpty) _mine[hash] = dl;
    for (final f in files) {
      if (f is! Map || f['id'] is! num) continue;
      final path = '${f['name'] ?? f['short_name'] ?? ''}';
      if (!isMusicFile(path)) continue;
      final c = Copy(kind, dl, (f['id'] as num).toInt(), path, hash: hash, size: ((f['size'] ?? 0) as num).toInt());
      if (!_onShelf.add(c.id)) continue;
      final full = path.contains('/') ? path : '$name/$path';
      for (final w in mWords(full.split('/').last.replaceAll('_', ' ')).toSet()) {
        (_shelf[w] ??= []).add((c, full.toLowerCase().contains(name.toLowerCase()) ? full : '$name/$full'));
      }
    }
  }

  static Future<void> _fill() {
    if (Mu.now - _shelfAt < 20 * 60000) return Future.value();
    return _filling ??= () async {
      try {
        final all = await TorBox.everything(key).timeout(const Duration(seconds: 25));
        var n = 0;
        for (final d in all) {
          if (!(d['download_finished'] == true || d['download_present'] == true) || d['id'] is! num) continue;
          _put('${d['_kind']}', (d['id'] as num).toInt(), '${d['name'] ?? ''}', '${d['hash'] ?? ''}'.toLowerCase(), (d['files'] ?? const []) as List);
          if (++n % 150 == 0) await Future<void>.delayed(Duration.zero); // let the screen draw
        }
        _shelfAt = Mu.now;
      } catch (_) {
        _shelfAt = Mu.now - 18 * 60000; // try again in two minutes
      } finally {
        _filling = null;
      }
    }();
  }

  static Copy? _own(Song s) {
    final want = mWords(plainName(s.title));
    if (want.isEmpty) return null;
    // Look under the rarest word of the title.
    List<(Copy, String)>? l;
    for (final w in want) {
      final x = _shelf[w];
      if (x == null) return null;
      if (l == null || x.length < l.length) l = x;
    }
    final not = _bad[s.id] ?? const <String>{};
    final pool = [for (final x in l!.take(4000)) if (!not.contains('${x.$1.kind}:${x.$1.dl}') && !not.contains(x.$1.hash)) x];
    final b = bestFile(s, [for (var i = 0; i < pool.length; i++) (i, pool[i].$2, pool[i].$1.size)], artistToo: true);
    return b == null ? null : pool[b.$1].$1;
  }

  // ---- copies seen before ----

  static Map<String, List<Cand>>? _seenKept; // artist -> copies, newest first
  static Map<String, List<Cand>> get _seen {
    if (_seenKept != null) return _seenKept!;
    final out = <String, List<Cand>>{};
    try {
      for (final e in (jsonDecode(Store.p.getString('mu_seen') ?? '{}') as Map).entries) {
        out['${e.key}'] = [
          for (final x in e.value as List) Cand('magnet', 'magnet:?xt=urn:btih:${x[0]}', '${x[0]}', '${x[1]}', '${x[2]}', '${x[3]}', (x[4] as num).toInt(), (x[5] as num).toInt(), 0),
        ];
      }
    } catch (_) {}
    return _seenKept = out;
  }

  static Timer? _seenSave;
  // Only what a torrent is called and how it's found: no links, those run out.
  static void _keepSeen() => _seenSave ??= Timer(const Duration(seconds: 4), () {
        _seenSave = null;
        final l = _seen.entries.toList().reversed.take(200);
        Store.p.setString('mu_seen', jsonEncode({for (final e in l.toList().reversed) e.key: [for (final c in e.value.take(40)) [c.hash, c.title, c.fit, c.format, c.seeders, c.size]]}));
      });
  static String _who(Song s) => mWords(leadArtist(s.artist)).join(' ');

  static void _remember(Song s, List<Cand> l) {
    final who = _who(s), had = _seen.remove(who) ?? [];
    _seen[who] = had; // the last one looked at goes last
    if (l.any((c) => c.hash.length == 40)) _keepSeen();
    for (final c in l) {
      if (c.hash.length != 40 || had.any((x) => x.hash == c.hash)) continue;
      had.insert(0, c);
    }
    if (had.length > 120) had.removeRange(120, had.length);
  }

  static final _cached = <String>{}, _notCached = <String, int>{};

  /// Which of these TorBox has. Asked once per copy, and again after half an hour for the ones it didn't have.
  static Future<void> _check(Iterable<Cand> l) async {
    final ask = {for (final c in l) if (c.hash.length == 40 && !_cached.contains(c.hash) && Mu.now - (_notCached[c.hash] ?? 0) > 30 * 60000) c.hash}.toList();
    if (ask.isEmpty) return;
    final got = await TorBox.cached(key, ask);
    for (final h in ask) {
      got.contains(h) ? _cached.add(h) : _notCached[h] = Mu.now;
    }
  }

  static int _fitRank(Cand c) => switch (c.fit) { 'song' => 0, 'album' => 1, _ => 2 };

  /// The best cached copy that really has the song in it.
  static Cand? _instant(Song s, Iterable<Cand> l, Set<String> not) {
    Cand? best;
    var top = -1.0;
    for (final c in l) {
      if (!_cached.contains(c.hash) || not.contains(c.key)) continue;
      final files = TorBox.filesOf[c.hash];
      if (files == null || files.isEmpty) continue;
      final b = bestFile(s, [for (var i = 0; i < files.length; i++) (i, files[i], 0)], release: c.title);
      if (b == null) continue;
      final lossless = RegExp(r'\.(flac|wav)$', caseSensitive: false).hasMatch(b.$2);
      final v = fileFit(s, b.$2, release: c.title) * 10 - _fitRank(c) * 0.4 + (lossless == Mu.best ? 2 : 0);
      if (v > top) {
        top = v;
        best = c;
      }
    }
    return best;
  }

  static int _silent = 0;

  /// Asks the addon, a batch at a time.
  static Stream<List<Cand>> _ask(Song s, bool fast, [bool wide = false]) async* {
    final l = _addons;
    if (l.isEmpty) {
      _trouble(Addons.enabled().isEmpty ? 'Add the addon on your PC to find songs.' : 'Restart the addon on your PC, so it can find songs too.');
      throw NoSignal();
    }
    // The PC didn't answer a moment ago: no use in every song waiting for it again.
    if (!fast && Mu.now - _silent < 20000) throw NoSignal();
    var heard = false, whole = true;
    for (final a in l) {
      try {
        final u = Uri.parse('${a.base}music.json').replace(queryParameters: {'artist': leadArtist(s.artist), 'title': s.title, 'album': s.album, if (fast) 'fast': '1', if (wide) 'wide': '1'});
        final r = await Net.client.send(http.Request('GET', u)..headers.addAll(Net.ua)).timeout(const Duration(seconds: 7));
        if (r.statusCode >= 400) {
          await r.stream.drain<void>();
          continue;
        }
        heard = true;
        var end = false;
        _trouble('');
        await for (final line in r.stream.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).timeout(const Duration(seconds: 40), onTimeout: (e) => e.close())) {
          if (line.trim().isEmpty) continue;
          try {
            final j = jsonDecode(line);
            if (j is! Map) continue;
            if (j['speeds'] is Map) {
              for (final e in (j['speeds'] as Map).entries) {
                if (e.value is num && e.value > 0) _speeds['${e.key}'] = (e.value as num).toDouble();
              }
            }
            if (j['done'] == true) {
              end = true;
              break;
            }
            final c = [for (final x in (j['sources'] as List? ?? const [])) if (x is Map) Cand.fromJson(x)];
            if (c.isNotEmpty) yield c;
          } catch (_) {}
        }
        if (!end) whole = false;
      } on TimeoutException {
        continue;
      } on SocketException {
        continue;
      } on http.ClientException {
        continue;
      }
    }
    if (!heard) {
      _silent = Mu.now;
      _trouble("Can't reach your PC, so new songs can't be looked up. Songs you already have still play.");
      throw NoSignal();
    }
    if (!whole) throw CutShort();
  }

  // ---- looking (nothing is added to TorBox) ----

  static Map<String, Set<String>>? _badKept; // song -> copies that turned out wrong or don't play
  static Map<String, Set<String>> get _bad {
    if (_badKept != null) return _badKept!;
    try {
      _badKept = {for (final e in (jsonDecode(Store.p.getString('mu_bad') ?? '{}') as Map).entries) '${e.key}': {for (final x in e.value as List) '$x'}};
    } catch (_) {
      _badKept = {};
    }
    return _badKept!;
  }

  static void _badCopy(Song s, String k) {
    if (k.isEmpty) return;
    final l = _bad.remove(s.id) ?? {};
    _bad[s.id] = l..add(k);
    while (_bad.length > 800) {
      _bad.remove(_bad.keys.first);
    }
    _saveBad();
  }

  static void markBad(Song s, String k) => _badCopy(s, k);
  static bool isBad(Song s, String k) => _bad[s.id]?.contains(k) ?? false;
  static void _saveBad() => Store.p.setString('mu_bad', jsonEncode({for (final e in _bad.entries) e.key: e.value.skip(math.max(0, e.value.length - 40)).toList()}));

  static final _from = <String, String>{for (final x in Store.p.getStringList('mu_from') ?? const <String>[]) if (x.contains(' ')) x.substring(0, x.indexOf(' ')): x.substring(x.indexOf(' ') + 1)}; // download -> the copy it came from
  static void _cameFrom(String kind, int dl, String k) {
    if (k.isEmpty || _from['$kind:$dl'] == k) return;
    _from['$kind:$dl'] = k;
    Store.p.setStringList('mu_from', [for (final e in _from.entries.skip(math.max(0, _from.length - 600))) '${e.key} ${e.value}']);
  }

  static final _fails = <String, int>{}, _tappedAt = <String, int>{};
  static final _refused = <String, int>{}; // copy -> until when it isn't tried again
  static bool _isRefused(String k) => (_refused[k] ?? 0) > Mu.now;

  /// Finds the copy to use. The first is one that's ready now; the second, when there is none, the ones to fetch, best first.
  static Future<(Cand?, List<Cand>)> _pick(Song s, {bool fast = false, bool wide = false, List<Cand>? into}) async {
    final not = {...?_bad[s.id], for (final e in _refused.entries) if (e.value > Mu.now) e.key};
    final had = List<Cand>.from(_seen[_who(s)] ?? const <Cand>[]);
    if (had.isNotEmpty) {
      await _check(had);
      final c = _instant(s, had, not);
      if (c != null) return (c, const <Cand>[]);
    }
    final all = into ?? <Cand>[];
    var cut = false;
    final plain = mWords(plainName(s.album)).join(' ');
    // Nothing ready among the song's own album? Its other releases, then everything by the artist, may have it.
    for (final album in [s.album, if (plain.isNotEmpty && plain != mWords(plainName(s.title)).join(' ')) '', 'discography', 'greatest hits']) {
      // Only an artist with a lot of releases around has one of those.
      if (album == 'greatest hits' && all.length + had.length < 12) break;
      try {
        await for (final batch in _ask(album == s.album ? s : Song(s.id, s.title, s.artist, album: album, ms: s.ms), fast, wide)) {
          final fresh = [for (final c in batch) if (!all.any((x) => x.key == c.key)) c];
          all.addAll(fresh);
          _remember(s, fresh);
          await _check(fresh);
          final c = _instant(s, fresh, not);
          if (c != null) return (c, const <Cand>[]);
        }
      } on CutShort {
        cut = true;
        break;
      } on NoSignal {
        if (all.isEmpty) rethrow;
        break;
      }
    }
    // Nothing ready: the ones to fetch, what would be in first at the top. Something huge only comes after everything small,
    // and nobody sharing it means waiting for nothing.
    bool alive(Cand c) => c.nzb || c.seeders > 0;
    final l = [
      for (final c in all)
        if (!not.contains(c.key) && !_isDead(c.key) && alive(c) && c.size <= _tooBig) c,
    ]..sort((a, b) => a.huge != b.huge ? (a.huge ? 1 : -1) : _secs(a).compareTo(_secs(b)));
    if (cut && l.isEmpty) throw CutShort();
    return (null, l);
  }

  static const _tooBig = 3000000000;

  /// Megabytes a second to expect, by how many people share a copy ('u' is Usenet). The PC sends better numbers, from
  /// how fast downloads really went.
  static final _speeds = {'t1': 0.7, 't2': 1.5, 't3': 3.0, 't4': 5.0, 't5': 7.0, 'u': 8.0};

  /// Seconds until a copy would be in: 100 MB from two people is there long before 5 GB from two hundred.
  /// [live]: what TorBox itself just said (people sharing it, size).
  static double _secs(Cand c, [(int, int)? live]) {
    final n = live?.$1 ?? c.seeders, size = (live?.$2 ?? 0) > 0 ? live!.$2 : c.size;
    final mb = size > 0 ? size / 1e6 : (c.fit == 'song' ? 12 : c.fit == 'album' ? 150 : 3000);
    final by = c.nzb ? 'u' : n < 2 ? 't1' : n < 5 ? 't2' : n < 15 ? 't3' : n < 50 ? 't4' : 't5';
    var t = (c.nzb ? 60 : 25) + mb / _speeds[by]!;
    if (c.format.toUpperCase() == 'FLAC' && !Mu.best) t *= 1.4; // an MP3 when there's a choice
    if (mb > 300) t *= 1 + (mb - 300) / 250; // a big album only when there's nothing smaller
    // A site's number is often old, and one or two on it usually means nobody is left.
    return c.nzb || live != null ? t : t * (n < 3 ? 5 : 2) + 60;
  }

  /// The copy that would be in first, of the ones that are really being shared, asked before anything is added. One TorBox
  /// can't tell about is only used when nothing better is certain; one with nobody sharing never is.
  static Future<Cand?> _firstIn(List<Cand> l) async {
    for (final group in [l.where((c) => !c.huge).toList(), l.where((c) => c.huge).toList()]) {
      Cand? maybe;
      for (var i = 0; i < group.length && i < 18; i += 6) {
        final got = <(Cand, double, bool)>[];
        await Future.wait([
          for (final c in group.skip(i).take(6))
            () async {
              if (c.nzb) return got.add((c, _secs(c), true));
              final live = c.hash.length == 40 ? await TorBox.sharedBy(key, c.hash) : null;
              if (live != null && live.$1 == 0) return _markDead(c.key);
              if (live != null && live.$2 > (c.huge ? _tooBig : 2000000000)) return;
              got.add((c, _secs(c, live), live != null));
            }(),
        ]);
        got.sort((a, b) => a.$2.compareTo(b.$2));
        final sure = got.where((x) => x.$3).firstOrNull;
        if (sure != null) return sure.$1;
        maybe ??= got.firstOrNull?.$1;
      }
      if (maybe != null) return maybe;
    }
    return null;
  }

  static String _whyNot(List<Cand> seen) => seen.isEmpty ? 'n' : 'd';

  static final _slow = <String, Set<String>>{}; // song -> copies that took too long while there were others
  static final _hard = <String>{}; // songs that only something huge has: after the ones that go quickly

  static final _lookLine = <Song>[];
  static int _looking = 0;

  /// Looks songs up quietly, a few at a time, so their badges can say what to expect.
  static void lookAll(Iterable<Song> l) {
    if (Mu.offline || key.isEmpty) return;
    for (final s in l) {
      if (Mu.step(s).$1 != Stage.none || _lookLine.any((x) => x.id == s.id)) continue;
      _lookLine.add(s);
    }
    while (_looking < 2 && _lookLine.isNotEmpty) {
      _looking++;
      unawaited(_lookNext().whenComplete(() => _looking--));
    }
  }

  /// Forgets what hasn't been looked up yet (you left the page it was for).
  static void lookNoMore() => _lookLine.clear();

  static final hunts = <String, Hunt>{}; // playlist -> how it's going, or how it went
  static final _hunting = <String>{};
  static bool huntingAny(Iterable<Song> l) => l.any((s) => _hunting.contains(s.id));

  /// "Retry missing songs": looks for these once more and gets what turns up. It goes on when you leave the page.
  static Future<void> hunt(String id, List<Song> l) async {
    if (hunts[id]?.over == false) return;
    final todo = [for (final s in l) if (!_hunting.contains(s.id)) s], h = hunts[id] = Hunt(todo.length);
    if (Mu.offline || key.isEmpty || todo.isEmpty) {
      h.cut = todo.isNotEmpty;
      h.over = true;
      return Mu.poke();
    }
    _hunting.addAll([for (final s in todo) s.id]);
    Mu.poke();
    Future<void> work() async {
      while (todo.isNotEmpty && !h.cut) {
        final s = todo.removeAt(0);
        Mu.setLive(s.id, Stage.looking);
        try {
          await _fill();
          final own = _own(s);
          if (own != null) {
            Mu.copies[s.id] = own;
            Mu.save(['copies']);
            h.found++;
            continue;
          }
          final seen = <Cand>[];
          final (now, later) = await _pick(s, wide: true, into: seen);
          Mu.look(s.id, now != null ? 'c' : (later.isNotEmpty ? 'u' : 'x'), _whyNot(seen));
          if (now == null && later.isEmpty) continue;
          h.found++;
          if (now == null) {
            // Slow, but it's there: off to the PC, or into this phone's own line.
            Mu.clearLive(s.id);
            if (!await toPc([s], rank: 2)) unawaited(get(s).then((_) {}, onError: (_) {}));
          }
        } on NoSignal {
          h.cut = true;
        } catch (_) {
        } finally {
          h.done++;
          _hunting.remove(s.id);
          if (Mu.live[s.id]?.$1 == Stage.looking) Mu.clearLive(s.id);
          Mu.poke();
        }
      }
    }

    await Future.wait([work(), work(), work()]);
    _hunting.removeAll([for (final s in todo) s.id]);
    h.over = true;
    Mu.poke();
  }

  static Future<void> _lookNext() async {
    while (_lookLine.isNotEmpty) {
      final s = _lookLine.removeAt(0);
      if (Mu.step(s).$1 != Stage.none) continue;
      Mu.setLive(s.id, Stage.looking);
      try {
        await _fill();
        final own = _own(s);
        if (own != null) {
          Mu.copies[s.id] = own;
          Mu.save(['copies']);
          continue;
        }
        final seen = <Cand>[];
        final (now, later) = await _pick(s, into: seen);
        Mu.look(s.id, now != null ? 'c' : (later.isNotEmpty ? 'u' : 'x'), _whyNot(seen));
      } on NoSignal {
        _lookLine.clear();
      } catch (_) {
      } finally {
        if (Mu.live[s.id]?.$1 == Stage.looking) Mu.clearLive(s.id);
      }
    }
  }

  // ---- getting ----

  static final _busy = <String, Future<Copy?>>{};

  /// The song's file in TorBox, found and added if it has to be. Null when it isn't ready yet: it's then being fetched
  /// (its badge says so), or there is no copy.
  /// [tapped]: somebody is waiting for this very song, so it doesn't stand in line behind the others.
  /// [rank]: 1 for what's playing now and what comes after it, 2 for a band you're looking at, 3 for the rest.
  static Future<Copy?> get(Song s, {bool fast = false, bool tapped = false, int rank = 3}) {
    final c = Mu.copies[s.id];
    if (c != null) return Future.value(c);
    // The same song is there already, from another album or an import: that one.
    final twin = Mu.copies[Mu.had(s) ?? ''];
    if (twin != null && !(_bad[s.id]?.contains(twin.hash) ?? false) && !(_bad[s.id]?.contains('${twin.kind}:${twin.dl}') ?? false)) {
      Mu.learn(s);
      return Future.value(_have(s, twin));
    }
    return _busy[s.id] ??= _get(s, fast, tapped, rank).whenComplete(() {
      _busy.remove(s.id);
    });
  }

  /// Is it one worth waiting for? Not dead, refused or found to be bad.
  static bool _usable(Song s, Cand c) => !_isRefused(c.key) && !_isDead(c.key) && !(_bad[s.id]?.contains(c.key) ?? false);

  /// You're waiting for this song and there's no instant copy yet: a small one gets going while the search goes on.
  static Future<void> _early(Song s, List<Cand> soFar) async {
    try {
      if (waits.containsKey(s.id) || Mu.copies.containsKey(s.id) || !_room(true)) return;
      final l = [for (final c in soFar) if (!c.huge && (c.nzb || c.seeders > 0) && _usable(s, c)) c]..sort((a, b) => _secs(a).compareTo(_secs(b)));
      final one = await _firstIn(l);
      if (one == null || waits.containsKey(s.id) || Mu.copies.containsKey(s.id)) return;
      await _add(s, one, more: l.length - 1);
      if (Mu.copies.containsKey(s.id)) _unwait(s.id);
    } catch (_) {} // the search itself goes on
  }

  /// The song is in: what was still coming for it isn't needed.
  static void _unwait(String id) {
    final l = waits.remove(id);
    if (l == null) return;
    _saveWaits();
    for (final w in l) {
      unawaited(_drop(w));
    }
  }

  static Future<Copy?> _get(Song s, bool fast, bool tapped, int rank) async {
    if (key.isEmpty) {
      _trouble('Connect TorBox in the menu to play music.');
      return null;
    }
    if (_pc.contains(s.id) && !tapped && rank < 3) first([s]);
    // Tapped, and what was on its way for it hasn't moved for a good while: from the start, with another copy.
    if (tapped && (waits[s.id]?.every((w) => w.last < 0.05 && Mu.now - w.at > 8 * 60000) ?? false)) {
      for (final w in waits[s.id]!) {
        if (w.tried.isNotEmpty) _badCopy(s, w.tried.last);
      }
      _unwait(s.id);
    }
    if (waits.containsKey(s.id) || (_pc.contains(s.id) && !tapped)) return null;
    if (tapped) {
      _queued.remove(s.id);
      _tappedAt[s.id] = Mu.now;
    }
    _lookLine.removeWhere((x) => x.id == s.id);
    Mu.learn(s);
    Mu.setLive(s.id, Stage.looking);
    final soFar = <Cand>[];
    Future<void>? early;
    Timer? timer;
    try {
      await _fill();
      final own = _own(s);
      if (own != null) return _have(s, own);
      // Tapped: the PC gets going at once, while this phone looks whether TorBox has it ready. Whoever has it first wins.
      final pc = tapped && await toPc([s], rank: 0);
      if (tapped && !pc) timer = Timer(const Duration(seconds: 5), () => early = _early(s, soFar));
      var wide = false;
      for (var i = 0; i < 5; i++) {
        final (now, found) = await _pick(s, fast: fast, wide: wide, into: soFar);
        if (now != null) {
          final Copy? got;
          try {
            got = await _add(s, now, cached: true);
          } on Full {
            return _backInLine(s, tapped, full: true);
          } on Hiccup {
            return _backInLine(s, tapped);
          } on Refused {
            continue; // not looked at again for a while
          }
          if (got != null) {
            timer?.cancel();
            final c = _have(s, got);
            unawaited(early?.then((_) => _unwait(s.id)));
            return c;
          }
          _badCopy(s, now.key);
          continue;
        }
        // The PC has it in hand: it does the rest.
        if (_pc.contains(s.id)) {
          Mu.look(s.id, 'u');
          return null;
        }
        // The slow ones from before only when nothing else is left, and then with more patience.
        final slow = _slow[s.id] ?? const <String>{};
        List<Cand> quick() => [for (final c in found) if (!c.huge && !slow.contains(c.key) && _usable(s, c)) c];
        List<Cand> later() => quick().isNotEmpty ? quick() : [for (final c in found) if (_usable(s, c)) c];
        timer?.cancel();
        await early;
        if (later().isEmpty && !waits.containsKey(s.id)) {
          if (found.any((c) => _isRefused(c.key))) return _backInLine(s, tapped);
          if (!wide && found.isNotEmpty) {
            wide = true;
            continue;
          }
          Mu.look(s.id, 'x', _whyNot(soFar));
          return null;
        }
        Mu.look(s.id, 'u');
        // The PC can do the waiting: it goes on while this phone sleeps.
        if (!tapped && await toPc([s], rank: rank)) return null;
        if (!tapped && rank > 1 && later().every((c) => c.huge) && _hard.add(s.id) && _queued.keys.any((k) => k != s.id && !_hard.contains(k))) {
          return _backInLine(s, false, wait: false);
        }
        var said = 0;
        while (!waits.containsKey(s.id)) {
          if (!_room(tapped)) return _backInLine(s, tapped, full: true);
          final one = await _firstIn(later());
          if (one == null) break;
          try {
            await _add(s, one, more: math.max(0, quick().length - 1));
          } on Full {
            return _backInLine(s, tapped, full: true);
          } on Hiccup {
            return _backInLine(s, tapped);
          } on Refused {
            if (++said >= 4) return _backInLine(s, tapped);
            continue;
          }
          if (!waits.containsKey(s.id)) _badCopy(s, one.key); // its link is gone
        }
        if (!waits.containsKey(s.id)) {
          if (said > 0) return _backInLine(s, tapped);
          // Everything small was dead: once more, looking everywhere (the dead ones are left out then).
          if (!wide || later().length > 18) {
            wide = true;
            continue;
          }
          Mu.look(s.id, 'x', _whyNot(soFar));
          return null;
        }
        // You're waiting for this one: get a second copy going, from Usenet if the first is a torrent and the other way
        // round. Whichever is in first plays.
        if (tapped && waits[s.id]!.length < 2 && _room(true)) {
          final k = waits[s.id]!.first, rest = [for (final c in quick()) if (c.key != k.tried.last) c], nzb = k.kind == 'usenet';
          final two = await _firstIn([for (final c in rest) if (c.nzb != nzb) c]) ?? await _firstIn([for (final c in rest) if (c.nzb == nzb) c]);
          try {
            if (two != null) await _add(s, two, more: rest.length - 1);
          } catch (_) {} // one is on its way
        }
        return null;
      }
      Mu.look(s.id, 'x', 'w');
      return null;
    } finally {
      timer?.cancel();
      if (Mu.live[s.id]?.$1 == Stage.looking) _pc.contains(s.id) ? Mu.setLive(s.id, Stage.getting) : Mu.clearLive(s.id);
    }
  }

  static final _slips = <String, int>{}; // song -> hiccups in a row
  static final _notBefore = <String, int>{};
  static int _fullUntil = 0;

  /// Back in line with the same copies, to be tried again in a while.
  static Copy? _backInLine(Song s, bool tapped, {bool full = false, bool wait = true}) {
    if (!wait) {
      // just behind the others
    } else if (full) {
      _fullUntil = math.max(_fullUntil, Mu.now + (_ours >= (tapped ? 9 : 6) ? 0 : 60000));
    } else {
      final n = _slips[s.id] = (_slips[s.id] ?? 0) + 1;
      if (n > 6) {
        _slips.remove(s.id);
        Mu.look(s.id, 'u');
        return null;
      }
      _notBefore[s.id] = Mu.now + 30000 * n;
    }
    if (tapped) {
      final rest = Map.of(_queued)..remove(s.id);
      _queued
        ..clear()
        ..[s.id] = s
        ..addAll(rest);
    } else {
      _queued[s.id] = s;
    }
    Mu.setLive(s.id, Stage.queued);
    _saveLine();
    _tickOn();
    return null;
  }

  static Copy _have(Song s, Copy c) {
    if (_pc.remove(s.id)) {
      _savePc();
      unawaited(_tellPc({'remove': [s.id]}));
    }
    if (waits.containsKey(s.id)) _unwait(s.id);
    _slips.remove(s.id);
    _slow.remove(s.id);
    _hard.remove(s.id);
    _fails.remove(s.id);
    _again.remove(s.id);
    _doneAt.add(Mu.now);
    Mu.copies[s.id] = c;
    Mu.look(s.id, 'c');
    Mu.clearLive(s.id);
    Mu.save(['copies', 'songs']);
    onReady(s);
    return c;
  }

  /// Told when a song has become playable.
  static void Function(Song) onReady = (_) {};

  /// Forgets a copy that didn't play, so another one is found.
  static void broken(Song s, {bool wrong = false}) {
    final c = Mu.copies.remove(s.id);
    Mu.setApart(s.id);
    if (c == null) return;
    _badCopy(s, c.hash);
    _badCopy(s, _from['${c.kind}:${c.dl}'] ?? '');
    _badCopy(s, '${c.kind}:${c.dl}');
    _onShelf.remove(c.id);
    for (final l in _shelf.values) {
      l.removeWhere((x) => x.$1.id == c.id);
    }
    Mu.looks.remove(s.id);
    Mu.save(['copies', 'looks']);
  }

  // ---- is it really the song? ----

  static final _settled = <String>{...?Store.p.getStringList('mu_ok')}; // files that were looked into and are fine
  static bool settled(Copy c) => _settled.contains(c.id);
  static void settle(Copy c) {
    if (!_settled.add(c.id)) return;
    Store.p.setStringList('mu_ok', _settled.toList().reversed.take(3000).toList().reversed.toList());
  }

  /// Another cut of the song than the one you picked (a video version, say): is there one that TorBox has ready and that
  /// isn't this file? The song keeps what it has when there isn't.
  static final _asked = <String>{};
  static Future<Copy?> better(Song s, Copy c) async {
    if (!_asked.add(s.id) || c.hash.isEmpty) return null;
    try {
      _badCopy(s, c.hash);
      final (now, _) = await _pick(s, fast: true);
      final got = now == null ? null : await _add(s, now, cached: true);
      if (got != null && got.id != c.id) {
        Mu.copies[s.id] = got;
        Mu.save(['copies']);
        return got;
      }
    } catch (_) {}
    _bad[s.id]?.remove(c.hash); // it's still the best there is
    _saveBad();
    return null;
  }

  // At most 45 new things an hour, and never more than six at once, so there's always room for books and for a song you tap.
  static int get _ours => {for (final l in waits.values) for (final w in l) '${w.kind}${w.dl}'}.length;

  static int _others = 0, _othersAt = 0;

  /// What else TorBox is busy with (books, things you added yourself): it stops at ten.
  static Future<void> _countOthers() async {
    if (Mu.now - _othersAt < 60000) return;
    _othersAt = Mu.now;
    try {
      final ours = {for (final l in waits.values) for (final w in l) '${w.kind}:${w.dl}'};
      _others = (await TorBox.everything(key)).where((d) => !(d['download_finished'] == true || d['download_present'] == true) && d['active'] != false && !ours.contains('${d['_kind']}:${d['id']}')).length;
    } catch (_) {}
  }

  static bool _room([bool tapped = false]) {
    if (Mu.now < _fullUntil || _ours + _others >= (tapped ? 10 : 9)) return false;
    final l = [for (final x in Store.p.getStringList('mu_adds') ?? const <String>[]) int.tryParse(x) ?? 0].where((t) => Mu.now - t < 3600000).toList();
    return l.length < (tapped ? 55 : 45) && _ours < (tapped ? 9 : 6);
  }

  static void _added() {
    final l = [for (final x in Store.p.getStringList('mu_adds') ?? const <String>[]) if (Mu.now - (int.tryParse(x) ?? 0) < 3600000) x, '${Mu.now}'];
    Store.p.setStringList('mu_adds', l);
  }

  static Future<Copy?> _add(Song s, Cand c, {bool cached = false, int more = 0}) async {
    int? id;
    final kind = c.kind == 'nzb' ? 'usenet' : 'torrents';
    var before = const <String>{'?'};
    // Another song from something that's in your TorBox: nothing to add.
    final had = _mine[c.hash];
    if (had != null) {
      final got = await _fileIn(s, kind, had, c.hash);
      if (got.$1 != null) return got.$1;
      _mine.remove(c.hash);
    }
    String name() => c.title.replaceAll(RegExp(r'[^\w .()-]+'), ' ').trim();
    final req = http.MultipartRequest('POST', Uri.parse('${TorBox.base}/$kind/${kind == 'usenet' ? 'createusenetdownload' : 'createtorrent'}'))..headers['Authorization'] = 'Bearer $key';
    if (c.kind == 'magnet') {
      req.fields['magnet'] = c.url;
    } else {
      try {
        final b = await Net.bytes(c.url).timeout(const Duration(seconds: 25));
        req.fields['name'] = name();
        req.files.add(http.MultipartFile.fromBytes('file', b, filename: '${name()}.${kind == 'usenet' ? 'nzb' : 'torrent'}'));
      } catch (e) {
        // The copy itself is gone from its site: that one is no use. Anything else: another copy now, this one maybe later.
        if (RegExp(r'HTTP 4(0[0-7]|1\d)').hasMatch('$e')) return null;
        Problems.add('Music', '${s.artist} - ${s.title}: the PC couldn\u2019t hand over a copy from ${kind == 'usenet' ? 'Usenet' : 'its site'} ($e)');
        _refused[c.key] = Mu.now + 15 * 60000;
        throw Refused();
      }
    }
    if (kind == 'torrents') req.fields['seed'] = '3'; // music isn't shared on, so it doesn't use up a slot
    req.fields['allow_zip'] = 'false';
    try {
      // What was there already is never taken for something this app started.
      if (cached) {
        req.fields['add_only_if_cached'] = 'true';
        before = const {};
      } else {
        before = {for (final d in await TorBox.everything(key).timeout(const Duration(seconds: 25))) '${d['_kind']}:${d['id']}'};
        _added();
      }
      id = await TorBox.send(req).timeout(const Duration(seconds: 25));
    } catch (e) {
      final t = '$e';
      if (RegExp(r'download limit|too many|cooldown|rate limit|short break', caseSensitive: false).hasMatch(t)) throw Full();
      final slow = e is TimeoutException || e is SocketException || e is http.ClientException || e is FormatException;
      if (slow && !before.contains('?')) {
        // TorBox took too long to say so, but it may have started it all the same: then that's the one.
        id = await _startedAnyway(c, kind, name(), before);
      }
      if (id == null) {
        Problems.add('Music', '${s.artist} - ${s.title}: ${slow ? 'TorBox took too long, trying again ($t)' : 'TorBox didn\u2019t take a copy, trying the next (${t.replaceFirst('Exception: ', '')})'}');
        if (slow) throw Hiccup();
        _refused[c.key] = Mu.now + 30 * 60000;
        throw Refused();
      }
    }
    if (id == null) throw Hiccup();
    if (!cached && !before.contains('$kind:$id')) {
      _started.add('$kind:$id');
      Store.p.setStringList('mu_started', _started.toList().reversed.take(200).toList().reversed.toList());
    }
    if (!cached) {
      (waits[s.id] ??= []).add(Wait(kind, id, Mu.now, [c.key], more: more));
      Mu.setLive(s.id, Stage.getting);
      _saveWaits();
      _tickOn();
      return null;
    }
    for (var i = 0; i < 12; i++) {
      final got = await _fileIn(s, kind, id, c.hash);
      if (got.$1 != null) return got.$1;
      if (got.$2) return null; // it's there, without the song
      await Future<void>.delayed(Duration(milliseconds: i < 4 ? 500 : 1200));
    }
    return null;
  }

  static Future<int?> _startedAnyway(Cand c, String kind, String name, Set<String> before) async {
    final want = mWords(name).join(' ');
    for (var i = 0; i < 3; i++) {
      await Future<void>.delayed(const Duration(seconds: 4));
      try {
        for (final d in await TorBox.everything(key, refresh: true).timeout(const Duration(seconds: 20))) {
          if (d['_kind'] != kind || d['id'] is! num || before.contains('$kind:${d['id']}')) continue;
          if (kind == 'usenet' ? mWords('${d['name'] ?? ''}').join(' ') == want : '${d['hash'] ?? ''}'.toLowerCase() == c.hash) return (d['id'] as num).toInt();
        }
      } catch (_) {}
    }
    return null;
  }

  /// The song inside one download, and whether that download is complete.
  static Future<(Copy?, bool)> _fileIn(Song s, String kind, int id, String hash) async {
    try {
      final j = jsonDecode(await Net.text('${TorBox.base}/$kind/mylist?bypass_cache=true&id=$id', auth: key).timeout(const Duration(seconds: 12)));
      var d = j is Map ? j['data'] : null;
      if (d is List) d = d.firstOrNull;
      if (d is! Map) return (null, false);
      final files = (d['files'] ?? const []) as List;
      if (!(d['download_finished'] == true || d['download_present'] == true) || files.isEmpty) return (null, false);
      final h = '${d['hash'] ?? hash}'.toLowerCase();
      _put(kind, id, '${d['name'] ?? ''}', h, files);
      if (h.length == 40) {
        _cached.add(h); // its other songs are ready now too
        TorBox.filesOf[h] = [for (final f in files) if (f is Map) '${f['name'] ?? f['short_name'] ?? ''}'];
      }
      final b = bestFile(s, [for (final f in files) if (f is Map && f['id'] is num) ((f['id'] as num).toInt(), '${f['name'] ?? f['short_name'] ?? ''}', ((f['size'] ?? 0) as num).toInt())], release: '${d['name'] ?? ''}');
      return (b == null ? null : Copy(kind, id, b.$1, b.$2, hash: h, size: b.$3), true);
    } catch (_) {
      return (null, false);
    }
  }

  // ---- waiting for TorBox ----

  static final waits = <String, List<Wait>>{};
  static final _queued = <String, Song>{};
  static Timer? _tick;
  static bool _ticking = false;
  static int _tockAt = 0, _beat = 0;

  static void _saveWaits() => Store.p.setString('mu_waits', jsonEncode({for (final e in waits.entries) e.key: [for (final w in e.value) w.toJson()]}));

  static void restore() {
    Mu.onDrop = _dropped;
    _forgive();
    try {
      final j = jsonDecode(Store.p.getString('mu_waits') ?? '{}') as Map;
      for (final e in j.entries) {
        if (Mu.songs[e.key] == null) continue;
        final l = e.value as List;
        waits['${e.key}'] = [for (final x in l.first is List ? l : [l]) Wait.fromJson(x as List)];
        Mu.live['${e.key}'] = (Stage.getting, 0);
      }
    } catch (_) {}
    for (final id in Store.p.getStringList('mu_line') ?? const <String>[]) {
      final s = Mu.songs[id];
      if (s == null || Mu.copies.containsKey(id) || waits.containsKey(id)) continue;
      _queued[id] = s;
      Mu.live[id] = (Stage.queued, 0);
    }
    for (final id in Store.p.getStringList('mu_pc') ?? const <String>[]) {
      if (Mu.songs[id] == null || Mu.copies.containsKey(id)) continue;
      _pc.add(id);
      Mu.live[id] = (Stage.queued, 0);
    }
    if (waits.isNotEmpty || _queued.isNotEmpty || _pc.isNotEmpty) _tickOn();
  }

  /// Until 0.9.7 a file that didn't say how long it is was taken for a wrong copy: those copies may be used again. Once.
  static void _forgive() {
    if (Store.p.getBool('mu_zero') ?? false) return;
    Store.p.setBool('mu_zero', true);
    final said = [for (final x in Problems.all()) if (x.contains(': a copy of 0:00 instead of')) x];
    if (said.isEmpty) return;
    for (final s in Mu.songs.values) {
      if (_bad.containsKey(s.id) && said.any((x) => x.contains('${s.artist} - ${s.title}: a copy of 0:00'))) {
        _bad.remove(s.id);
        if (Mu.looks[s.id]?.$1 == 'x') Mu.looks.remove(s.id);
      }
    }
    _saveBad();
  }

  /// Songs that left a playlist: a little later (there's an Undo) they leave the line too, unless something else has them.
  static void _dropped(List<String> ids) {
    Timer(const Duration(seconds: 7), () {
      final mine = {for (final p in Mu.lists) ...p.songs, ...Mu.singles, ...Mu.liked};
      for (final id in ids) {
        final s = Mu.songs[id];
        if (s == null || mine.contains(id) || Mu.now - (_tappedAt[id] ?? 0) < 30 * 60000 || !coming(s)) continue;
        takeOut(s);
      }
    });
  }

  /// Is it in line, or being fetched?
  static bool coming(Song s) => _queued.containsKey(s.id) || waits.containsKey(s.id) || _pc.contains(s.id);

  /// Out of the line, here and on the PC. What was still on its way for it stops, unless another song needs it.
  static void takeOut(Song s) {
    _queued.remove(s.id);
    if (_pc.remove(s.id)) unawaited(_tellPc({'drop': [s.id]}));
    _unwait(s.id);
    _tappedAt.remove(s.id);
    Mu.clearLive(s.id);
    Mu.look(s.id, 'u');
    _savePc();
    _saveLine();
    Mu.poke();
  }

  static void _tickOn() => _tick ??= Timer.periodic(const Duration(seconds: 4), (_) => _tock());

  static Future<void> _tock() async {
    if (_ticking || key.isEmpty) return;
    checkJobs();
    if (waits.isEmpty && _queued.isEmpty && _pc.isEmpty) {
      _tick?.cancel();
      _tick = null;
      return;
    }
    _ticking = true;
    // The app was asleep in between: that time says nothing about a download being stuck.
    final gap = _tockAt == 0 ? 0 : Mu.now - _tockAt - 4000;
    if (gap > 20000) {
      for (final l in waits.values) {
        for (final w in l) {
          w.moved += gap;
          w.slept += gap;
        }
      }
    }
    _tockAt = Mu.now;
    try {
      final by = <(String, int), List<String>>{};
      for (final e in waits.entries) {
        for (final w in e.value) {
          (by[(w.kind, w.dl)] ??= []).add(e.key);
        }
      }
      _beat++;
      if (_beat.isOdd) {
        for (final g in by.entries) {
          await _progress(g.key.$1, g.key.$2, g.value);
        }
      }
      await _askPc();
      await _handOver();
      await report();
      unawaited(_pump());
    } finally {
      _ticking = false;
    }
  }

  static bool _pumping = false;

  /// Works through the songs in line, as long as there's room.
  static Future<void> _pump() async {
    if (_pumping || Mu.offline || paused || _queued.isEmpty) return;
    _pumping = true;
    try {
      await _countOthers();
      while (!paused && _room()) {
        // An album that's coming for one song brings its other songs too: those wait for it.
        final coming = {for (final k in waits.keys) if (Mu.songs[k] != null) _group(Mu.songs[k]!)};
        final can = _queued.values.where((s) => (_notBefore[s.id] ?? 0) <= Mu.now && !coming.contains(_group(s)));
        final s = can.where((s) => !_hard.contains(s.id)).firstOrNull ?? can.firstOrNull;
        if (s == null) break;
        _queued.remove(s.id);
        Mu.clearLive(s.id);
        try {
          await get(s);
        } catch (_) {
          // The PC is off or busy: back in line, and on with it at a later tick.
          _queued[s.id] = s;
          _notBefore[s.id] = Mu.now + 60000;
          Mu.setLive(s.id, Stage.queued);
          break;
        }
      }
    } finally {
      _pumping = false;
      _saveLine();
    }
  }

  static void _saveLine() => Store.p.setStringList('mu_line', _queued.keys.toList());

  static bool inLine(Song s) => _queued.containsKey(s.id) || (_pc.contains(s.id) && Mu.live[s.id]?.$1 == Stage.queued);

  // ---- the line, as the downloads page shows it ----

  static bool get paused => Store.p.getBool('mu_pause') ?? false;
  static set paused(bool v) {
    Store.p.setBool('mu_pause', v);
    if (_pc.isNotEmpty) unawaited(_tellPc({'paused': v}));
    if (!v) unawaited(_pump());
    Mu.poke();
  }

  static List<Song> _live(Stage st) => [for (final e in Mu.live.entries) if (e.value.$1 == st && Mu.songs[e.key] != null) Mu.songs[e.key]!];
  static List<Song> get fetching => _live(Stage.getting)..sort((a, b) => Mu.live[b.id]!.$2.compareTo(Mu.live[a.id]!.$2));
  static List<Song> get inTheLine => [..._queued.values, for (final id in _pc) if (Mu.live[id]?.$1 == Stage.queued && Mu.songs[id] != null) Mu.songs[id]!];
  static bool onPc(Song s) => _pc.contains(s.id);
  static bool get pcHelps => _pcAddon != null;

  static void toTop(Song s) {
    _notBefore.remove(s.id);
    if (_pc.remove(s.id)) {
      _pc = {s.id, ..._pc};
      unawaited(_tellPc({'top': s.id}));
    } else if (_queued.remove(s.id) != null) {
      final rest = Map.of(_queued);
      _queued
        ..clear()
        ..[s.id] = s
        ..addAll(rest);
      _saveLine();
      unawaited(_pump());
    }
    Mu.poke();
  }

  static final _doneAt = <int>[];

  /// Roughly how long the line still takes, from how fast songs came in lately. Null until that can be told.
  static Duration? get timeLeft {
    final l = _doneAt.where((t) => Mu.now - t < 40 * 60000).toList(), n = inTheLine.length + fetching.length;
    if (l.length < 4 || n == 0) return null;
    final span = math.max(60000, Mu.now - l.first);
    return Duration(milliseconds: (n * span / l.length).round());
  }

  // ---- the PC does the waiting ----

  static Set<String> _pc = {}; // songs the PC is getting
  static Addon? get _pcAddon => _addons.where((a) => a.fetch).firstOrNull;
  static int _pcMissed = 0, _pcAt = 0;

  static Future<Map?> _tellPc(Map body) async {
    final a = _pcAddon;
    if (a == null) return null;
    try {
      final r = await Net.client.post(Uri.parse('${a.base}music-line.json'), headers: {...Net.ua, 'Content-Type': 'application/json'}, body: jsonEncode(body)).timeout(const Duration(seconds: 10));
      if (r.statusCode >= 400) return null;
      final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
      return j is Map && j['key'] == true ? j : null;
    } catch (_) {
      return null;
    }
  }

  static void _savePc() => Store.p.setStringList('mu_pc', _pc.toList());

  /// Hands songs over to the PC. False when it can't take them (off, or no TorBox key in it): then the phone does it.
  static Future<bool> toPc(List<Song> l, {int rank = 3}) async {
    if (_pcAddon == null || l.isEmpty || paused) return false;
    final j = await _tellPc({
      'add': [for (final s in l) {'id': s.id, 'title': s.title, 'artist': s.artist, 'album': s.album, 'ms': s.ms}],
      'paused': false,
      if (rank < 3) 'rank': rank,
      'bad': {for (final s in l) if (_bad[s.id]?.isNotEmpty ?? false) s.id: _bad[s.id]!.toList()},
    });
    if (j == null) return false;
    if (rank < 3) {
      for (final s in l) {
        _told[s.id] = Mu.now;
      }
    }
    for (final s in l) {
      Mu.learn(s);
      _queued.remove(s.id);
      _pc.add(s.id);
      Mu.setLive(s.id, rank == 0 ? Stage.getting : Stage.queued);
    }
    _savePc();
    _saveLine();
    Mu.save(['songs']);
    _tickOn();
    return true;
  }

  static final _told = <String, int>{}, _again = <String, int>{};

  /// With a PC that fetches, nothing waits on this phone: whatever still does is handed over, so it can't get stuck here.
  static Future<void> _handOver() async {
    if (!pcHelps || paused || (waits.isEmpty && _queued.isEmpty)) return;
    final l = <Song>[..._queued.values];
    for (final e in waits.entries) {
      // Nearly in: that one may finish.
      if (Mu.songs[e.key] != null && !e.value.any((w) => w.last > 0.5 && Mu.now - w.moved < 120000)) l.add(Mu.songs[e.key]!);
    }
    if (l.isEmpty) return;
    final tapped = [for (final s in l) if (Mu.now - (_tappedAt[s.id] ?? 0) < 30 * 60000) s], rest = [for (final s in l) if (!tapped.contains(s)) s];
    for (final (part, rank) in [(tapped, 0), (rest, 3)]) {
      if (part.isEmpty || !await toPc(part, rank: rank)) continue;
      for (final s in part) {
        _unwait(s.id);
        Mu.setLive(s.id, Stage.queued);
      }
    }
  }

  static int _reportAt = 0;
  static String _reported = '';

  /// Tells your own PC what this phone is waiting for and what went wrong, so a problem can be looked up instead of guessed at.
  static Future<void> report() async {
    if (!pcHelps || Mu.now - _reportAt < 60000) return;
    _reportAt = Mu.now;
    final now = {
      'app': version,
      'waits': {for (final e in waits.entries) Mu.songs[e.key]?.title ?? e.key: [for (final w in e.value) {'kind': w.kind, 'id': w.dl, 'minutes': (Mu.now - w.at) ~/ 60000, 'part': w.last}]},
      'line': [for (final s in _queued.values.take(50)) '${s.artist} - ${s.title}'],
      'onPc': _pc.length,
      'notFound': [for (final e in Mu.looks.entries) if (e.value.$1 == 'x' && Mu.songs[e.key] != null) '${Mu.songs[e.key]!.artist} - ${Mu.songs[e.key]!.title}'].take(100).toList(),
      'trouble': trouble,
      'problems': Problems.all().take(40).toList(),
    };
    final t = jsonEncode(now);
    if (t == _reported) return;
    if (await _tellPc({'phone': now}) != null) _reported = t;
  }

  static String version = '';

  /// What's playing now, or comes after it, goes before the rest of the PC's line.
  static void first(List<Song> l) {
    final ids = [for (final s in l) if (_pc.contains(s.id) && Mu.now - (_told[s.id] ?? 0) > 60 * 60000) s.id];
    if (ids.isEmpty) return;
    for (final id in ids) {
      _told[id] = Mu.now;
    }
    unawaited(_tellPc({'first': ids, 'rank': 1}));
  }

  static final _warmed = <String, int>{};

  /// A band's page was opened: its top songs that aren't ready get going on the PC, once a day for each band.
  static Future<void> warm(List<Song> l) async {
    if (!pcHelps || paused || Mu.offline || l.isEmpty) return;
    final who = _who(l.first);
    if (Mu.now - (_warmed[who] ?? 0) < 86400000) return;
    _warmed[who] = Mu.now;
    for (var i = 0; i < 25; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!l.any((s) => Mu.step(s).$1 == Stage.looking || Mu.step(s).$1 == Stage.none)) break;
    }
    final go = [for (final s in l) if (Mu.step(s).$1 == Stage.slow) s];
    if (go.isNotEmpty) await toPc(go, rank: 2);
  }

  /// Songs of yours that weren't found anywhere are looked for again every three days, a few at a time.
  static Future<void> retryMissing() async {
    if (Mu.offline || key.isEmpty || paused) return;
    final due = [
      for (final s in Mu.all())
        if (Mu.looks[s.id] case (final what, final at) when what == 'x' && Mu.now - at > 3 * 86400000 && !Mu.copies.containsKey(s.id) && !waits.containsKey(s.id) && !_pc.contains(s.id) && !_queued.containsKey(s.id)) s,
    ]..sort((a, b) => Mu.looks[a.id]!.$2.compareTo(Mu.looks[b.id]!.$2));
    if (due.isEmpty || await toPc(due.take(20).toList())) return;
    for (final s in due.take(5)) {
      try {
        await get(s);
      } catch (_) {
        return; // the PC is off
      }
    }
  }

  // ---- telling you when a playlist is done ----

  static final _jobs = <String, Set<String>>{
    for (final x in Store.p.getStringList('mu_jobs') ?? const <String>[])
      if (x.contains('\n')) x.split('\n').first: x.split('\n').skip(1).toSet(),
  };
  static void _saveJobs() => Store.p.setStringList('mu_jobs', [for (final e in _jobs.entries) [e.key, ...e.value].join('\n')]);

  /// Says so, once, when all these songs are in.
  static void job(String name, Iterable<Song> l) {
    final ids = {for (final s in l) s.id};
    if (name.isEmpty || ids.length < 2) return;
    _jobs[name.replaceAll('\n', ' ')] = ids;
    _saveJobs();
    Mu.mayTell();
  }

  static void checkJobs() {
    if (_jobs.isEmpty) return;
    final want = Mu.wanted();
    for (final e in _jobs.entries.toList()) {
      var ready = 0, gone = 0, busy = 0;
      for (final id in e.value) {
        if (Mu.songs[id] == null) continue;
        final st = Mu.step(Mu.songs[id]!).$1;
        if (st == Stage.saved) {
          ready++;
        } else if (st == Stage.ready) {
          want.contains(id) && !Keeper.full && !Mu.offline ? busy++ : ready++;
        } else if (st == Stage.missing) {
          gone++;
        } else if (st == Stage.queued || st == Stage.getting || st == Stage.looking || st == Stage.saving || want.contains(id)) {
          busy++;
        }
      }
      if (busy > 0) continue;
      _jobs.remove(e.key);
      _saveJobs();
      if (ready + gone > 0) Mu.tell('"${e.key}" is done: $ready ready${gone > 0 ? ', $gone not found' : ''}');
    }
  }

  /// Asks the PC how far it is, and takes over what's in.
  static Future<void> _askPc() async {
    if (_pc.isEmpty || Mu.now - _pcAt < 3500) return;
    _pcAt = Mu.now;
    final j = await _tellPc(const {});
    if (j == null) {
      // Off for ten minutes while the app is open: the phone goes on with them itself.
      if (++_pcMissed > 75) {
        _pcMissed = 0;
        for (final id in _pc) {
          if (Mu.songs[id] != null) _queued[id] = Mu.songs[id]!;
        }
        _pc = {};
        _savePc();
        _saveLine();
      }
      return;
    }
    _pcMissed = 0;
    final all = (j['songs'] as Map?) ?? const {}, done = <String>[];
    for (final id in _pc.toList()) {
      final x = all[id], s = Mu.songs[id];
      if (s == null || x is! List) {
        // The PC doesn't know about it (any more): told again, a few times.
        if (s != null && (_again[id] = (_again[id] ?? 0) + 1) <= 3) {
          unawaited(toPc([s], rank: Mu.now - (_tappedAt[id] ?? 0) < 30 * 60000 ? 0 : 3));
          continue;
        }
        _pc.remove(id);
        Mu.clearLive(id);
        continue;
      }
      switch ('${x[0]}') {
        case 'get':
          Mu.setLive(id, Stage.getting, (x[1] as num).toDouble());
        case 'ready':
          Copy? c;
          var there = false;
          if (x.length > 5 && x[5] is List && (x[5] as List).length > 2) {
            // The PC looked inside and knows which file it is.
            final f = x[5] as List, h = '${x[4]}'.toLowerCase();
            c = Copy('${x[2]}', (x[3] as num).toInt(), (f[0] as num).toInt(), '${f[1]}', hash: RegExp(r'^[0-9a-f]{40}$').hasMatch(h) ? h : '', size: (f[2] as num).toInt());
          } else {
            (c, there) = await _fileIn(s, '${x[2]}', (x[3] as num).toInt(), '');
          }
          if (c == null && !there) continue;
          if (c == null && x.length > 4 && '${x[4]}'.isNotEmpty && (_bad[id]?.length ?? 0) < 8) {
            // It came in without the song: that copy is out, and the PC goes on with the next one.
            _badCopy(s, '${x[4]}');
            unawaited(toPc([s], rank: _told.containsKey(id) ? 1 : 3));
            continue;
          }
          _pc.remove(id);
          done.add(id);
          if (c != null && x.length > 4) _cameFrom(c.kind, c.dl, '${x[4]}');
          c != null ? _have(s, c) : Mu.clearLive(id);
        case 'none':
          _pc.remove(id);
          done.add(id);
          Mu.clearLive(id);
          Mu.look(id, 'x', x.length > 6 ? '${x[6]}' : '');
        default:
          Mu.setLive(id, Stage.queued);
      }
    }
    if (done.isNotEmpty) unawaited(_tellPc({'remove': done}));
    _savePc();
  }

  // ---- stuck downloads ----

  static final _dead = <String, int>{
    for (final x in Store.p.getStringList('mu_dead') ?? const <String>[])
      if (x.contains('@') && Mu.now - (int.tryParse(x.split('@').last) ?? 0) < 7 * 86400000) x.substring(0, x.lastIndexOf('@')): int.parse(x.split('@').last),
  };
  static bool _isDead(String k) => _dead.containsKey(k);
  static void _markDead(String k) {
    _dead[k] = Mu.now;
    Store.p.setStringList('mu_dead', [for (final e in _dead.entries.toList().reversed.take(800)) '${e.key}@${e.value}']);
  }

  static final _started = <String>{...?Store.p.getStringList('mu_started')}; // unfinished downloads this app began for music

  /// Music that's stuck in TorBox, from before the app cleaned up after itself: only things by an artist you have songs of.
  static Future<List<(String, int, String)>> leftovers() async {
    final who = {for (final s in Mu.all()) mWords(leadArtist(s.artist)).join(' ')}..remove('');
    final busy = {for (final l in waits.values) for (final w in l) '${w.kind}:${w.dl}'};
    return [
      for (final x in await TorBox.stuck(key))
        if (!busy.contains('${x.$1}:${x.$2}') && !RegExp(r'\b(epub|audiobook|m4b|unabridged|1080p|720p|2160p|x26[45])\b', caseSensitive: false).hasMatch(x.$3))
          if (' ${mWords(x.$3.replaceAll(RegExp('[._]'), ' ')).join(' ')} ' case final n when who.any((w) => n.contains(' $w '))) x,
    ];
  }

  static Future<int> cleanUp(List<(String, int, String)> l) async {
    var n = 0;
    for (final (kind, id, name) in l) {
      try {
        kind == 'queued' ? await TorBox.cancelQueued(key, id) : await TorBox.cancel(key, kind, id);
        n++;
      } catch (e) {
        Problems.add('Music', "Couldn't remove $name from TorBox: $e");
      }
    }
    _othersAt = 0;
    _fullUntil = 0;
    unawaited(_pump());
    return n;
  }

  /// Frees the spot of a download that's stuck, or lost the race. Only one this app started for a song, and never a finished one.
  static Future<void> _drop(Wait w) async {
    final k = '${w.kind}:${w.dl}';
    if (!_started.contains(k) || waits.values.any((l) => l.any((x) => x.kind == w.kind && x.dl == w.dl))) return;
    try {
      final j = jsonDecode(await Net.text('${TorBox.base}/${w.kind}/mylist?bypass_cache=true&id=${w.dl}', auth: key).timeout(const Duration(seconds: 12)));
      var d = j is Map ? j['data'] : null;
      if (d is List) d = d.firstOrNull;
      if (d is Map && !(d['download_finished'] == true || d['download_present'] == true)) await TorBox.cancel(key, w.kind, w.dl);
      _started.remove(k);
      Store.p.setStringList('mu_started', _started.toList());
    } catch (e) {
      Problems.add('Music', "Couldn't cancel a stuck download: $e");
    }
  }

  static String _group(Song s) => '${mWords(leadArtist(s.artist)).join(' ')}|${mWords(plainName(s.album.isEmpty ? s.title : s.album)).join(' ')}';

  /// Has TorBox fetch every song in the list that isn't ready, so they all play at once later.
  static int readyAll(List<Song> l, {String name = ''}) {
    final go = <Song>[];
    for (final s in l) {
      final st = Mu.step(s).$1;
      if (st != Stage.slow && st != Stage.none) continue;
      go.add(Mu.learn(s));
    }
    // Albums that cover the most songs first: one download makes them all ready.
    const album = _group;
    final n = <String, int>{};
    for (final s in go) {
      n[album(s)] = (n[album(s)] ?? 0) + 1;
    }
    job(name, l);
    final at = {for (final (i, s) in go.indexed) s.id: i};
    go.sort((a, b) {
      final x = n[album(b)]!.compareTo(n[album(a)]!);
      return x != 0 ? x : at[a.id]!.compareTo(at[b.id]!);
    });
    for (final s in go) {
      _queued[s.id] = s;
      Mu.setLive(s.id, Stage.queued);
    }
    _saveLine();
    _tickOn();
    unawaited(toPc(go).then((ok) {
      if (!ok) _pump();
    }));
    return go.length;
  }

  static void stopReady(List<Song> l) {
    final off = <String>[];
    for (final s in l) {
      if (_queued.remove(s.id) != null) Mu.clearLive(s.id);
      if (Mu.live[s.id]?.$1 == Stage.queued && _pc.remove(s.id)) {
        off.add(s.id);
        Mu.clearLive(s.id);
      }
    }
    if (off.isNotEmpty) unawaited(_tellPc({'remove': off}));
    _savePc();
    _saveLine();
    Mu.poke();
  }

  static final _lost = <String, int>{}; // download -> times in a row TorBox had no answer about it

  /// TorBox keeps giving an error for this download: is it gone?
  static Future<bool> _isGone(String kind, int id) async {
    final n = _lost['$kind:$id'] = (_lost['$kind:$id'] ?? 0) + 1;
    if (n < 3) return false;
    _lost['$kind:$id'] = 0;
    try {
      final all = await TorBox.everything(key, refresh: true).timeout(const Duration(seconds: 25));
      return !all.any((d) => d['_kind'] == kind && d['id'] == id);
    } catch (_) {
      return false; // TorBox itself is having trouble
    }
  }

  /// Leaves the copy that's on its way and looks for another.
  static Future<void> another(Song s) async {
    for (final w in waits[s.id] ?? const <Wait>[]) {
      if (w.tried.isNotEmpty) _badCopy(s, w.tried.last);
    }
    _unwait(s.id);
    Mu.clearLive(s.id);
    try {
      await get(s, fast: true, tapped: true);
    } catch (_) {}
  }

  static Future<void> _progress(String kind, int id, List<String> ids) async {
    Object? failed;
    double p = 0;
    var ready = false;
    try {
      final (r, v, _, _) = await TorBox.torrent(key, id, kind: kind).timeout(const Duration(seconds: 12));
      ready = r;
      p = v > 1 ? v / 100 : v;
      _lost.remove('$kind:$id');
    } on TorBoxFailed catch (e) {
      failed = e;
    } on TimeoutException {
      return;
    } on SocketException {
      return;
    } on http.ClientException {
      return;
    } catch (e) {
      // A download that was removed gets an error too, not only "it isn't there".
      if (!'$e'.contains('not in your TorBox') && !await _isGone(kind, id)) return;
      failed = 'it is not in TorBox any more';
    }
    for (final k in ids) {
      final l = waits[k], s = Mu.songs[k], w = l?.where((w) => w.kind == kind && w.dl == id).firstOrNull;
      if (l == null || w == null) continue;
      if (s == null) {
        waits.remove(k);
        continue;
      }
      if (p > w.last + 0.002) {
        w.last = p;
        w.moved = Mu.now;
      }
      // Usenet starts at 0% for a while: as long as TorBox is really pulling it in, it's fine.
      if ((TorBox.speeds['$kind:$id'] ?? 0) > 50000 && Mu.now - w.at < 20 * 60000) w.moved = math.max(w.moved, Mu.now - 45000);
      if (ready) {
        final (c, there) = await _fileIn(s, kind, id, '');
        if (c != null) {
          waits.remove(k);
          _saveWaits();
          if (w.tried.isNotEmpty) _cameFrom(kind, id, w.tried.last);
          _have(s, c);
          for (final x in l) {
            if (x != w) unawaited(_drop(x)); // the one that lost the race
          }
          continue;
        }
        if (!there) continue;
        failed = 'the song is not in it';
        if (w.tried.isNotEmpty) _badCopy(s, w.tried.last);
      }
      // Three minutes without a start, or five without moving: nobody is sharing it any more.
      // Nobody shares it, whatever the site said: out within a minute and a half, and not tried again for a week.
      final nobody = failed == null && kind == 'torrents' && (TorBox.sharing['$kind:$id'] ?? 1) == 0 && Mu.now - w.moved > 90000;
      if (nobody && w.tried.isNotEmpty) _markDead(w.tried.last);
      // With other small copies around there's no waiting for a slow one. At 100% it's being checked and unpacked.
      final still = Mu.now - w.moved, age = Mu.now - w.at - w.slept;
      final limit = w.last >= 0.99 ? 20 * 60000 : w.last > 0 ? (w.more > 0 ? 150000 : 300000) : (kind == 'usenet' ? 300000 : w.more > 0 ? 90000 : 180000);
      final crawls = w.more > 0 && p > 0 && p < 0.7 && age > 180000 && age / p * (1 - p) > 9 * 60000;
      // Days can go by with the app opened for a minute at a time: an hour and a half is enough for any song.
      final old = !ready && w.last < 0.9 && Mu.now - w.at > 90 * 60000;
      if (failed != null || nobody || crawls || old || still > limit) {
        final slow = failed == null && !nobody && w.more > 0;
        if (slow) (_slow[k] ??= {}).add(w.tried.last);
        l.remove(w);
        unawaited(_drop(w));
        if (l.isNotEmpty) {
          if (!slow) _badCopy(s, w.tried.last); // the other copy is still coming
          _saveWaits();
          continue;
        }
        waits.remove(k);
        _saveWaits();
        for (final t in w.tried) {
          if (!slow || t != w.tried.last) _badCopy(s, t);
        }
        Mu.clearLive(k);
        final n = _fails[k] = (_fails[k] ?? 0) + 1;
        if (n < 7) {
          // One you tapped stays in front.
          unawaited(get(s, tapped: Mu.now - (_tappedAt[k] ?? 0) < 30 * 60000).then((_) {}, onError: (_) {}));
        } else {
          Mu.look(k, 'x');
        }
        continue;
      }
      Mu.setLive(k, Stage.getting, l.fold(p, (a, x) => x.last > a ? x.last : a));
    }
  }

  static String url(Copy c) => TorBox.fileUrl(key, c.kind, c.dl, c.file);
}

// ---------- songs on the phone ----------

class Keeper {
  static final _line = <String>[]; // song ids still to save
  static final _now = <String>{};
  static final _tries = <String, int>{};
  static Timer? _later;

  // ---- how much room they take ----

  static int _bytes = -1;
  static int get bytes {
    if (_bytes < 0) {
      _bytes = 0;
      for (final f in Mu.files.values) {
        try {
          _bytes += File(Store.path(f)).lengthSync();
        } catch (_) {}
      }
    }
    return _bytes;
  }

  /// Is the limit you set reached? Songs still to save wait until there's room again.
  static bool get full => Mu.cap > 0 && bytes >= Mu.cap * 1000000000;

  /// Gets a song onto the phone right now, for when it won't play as a stream.
  static Future<bool> fetchNow(Song s) async {
    final c = Mu.copies[s.id];
    if (c == null || Mu.offline) return false;
    try {
      _near[s.id] = await _fetch(s, c, _ahead, (_) {}).timeout(const Duration(seconds: 90));
      return true;
    } catch (e) {
      Problems.add('Music', '${s.artist} - ${s.title}, onto the phone: $e');
      return false;
    }
  }

  static Timer? _daily;

  /// What runs quietly while the app is open: looking again for what wasn't found, and into the songs saved before the
  /// app checked them.
  static void wake() {
    Timer(const Duration(seconds: 25), () async {
      await Finder.retryMissing().catchError((_) {});
      await _lookInside();
    });
    _daily ??= Timer.periodic(const Duration(hours: 6), (_) => Finder.retryMissing().catchError((_) {}));
    Timer.periodic(const Duration(seconds: 65), (_) => Finder.report().catchError((_) {}));
  }

  static Future<void> _lookInside() async {
    final ok = {...?Store.p.getStringList('mu_checked')};
    var n = 0;
    for (final id in Mu.files.keys.toList()) {
      final s = Mu.songs[id], p = Mu.files[id];
      if (s == null || p == null || ok.contains(id) || Mu.own.contains(id)) continue;
      if (Mu.offline) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final facts = await SongCheck.file(File(Store.path(p)));
      if (facts != null && SongCheck.judge(s, facts, Mu.copies[id]?.name ?? '') == Verdict.wrong && Mu.files[id] == p && !playing(id)) {
        Problems.add('Music', '${s.artist} - ${s.title}: the saved copy was another song ($facts), replacing it');
        Mu.files.remove(id);
        try {
          File(Store.path(p)).deleteSync();
        } catch (_) {}
        Finder.broken(s, wrong: true);
        Mu.save(['files']);
        sync();
        continue;
      }
      ok.add(id);
      if (++n % 20 == 0) Store.p.setStringList('mu_checked', ok.toList());
    }
    Store.p.setStringList('mu_checked', [for (final id in ok) if (Mu.files.containsKey(id)) id]);
  }

  static bool Function(String id) playing = (_) => false;

  static String get _dir => 'music';
  static Directory get _ahead => Directory('${Store.cache}/music');

  static void start() {
    Mu.onKeep = sync;
    Finder.onReady = (s) {
      if (Mu.wanted().contains(s.id)) sync();
      for (final f in List.of(ready)) {
        f(s);
      }
    };
    sync();
    _trimAhead();
  }

  /// More who want to know when a song can be played.
  static final ready = <void Function(Song)>[];

  /// Makes the phone hold exactly what should be kept: fetches what's missing, removes what nothing keeps any more.
  static void sync() {
    final want = Mu.wanted();
    for (final id in Mu.files.keys.where((id) => !want.contains(id)).toList()) {
      final f = File(Store.path(Mu.files.remove(id)!));
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      Mu.save(['files']);
    }
    _bytes = -1;
    _line.removeWhere((id) => !want.contains(id));
    for (final id in want) {
      if (Mu.files.containsKey(id) || _line.contains(id) || _now.contains(id) || Mu.songs[id] == null || (_tries[id] ?? 0) > 3) continue;
      // Known not to be anywhere: looked for again after three days, or when you ask.
      final (what, at) = Mu.looks[id] ?? ('', 0);
      if (what == 'x' && Mu.now - at < 3 * 86400000) continue;
      _line.add(id);
    }
    _go();
  }

  /// Tries the ones that failed again.
  static void again() {
    _tries.clear();
    for (final id in Mu.wanted()) {
      if (Mu.looks[id]?.$1 == 'x') Mu.looks.remove(id);
    }
    sync();
  }

  static int get left => _line.length + _now.length;

  static void _go() {
    while (_now.length < 3 && _line.isNotEmpty && !Mu.offline && !full) {
      final id = _line.removeAt(0);
      final s = Mu.songs[id];
      if (s == null) continue;
      _now.add(id);
      unawaited(_one(s).whenComplete(() {
        _now.remove(id);
        Mu.poke();
        _go();
      }));
    }
  }

  static Future<void> _one(Song s) async {
    // On the phone already as part of something else: no need to fetch it again.
    final twin = Mu.path(s);
    if (twin != null && File(twin).existsSync()) {
      try {
        final rel = '$_dir/${s.id}_${twin.split('/').last}';
        await File(twin).copy(Store.path(rel));
        _done(s, rel);
        return;
      } catch (_) {}
    }
    // Saved ahead already: it only has to move.
    final near = aheadFile(s);
    if (near != null) {
      try {
        final rel = '$_dir/${near.path.split('/').last}';
        await Directory(Store.path(_dir)).create(recursive: true);
        await near.copy(Store.path(rel));
        await near.delete();
        _done(s, rel);
        return;
      } catch (_) {}
    }
    Copy? c;
    try {
      c = await Finder.get(s);
    } catch (_) {
      // The PC was off or busy: once more in a while.
      _later ??= Timer(const Duration(seconds: 90), () {
        _later = null;
        sync();
      });
    }
    if (c == null) return; // it's on its way (onReady calls again), or there is no copy
    Mu.setLive(s.id, Stage.saving, 0);
    try {
      final f = await _fetch(s, c, Directory(Store.path(_dir)), (p) => Mu.setLive(s.id, Stage.saving, p));
      if (!Mu.wanted().contains(s.id)) {
        await f.delete();
        return;
      }
      _done(s, '$_dir/${f.path.split('/').last}');
    } catch (e) {
      if (e is! WrongSong) Problems.add('Music', 'Saving ${s.artist} - ${s.title}: $e');
      if (e is! WrongSong) _tries[s.id] = (_tries[s.id] ?? 0) + 1;
      if ('$e'.contains('HTTP 4') || '$e'.contains('not audio')) Finder.broken(s);
      if ((_tries[s.id] ?? 0) <= 3 && !'$e'.contains('Not enough room')) {
        Timer(Duration(seconds: 6 * math.max(1, _tries[s.id] ?? 1)), sync);
      } else {
        _tries[s.id] = 9;
      }
    } finally {
      if (Mu.live[s.id]?.$1 == Stage.saving) Mu.clearLive(s.id);
    }
  }

  /// A file of your own for a song. Returns what the file says it is when that's plainly another song, and then only takes
  /// it when you're [sure].
  static Future<String?> takeOwn(Song s, String name, Stream<List<int>> bytes, {bool sure = false}) async {
    final ext = RegExp(r'\.(mp3|m4a|flac|aac|wav)$', caseSensitive: false).firstMatch(name)?.group(1)?.toLowerCase();
    if (ext == null) throw Exception('That isn\u2019t a music file. MP3, M4A, FLAC, AAC and WAV work.');
    await Directory(Store.path(_dir)).create(recursive: true);
    final rel = '$_dir/own_${s.id}_${Mu.now}.$ext', f = File(Store.path(rel));
    try {
      final out = f.openWrite();
      await out.addStream(bytes);
      await out.close();
    } catch (_) {
      if (f.existsSync()) f.deleteSync();
      rethrow;
    }
    if (!sure) {
      final facts = await SongCheck.file(f);
      if (facts != null && SongCheck.judge(s, facts, name) == Verdict.wrong) {
        f.deleteSync();
        return '$facts';
      }
    }
    final old = Mu.files[s.id];
    if (Finder.coming(s)) Finder.takeOut(s);
    Mu.learn(s);
    Mu.own.add(s.id);
    Mu.looks.remove(s.id);
    Mu.whys.remove(s.id);
    _line.remove(s.id);
    _done(s, rel);
    if (old != null) {
      try {
        File(Store.path(old)).deleteSync();
      } catch (_) {}
    }
    Mu.save(['keep', 'looks']);
    return null;
  }

  /// Takes your own file for a song off the phone again.
  static void dropOwn(Song s) {
    if (!Mu.own.remove(s.id)) return;
    Mu.save(['keep']);
    sync();
  }

  static void _done(Song s, String rel) {
    final had = bytes;
    Mu.files[s.id] = rel;
    try {
      _bytes = had + File(Store.path(rel)).lengthSync();
    } catch (_) {}
    Mu.clearLive(s.id);
    Mu.save(['files', 'songs']);
    Finder.checkJobs();
  }

  static Future<File> _fetch(Song s, Copy c, Directory to, void Function(double) show, {bool again = false}) async {
    await to.create(recursive: true);
    final r = await Net.client.send(http.Request('GET', Uri.parse(Finder.url(c)))..headers.addAll(Net.ua)).timeout(const Duration(seconds: 30));
    if (r.statusCode >= 400) {
      await r.stream.drain<void>();
      throw Exception('HTTP ${r.statusCode}');
    }
    final all = r.contentLength ?? c.size, full = PhoneSpace.tooBig(all);
    if (full != null) {
      unawaited(r.stream.listen((_) {}).cancel());
      throw Exception(full);
    }
    final tmp = File('${to.path}/${s.id}.part');
    final sink = tmp.openWrite();
    var got = 0;
    try {
      await for (final b in r.stream.timeout(const Duration(seconds: 40))) {
        sink.add(b);
        got += b.length;
        if (all > 0) show((got / all).clamp(0.0, 1.0));
      }
    } finally {
      await sink.close();
    }
    // Is it the song at all? What the file says about itself settles it.
    if (!Finder.settled(c)) {
      final facts = await SongCheck.file(tmp);
      final v = facts == null ? Verdict.fine : SongCheck.judge(s, facts, c.name);
      if (v == Verdict.wrong) {
        try {
          await tmp.delete();
        } catch (_) {}
        Problems.add('Music', '${s.artist} - ${s.title}: a copy was another song ($facts), replacing it');
        Finder.broken(s, wrong: true);
        throw WrongSong('$facts');
      }
      if (v == Verdict.close && !again) {
        final other = await Finder.better(s, c);
        if (other != null) {
          try {
            await tmp.delete();
          } catch (_) {}
          return _fetch(s, other, to, show, again: true);
        }
      }
      Finder.settle(c);
    }
    final kind = Offline.sniff(tmp);
    if (kind == null || (all > 0 && got < all)) {
      try {
        await tmp.delete();
      } catch (_) {}
      throw Exception(kind == null ? 'TorBox sent something that is not audio' : 'The connection dropped');
    }
    final ext = kind == '?' ? c.name.split('.').last.toLowerCase() : (kind == 'm4b' ? 'm4a' : kind);
    return tmp.rename('${to.path}/${s.id}.$ext');
  }

  // ---- the next songs, saved a little ahead so a bad signal doesn't stop the music ----

  static final _near = <String, File>{};
  static bool _nearRead = false, _nearBusy = false;

  static File? aheadFile(Song s) {
    if (!_nearRead) {
      _nearRead = true;
      try {
        if (_ahead.existsSync()) {
          for (final f in _ahead.listSync().whereType<File>()) {
            final n = f.path.split('/').last;
            if (n.endsWith('.part')) {
              f.deleteSync();
            } else {
              _near[n.substring(0, n.lastIndexOf('.'))] = f;
            }
          }
        }
      } catch (_) {}
    }
    final f = _near[s.id];
    if (f == null) return null;
    if (f.existsSync()) return f;
    _near.remove(s.id);
    return null;
  }

  static List<Song> _nextUp = const [];

  static void ahead(List<Song> l) {
    _nextUp = Mu.ahead ? l.take(10).toList() : const [];
    Finder.first(_nextUp);
    if (!_nearBusy) unawaited(_goAhead());
  }

  static Future<void> _goAhead() async {
    _nearBusy = true;
    try {
      for (var i = 0; i < 10; i++) {
        final s = _nextUp.where((s) => !Mu.files.containsKey(s.id) && aheadFile(s) == null && !_now.contains(s.id) && !Finder.waits.containsKey(s.id) && (_tries['near ${s.id}'] ?? 0) < 2).firstOrNull;
        if (s == null || Mu.offline) return;
        _tries['near ${s.id}'] = (_tries['near ${s.id}'] ?? 0) + 1;
        try {
          final c = await Finder.get(s, rank: 1);
          if (c == null) continue;
          _near[s.id] = await _fetch(s, c, _ahead, (_) {});
          _tries.remove('near ${s.id}');
          Mu.poke();
        } on WrongSong {
          _tries.remove('near ${s.id}'); // the next copy gets its own two tries
        } catch (_) {}
      }
    } finally {
      _nearBusy = false;
      unawaited(_trimAhead());
    }
  }

  static Future<void> _trimAhead() async {
    try {
      if (!await _ahead.exists()) return;
      final l = <(File, DateTime, int)>[];
      await for (final x in _ahead.list()) {
        if (x is File) {
          final st = await x.stat();
          l.add((x, st.modified, st.size));
        }
      }
      l.sort((a, b) => b.$2.compareTo(a.$2));
      var room = 600000000;
      for (final x in l) {
        room -= math.max(x.$3, 0);
        if (room < 0) {
          await x.$1.delete();
          _near.removeWhere((_, f) => f.path == x.$1.path);
        }
      }
    } catch (_) {}
  }

  static Future<void> clearAhead() async {
    _near.clear();
    try {
      if (await _ahead.exists()) await _ahead.delete(recursive: true);
    } catch (_) {}
  }
}
