import 'dart:async';
import 'dart:convert';

import 'data.dart';
import 'music.dart';
import 'music_find.dart';
import 'music_web.dart';

// ---------- the band behind a YouTube channel ----------
//
// "takingbacksunday", "ReelBigFishVIDEOS" and "fftlvideos" are channels, not names. The song says who it is: of everybody who
// has a song with that title, the one whose name is the same without the spaces. When nobody fits it isn't guessed: you're
// asked. The PC addon has the same rules (realArtist in server.mjs).

class Names {
  static final _extras = RegExp(r'(videos?|vids?|music|band|official|tv|vevo|records|channel|topic|hq|njhc|nj|online|inc|usa|uk)$');

  /// One word, as a channel's name is.
  static bool joined(String n) => n.trim().length > 3 && RegExp(r'^[\p{L}\p{N}_.\-]+$', unicode: true).hasMatch(n.trim());

  /// A name nobody would write like that: "THURSDAYNJHC", "metricmusic".
  static bool odd(String n) {
    final t = n.trim(), w = mWords(t).join();
    return joined(t) && ((_extras.hasMatch(w) && w.replaceFirst(_extras, '').length > 2) || (w.length > 6 && (t == t.toLowerCase() || t == t.toUpperCase())) || RegExp(r'[a-z][A-Z]').hasMatch(t));
  }

  /// [sure]: the song's length agrees as well, so initials will do ("fftl" for From First to Last).
  static bool same(String channel, String artist, {bool sure = false}) {
    final all = mWords(artist).join(), cores = <String>[];
    for (var c = mWords(channel).join(); c.length > 2;) {
      cores.add(c);
      final d = c.replaceFirst(_extras, '');
      if (d == c) break;
      c = d;
    }
    if (all.isEmpty) return false;
    if (cores.contains(all) || cores.contains('the$all')) return true;
    final first = [for (final w in Meta.decode(artist).toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) if (w.isNotEmpty) w[0]].join();
    return sure && first.length > 2 && cores.skip(1).contains(first);
  }

  static Map<String, dynamic>? _all;
  static Map<String, dynamic> get _kept {
    if (_all != null) return _all!;
    try {
      _all = jsonDecode(Store.p.getString('mu_names') ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      _all = {};
    }
    return _all!;
  }

  static void forget() => _all = null; // after a restore, and in tests
  static void _save() => Store.p.setString('mu_names', jsonEncode(_kept));
  static String _k(String c) => c.trim().toLowerCase();

  /// The band a channel turned out to be; null when that isn't known.
  static String? known(String channel) => _kept[_k(channel)] is String ? _kept[_k(channel)] as String : null;

  /// Who it could be, when nobody fitted. Null when there's nothing to ask.
  static List<String>? choices(String channel) => _kept[_k(channel)] is List ? [for (final x in _kept[_k(channel)] as List) '$x'] : null;

  /// Looks up who a channel is, by the songs you have from it. Null when nobody fits.
  static Future<String?> find(String channel, List<Song> l) async {
    final had = known(channel);
    if (had != null) return had;
    if (choices(channel) != null) return null;
    var answered = false;
    final maybe = <String>[];
    String? look(Song s, List<Song> hits) {
      final ways = {for (final w in titleWays(s.title)) w.join()};
      for (final x in hits) {
        if (!titleWays(x.title).any((w) => ways.contains(w.join()))) continue;
        final off = s.ms > 0 && x.ms > 0 ? (s.ms - x.ms).abs() : -1;
        final sure = off >= 0 ? off < 9000 : mWords(plainName(s.title)).length > 1;
        final lead = x.artist.split(RegExp(r'\s*(?:,|&| x | feat\.? | ft\.? | with )\s*', caseSensitive: false)).first;
        for (final n in [x.artist, lead]) {
          if (same(channel, n, sure: sure)) return n;
        }
        if ((off < 0 || off < 9000) && maybe.length < 4 && !maybe.contains(x.artist)) maybe.add(x.artist);
      }
      return null;
    }

    for (final s in l.take(5)) {
      final t = plainName(s.title);
      for (final ask in [() => MusicWeb.songs('$channel $t', limit: 25), () => MusicWeb.songs(t, limit: 150), () => _deezer(t)]) {
        try {
          final n = look(s, await ask());
          answered = true;
          if (n == null) continue;
          _kept[_k(channel)] = n;
          _save();
          return n;
        } catch (_) {}
      }
    }
    if (answered && odd(channel)) {
      _kept[_k(channel)] = maybe;
      _save();
    }
    return null;
  }

  static Future<List<Song>> _deezer(String title) async {
    final r = await Net.client.get(Uri.https('api.deezer.com', '/search', {'q': 'track:"${title.replaceAll('"', '')}"', 'limit': '50'}), headers: Net.ua).timeout(const Duration(seconds: 12));
    final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true)) as Map;
    return [
      for (final x in j['data'] as List)
        if (x is Map) Song('', '${x['title']}', '${(x['artist'] as Map?)?['name'] ?? ''}', ms: ((x['duration'] as num?)?.toInt() ?? 0) * 1000),
    ];
  }

  /// A song from YouTube with the band's own name.
  static Future<Song> right(Song s, List<Song> all) async {
    if (!s.id.startsWith('k') || !joined(s.artist)) return s;
    final n = await find(s.artist, [s, for (final x in all) if (x.artist == s.artist && x.id != s.id) x]);
    return n == null || n == s.artist ? s : Song.of(s.title, n, album: s.album, art: s.art, ms: s.ms);
  }

  static bool _busy = false, _again = false;

  /// Everything of yours that came in under a channel's name. A channel is only looked up once.
  static Future<void> fixAll() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        final by = <String, List<Song>>{};
        for (final s in Mu.all()) {
          if (s.id.startsWith('k') && joined(s.artist) && known(s.artist) != s.artist) (by[s.artist] ??= []).add(s);
        }
        for (final e in by.entries) {
          if (Mu.offline) return;
          final n = await find(e.key, e.value);
          if (n != null && n != e.key) apply(e.key, n);
        }
      } while (_again);
    } finally {
      _busy = false;
    }
    unawaited(MusicWeb.fillCovers());
  }

  /// Gives a channel's songs the band's name. They keep their place, their plays and their files.
  static void apply(String channel, String name) {
    _kept[_k(channel)] = name;
    _save();
    final look = <Song>[];
    for (final s in Mu.songs.values.toList()) {
      if (s.artist != channel || !s.id.startsWith('k') || name == channel) continue;
      final x = Song(s.id, s.title, name, album: s.album, art: s.art, ms: s.ms);
      // The same song is there already, under its right name: that one it is.
      final twin = Mu.songs.values.where((y) => y.id != s.id && y.artist != channel && y.key == x.key && y.same(x)).firstOrNull;
      if (twin != null) {
        Mu.merge(s, twin);
        continue;
      }
      Mu.songs[s.id] = x;
      if (Mu.looks[s.id]?.$1 == 'x') {
        Mu.looks.remove(s.id);
        look.add(x);
      }
      MusicWeb.forgetTried(s.id);
    }
    Mu.save(['songs', 'looks']);
    Finder.lookAll(look);
  }

  /// Songs whose band nobody could be sure of.
  static List<Song> unsure(List<Song> l) => [for (final s in l) if (s.id.startsWith('k') && choices(s.artist) != null) s];

  static void keepAsIs(String channel) {
    _kept[_k(channel)] = channel;
    _save();
    Mu.poke();
  }

  static bool _on = false;
  static void start() {
    Mu.onAdded = () => unawaited(fixAll().catchError((_) {}));
    if (_on) return;
    _on = true;
    Timer(const Duration(seconds: 3), Mu.onAdded);
  }
}
