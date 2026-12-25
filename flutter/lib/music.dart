import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'data.dart';

// ---------- names, brought to one spelling so songs can be compared ----------

const _accents = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'æ': 'ae', 'ç': 'c', 'ć': 'c', 'č': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', //
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ń': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'œ': 'oe', 'š': 's', 'ś': 's', 'ß': 'ss',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ý': 'y', 'ÿ': 'y', 'ž': 'z', 'ź': 'z', 'ż': 'z',
};

final _censored = <(RegExp, String)>[
  (RegExp(r'f[*#@]+c?k|\bf[u*#@][*#@]+k|\bf[*#@u]*[*#@]+c?k|\bfck\b', caseSensitive: false), 'fuck'),
  (RegExp(r'\bs[h*#@][*#@i]t\b|\bs[*#@]+t\b', caseSensitive: false), 'shit'),
  (RegExp(r'\bb[i*#@][*#@]?t?[*#@]+h', caseSensitive: false), 'bitch'),
  (RegExp(r'\bp[u*#@][*#@]+y\b', caseSensitive: false), 'pussy'),
  (RegExp(r'\bn[i*#@][*#@]+[a-z]*\b', caseSensitive: false), 'nigga'),
];

/// The words of a name: lower case, without accents, punctuation, "the" and "and", with censored words spelled out.
List<String> mWords(String s) {
  var t = Meta.decode(s);
  if (RegExp(r'[*#@]|fck', caseSensitive: false).hasMatch(t)) {
    for (final (re, w) in _censored) {
      t = t.replaceAll(re, w);
    }
  }
  t = t.toLowerCase().replaceAll(r'$', 's').replaceAll(RegExp('[\'\u2019\u2018`\u00b4]'), '');
  final b = StringBuffer();
  for (final r in t.runes) {
    final c = String.fromCharCode(r);
    b.write(_accents[c] ?? c);
  }
  return b
      .toString()
      .replaceAll('&', ' ')
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((w) => w.isNotEmpty && w != 'the' && w != 'and' && w != 'a' && w != 'an')
      .toList();
}

final _extra = RegExp(
    r'\s*[(\[](?=[^)\]]*\b(feat|ft|featuring|with|edition|deluxe|remaster(ed)?|anniversary|expanded|explicit|clean|bonus|reissue|re-issue|single|ep|original|motion picture|soundtrack|prod)\b)[^)\]]*[)\]]',
    caseSensitive: false);

/// "Sunshine (feat. X)" -> "Sunshine"; "Finally Rich (Deluxe Edition)" -> "Finally Rich". Live, acoustic and remix stay.
String plainName(String t) {
  final s = t.replaceAll(_extra, '').replaceAll(RegExp(r'\s+-\s+(single|ep|(\d{4} )?remaster(ed)?( \d{4})?)$', caseSensitive: false), '').replaceAll(RegExp(r'\s+(feat|ft)\.?\s.*$', caseSensitive: false), '').trim();
  return s.isEmpty ? t.trim() : s;
}

/// The first of several artists: "Juice WRLD & Marshmello" -> "Juice WRLD". Bands with "&" in their name keep it when it can't be told.
String leadArtist(String a) => a.split(RegExp(r'\s*(?:,|;| x | feat\.? | ft\.? | featuring )\s*', caseSensitive: false)).first.trim();

const songVersions = {
  'live', 'acoustic', 'remix', 'instrumental', 'karaoke', 'demo', 'cover', 'commentary', 'acapella', 'sped', 'slowed', 'nightcore', 'rehearsal', 'unplugged', 'mashup', //
  'tribute', 'reverb', '8d', 'bootleg', 'medley', 'remake', 'stripped', 'orchestral', 'lullaby', 'ringtone',
};

const _noise = {
  'track', 'cd', 'disc', 'explicit', 'album', 'version', 'remaster', 'remastered', 'original', 'mix', 'web', 'mp3', 'flac', 'm4a', 'official', 'audio', 'kbps', '320', 'by', 'single', 'bonus', //
  'deluxe', 'edition', 'hq', 'prod', 'radio', 'edit', 'main', 'dirty', 'clean', 'lp', 'ep', 'rip', 'vbr', 'v0', 'feat', 'ft', 'featuring', 'with', //
  'cbr', 'lyrics', 'lame', 'promo', 'ost', 'soundtrack', 'cdrip', '24bit', '16bit', 'itunes',
};

int _inOrder(List<String> hay, List<String> needle) {
  if (needle.isEmpty) return -1;
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var ok = true;
    for (var k = 0; k < needle.length && ok; k++) {
      ok = hay[i + k] == needle[k];
    }
    if (ok) return i;
  }
  return -1;
}

// ---------- a song and a playlist ----------

class Song {
  final String id, title, artist, album, art, albumId, artistId;
  final int ms;
  const Song(this.id, this.title, this.artist, {this.album = '', this.art = '', this.ms = 0, this.albumId = '', this.artistId = ''});

  factory Song.of(String title, String artist, {String id = '', String album = '', String art = '', int ms = 0, String albumId = '', String artistId = ''}) =>
      Song(id.isNotEmpty ? id : 'k${_hash('${mWords(leadArtist(artist)).join(' ')}|${mWords(title).join(' ')}')}', title.trim(), artist.trim(), album: album.trim(), art: art, ms: ms, albumId: albumId, artistId: artistId);

  static String _hash(String s) {
    var a = 0x811c9dc5, b = 0x1000193;
    for (final c in s.codeUnits) {
      a = ((a ^ c) * 0x01000193) & 0xffffffff;
      b = ((b + c) * 0x5bd1e995 + (b >> 13)) & 0xffffffff;
    }
    return '${a.toRadixString(16)}${b.toRadixString(16)}';
  }

  factory Song.fromJson(Map j) => Song('${j['i']}', '${j['t']}', '${j['a']}',
      album: '${j['b'] ?? ''}', art: '${j['c'] ?? ''}', ms: (j['m'] as num?)?.toInt() ?? 0, albumId: '${j['bi'] ?? ''}', artistId: '${j['ai'] ?? ''}');

  Map<String, dynamic> toJson() => {
        'i': id, 't': title, 'a': artist, //
        if (album.isNotEmpty) 'b': album,
        if (art.isNotEmpty) 'c': art,
        if (ms > 0) 'm': ms,
        if (albumId.isNotEmpty) 'bi': albumId,
        if (artistId.isNotEmpty) 'ai': artistId,
      };

  /// The cover at the size it's needed: Apple's links carry the size in the name.
  String cover([int size = 300]) => art.replaceAllMapped(RegExp(r'/\d+x\d+(SC\.[A-Z0-9]+)?[a-z]*(-\d+)?\.(?=\w+(\?|$))'), (m) => '/${size}x$size${m.group(1) ?? 'bb'}.');

  /// The same for two copies of one song from different albums; different for a live, acoustic or remixed version.
  String get key {
    final v = mWords(title).where(songVersions.contains).toSet().toList()..sort();
    final t = mWords(plainName(title)).where((w) => !songVersions.contains(w) && w != 'version');
    return '${mWords(leadArtist(artist)).join(' ')}|${t.join(' ')}|${v.join(' ')}';
  }

  /// Is this the same recording? Names have to agree, and so do the lengths when both are known.
  bool same(Song o) => id == o.id || (key == o.key && (ms == 0 || o.ms == 0 || (ms - o.ms).abs() <= 15000));
}

class Playlist {
  final String id;
  String name, by, art;

  /// Where an Apple playlist came from; empty for your own.
  final String link;
  List<String> songs;
  bool keep; // saved on the phone, and so is whatever is added later
  int at;
  Playlist(this.id, this.name, {this.by = '', this.art = '', this.link = '', List<String>? songs, this.keep = false, this.at = 0}) : songs = songs ?? [];

  factory Playlist.fromJson(Map j) => Playlist('${j['id']}', '${j['n']}',
      by: '${j['by'] ?? ''}', art: '${j['art'] ?? ''}', link: '${j['l'] ?? ''}', songs: [for (final x in (j['s'] as List? ?? const [])) '$x'], keep: j['k'] == true, at: (j['at'] as num?)?.toInt() ?? 0);
  Map<String, dynamic> toJson() => {'id': id, 'n': name, 'by': by, 'art': art, 'l': link, 's': songs, 'k': keep, 'at': at};
}

/// Where a song's file is in your TorBox.
class Copy {
  final String kind, name, hash;
  final int dl, file, size;
  const Copy(this.kind, this.dl, this.file, this.name, {this.hash = '', this.size = 0});
  factory Copy.fromJson(List j) => Copy('${j[0]}', (j[1] as num).toInt(), (j[2] as num).toInt(), '${j[3]}', hash: '${j[4]}', size: (j[5] as num).toInt());
  List toJson() => [kind, dl, file, name, hash, size];
  String get id => '$kind:$dl:$file';
}

/// What a song's badge says.
enum Stage { none, looking, ready, slow, missing, queued, getting, saving, saved }

const _edit = r'(?:radio|single|album|main|explicit|clean|original|dirty)[ -](?:edit|version|mix)';

/// The ways a title may be written: without "(Radio Edit)" and the like, and, only when it's written exactly so, without
/// what's in brackets or as one side of "This / That". The first is the title itself.
List<List<String>> titleWays(String title) {
  final core = plainName(title)
      .replaceAll(RegExp('\\s*[(\\[][^)\\]]*\\b$_edit\\b[^)\\]]*[)\\]]', caseSensitive: false), '')
      .replaceAll(RegExp('\\s+-\\s+$_edit\\b.*\$', caseSensitive: false), '')
      .trim();
  List<String> words(String x) => mWords(x).where((w) => !songVersions.contains(w) && w != 'version').toList();
  final out = [words(core.isEmpty ? title : core)];
  void add(String x) {
    final w = words(x);
    if (w.isNotEmpty && !out.any((y) => y.join(' ') == w.join(' '))) out.add(w);
  }

  add(core.replaceAll(RegExp(r'[(\[][^)\]]*[)\]]'), ' '));
  final sides = core.split(RegExp(r'\s+/\s+'));
  if (sides.length > 1) sides.forEach(add);
  if (out.first.isEmpty) out[0] = mWords(title);
  return out.where((w) => w.isNotEmpty).toList();
}

/// A file name in its parts: "07 - Band Six - Sixer (Live)" is 07, Band Six, Sixer and Live. Words with the part they're in.
List<(String, int)> _nameParts(String base) {
  final parts = RegExp(r'\s').hasMatch(base.trim())
      ? base.replaceFirst(RegExp(r'^\s*(?:cd|disc)?\s*\d{1,3}(?:[-.]\d{1,3})?\s*[.)\-_]+\s*', caseSensitive: false), '').split(RegExp(r'\s+[-\u2013\u2014~|]+\s+|_-_|[()\[\]{}]'))
      : base.split(RegExp(r'[-\u2013\u2014()\[\]{}]+'));
  return [
    for (final (k, p) in parts.indexed)
      for (final w in mWords(p.replaceAll('_', ' '))) (w, k),
  ];
}

/// How well a file inside a download fits a song: 0 is not it, 1 is exactly it. [release]: the download's own name, when
/// it's known. The PC addon has the same rules (fileFit in server.mjs); test/fixtures/song_files.json holds for both.
double fileFit(Song s, String path, {String release = ''}) => _fit(Song(s.id, unbang(s.title), unbang(s.artist), album: unbang(s.album)), unbang(path), unbang(release));

/// "P!nk" is written "Pink" as often.
String unbang(String t) => t.contains('!') ? t.replaceAllMapped(RegExp(r'(?<=[A-Za-z])!(?=[A-Za-z])'), (_) => 'i') : t;

double _fit(Song s, String path, String release) {
  final dirs = path.replaceAll('\\', '/').split('/');
  final base = dirs.removeLast().replaceAll(RegExp(r'\.[^.]{2,4}$'), '');
  final all = _nameParts(base), name = [for (final x in all) x.$1], folder = mWords(dirs.join(' ').replaceAll('_', ' '));
  final full = mWords(s.title).toSet(), ways = titleWays(s.title), who = mWords(leadArtist(s.artist)), album = mWords(s.album);
  final mine = {...mWords(s.artist), mWords(s.artist).join(), who.join(), ...album, ...full};
  bool other(String w) => !RegExp(r'^\d+$').hasMatch(w) && !mine.contains(w) && !_noise.contains(w);
  var best = 0.0;
  for (final (n, want) in ways.indexed) {
    var at = _inOrder(name, want), len = want.length, cut = false;
    if (at < 0) {
      // "Fuckyougoodbye", "MakeDamnSure" against "Make Damn Sure".
      final joined = want.join();
      for (var i = 0; joined.length > 4 && i < name.length && at < 0; i++) {
        var w = '';
        for (var k = i; k < name.length && w.length < joined.length; k++) {
          w += name[k];
          if (w == joined) {
            at = i;
            len = k - i + 1;
          }
        }
      }
    }
    // A very long title is often cut off in a file name.
    if (at < 0 && n == 0 && want.length >= 7) {
      final i = _inOrder(name, want.sublist(0, 5));
      if (i >= 0) {
        var k = 5;
        while (k < want.length && i + k < name.length && name[i + k] == want[k]) {
          k++;
        }
        if (i + k >= name.length || (k < want.length && want[k].startsWith(name[i + k])) || all[i + k].$2 != all[i + k - 1].$2) {
          at = i;
          len = math.min(k, name.length - i);
          cut = true;
        }
      }
    }
    if (at < 0) continue;
    final inside = {for (var i = at; i < at + len; i++) all[i].$2};
    final left = [for (var i = 0; i < all.length; i++) if (i < at || i >= at + len) all[i]];
    if (left.any((x) => songVersions.contains(x.$1) && !full.contains(x.$1))) continue; // someone else's version, or another take of it
    final feat = left.indexWhere((x) => x.$1 == 'feat' || x.$1 == 'ft' || x.$1 == 'featuring');
    final rest = (feat < 0 ? left : left.take(feat)).where((x) => other(x.$1)).toList();
    // More words right around the title make it another song: "Stay" isn't "Stay With Me".
    final near = cut ? 0 : rest.where((x) => inside.contains(x.$2)).length, far = rest.length - near;
    if (near > 0 && (n > 0 || want.length <= 2 || near >= want.length || near > 2)) continue;
    if (far > 4 || (want.join().length <= 4 && far > 1)) continue;
    var v = 1 - 0.13 * rest.length - (n > 0 ? 0.04 : 0) - (cut ? 0.1 : 0);
    // On something by several artists, a name that isn't this artist's is somebody else's song with the same title.
    final known = [...name, '|', ...folder, '|', ...mWords(release)];
    if (release.isNotEmpty && who.isNotEmpty && _inOrder(known, who) < 0 && !known.join().contains(who.join())) {
      if (far > 0) continue;
      v -= 0.15;
    }
    if (v > best) best = v;
  }
  if (best <= 0) return 0;
  final asked = full.where(songVersions.contains).toList(), around = {...name, ...folder, ...mWords(release)};
  if (asked.isNotEmpty && !asked.every(around.contains)) return 0;
  if (folder.any((w) => (w == 'live' || w == 'karaoke' || w == 'tribute' || w == 'instrumentals') && !full.contains(w) && !mine.contains(w))) best *= 0.55;
  final plain = mWords(plainName(s.album));
  if (plain.isNotEmpty && _inOrder(folder, plain) >= 0) best += 0.06;
  return best.clamp(0.0, 1.06).toDouble();
}

final _plays = RegExp(r'\.(mp3|m4a|flac|aac|wav)$', caseSensitive: false);
bool isMusicFile(String n) => _plays.hasMatch(n) && !RegExp(r'(^|/)(sample|\._)', caseSensitive: false).hasMatch(n);

/// The best file for a song among these (id, path, size). Small files win a tie unless you asked for the best quality.
(int, String, int)? bestFile(Song s, List<(int, String, int)> files, {bool artistToo = false, String release = ''}) {
  (int, String, int)? best;
  var top = 0.0;
  for (final f in files) {
    if (!isMusicFile(f.$2)) continue;
    var v = fileFit(s, f.$2, release: release);
    if (v < 0.45) continue;
    if (artistToo) {
      final who = mWords(leadArtist(s.artist));
      if (_inOrder(mWords(f.$2.replaceAll('_', ' ')), who) < 0) continue;
    }
    final lossless = RegExp(r'\.(flac|wav)$', caseSensitive: false).hasMatch(f.$2);
    v += lossless == Mu.best ? 0.05 : 0;
    // A file far too small or big for the song isn't it (a preview, or a whole album in one file).
    if (s.ms > 0 && f.$3 > 0) {
      final kbps = f.$3 * 8 / s.ms;
      if (kbps < 40 || kbps > 12000) continue;
    }
    if (v > top) {
      top = v;
      best = f;
    }
  }
  return best;
}

// ---------- everything the music part remembers ----------

class Mu {
  /// Bumped when anything a page shows has changed.
  static final changed = ValueNotifier<int>(0);
  static bool _poked = false;
  static void poke() {
    _byKey = null;
    if (_poked) return;
    _poked = true;
    Timer(const Duration(milliseconds: 80), () {
      _poked = false;
      changed.value++;
    });
  }

  // ---------- the same song under another number ----------

  static Map<String, List<Song>>? _byKey;
  static final _keys = Expando<String>();
  static String _keyOf(Song s) => _keys[s] ??= s.key;

  /// The entry that already has this recording's file: this one, or the same song from another album or an import. The
  /// phone goes before TorBox. A live or acoustic version is another song.
  static String? had(Song s) {
    if (files.containsKey(s.id)) return s.id;
    if (_apart.contains(s.id)) return copies.containsKey(s.id) ? s.id : null;
    final by = _byKey ??= () {
      final m = <String, List<Song>>{};
      for (final id in {...files.keys, ...copies.keys}) {
        final x = songs[id];
        if (x != null) (m[_keyOf(x)] ??= []).add(x);
      }
      return m;
    }();
    final l = [for (final x in by[_keyOf(s)] ?? const <Song>[]) if (x.id != s.id && x.same(s)) x];
    for (final x in l) {
      if (files.containsKey(x.id)) return x.id;
    }
    if (copies.containsKey(s.id)) return s.id;
    for (final x in l) {
      if (copies.containsKey(x.id)) return x.id;
    }
    return null;
  }

  /// Songs whose shared file turned out wrong: those look for one of their own.
  static final _apart = <String>{};
  static void setApart(String id) {
    if (_apart.add(id)) Store.p.setStringList('mu_apart', _apart.toList());
  }

  /// How many of these are yours: in a playlist, kept, or playable already.
  static int yours(Iterable<Song> l) => l.where((s) => had(s) != null || holding(s).isNotEmpty).length;

  static final own = <String>{}; // songs whose file you put in yourself
  static final whys = <String, String>{}; // not found, and why: n on no site, d nobody shares it, w what's there is something else
  static String why(Song s) => switch (whys[s.id]) { 'n' => 'On no site', 'd' => 'Nobody shares it', 'w' => 'Only wrong copies', _ => 'Not found' };

  static final songs = <String, Song>{};
  static List<Playlist> lists = [];
  static final copies = <String, Copy>{}; // song id -> its file in TorBox
  static final files = <String, String>{}; // song id -> its file on the phone (path inside the app folder)
  static final singles = <String>{}; // songs kept on the phone on their own
  static final looks = <String, (String, int)>{}; // song id -> (c: cached, u: has to be fetched, x: not found), when
  static final plays = <String, (int, int)>{}; // song id -> times played, last time
  static final added = <String, int>{}; // song id -> when you added it
  static final stats = <String, Map<String, (int, int)>>{}; // '2026-12' -> song id -> times played, seconds
  static final liked = <String>{}; // songs added to your library without a playlist
  static List<String> recent = []; // playlists and albums opened last

  static final live = <String, (Stage, double)>{}; // what's happening to a song right now
  static bool _loaded = false;

  static bool get best => Store.p.getBool('mu_best') ?? false;
  static set best(bool v) => Store.p.setBool('mu_best', v);
  static bool get offline => Store.p.getBool('mu_offline') ?? false;
  static set offline(bool v) {
    Store.p.setBool('mu_offline', v);
    poke();
  }

  static bool get autoCar => Store.p.getBool('mu_car') ?? true;
  static set autoCar(bool v) => Store.p.setBool('mu_car', v);

  /// What starts in the car: 0 the last thing played, 1 always music, 2 always the audiobook.
  static int get carWhat => Store.p.getInt('mu_car_what') ?? 0;
  static set carWhat(int v) => Store.p.setInt('mu_car_what', v);
  static bool get even => Store.p.getBool('mu_even') ?? true;
  static set even(bool v) => Store.p.setBool('mu_even', v);
  static bool get fade => Store.p.getBool('mu_fade') ?? false;
  static set fade(bool v) => Store.p.setBool('mu_fade', v);

  /// Only songs that need attention get a badge.
  static bool get quiet => Store.p.getBool('mu_quiet') ?? false;
  static set quiet(bool v) {
    Store.p.setBool('mu_quiet', v);
    poke();
  }

  /// The most room saved songs may take, in GB. 0: as much as there is.
  static int get cap => Store.p.getInt('mu_cap') ?? 0;
  static set cap(int v) {
    Store.p.setInt('mu_cap', v);
    onKeep();
    poke();
  }

  /// About how big these songs are on the phone, leaving out the ones that are there already.
  static int sizeOf(Iterable<Song> l) {
    var n = 0;
    for (final s in l) {
      if (files.containsKey(s.id)) continue;
      final c = copies[s.id]?.size ?? 0;
      n += c > 0 ? c : (s.ms > 0 ? s.ms : 210000) * (best ? 115 : 36);
    }
    return n;
  }

  /// Puts another song in the place of one, in every playlist that has it.
  static void swap(Song old, Song s) {
    learn(s);
    for (final p in lists) {
      final i = p.songs.indexOf(old.id);
      if (i < 0) continue;
      p.songs.contains(s.id) ? p.songs.removeAt(i) : p.songs[i] = s.id;
    }
    if (singles.remove(old.id)) singles.add(s.id);
    save(['songs', 'lists', 'keep']);
    onKeep();
  }

  /// Two entries that turned out to be one song: everything the first had goes to the second.
  static void merge(Song old, Song s) {
    final p = plays.remove(old.id), had = plays[s.id];
    if (p != null) plays[s.id] = ((had?.$1 ?? 0) + p.$1, math.max(had?.$2 ?? 0, p.$2));
    for (final m in stats.values) {
      final x = m.remove(old.id), y = m[s.id];
      if (x != null) m[s.id] = ((y?.$1 ?? 0) + x.$1, (y?.$2 ?? 0) + x.$2);
    }
    if (liked.remove(old.id)) liked.add(s.id);
    if (added[old.id] case final at?) added.putIfAbsent(s.id, () => at);
    swap(old, s);
    save(['plays', 'stats', 'added']);
    onDrop([old.id]);
  }

  /// Room for the songs you play most, saved by themselves, in GB. 0: off.
  static int get fav => Store.p.getInt('mu_fav') ?? 1;
  static set fav(int v) {
    Store.p.setInt('mu_fav', v);
    _favAt = 0;
    onKeep();
    poke();
  }

  static int _favAt = 0;
  static Set<String> _favs = const {};

  /// The songs you play most, as many as fit in the room for them.
  static Set<String> favs() {
    if (fav == 0) return const {};
    if (_favAt > 0 && now - _favAt < 60000) return _favs;
    _favAt = now;
    final l = [for (final e in plays.entries) if (e.value.$1 >= 3 && songs[e.key] != null) e]..sort((a, b) => b.value.$1 != a.value.$1 ? b.value.$1.compareTo(a.value.$1) : b.value.$2.compareTo(a.value.$2));
    final out = <String>{};
    var room = fav * 1000000000;
    for (final e in l) {
      final s = songs[e.key]!, c = copies[e.key]?.size ?? 0;
      room -= c > 0 ? c : (s.ms > 0 ? s.ms : 210000) * (best ? 115 : 36);
      if (room < 0) break;
      out.add(e.key);
    }
    return _favs = out;
  }

  static bool get ahead => Store.p.getBool('mu_ahead') ?? true;
  static set ahead(bool v) => Store.p.setBool('mu_ahead', v);

  static T _read<T>(String k, T Function(Object j) f, T none) {
    try {
      final s = Store.p.getString(k);
      return s == null ? none : f(jsonDecode(s) as Object);
    } catch (_) {
      return none;
    }
  }

  static void load({bool again = false}) {
    if (_loaded && !again) return;
    _loaded = true;
    songs
      ..clear()
      ..addAll(_read('mu_songs', (j) => {for (final x in j as List) '${(x as Map)['i']}': Song.fromJson(x)}, {}));
    lists = _read('mu_lists', (j) => [for (final x in j as List) Playlist.fromJson(x as Map)], <Playlist>[]);
    copies
      ..clear()
      ..addAll(_read('mu_copies', (j) => {for (final e in (j as Map).entries) '${e.key}': Copy.fromJson(e.value as List)}, {}));
    files
      ..clear()
      ..addAll(_read('mu_files', (j) => {for (final e in (j as Map).entries) '${e.key}': '${e.value}'}, {}));
    singles
      ..clear()
      ..addAll(Store.p.getStringList('mu_singles') ?? const []);
    liked
      ..clear()
      ..addAll(Store.p.getStringList('mu_liked') ?? const []);
    _apart
      ..clear()
      ..addAll(Store.p.getStringList('mu_apart') ?? const []);
    own
      ..clear()
      ..addAll(Store.p.getStringList('mu_own') ?? const []);
    whys
      ..clear()
      ..addAll(_read('mu_whys', (j) => {for (final e in (j as Map).entries) '${e.key}': '${e.value}'}, {}));
    looks
      ..clear()
      ..addAll(_read('mu_looks', (j) => {for (final e in (j as Map).entries) '${e.key}': ('${(e.value as List)[0]}', ((e.value as List)[1] as num).toInt())}, {}));
    // 0.9.0 called songs "not found" when the PC was only busy: those are looked up again.
    // 0.9.5 knows more ways a title is written and looks in more places: the ones not found are due again right away.
    if ((Store.p.getInt('mu_looks_v') ?? 0) < 2) {
      looks.updateAll((_, v) => v.$1 == 'x' ? ('x', 0) : v);
      Store.p.setInt('mu_looks_v', 2);
      _write('looks', () => _saveNow('looks'));
    }
    plays
      ..clear()
      ..addAll(_read('mu_plays', (j) => {for (final e in (j as Map).entries) '${e.key}': (((e.value as List)[0] as num).toInt(), ((e.value as List)[1] as num).toInt())}, {}));
    stats
      ..clear()
      ..addAll(_read('mu_stats', (j) => {
            for (final e in (j as Map).entries) '${e.key}': {for (final x in (e.value as Map).entries) '${x.key}': (((x.value as List)[0] as num).toInt(), ((x.value as List)[1] as num).toInt())}
          }, {}));
    added
      ..clear()
      ..addAll(_read('mu_added', (j) => {for (final e in (j as Map).entries) '${e.key}': (e.value as num).toInt()}, {}));
    // Songs from before this was kept: as old as their playlist.
    for (final p in lists) {
      for (final id in p.songs) {
        added.putIfAbsent(id, () => p.at);
      }
    }
    _favAt = 0;
    recent = Store.p.getStringList('mu_recent') ?? [];
    live.clear();
    // A file the phone doesn't have (after a restore, say) has to be saved again.
    files.removeWhere((_, f) => !File(Store.path(f)).existsSync());
    poke();
  }

  static final _due = <String, Timer>{};
  static void _write(String k, void Function() f) {
    _due[k]?.cancel();
    _due[k] = Timer(const Duration(milliseconds: 350), () {
      _due.remove(k);
      f();
    });
  }

  /// Writes what's still waiting right away (before a backup, or when the app goes to the background).
  static void flush() {
    if (!_loaded) return;
    for (final k in _due.keys.toList()) {
      _due.remove(k)?.cancel();
      _saveNow(k);
    }
  }

  static void _saveNow(String k) {
    switch (k) {
      case 'songs':
        // Only songs something still points at.
        final used = {for (final p in lists) ...p.songs, ...singles, ...own, ...liked, ...plays.keys, ...queueIds()};
        Store.p.setString('mu_songs', jsonEncode([for (final s in songs.values) if (used.contains(s.id)) s.toJson()]));
      case 'lists':
        Store.p.setString('mu_lists', jsonEncode([for (final p in lists) p.toJson()]));
      case 'copies':
        Store.p.setString('mu_copies', jsonEncode({for (final e in copies.entries) e.key: e.value.toJson()}));
      case 'files':
        Store.p.setString('mu_files', jsonEncode(files));
      case 'keep':
        Store.p.setStringList('mu_singles', singles.toList());
        Store.p.setStringList('mu_liked', liked.toList());
        Store.p.setStringList('mu_own', own.toList());
      case 'looks':
        final l = looks.entries.toList()..sort((a, b) => b.value.$2.compareTo(a.value.$2));
        Store.p.setString('mu_whys', jsonEncode({for (final e in whys.entries) if (e.value.isNotEmpty && looks[e.key]?.$1 == 'x') e.key: e.value}));
        Store.p.setString('mu_looks', jsonEncode({for (final e in l.take(3000)) e.key: [e.value.$1, e.value.$2]}));
      case 'added':
        final used = {for (final p in lists) ...p.songs, ...singles, ...liked};
        Store.p.setString('mu_added', jsonEncode({for (final e in added.entries) if (used.contains(e.key)) e.key: e.value}));
      case 'stats':
        for (final k in (stats.keys.toList()..sort()).reversed.skip(24)) {
          stats.remove(k);
        }
        Store.p.setString('mu_stats', jsonEncode({for (final m in stats.entries) m.key: {for (final e in m.value.entries) e.key: [e.value.$1, e.value.$2]}}));
      case 'plays':
        final l = plays.entries.toList()..sort((a, b) => b.value.$2.compareTo(a.value.$2));
        Store.p.setString('mu_plays', jsonEncode({for (final e in l.take(2000)) e.key: [e.value.$1, e.value.$2]}));
    }
  }

  static void save(List<String> what) {
    for (final k in what) {
      _write(k, () => _saveNow(k));
    }
    poke();
  }

  /// The songs in the player's line; set by the player.
  static Iterable<String> Function() queueIds = () => const [];

  static int get now => DateTime.now().millisecondsSinceEpoch;

  // ---------- songs ----------

  /// Remembers a song. One already known under another number (from another album, say) is handed back instead.
  static Song learn(Song s) {
    final had = songs[s.id];
    if (had != null) {
      // Fill in what was missing the first time.
      if ((had.art.isEmpty && s.art.isNotEmpty) || (had.ms == 0 && s.ms > 0) || (had.album.isEmpty && s.album.isNotEmpty)) songs[s.id] = s;
      return songs[s.id]!;
    }
    songs[s.id] = s;
    return s;
  }

  static List<Song> of(Playlist p) => [for (final id in p.songs) if (songs[id] != null) songs[id]!];
  static Playlist? list(String id) => lists.where((p) => p.id == id).firstOrNull;

  /// Is it in one of your playlists already (under any number)?
  static List<Playlist> holding(Song s) => [for (final p in lists) if (has(p, s)) p];
  static bool has(Playlist p, Song s) => p.songs.contains(s.id) || p.songs.any((id) => songs[id]?.key == s.key && songs[id]!.same(s));

  /// Every song of yours: in a playlist, kept or added.
  static List<Song> all() {
    final ids = <String>{for (final p in lists) ...p.songs, ...singles, ...liked};
    final l = [for (final id in ids) if (songs[id] != null) songs[id]!];
    return l..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }

  // ---------- playlists ----------

  static String _free(String name) {
    var n = name.trim().isEmpty ? 'New playlist' : name.trim();
    final taken = {for (final p in lists) p.name.toLowerCase()};
    if (!taken.contains(n.toLowerCase())) return n;
    for (var i = 2;; i++) {
      if (!taken.contains('$n $i'.toLowerCase())) return '$n $i';
    }
  }

  static Playlist create(String name, List<Song> l, {String by = '', String art = '', String link = '', bool keep = false}) {
    final p = Playlist('p${DateTime.now().microsecondsSinceEpoch}', _free(name), by: by, art: art, link: link, keep: keep, at: now);
    lists.insert(0, p);
    add(p, l);
    lastList = p.id;
    return p;
  }

  static String get lastList => Store.p.getString('mu_last') ?? '';
  static set lastList(String v) => Store.p.setString('mu_last', v);

  static void Function() onAdded = () {};

  /// Adds songs, leaving out the ones it already has. Returns how many were new.
  static int add(Playlist p, List<Song> l) {
    var n = 0;
    for (final x in l) {
      final s = learn(x);
      if (has(p, s)) continue;
      p.songs.add(s.id);
      added[s.id] = now;
      n++;
    }
    p.at = now;
    lastList = p.id;
    save(['songs', 'lists', 'added']);
    onKeep();
    if (n > 0) onAdded();
    return n;
  }

  /// Told which songs left a playlist: nothing has to be fetched for one that's in none any more.
  static void Function(List<String> ids) onDrop = (_) {};

  static void drop(Playlist p, List<String> ids) {
    p.songs.removeWhere(ids.contains);
    save(['lists', 'songs']);
    onKeep();
    onDrop(ids);
  }

  static void delete(Playlist p) {
    lists.removeWhere((x) => x.id == p.id);
    save(['lists', 'songs']);
    onKeep();
    onDrop([...p.songs]);
  }

  static void rename(Playlist p, String name) {
    if (name.trim().isEmpty) return;
    p.name = name.trim();
    save(['lists']);
  }

  /// One playlist out of several. Songs that are in more than one of them come in once.
  static (List<Song>, int) combined(List<Playlist> l) {
    final out = <Song>[];
    final by = <String, List<Song>>{};
    var twice = 0;
    for (final p in l) {
      for (final s in of(p)) {
        final had = by[s.key] ??= [];
        if (had.any((x) => x.same(s))) {
          twice++;
          continue;
        }
        had.add(s);
        out.add(s);
      }
    }
    return (out, twice);
  }

  /// The songs a playlist holds more than once.
  static List<int> doubles(Playlist p) {
    final by = <String, List<Song>>{};
    final out = <int>[];
    for (var i = 0; i < p.songs.length; i++) {
      final s = songs[p.songs[i]];
      if (s == null) continue;
      final had = by[s.key] ??= [];
      had.any((x) => x.same(s)) ? out.add(i) : had.add(s);
    }
    return out;
  }

  // ---------- kept on the phone ----------

  /// Called when what has to be on the phone may have changed.
  static void Function() onKeep = () {};

  static Set<String> wanted() => {for (final p in lists) if (p.keep) ...p.songs, ...singles, ...own, ...favs()};

  static void keepList(Playlist p, bool on) {
    p.keep = on;
    save(['lists']);
    onKeep();
  }

  static void keepSong(Song s, bool on) {
    learn(s);
    on ? singles.add(s.id) : singles.remove(s.id);
    save(['songs', 'keep']);
    onKeep();
  }

  static String? path(Song s) {
    final f = files[had(s) ?? s.id];
    return f == null ? null : Store.path(f);
  }

  static (Stage, double) step(Song s) {
    final h = had(s);
    if (h != null && files.containsKey(h)) return (Stage.saved, 1);
    final l = live[s.id];
    if (l != null) return l;
    if (h != null) return (Stage.ready, 1);
    final k = looks[s.id];
    if (k != null) {
      final days = (now - k.$2) / 86400000;
      if (k.$1 == 'c' && days < 7) return (Stage.ready, 1);
      if (k.$1 == 'u' && days < 3) return (Stage.slow, 0);
      if (k.$1 == 'x' && days < 3) return (Stage.missing, 0);
    }
    return (Stage.none, 0);
  }

  static void setLive(String id, Stage s, [double p = 0]) {
    final had = live[id];
    if (had != null && had.$1 == s && (had.$2 - p).abs() < 0.01) return;
    live[id] = (s, p);
    poke();
  }

  static void clearLive(String id) {
    if (live.remove(id) != null) poke();
  }

  static void look(String id, String what, [String why = '']) {
    looks[id] = (what, now);
    what == 'x' ? whys[id] = why : whys.remove(id);
    save(['looks']);
  }

  /// [ms]: how long it was listened to.
  static void played(Song s, [int ms = 0]) {
    learn(s);
    final p = plays[s.id];
    plays[s.id] = ((p?.$1 ?? 0) + 1, now);
    final d = DateTime.now(), m = stats['${d.year}-${d.month.toString().padLeft(2, '0')}'] ??= {}, h = m[s.id];
    m[s.id] = ((h?.$1 ?? 0) + 1, (h?.$2 ?? 0) + ms ~/ 1000);
    save(['plays', 'songs', 'stats']);
    // Another favorite may have to be saved.
    if (fav > 0 && plays[s.id]!.$1 >= 3 && !files.containsKey(s.id)) {
      _favAt = 0;
      onKeep();
    }
  }

  /// What was played since a month ('2026-12'), or ever (''): song id -> times, seconds.
  static Map<String, (int, int)> heard(String since) {
    final out = <String, (int, int)>{};
    for (final m in stats.entries) {
      if (m.key.compareTo(since) < 0) continue;
      for (final e in m.value.entries) {
        final h = out[e.key];
        out[e.key] = ((h?.$1 ?? 0) + e.value.$1, (h?.$2 ?? 0) + e.value.$2);
      }
    }
    // Plays from before the months were kept.
    if (since.isEmpty) {
      for (final e in plays.entries) {
        final h = out[e.key];
        if ((h?.$1 ?? 0) < e.value.$1) out[e.key] = (e.value.$1, (h?.$2 ?? 0) + (e.value.$1 - (h?.$1 ?? 0)) * (songs[e.key]?.ms ?? 0) ~/ 1000);
      }
    }
    return out..removeWhere((id, _) => songs[id] == null);
  }

  // ---------- playlists that fill themselves ----------

  static const smartNames = ['Added this month', 'Haven\u2019t played lately', 'Most played', 'Not found yet'];
  static List<Song> smart(String name) {
    final mine = all(), month = now - 30 * 86400000;
    int last(Song s) => plays[s.id]?.$2 ?? 0;
    int when(Song s) => added[s.id] ?? 0;
    return switch (smartNames.indexOf(name)) {
      0 => [for (final s in mine) if (when(s) > month) s]..sort((a, b) => when(b).compareTo(when(a))),
      1 => [for (final s in mine) if (last(s) < month && (last(s) > 0 || when(s) < now - 14 * 86400000)) s]..sort((a, b) => last(a).compareTo(last(b))),
      2 => ([for (final e in plays.entries) if (e.value.$1 > 1 && songs[e.key] != null) songs[e.key]!]..sort((a, b) => plays[b.id]!.$1.compareTo(plays[a.id]!.$1))).take(100).toList(),
      _ => [for (final s in mine) if (looks[s.id]?.$1 == 'x' && !copies.containsKey(s.id) && !files.containsKey(s.id)) s],
    };
  }

  /// Something to tell you: a line at the bottom of the app, or a notification when it's in the background.
  static final news = ValueNotifier<String>('');
  static bool away = false;
  static void tell(String t) {
    if (away) {
      _waiting = t;
      try {
        if (Platform.isIOS) File(Store.path('notify.txt')).writeAsStringSync(t); // the iPhone part of the app shows it
      } catch (_) {}
      return;
    }
    news.value = '';
    news.value = t;
  }

  static String _waiting = '';

  /// The app is in front again: says what couldn't be said while it was away.
  static void back() {
    away = false;
    final t = _waiting;
    _waiting = '';
    if (t.isEmpty) return;
    try {
      final f = File(Store.path('notify.txt'));
      if (Platform.isIOS && !f.existsSync()) return; // shown as a notification already
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    tell(t);
  }

  /// Asks for permission to show notifications, the first time something is worth telling later.
  static void mayTell() {
    try {
      if (Platform.isIOS) File(Store.path('notify.ask')).writeAsStringSync('1');
    } catch (_) {}
  }

  // ---------- mixes made from your own songs ----------

  static List<(String, String, List<Song>)> mixes() {
    final mine = all();
    if (mine.length < 8) return const [];
    int last(Song s) => plays[s.id]?.$2 ?? 0;
    final rnd = math.Random(DateTime.now().day);
    final old = [...mine]..sort((a, b) => last(a).compareTo(last(b)));
    final top = [for (final s in mine) if ((plays[s.id]?.$1 ?? 0) > 1) s]..sort((a, b) => plays[b.id]!.$1.compareTo(plays[a.id]!.$1));
    final fresh = <Song>[
      for (final p in [...lists]..sort((a, b) => b.at.compareTo(a.at)))
        for (final id in p.songs.reversed.take(12)) if (songs[id] != null) songs[id]!,
    ];
    return [
      ("Haven't heard lately", 'Old favorites', old.take(40).toList()..shuffle(rnd)),
      if (top.length >= 8) ('Most played', 'Your top songs', top.take(50).toList()),
      if (fresh.length >= 8) ('Just added', 'Your newest songs', {for (final s in fresh) s.id: s}.values.take(40).toList()),
    ];
  }
}
