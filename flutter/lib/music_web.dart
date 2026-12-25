import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'covers.dart' show Kept;
import 'data.dart';
import 'music.dart';

// ---------- what to listen to: Apple's catalog, charts and playlists ----------
//
// Only names, covers and lengths come from here. The music itself comes from your own sources.

class Album {
  final String id, name, artist, art, artistId, year;
  final int count;
  const Album(this.id, this.name, this.artist, {this.art = '', this.artistId = '', this.year = '', this.count = 0});
  String get cover => Song('', '', '', art: art).cover();
}

class Artist {
  final String id, name, art;
  const Artist(this.id, this.name, {this.art = ''});
}

/// A playlist out there: opened by its link.
class WebList {
  final String name, by, art, link;
  const WebList(this.name, this.link, {this.by = '', this.art = ''});
  factory WebList.fromJson(Map j) => WebList('${j['n']}', '${j['l']}', by: '${j['b'] ?? ''}', art: '${j['a'] ?? ''}');
  Map toJson() => {'n': name, 'l': link, 'b': by, 'a': art};
  String get cover => Song('', '', '', art: art).cover();
}

class Found {
  final List<Song> songs;
  final List<Album> albums;
  final List<Artist> artists;
  final List<WebList> lists;
  const Found(this.songs, this.albums, this.artists, this.lists);
  bool get isEmpty => songs.isEmpty && albums.isEmpty && artists.isEmpty && lists.isEmpty;
}

class MusicWeb {
  static const _desk = {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/json;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  static Future<String> _page(String url) async {
    final r = await Net.client.get(Uri.parse(url), headers: _desk).timeout(const Duration(seconds: 20));
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  // Apple's search turns away anyone who asks too often: a little apart, and answers are kept.
  static Future<void> _turn = Future.value();
  static Future<List<Map>> _itunes(String path, Map<String, String> q, {int days = 3}) async {
    final u = Uri.https('itunes.apple.com', path, {'country': 'us', ...q});
    final k = Kept.read('$u', days: days);
    if (k != null && k.$2) return (k.$1 as List).cast<Map>();
    final c = Completer<void>();
    final before = _turn;
    _turn = c.future;
    await before;
    Timer(const Duration(milliseconds: 220), c.complete);
    try {
      final r = await Net.client.get(u, headers: Net.ua).timeout(const Duration(seconds: 12));
      if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
      final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
      final l = [for (final x in ((j is Map ? j['results'] : null) ?? const []) as List) if (x is Map) x];
      if (l.isNotEmpty) unawaited(Kept.write('$u', l));
      return l;
    } catch (_) {
      if (k != null) return (k.$1 as List).cast<Map>(); // an old answer beats none
      rethrow;
    }
  }

  static Song? _song(Map x) {
    if ('${x['kind'] ?? 'song'}' != 'song' || x['trackId'] == null || x['trackName'] == null) return null;
    return Song('a${x['trackId']}', '${x['trackName']}', '${x['artistName'] ?? ''}', //
        album: '${x['collectionName'] ?? ''}'.replaceAll(RegExp(r' - (Single|EP)$'), ''), art: '${x['artworkUrl100'] ?? ''}', ms: (x['trackTimeMillis'] as num?)?.toInt() ?? 0, albumId: '${x['collectionId'] ?? ''}', artistId: '${x['artistId'] ?? ''}');
  }

  static Album? _album(Map x) => x['collectionId'] == null || x['collectionName'] == null
      ? null
      : Album('${x['collectionId']}', '${x['collectionName']}', '${x['artistName'] ?? ''}', art: '${x['artworkUrl100'] ?? ''}', artistId: '${x['artistId'] ?? ''}', year: '${x['releaseDate'] ?? ''}'.split('-').first, count: (x['trackCount'] as num?)?.toInt() ?? 0);

  /// One entry for each recording: Apple lists the same song on many albums.
  static List<Song> once(Iterable<Song> l) {
    final by = <String, List<Song>>{};
    final out = <Song>[];
    for (final s in l) {
      final had = by[s.key] ??= [];
      if (had.any((x) => x.same(s))) continue;
      had.add(s);
      out.add(s);
    }
    return out;
  }

  static Future<List<Song>> songs(String q, {int limit = 40}) async {
    try {
      return once((await _itunes('/search', {'media': 'music', 'entity': 'song', 'term': q, 'limit': '$limit'})).map(_song).whereType<Song>()).toList();
    } catch (_) {
      // Apple's quick search wants a break after some 40 questions a minute. Its web page has the same songs.
      return once(readHits(await _page(_searchPage(q))));
    }
  }

  static String _searchPage(String q) => 'https://music.apple.com/us/search?term=${Uri.encodeQueryComponent(q)}';

  /// The songs on Apple's search page: name, artist and cover, no lengths.
  static List<Song> readHits(String html) {
    final out = <String, Song>{};
    _walk(_data(html), (o) {
      final d = o['contentDescriptor'];
      if (d is! Map || d['kind'] != 'song' || o['title'] is! String) return;
      final i = d['identifiers'], id = '${(i is Map ? i['storeAdamID'] : null) ?? ''}';
      final by = _text(o['subtitle']).isNotEmpty ? _text(o['subtitle']) : (_text(o['subtitleLinks']).isNotEmpty ? _text(o['subtitleLinks']) : _text(o['artistName']));
      final a = by.replaceAll(RegExp(r'^Song\s*\u00b7\s*'), '').trim();
      if (int.tryParse(id) == null || a.isEmpty) return;
      out.putIfAbsent(id, () => Song('a$id', '${o['title']}', a, art: _picture(o)));
    });
    return out.values.toList();
  }

  static final _tried = <String>{};
  static bool _filling = false;
  static void forgetTried(String id) => _tried.remove(id);

  /// Playlists from Spotify and YouTube come without covers: finds Apple's details for the songs that still miss them.
  static Future<void> fillCovers() async {
    if (_filling) return;
    _filling = true;
    try {
      for (final p in [...Mu.lists]) {
        for (final s in Mu.of(p)) {
          if (s.art.isNotEmpty || s.id.startsWith('a') || !_tried.add(s.id)) continue;
          final x = await polish(s);
          if (x == null || !Mu.songs.containsKey(s.id)) continue;
          Mu.songs[s.id] = Song(s.id, x.title, x.artist, album: x.album, art: x.art, ms: x.ms > 0 ? x.ms : s.ms, albumId: x.albumId, artistId: x.artistId);
          Mu.save(['songs']);
          Mu.poke();
        }
      }
    } finally {
      _filling = false;
    }
  }

  static Future<List<Album>> albums(String q) async {
    final seen = <String>{};
    return [
      for (final a in (await _itunes('/search', {'media': 'music', 'entity': 'album', 'term': q, 'limit': '20'})).map(_album).whereType<Album>())
        if (seen.add('${mWords(a.artist).join(' ')}|${mWords(plainName(a.name)).join(' ')}')) a,
    ];
  }

  static Future<List<Artist>> artists(String q, List<Song> hits) async {
    final l = await _itunes('/search', {'media': 'music', 'entity': 'musicArtist', 'term': q, 'limit': '6'});
    final want = mWords(q);
    return [
      for (final x in l)
        if (x['artistId'] != null && mWords('${x['artistName']}').any((w) => want.any((y) => w.startsWith(y))))
          Artist('${x['artistId']}', '${x['artistName']}', art: hits.where((s) => s.artistId == '${x['artistId']}').firstOrNull?.art ?? ''),
    ];
  }

  static Future<List<Song>> albumSongs(String id) async => [for (final x in await _itunes('/lookup', {'id': id, 'entity': 'song', 'limit': '200'}, days: 30)) if (x['wrapperType'] == 'track') _song(x)].whereType<Song>().toList();

  static Future<List<Song>> artistSongs(String id) async => once((await _itunes('/lookup', {'id': id, 'entity': 'song', 'limit': '60'}, days: 7)).map(_song).whereType<Song>()).toList();

  static Future<List<Album>> artistAlbums(String id) async {
    final seen = <String>{};
    final l = [for (final x in await _itunes('/lookup', {'id': id, 'entity': 'album', 'limit': '100'}, days: 7)) if (x['wrapperType'] == 'collection') _album(x)].whereType<Album>().toList()..sort((a, b) => b.year.compareTo(a.year));
    return [for (final a in l) if (seen.add(mWords(plainName(a.name)).join(' '))) a];
  }

  /// Full details (album, cover, length) for songs that came with just a number.
  static Future<List<Song>> _fillIn(List<Song> l) async {
    final by = <String, Song>{};
    final ids = [for (final s in l) if (s.id.startsWith('a') && int.tryParse(s.id.substring(1)) != null) s.id.substring(1)];
    for (var i = 0; i < ids.length; i += 120) {
      try {
        for (final x in await _itunes('/lookup', {'id': ids.skip(i).take(120).join(',')}, days: 30)) {
          final s = _song(x);
          if (s != null) by[s.id] = s;
        }
      } catch (_) {}
    }
    return [for (final s in l) by[s.id] ?? s];
  }

  // ---------- Apple's playlists, read from their public pages ----------

  static Object? _data(String html) {
    final m = RegExp(r'<script[^>]*id="serialized-server-data"[^>]*>([\s\S]*?)</script>').firstMatch(html);
    return m == null ? null : jsonDecode(m.group(1)!);
  }

  static void _walk(Object? o, void Function(Map) f) {
    if (o is Map) {
      f(o);
      for (final v in o.values) {
        _walk(v, f);
      }
    } else if (o is List) {
      for (final v in o) {
        _walk(v, f);
      }
    }
  }

  static String _picture(Map o) {
    var art = '';
    void dig(Object? v, int deep) {
      if (art.isNotEmpty || deep > 4) return;
      if (v is String && v.contains('mzstatic.com')) {
        art = v.replaceAll('{w}', '300').replaceAll('{h}', '300').replaceAll('{c}', 'bb').replaceAll('{f}', 'jpg');
      } else if (v is Map) {
        for (final e in v.entries) {
          if (deep > 0 || '${e.key}'.toLowerCase().contains('artwork')) dig(e.value, deep + 1);
        }
      } else if (v is List && v.isNotEmpty) {
        dig(v.first, deep + 1);
      }
    }

    dig(o, 0);
    return art;
  }

  static String _text(Object? v) => v is String ? v : (v is List && v.isNotEmpty && v.first is Map ? '${(v.first as Map)['title'] ?? ''}' : '');

  static List<WebList> readLists(String html) {
    final out = <String, WebList>{};
    _walk(_data(html), (o) {
      final d = o['contentDescriptor'];
      final u = '${(d is Map ? d['url'] : null) ?? o['url'] ?? ''}';
      if (!u.contains('/playlist/') || out.containsKey(u)) return;
      final t = _text(o['title']).isNotEmpty ? _text(o['title']) : _text(o['titleLinks']);
      if (t.isEmpty) return;
      final by = (_text(o['subtitle']).isNotEmpty ? _text(o['subtitle']) : _text(o['subtitleLinks'])).replaceAll(RegExp(r'^Playlist(\s*[·•]\s*)?'), '').trim();
      out[u] = WebList(Meta.decode(t), u, by: Meta.decode(by), art: _picture(o));
    });
    return out.values.toList();
  }

  static List<Song> readSongs(String html) {
    final out = <Song>[];
    final seen = <String>{};
    _walk(_data(html), (o) {
      if (o['title'] is! String || o['artistName'] is! String || o['duration'] is! num) return;
      var id = '';
      final d = o['contentDescriptor'];
      if (d is Map) {
        final i = d['identifiers'];
        id = '${(i is Map ? i['storeAdamID'] ?? i['storeAdamId'] : null) ?? ''}';
        if (id.isEmpty) id = RegExp(r'/song/(?:[^/]+/)?(\d+)|[?&]i=(\d+)').firstMatch('${d['url'] ?? ''}')?.group(1) ?? '';
      }
      final n = (o['duration'] as num).toInt();
      final s = Song.of('${o['title']}', '${o['artistName']}', id: int.tryParse(id) == null ? '' : 'a$id', album: _text(o['tertiaryLinks']), art: _picture(o), ms: n < 10000 ? n * 1000 : n);
      if (seen.add('${s.id}${s.title}')) out.add(s);
    });
    return out;
  }

  static List<WebList> _keptLists(String k) => [for (final x in (Kept.read(k, days: 3650)?.$1 as List? ?? const [])) if (x is Map) WebList.fromJson(x)];

  static Future<List<WebList>> _lists(String key, int days, Future<List<WebList>> Function() get) async {
    final k = Kept.read(key, days: days);
    if (k != null && k.$2) return _keptLists(key);
    try {
      final l = await get();
      if (l.isNotEmpty) {
        unawaited(Kept.write(key, [for (final x in l) x.toJson()]));
        return l;
      }
    } catch (e) {
      if (k == null) rethrow;
    }
    return _keptLists(key);
  }

  static Future<List<WebList>> searchLists(String q) => _lists('am-search $q', 3, () async => readLists(await _page(_searchPage(q))));

  /// What's popular on Apple Music right now.
  static Future<List<WebList>> popularLists() => _lists('am-popular', 1, () async {
        final j = jsonDecode(await _page('https://rss.marketingtools.apple.com/api/v2/us/music/most-played/50/playlists.json')) as Map;
        return [
          for (final x in (j['feed'] as Map)['results'] as List)
            if (x is Map) WebList('${x['name']}', '${x['url']}', by: '${x['curatorName'] ?? x['artistName'] ?? 'Apple Music'}', art: '${x['artworkUrl100'] ?? ''}'),
        ];
      });

  static Future<List<Song>> topSongs() async {
    const key = 'am-top';
    final k = Kept.read(key, days: 1);
    List<Song> old() => [for (final x in (k?.$1 as List? ?? const [])) if (x is Map) Song.fromJson(x)];
    if (k != null && k.$2) return old();
    try {
      final j = jsonDecode(await _page('https://rss.marketingtools.apple.com/api/v2/us/music/most-played/50/songs.json')) as Map;
      final l = await _fillIn([
        for (final x in (j['feed'] as Map)['results'] as List)
          if (x is Map) Song.of('${x['name']}', '${x['artistName']}', id: 'a${x['id']}', art: '${x['artworkUrl100'] ?? ''}', artistId: '${x['artistId'] ?? ''}'),
      ]);
      unawaited(Kept.write(key, [for (final s in l) s.toJson()]));
      return l;
    } catch (_) {
      if (k == null) rethrow;
      return old();
    }
  }

  // ---------- playlists by link: Apple Music, Spotify, YouTube ----------

  static bool isLink(String s) => RegExp(r'^\s*https?://', caseSensitive: false).hasMatch(s) || s.trim().startsWith('spotify:');

  /// Reads a playlist or album behind a link: its name and its songs. [note] says what got left out.
  static Future<(String name, String by, String art, List<Song> songs, String note)> open(String link) async {
    var u = link.trim();
    final sp = RegExp(r'^spotify:(playlist|album):(\w+)').firstMatch(u);
    if (sp != null) u = 'https://open.spotify.com/${sp.group(1)}/${sp.group(2)}';
    var uri = Uri.tryParse(u);
    if (uri == null || !uri.hasScheme) throw Exception("That isn't a link");
    // Share buttons give short links that lead to the real one.
    if (RegExp(r'^(spotify\.link|spotify\.app\.link|youtu\.be|apple\.co)$').hasMatch(uri.host)) {
      final r = await Net.client.send(http.Request('GET', uri)..headers.addAll(_desk)..followRedirects = false).timeout(const Duration(seconds: 12));
      final to = r.headers['location'];
      unawaited(r.stream.drain<void>().catchError((_) {}));
      if (to != null) uri = uri.resolve(to);
    }
    if (uri.host.contains('apple.com')) return _apple(uri);
    if (uri.host.contains('spotify.com')) return _spotify(uri);
    if (uri.host.contains('youtube.com') || uri.host.contains('youtu.be')) return _youtube(uri);
    throw Exception('Use a playlist link from Apple Music, Spotify or YouTube');
  }

  static Future<(String, String, String, List<Song>, String)> _apple(Uri u) async {
    final album = RegExp(r'/album/(?:[^/]+/)?(\d+)').firstMatch(u.path)?.group(1);
    if (album != null) {
      final l = await albumSongs(album);
      if (l.isEmpty) throw Exception("Apple didn't give any songs for that album");
      return (l.first.album, l.first.artist, l.first.art, l, '');
    }
    if (!u.path.contains('/playlist/')) throw Exception("That Apple Music link isn't a playlist");
    final key = 'am-list ${u.path}';
    final k = Kept.read(key, days: 1);
    if (k != null && k.$2) {
      final j = k.$1 as Map;
      return ('${j['n']}', '${j['b']}', '${j['a']}', [for (final x in j['s'] as List) Song.fromJson(x as Map)], '');
    }
    try {
      final html = await _page('https://music.apple.com${u.path}');
      final songs = await _fillIn(readSongs(html));
      if (songs.isEmpty) throw Exception("Apple didn't show any songs for that playlist. It may be private.");
      String meta(String p) => Meta.decode(RegExp('<meta[^>]*property="$p"[^>]*content="([^"]*)"').firstMatch(html)?.group(1) ?? RegExp('<meta[^>]*content="([^"]*)"[^>]*property="$p"').firstMatch(html)?.group(1) ?? '');
      var name = meta('og:title').replaceAll('\u200e', '').replaceAll(RegExp(r'\s+(on|by [^|]+ on|- Playlist -)\s+Apple\s?Music.*$', caseSensitive: false), '').trim();
      if (name.isEmpty) name = u.pathSegments.length > 2 ? u.pathSegments[u.pathSegments.length - 2].replaceAll('-', ' ') : 'Playlist';
      final by = RegExp(r'\bby (.+?) on Apple\s?Music').firstMatch(meta('og:title'))?.group(1) ?? '';
      final art = meta('og:image');
      unawaited(Kept.write(key, {'n': name, 'b': by, 'a': art, 's': [for (final s in songs) s.toJson()]}));
      return (name, by, art, songs, '');
    } catch (_) {
      if (k == null) rethrow;
      final j = k.$1 as Map;
      return ('${j['n']}', '${j['b']}', '${j['a']}', [for (final x in j['s'] as List) Song.fromJson(x as Map)], '');
    }
  }

  static Future<(String, String, String, List<Song>, String)> _spotify(Uri u) async {
    final m = RegExp(r'/(playlist|album)/(\w+)').firstMatch(u.path);
    if (m == null) throw Exception("That Spotify link isn't a playlist");
    final (name, songs) = readSpotify(await _page('https://open.spotify.com/embed/${m.group(1)}/${m.group(2)}'));
    if (songs.isEmpty) throw Exception("Spotify didn't show any songs for that playlist. It may be private.");
    return (name.isEmpty ? 'Spotify playlist' : name, '', '', songs, songs.length >= 100 ? 'Spotify only shows the first 100 songs. To get them all, export the playlist to a file and use Import from a file.' : '');
  }

  static (String, List<Song>) readSpotify(String html) {
    final d = RegExp(r'<script id="__NEXT_DATA__"[^>]*>([\s\S]*?)</script>').firstMatch(html);
    var name = '';
    final songs = <Song>[];
    if (d != null) {
      _walk(jsonDecode(d.group(1)!), (o) {
        final l = o['trackList'];
        if (l is! List || songs.isNotEmpty) return;
        name = '${o['name'] ?? o['title'] ?? ''}';
        for (final t in l) {
          if (t is! Map || t['title'] == null) continue;
          songs.add(Song.of('${t['title']}'.replaceAll(RegExp(r'\s+-\s+(\d{4} )?Remaster(ed)?( \d{4})?( Version)?$', caseSensitive: false), ''), '${t['subtitle'] ?? ''}'.replaceAll('\u00a0', ' '), ms: (t['duration'] as num?)?.toInt() ?? 0));
        }
      });
    }
    return (name, songs);
  }

  static Future<(String, String, String, List<Song>, String)> _youtube(Uri u) async {
    final list = u.queryParameters['list'];
    if (list == null || list.isEmpty) throw Exception("That YouTube link isn't a playlist");
    final html = await _page('https://www.youtube.com/playlist?list=${Uri.encodeQueryComponent(list)}&hl=en');
    final (name, songs) = readYouTube(html);
    // The page has the first 100. The rest comes the way the page itself gets it when you scroll down.
    var more = moreToken(html), short = false;
    final version = RegExp(r'"INNERTUBE_CLIENT_VERSION":"([^"]+)"').firstMatch(html)?.group(1) ?? '2.20250101.00.00';
    for (var i = 0; i < 50 && more.isNotEmpty; i++) {
      try {
        final r = await Net.client
            .post(Uri.parse('https://www.youtube.com/youtubei/v1/browse?prettyPrint=false'),
                headers: {..._desk, 'Content-Type': 'application/json'},
                body: jsonEncode({
                  'context': {'client': {'clientName': 'WEB', 'clientVersion': version, 'hl': 'en', 'gl': 'US'}},
                  'continuation': more,
                }))
            .timeout(const Duration(seconds: 15));
        if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
        final body = utf8.decode(r.bodyBytes, allowMalformed: true), before = songs.length;
        _videos(jsonDecode(body), songs);
        final next = moreToken(body);
        if (songs.length == before || next == more) break;
        more = next;
      } catch (_) {
        short = true;
        break;
      }
    }
    if (songs.isEmpty) throw Exception("YouTube didn't show any songs for that playlist. It may be private.");
    return (name.isEmpty ? 'YouTube playlist' : name, '', '', songs, short ? 'YouTube only gave the first ${songs.length} songs of this playlist.' : '');
  }

  /// A playlist exported to a file: a table with a header row (what Spotify exporters make), an .m3u, or plain lines with
  /// "Artist - Song".
  static List<Song> readListFile(String text) {
    final t = text.replaceFirst('\ufeff', ''), out = <Song>[];
    if (t.contains('#EXTINF')) {
      for (final m in RegExp(r'#EXTINF:\s*(-?\d+)[^,\n]*,([^\r\n]+)').allMatches(t)) {
        final d = m.group(2)!.split(RegExp(r'\s+[-\u2013]\s+')), secs = int.parse(m.group(1)!);
        out.add(Song.of(d.length > 1 ? d.skip(1).join(' - ') : d.first, d.length > 1 ? d.first : '', ms: secs > 0 ? secs * 1000 : 0));
      }
      return out;
    }
    final head = t.split('\n').first, cut = ['\t', ';', ','].firstWhere((c) => head.contains(c), orElse: () => '');
    if (cut.isNotEmpty) {
      final rows = _table(t, cut), names = [for (final x in rows.first) x.trim().toLowerCase()];
      int at(List<RegExp> l) {
        for (final r in l) {
          final i = names.indexWhere(r.hasMatch);
          if (i >= 0) return i;
        }
        return -1;
      }

      final ti = at([RegExp(r'^(track|song) ?(name|title)$'), RegExp(r'^(title|name|track|song)$')]), ar = at([RegExp(r'^(track )?artist'), RegExp(r'^(?!album).*artist')]);
      final al = at([RegExp(r'^album( name| title)?$')]), du = at([RegExp(r'duration|^length$|^time$')]);
      if (ti >= 0 && ar >= 0) {
        for (final r in rows.skip(1)) {
          String cell(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
          if (cell(ti).isEmpty) continue;
          final d = cell(du), n = double.tryParse(d);
          final ms = d.contains(':') ? d.split(':').fold(0, (int a, x) => a * 60 + (int.tryParse(x) ?? 0)) * 1000 : (n == null ? 0 : (names[du].contains('ms') || n > 10000 ? n : n * 1000).round());
          out.add(Song.of(cell(ti), cell(ar).replaceAll(RegExp(r'\s*;\s*|\\?,\s*'), ', '), album: cell(al), ms: ms));
        }
        return out;
      }
    }
    for (final x in t.split('\n')) {
      final d = RegExp(r'^\s*(?:\d+[.)]\s+)?(.+?)\s+[-\u2013\u2014]\s+(.+?)\s*$').firstMatch(x);
      if (d != null) out.add(Song.of(d.group(2)!, d.group(1)!));
    }
    return out;
  }

  static List<List<String>> _table(String t, String cut) {
    final rows = <List<String>>[], cell = StringBuffer();
    var row = <String>[], quoted = false;
    for (var i = 0; i < t.length; i++) {
      final c = t[i];
      if (quoted) {
        if (c != '"') {
          cell.write(c);
        } else if (i + 1 < t.length && t[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else if (c == '"' && cell.isEmpty) {
        quoted = true;
      } else if (c == cut || c == '\n') {
        row.add(cell.toString());
        cell.clear();
        if (c == '\n') {
          rows.add(row);
          row = [];
        }
      } else if (c != '\r') {
        cell.write(c);
      }
    }
    row.add(cell.toString());
    if (row.any((x) => x.isNotEmpty)) rows.add(row);
    return rows;
  }

  static String moreToken(String s) => RegExp(r'"continuationCommand":\s*\{\s*"token":\s*"([^"]+)"').firstMatch(s)?.group(1) ?? '';

  static (String, List<Song>) readYouTube(String html) {
    final d = RegExp(r'var ytInitialData = (\{[\s\S]*?\});\s*</script>').firstMatch(html);
    final songs = <Song>[];
    var name = Meta.decode(RegExp(r'<title>([\s\S]*?)</title>').firstMatch(html)?.group(1) ?? '').replaceAll(RegExp(r'\s*-\s*YouTube( Music)?\s*$'), '').trim();
    if (d != null) _videos(jsonDecode(d.group(1)!), songs);
    return (name, songs);
  }

  /// The videos in what YouTube answered, added to [songs].
  static void _videos(Object? data, List<Song> songs) {
    String run(Object? v) => v is Map ? (v['simpleText'] != null ? '${v['simpleText']}' : [for (final r in (v['runs'] as List? ?? const [])) '${(r as Map)['text']}'].join()) : '';
    void put(String title, String by, int secs) {
      final (t, a) = cleanVideo(title, by);
      if (t.isNotEmpty) songs.add(Song.of(t, a, ms: secs * 1000));
    }

    _walk(data, (o) {
      final v = o['playlistVideoRenderer'];
      if (v is Map) put(run(v['title']), run(v['shortBylineText']), int.tryParse('${v['lengthSeconds'] ?? ''}') ?? 0);
      final w = o['lockupViewModel'];
      if (w is Map) {
        final m = (w['metadata'] as Map?)?['lockupMetadataViewModel'];
        if (m is! Map) return;
        var by = '';
        _walk(m['metadata'], (x) {
          if (by.isEmpty && x['metadataParts'] is List) by = '${((((x['metadataParts'] as List).firstOrNull as Map?)?['text'] as Map?)?['content']) ?? ''}';
        });
        var secs = 0;
        _walk(w['contentImage'], (x) {
          if (secs == 0 && x['text'] is String && RegExp(r'^\d+(:\d\d)+$').hasMatch(x['text'] as String)) secs = (x['text'] as String).split(':').fold(0, (n, p) => n * 60 + int.parse(p));
        });
        put('${(m['title'] as Map?)?['content'] ?? ''}', by, secs);
      }
    });
  }

  /// "Mariah Carey - All I Want for Christmas Is You (Official Video)" by "MariahCareyVEVO" -> the song and who it's by.
  static (String, String) cleanVideo(String title, String by) {
    if (RegExp(r'^\[?(deleted|private) video\]?$', caseSensitive: false).hasMatch(title.trim())) return ('', '');
    var t = Meta.decode(title)
        .replaceAll(RegExp(r'[(\[][^)\]]*\b(official|video|audio|lyrics?|visuali[sz]er|hd|hq|4k|mv|m/v|explicit|remaster(ed)?|color coded)\b[^)\]]*[)\]]', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\b(official (music |lyric )?(video|audio)|lyric video|with lyrics)\b', caseSensitive: false), ' ')
        .split(RegExp(r'\s\|\s|\s//\s'))
        .first
        .replaceAll(RegExp('["\u201c\u201d]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    var a = Meta.decode(by).replaceAll(RegExp(r'\s*-\s*Topic$|VEVO$|\s+Official$', caseSensitive: false), '').trim();
    // A label's channel has "Paramore: Misery Business".
    final label = RegExp(r'\b(records|ramen|recordings|epitaph|music group|entertainment)\b', caseSensitive: false).hasMatch(a);
    final dash = RegExp(r'^(.+?)\s+[-\u2013\u2014]\s+(.+)$').firstMatch(t) ?? (label ? RegExp(r'^([^:]+):\s+(.+)$').firstMatch(t) : null);
    if (dash != null) {
      a = dash.group(1)!.trim();
      t = dash.group(2)!.trim();
    }
    return (t.replaceAll(RegExp(r'^[-\s]+|[-\s]+$'), ''), a);
  }

  /// Gives songs from Spotify or YouTube their Apple details: a cover, the album, the right spelling and the length.
  /// Returns null where Apple has nothing that fits.
  static Future<Song?> polish(Song s) async {
    try {
      final l = await songs('${leadArtist(s.artist)} ${plainName(s.title)}', limit: 12);
      Song? near;
      for (final x in l) {
        final sameName = mWords(plainName(x.title)).join(' ') == mWords(plainName(s.title)).join(' ');
        final a = mWords(x.artist), b = mWords(leadArtist(s.artist));
        if (!sameName || !(b.isEmpty || b.any(a.contains))) continue;
        if (x.key == s.key && (s.ms == 0 || x.ms == 0 || (x.ms - s.ms).abs() < 8000)) return x;
        near ??= x;
      }
      return near;
    } catch (_) {
      return null;
    }
  }

  static Future<Found> search(String q, void Function(Found) show) async {
    var so = <Song>[], al = <Album>[], ar = <Artist>[], li = <WebList>[];
    Object? bad;
    void out() => show(Found(so, al, ar, li));
    Future<void> go(Future<void> f) => f.then((_) => out(), onError: (Object e) => bad ??= e);
    await Future.wait([
      go(songs(q).then((l) => so = l)),
      go(searchLists(q).then((l) => li = l)),
      go(albums(q).then((l) => al = l)),
    ]);
    await go(artists(q, so).then((l) => ar = l));
    final f = Found(so, al, ar, li);
    if (f.isEmpty && bad != null) throw bad!;
    return f;
  }
}
