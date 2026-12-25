import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'covers.dart' show Kept;
import 'data.dart';
import 'music.dart';
import 'music_find.dart';
import 'music_player.dart';
import 'music_web.dart';

// ---------- "Enhance": new songs that go with a playlist ----------
//
// Looks at everybody in the playlist, finds who goes with them (Deezer's lists of related artists, ListenBrainz when that
// doesn't answer), and keeps a few of their songs ready. Only names come from there: the music comes from your own sources,
// like any other song. Nothing is added to the playlist until you tap the add button.

class _Mix {
  bool on;
  final Set<String> no; // songs you skipped or sent away (their keys)
  List<Song> pool;
  int at; // when the pool was made
  int every; // one new song after so many of yours
  final Map<String, String> why; // song key -> the artist of yours it goes with
  _Mix({this.on = false, Set<String>? no, List<Song>? pool, this.at = 0, this.every = 3, Map<String, String>? why})
      : no = no ?? {},
        pool = pool ?? [],
        why = why ?? {};
}

class Fresh {
  static Map<String, _Mix>? _all;
  static Map<String, _Mix> get _mixes => _all ??= () {
        final out = <String, _Mix>{};
        try {
          final j = jsonDecode(Store.p.getString('mu_fresh') ?? '{}') as Map;
          for (final e in j.entries) {
            final v = e.value as Map;
            out['${e.key}'] = _Mix(
              on: v['on'] == true,
              no: {for (final x in (v['no'] ?? const []) as List) '$x'},
              pool: [for (final x in (v['pool'] ?? const []) as List) Song.fromJson(x as Map)],
              at: ((v['at'] ?? 0) as num).toInt(),
              every: ((v['ev'] ?? 3) as num).toInt().clamp(1, 20),
              why: {for (final x in ((v['w'] ?? const {}) as Map).entries) '${x.key}': '${x.value}'},
            );
          }
        } catch (_) {}
        return out;
      }();

  /// Reads it all again (after a backup was put back).
  static void reload() {
    _all = null;
    _slots.clear();
  }

  static void _save() {
    _mixes.removeWhere((id, m) => Mu.list(id) == null);
    Store.p.setString('mu_fresh', jsonEncode({
      for (final e in _mixes.entries)
        e.key: {
          'on': e.value.on,
          'no': e.value.no.toList().reversed.take(600).toList().reversed.toList(),
          'pool': [for (final s in e.value.pool) s.toJson()],
          'at': e.value.at,
          'ev': e.value.every,
          'w': {for (final s in e.value.pool) if (e.value.why[s.key] != null) s.key: e.value.why[s.key]},
        }
    }));
    Mu.poke();
  }

  static bool on(String list) => _mixes[list]?.on ?? false;

  static final _busy = <String>{};
  static final _trouble = <String, String>{};
  static bool busy(String list) => _busy.contains(list);
  static String trouble(String list) => _trouble[list] ?? '';

  static bool _fits(Playlist p, _Mix m, Song s) => !m.no.contains(s.key) && !m.no.contains(_who(s)) && !Mu.has(p, s);
  static String _who(Song s) => 'artist:${_name(s.artist)}';

  /// The songs picked for a playlist that aren't in it, best ones first.
  static List<Song> pool(String list) {
    final p = Mu.list(list), m = _mixes[list];
    return p == null || m == null ? const [] : [for (final s in m.pool) if (_fits(p, m, s)) s];
  }

  static List<Song> ready(String list) => [for (final s in pool(list)) if (Tunes.playable(s)) s];

  /// Songs that have to be remembered though they're in no playlist.
  static Iterable<String> ids() => [for (final m in _mixes.values) if (m.on) for (final s in m.pool) s.id];

  // ---- mixed into the playlist ----

  static final _slots = <String, Map<String, String>>{}; // playlist -> new song -> the song of yours it stands behind

  static final _was = <String, String>{}; // playlist and song -> where it stood, for Undo
  static final _kept = <String>{}; // became yours just now: no other new one pops up right next to it

  static int everyOf(String list) => _mixes[list]?.every ?? 3;
  static void setEvery(Playlist p, int n) {
    (_mixes[p.id] ??= _Mix()).every = n;
    _slots.remove(p.id);
    _save();
  }

  /// The playlist as it's shown while Enhance is on: your songs, with the new ones that are ready in between. A new one keeps
  /// its place, so nothing jumps while you look at it.
  static List<(Song, bool)> mixed(Playlist p) {
    final mine = Mu.of(p);
    if (!on(p.id)) return [for (final s in mine) (s, false)];
    final n = everyOf(p.id), l = {for (final s in ready(p.id)) s.id: s}, at = _slots[p.id] ??= {}, ids = {for (final s in mine) s.id};
    at.removeWhere((id, after) => !l.containsKey(id) || !ids.contains(after));
    final behind = {for (final e in at.entries) e.value: e.key}, free = [for (final id in l.keys) if (!at.containsKey(id)) id];
    final out = <(Song, bool)>[];
    var since = 0;
    for (final (i, s) in mine.indexed) {
      out.add((s, false));
      since = _kept.contains('${p.id} ${s.id}') ? 0 : since + 1;
      var x = behind[s.id];
      if (x == null && since >= n && free.isNotEmpty && !(i + 1 < mine.length && _kept.contains('${p.id} ${mine[i + 1].id}'))) at[x = free.removeAt(0)] = s.id;
      if (x == null) continue;
      out.add((l[x]!, true));
      since = 0;
    }
    return out;
  }

  /// Yours from now on: a song of the playlist like any other, in the place where it stood.
  static bool keep(Playlist p, Song s) {
    final after = _slots[p.id]?[s.id] ?? Tunes.before(p.id, s);
    if (Mu.add(p, [s]) == 0) return false;
    final i = after == null ? -1 : p.songs.indexOf(after);
    if (i >= 0) {
      p.songs.insert(i + 1, p.songs.removeLast());
      Mu.save(['lists']);
    }
    _kept.add('${p.id} ${s.id}');
    Tunes.kept(s);
    if (Mu.live[s.id] == null) Mu.poke();
    final m = _mixes[p.id];
    if (m != null && m.on) unawaited(prepare(p));
    return true;
  }

  /// Why it was picked: the artist of yours it goes with.
  static String why(String list, Song s) => _mixes[list]?.why[s.key] ?? '';

  /// Takes back "Not for me".
  static void yes(String list, Song s) {
    final m = _mixes[list];
    if (m == null) return;
    m.no
      ..remove(s.key)
      ..remove(_who(s));
    if (!m.pool.any((x) => x.id == s.id)) m.pool.insert(0, s);
    final spot = _was.remove('$list ${s.id}');
    if (spot != null) {
      (_slots[list] ??= {})
        ..removeWhere((_, after) => after == spot)
        ..[s.id] = spot;
    }
    _save();
  }

  /// Nothing by this artist any more, in this playlist.
  static void noArtist(String list, Song s) {
    final m = _mixes[list];
    if (m == null) return;
    m.no.add(_who(s));
    for (final x in m.pool.where((x) => _who(x) == _who(s))) {
      Tunes.away(list, x);
    }
    no(list, s);
  }

  /// Other songs than the ones picked now.
  static Future<void> others(Playlist p) async {
    final m = _mixes[p.id];
    if (m == null || !m.on || Mu.offline || busy(p.id)) return;
    final had = m.pool;
    _seen[p.id] = {for (final s in had) s.key};
    m.pool = [];
    _triedAt.remove(p.id);
    for (final s in had) {
      Tunes.away(p.id, s);
    }
    await prepare(p, soon: true);
    _seen.remove(p.id);
    if (m.pool.isEmpty) m.pool = had; // nothing else to be found: these again
    _save();
  }

  static final _seen = <String, Set<String>>{};

  static void turn(Playlist p, bool v) {
    final m = _mixes[p.id] ??= _Mix();
    m.on = v;
    if (!v) {
      Finder.stopReady(m.pool.where((s) => Mu.holding(s).isEmpty).toList());
      _trouble.remove(p.id);
    }
    _save();
    Tunes.freshChanged(p.id);
    if (v) unawaited(prepare(p, soon: true));
  }

  /// Not this one: it isn't suggested for this playlist again.
  static void no(String list, Song s) {
    final m = _mixes[list];
    if (m == null) return;
    m.no.add(s.key);
    if (_slots[list]?.remove(s.id) case final spot?) _was['$list ${s.id}'] = spot;
    m.pool.removeWhere((x) => x.id == s.id || x.key == s.key);
    Tunes.away(list, s);
    _save();
    final p = Mu.list(list);
    if (p != null && m.on) unawaited(prepare(p));
  }

  static const _ahead = 8; // so many are kept ready

  /// Where new songs go among the ones coming up. [next]: 0 one of yours that can play, 1 one that can't yet, 2 a new one.
  /// [since]: how many of yours played since the last new one. [most]: how many new ones may stand in line at once.
  static List<int> spots(List<int> next, int since, int most, [int every = 3]) {
    final out = <int>[];
    var n = since, there = next.where((x) => x == 2).length;
    for (var i = 0; i <= next.length && there < most; i++) {
      if (n >= every && (i == next.length || next[i] != 2)) {
        out.add(i);
        there++;
        n = 0;
      }
      if (i == next.length) break;
      if (next[i] == 2) n = 0;
      if (next[i] == 0) n++;
    }
    return out;
  }

  // ---- getting a few of them ready ----

  static final _triedAt = <String, int>{}, _ranAt = <String, int>{};

  static Future<void> prepare(Playlist p, {bool soon = false}) async {
    final m = _mixes[p.id];
    if (m == null || !m.on || Mu.offline || (!soon && Mu.now - (_ranAt[p.id] ?? 0) < 45000) || !_busy.add(p.id)) return;
    Mu.poke();
    try {
      // A new round when it runs low, and every two weeks. Not again and again when nothing comes of it.
      final low = pool(p.id).length < 12, wait = Mu.now - (_triedAt[p.id] ?? 0) < 10 * 60000;
      if ((m.pool.isEmpty || low || Mu.now - m.at > 14 * 86400000) && !wait) {
        _triedAt[p.id] = Mu.now;
        try {
          final why = <String, String>{}, l = await find(p, not: {...m.no, ...?_seen[p.id]}, why: why);
          if (l.isNotEmpty) {
            final had = {for (final s in m.pool) s.key};
            m.pool = [...pool(p.id), for (final s in l) if (!had.contains(s.key)) s].take(60).toList();
            m.why.addAll(why);
            m.at = Mu.now;
            _trouble.remove(p.id);
          } else if (m.pool.isEmpty) {
            _trouble[p.id] = 'Nothing similar was found for these artists.';
          }
        } catch (e) {
          Problems.add('Music', 'Enhance, "${p.name}": $e');
          if (m.pool.isEmpty) {
            _trouble[p.id] = 'The lists of similar music couldn\u2019t be reached. It tries again by itself.';
            _triedAt[p.id] = Mu.now - 8 * 60000;
          }
        }
        _save();
      }
      for (var round = 0; round < 4 && m.on; round++) {
        if (ready(p.id).length >= _ahead) break;
        final open = [for (final s in pool(p.id)) if (Mu.step(s).$1 == Stage.none) s].take(6).toList();
        if (open.isEmpty) break;
        for (final s in open) {
          // Apple's spelling, length and cover, like every other song in the app.
          final x = s.id.startsWith('a') ? s : (await MusicWeb.polish(s) ?? s), i = m.pool.indexOf(s);
          if (i < 0) continue;
          if (x != s && (!_fits(p, m, x) || m.pool.any((y) => y.id == x.id))) {
            m.pool.removeAt(i);
            continue;
          }
          if (m.why[s.key] case final w?) m.why[x.key] = w;
          m.pool[i] = Mu.learn(x);
          Finder.lookAll([m.pool[i]]);
        }
        for (var i = 0; i < 25; i++) {
          if (!pool(p.id).any((s) => Mu.step(s).$1 == Stage.looking)) break;
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        // Not to be had: out of the way for the others.
        m.pool.removeWhere((s) => Mu.step(s).$1 == Stage.missing);
      }
      if (!m.on) return;
      final l = pool(p.id);
      bool coming(Song s) => const {Stage.queued, Stage.getting}.contains(Mu.step(s).$1);
      final short = _ahead - ready(p.id).length - l.where(coming).length;
      final slow = [for (final s in l) if (Mu.step(s).$1 == Stage.slow) s].take(short.clamp(0, 3)).toList();
      // Behind the songs of your own: they may take their time.
      if (slow.isNotEmpty && !await Finder.toPc(slow)) {
        for (final s in slow.take(2)) {
          unawaited(Finder.get(s).then((_) {}, onError: (_) {}));
        }
      }
      _save();
      Mu.save(['songs']);
    } finally {
      _busy.remove(p.id);
      _ranAt[p.id] = Mu.now;
      Mu.poke();
      Tunes.freshChanged(p.id);
    }
  }

  // ---- who goes with whom ----

  static String _name(String artist) => mWords(leadArtist(artist)).join(' ');

  static Future<List<Map>> _deezer(String path, [Map<String, String> q = const {}]) async {
    final u = Uri.https('api.deezer.com', path, q), k = Kept.read('$u', days: 30);
    if (k != null && k.$2) return (k.$1 as List).cast<Map>();
    final r = await Net.client.get(u, headers: Net.ua).timeout(const Duration(seconds: 12));
    if (r.statusCode >= 400) throw Exception('Deezer HTTP ${r.statusCode}');
    final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
    if (j is! Map || j['data'] is! List) throw Exception('Deezer: ${j is Map && j['error'] is Map ? (j['error'] as Map)['message'] : 'no answer'}');
    final l = [for (final x in j['data'] as List) if (x is Map) x];
    unawaited(Kept.write('$u', l));
    return l;
  }

  static Song? _track(Map x) {
    final a = x['artist'], b = x['album'];
    if (a is! Map || x['title'] == null || a['name'] == null) return null;
    return Song.of('${x['title']}', '${a['name']}',
        album: b is Map ? '${b['title'] ?? ''}' : '', art: b is Map ? '${b['cover_big'] ?? b['cover_medium'] ?? ''}' : '', ms: ((x['duration'] as num?)?.toInt() ?? 0) * 1000);
  }

  /// The names ListenBrainz gives for an artist, most alike first.
  static Future<List<String>> _brainz(String artist) async {
    Future<Object?> get(Uri u) async {
      final r = await Net.client.get(u, headers: {'User-Agent': 'BadWolf/1 (https://github.com/mendopc/bad-wolf)', 'Accept': 'application/json'}).timeout(const Duration(seconds: 15));
      if (r.statusCode >= 400) throw Exception('ListenBrainz HTTP ${r.statusCode}');
      return jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
    }

    final found = await get(Uri.https('musicbrainz.org', '/ws/2/artist', {'query': 'artist:"${artist.replaceAll('"', '')}"', 'fmt': 'json', 'limit': '3'}));
    final id = [for (final x in ((found is Map ? found['artists'] : null) ?? const []) as List) if (x is Map && _name('${x['name']}') == _name(artist)) '${x['id']}'].firstOrNull;
    if (id == null) return const [];
    final j = await get(Uri.https('api.listenbrainz.org', '/1/lb-radio/artist/$id', {'mode': 'easy', 'max_similar_artists': '15', 'max_recordings_per_artist': '1', 'pop_begin': '0', 'pop_end': '100'}));
    final out = <String>{};
    void walk(Object? o) {
      if (o is Map) {
        if (o['similar_artist_name'] is String) out.add('${o['similar_artist_name']}');
        o.values.forEach(walk);
      } else if (o is List) {
        o.forEach(walk);
      }
    }

    walk(j);
    return out.where((n) => _name(n) != _name(artist)).toList();
  }

  /// New songs for a playlist, best first. The whole playlist counts: who is in it more, or is played more, weighs more, and
  /// an artist or a song that goes with several of them comes out on top.
  static Future<List<Song>> find(Playlist p, {Set<String> not = const {}, math.Random? random, Map<String, String>? why}) async {
    final rnd = random ?? math.Random(), mine = Mu.of(p);
    final weight = <String, double>{}, name = <String, String>{};
    for (final s in mine) {
      final k = _name(s.artist);
      if (k.isEmpty) continue;
      name[k] ??= leadArtist(s.artist);
      weight[k] = (weight[k] ?? 0) + 1 + math.min(Mu.plays[s.id]?.$1 ?? 0, 10) * 0.15;
    }
    final by = weight.keys.toList()..sort((a, b) => weight[b]!.compareTo(weight[a]!));
    // The ones it has most of, and a few of the others so every round is a bit different.
    final seeds = [...by.take(10), ...(by.skip(10).toList()..shuffle(rnd)).take(5)];
    final likes = <String, double>{}, ids = <String, String>{}; // artist -> how well they go with it all
    final songs = <String, (Song, double)>{}, from = <String, (String, double)>{}; // from: artist -> who of yours leads to them
    void leads(String o, String k, double v) {
      if (v > (from[o]?.$2 ?? 0)) from[o] = (name[k]!, v);
    }

    void song(Song? s, double v) {
      if (s == null || v <= 0) return;
      final had = songs[s.key];
      songs[s.key] = (had?.$1 ?? s, (had?.$2 ?? 0) + v);
    }

    Object? bad;
    var heard = false;
    Future<void> one(int n, String k) async {
      final w = math.sqrt(weight[k]!);
      try {
        final hit = [for (final x in await _deezer('/search/artist', {'q': name[k]!, 'limit': '6'})) if (_name('${x['name']}') == k) x].firstOrNull;
        if (hit == null) return;
        heard = true;
        for (final (i, x) in (await _deezer('/artist/${hit['id']}/related', {'limit': '20'})).indexed) {
          final o = _name('${x['name']}');
          if (o.isEmpty) continue;
          ids[o] = '${x['id']}';
          name[o] ??= '${x['name']}';
          likes[o] = (likes[o] ?? 0) + w * (1 - i / 28);
          leads(o, k, w * (1 - i / 28));
        }
        if (n < 6) {
          for (final x in await _deezer('/artist/${hit['id']}/radio', {'limit': '40'})) {
            final t = _track(x);
            song(t, w * 0.5);
            if (t != null) leads(_name(t.artist), k, w * 0.3);
          }
        }
      } catch (e) {
        bad = e;
      }
    }

    for (var i = 0; i < seeds.length; i += 3) {
      await Future.wait([for (var k = i; k < math.min(i + 3, seeds.length); k++) one(k, seeds[k])]);
    }
    if (!heard || likes.isEmpty) {
      for (final k in seeds.take(6)) {
        try {
          for (final (i, x) in (await _brainz(name[k]!)).indexed) {
            final o = _name(x);
            name[o] ??= x;
            likes[o] = (likes[o] ?? 0) + math.sqrt(weight[k]!) * (1 - math.min(i, 20) / 28);
            leads(o, k, math.sqrt(weight[k]!) * (1 - math.min(i, 20) / 28));
          }
        } catch (e) {
          bad = e;
        }
        await Future<void>.delayed(const Duration(milliseconds: 1100)); // MusicBrainz asks for one question a second
      }
    }
    if (likes.isEmpty && songs.isEmpty) {
      if (bad != null) throw bad!;
      return const [];
    }
    final best = likes.keys.toList()..sort((a, b) => likes[b]!.compareTo(likes[a]!));
    Future<void> top(String k) async {
      try {
        final id = ids[k];
        final l = <Song?>[
          if (id != null)
            for (final x in await _deezer('/artist/$id/top', {'limit': '8'})) _track(x)
          else
            ...[for (final s in await MusicWeb.songs(name[k]!, limit: 12)) if (_name(s.artist) == k) s].take(6),
        ];
        for (final (i, s) in l.indexed) {
          song(s, likes[k]! * (1 - i * 0.08));
        }
      } catch (_) {}
    }

    final go = best.take(24).toList();
    for (var i = 0; i < go.length; i += 4) {
      await Future.wait([for (final k in go.skip(i).take(4)) top(k)]);
    }

    // A live or karaoke version isn't what somebody means by a new song, unless the playlist is full of them.
    final odd = mine.where((s) => mWords(s.title).any(songVersions.contains)).length * 3 > mine.length;
    final l = [
      for (final (s, v) in songs.values)
        if (!not.contains(s.key) && !not.contains(_who(s)) && !Mu.has(p, s) && (s.ms == 0 || (s.ms > 75000 && s.ms < 600000)) && (odd || !mWords(s.title).any(songVersions.contains))) (s, v * (0.9 + rnd.nextDouble() * 0.2)),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    // No more than two by one artist, and never two in a row.
    final n = <String, int>{}, first = <Song>[], second = <Song>[];
    for (final (s, _) in l) {
      final k = _name(s.artist), c = n[k] = (n[k] ?? 0) + 1;
      if (c == 1) first.add(s);
      if (c == 2) second.add(s);
    }
    final out = [...first, ...second].take(48).toList();
    for (final s in out) {
      final k = _name(s.artist), w = weight.containsKey(k) ? '' : from[k]?.$1 ?? '';
      if (w.isNotEmpty) why?[s.key] = w;
    }
    return out;
  }
}
