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

const _versions = {
  'live', 'acoustic', 'remix', 'instrumental', 'karaoke', 'demo', 'cover', 'commentary', 'acapella', 'sped', 'slowed', 'nightcore', 'rehearsal', 'unplugged', 'mashup', //
  'tribute', 'reverb', '8d', 'bootleg', 'medley', 'remake', 'stripped', 'orchestral', 'lullaby', 'ringtone',
};

const _noise = {
  'track', 'cd', 'disc', 'explicit', 'album', 'version', 'remaster', 'remastered', 'original', 'mix', 'web', 'mp3', 'flac', 'm4a', 'official', 'audio', 'kbps', '320', 'by', 'single', 'bonus', //
  'deluxe', 'edition', 'hq', 'prod', 'radio', 'edit', 'main', 'dirty', 'clean', 'lp', 'ep', 'rip', 'vbr', 'v0', 'feat', 'ft', 'featuring', 'with',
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
    final v = mWords(title).where(_versions.contains).toSet().toList()..sort();
    final t = mWords(plainName(title)).where((w) => !_versions.contains(w) && w != 'version');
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

/// How well a file inside a download fits a song: 0 is not it, 1 is exactly it.
double fileFit(Song s, String path) {
  final parts = path.replaceAll('\\', '/').split('/');
  final file = parts.last.replaceAll(RegExp(r'\.[^.]{2,4}$'), '');
  final folder = mWords(parts.take(parts.length - 1).join(' ')), name = mWords(file.replaceAll('_', ' '));
  final full = mWords(s.title).toSet(), t = mWords(plainName(s.title)).where((w) => !_versions.contains(w) && w != 'version').toList();
  final want = t.isEmpty ? mWords(s.title) : t;
  var at = _inOrder(name, want);
  var len = want.length;
  if (at < 0) {
    // "Fuckyougoodbye", "MakeDamnSure" against "Make Damn Sure".
    final joined = want.join();
    for (var i = 0; i < name.length && at < 0; i++) {
      var w = '';
      for (var k = i; k < name.length && w.length < joined.length; k++) {
        w += name[k];
        if (w == joined && joined.length > 4) {
          at = i;
          len = k - i + 1;
        }
      }
    }
    if (at < 0) return 0;
  }
  final mine = {...mWords(s.artist), ...mWords(s.album), ...full};
  final left = [
    for (var i = 0; i < name.length; i++)
      if ((i < at || i >= at + len) && !RegExp(r'^\d+$').hasMatch(name[i])) name[i],
  ];
  final feat = left.indexWhere((w) => w == 'feat' || w == 'ft' || w == 'featuring');
  final rest = (feat < 0 ? left : left.take(feat)).where((w) => !mine.contains(w) && !_noise.contains(w)).toList();
  // Someone else's version, or another take of it.
  if (left.any((w) => _versions.contains(w) && !full.contains(w))) return 0;
  final asked = full.where(_versions.contains).toList();
  final around = {...name, ...folder};
  if (asked.isNotEmpty && !asked.every(around.contains)) return 0;
  if (want.join().length <= 4 && rest.length > 1) return 0;
  if (rest.length > 4) return 0;
  var v = 1 - 0.13 * rest.length;
  if (folder.any((w) => (w == 'live' || w == 'karaoke' || w == 'tribute' || w == 'instrumentals') && !full.contains(w) && !mine.contains(w))) v *= 0.55;
  final album = mWords(plainName(s.album));
  if (album.isNotEmpty && _inOrder(folder, album) >= 0) v += 0.06;
  return v.clamp(0.0, 1.06).toDouble();
}

final _plays = RegExp(r'\.(mp3|m4a|flac|aac|wav)$', caseSensitive: false);
bool isMusicFile(String n) => _plays.hasMatch(n) && !RegExp(r'(^|/)(sample|\._)', caseSensitive: false).hasMatch(n);

/// The best file for a song among these (id, path, size). Small files win a tie unless you asked for the best quality.
(int, String, int)? bestFile(Song s, List<(int, String, int)> files, {bool artistToo = false}) {
  (int, String, int)? best;
  var top = 0.0;
  for (final f in files) {
    if (!isMusicFile(f.$2)) continue;
    var v = fileFit(s, f.$2);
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
    if (_poked) return;
    _poked = true;
    Timer(const Duration(milliseconds: 80), () {
      _poked = false;
      changed.value++;
    });
  }

  static final songs = <String, Song>{};
  static List<Playlist> lists = [];
  static final copies = <String, Copy>{}; // song id -> its file in TorBox
  static final files = <String, String>{}; // song id -> its file on the phone (path inside the app folder)
  static final singles = <String>{}; // songs kept on the phone on their own
  static final looks = <String, (String, int)>{}; // song id -> (c: cached, u: has to be fetched, x: not found), when
  static final plays = <String, (int, int)>{}; // song id -> times played, last time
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
    looks
      ..clear()
      ..addAll(_read('mu_looks', (j) => {for (final e in (j as Map).entries) '${e.key}': ('${(e.value as List)[0]}', ((e.value as List)[1] as num).toInt())}, {}));
    // 0.9.0 called songs "not found" when the PC was only busy: those are looked up again.
    if ((Store.p.getInt('mu_looks_v') ?? 0) < 1) {
      looks.removeWhere((_, v) => v.$1 == 'x');
      Store.p.setInt('mu_looks_v', 1);
      _write('looks', () => _saveNow('looks'));
    }
    plays
      ..clear()
      ..addAll(_read('mu_plays', (j) => {for (final e in (j as Map).entries) '${e.key}': (((e.value as List)[0] as num).toInt(), ((e.value as List)[1] as num).toInt())}, {}));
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
        final used = {for (final p in lists) ...p.songs, ...singles, ...liked, ...plays.keys, ...queueIds()};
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
      case 'looks':
        final l = looks.entries.toList()..sort((a, b) => b.value.$2.compareTo(a.value.$2));
        Store.p.setString('mu_looks', jsonEncode({for (final e in l.take(3000)) e.key: [e.value.$1, e.value.$2]}));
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

  /// Adds songs, leaving out the ones it already has. Returns how many were new.
  static int add(Playlist p, List<Song> l) {
    var n = 0;
    for (final x in l) {
      final s = learn(x);
      if (has(p, s)) continue;
      p.songs.add(s.id);
      n++;
    }
    p.at = now;
    lastList = p.id;
    save(['songs', 'lists']);
    onKeep();
    return n;
  }

  static void drop(Playlist p, List<String> ids) {
    p.songs.removeWhere(ids.contains);
    save(['lists', 'songs']);
    onKeep();
  }

  static void delete(Playlist p) {
    lists.removeWhere((x) => x.id == p.id);
    save(['lists', 'songs']);
    onKeep();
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

  static Set<String> wanted() => {for (final p in lists) if (p.keep) ...p.songs, ...singles};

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
    final f = files[s.id];
    return f == null ? null : Store.path(f);
  }

  static (Stage, double) step(Song s) {
    if (files.containsKey(s.id)) return (Stage.saved, 1);
    final l = live[s.id];
    if (l != null) return l;
    if (copies.containsKey(s.id)) return (Stage.ready, 1);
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

  static void look(String id, String what) {
    looks[id] = (what, now);
    save(['looks']);
  }

  static void played(Song s) {
    learn(s);
    final p = plays[s.id];
    plays[s.id] = ((p?.$1 ?? 0) + 1, now);
    save(['plays', 'songs']);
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
