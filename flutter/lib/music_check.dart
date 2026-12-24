import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'data.dart';
import 'music.dart';

// ---------- is this file really the song? ----------
//
// The names of files are checked before anything is used. Once there's a file or a stream, what it says about itself is
// read too: its title, artist and length. A wrong one is thrown out and another copy takes its place.

class SongFacts {
  final String title, artist, album;
  final int ms;
  const SongFacts({this.title = '', this.artist = '', this.album = '', this.ms = 0});
  @override
  String toString() => [if (artist.isNotEmpty) artist, if (title.isNotEmpty) title, if (ms > 0) '${ms ~/ 60000}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}'].join(' - ');
}

/// fine: nothing speaks against it. close: the song, but another cut of it. wrong: something else.
enum Verdict { fine, close, wrong }

class SongCheck {
  static const _nobody = {'various', 'artists', 'unknown', 'artist', 'va', 'track'};

  static Verdict judge(Song s, SongFacts f, String path) =>
      _judge(Song(s.id, unbang(s.title), unbang(s.artist), album: unbang(s.album), ms: s.ms), SongFacts(title: unbang(f.title), artist: unbang(f.artist), album: unbang(f.album), ms: f.ms), unbang(path));

  static Verdict _judge(Song s, SongFacts f, String path) {
    final full = mWords(s.title).toSet(), title = mWords(f.title), by = mWords(f.artist);
    final known = {...full, ...mWords(s.artist), ...mWords(s.album)};
    // Karaoke and tribute bands put it in their tags, when the file's name kept quiet about it.
    if ([...by, ...mWords(f.album)].any((w) => (w == 'karaoke' || w == 'tribute' || w == 'lullaby') && !known.contains(w))) return Verdict.wrong;
    if (title.any((w) => songVersions.contains(w) && !known.contains(w))) return Verdict.wrong;
    final off = s.ms > 0 && f.ms > 0 ? (f.ms - s.ms).abs() : -1;
    if (off > math.max(60000, s.ms * 0.35)) return Verdict.wrong;
    // Somebody else's song with the same name. Names are compared without spaces: "blink-182" is "Blink 182".
    final who = mWords(leadArtist(s.artist)), named = by.where((w) => !_nobody.contains(w)).toList();
    // The same title to the second is the same song, whatever way the band's name is written there.
    final twin = off >= 0 && off <= 3000 && titleWays(s.title).any((w) => titleWays(f.title).any((x) => x.join() == w.join()));
    if (!twin && who.isNotEmpty && named.isNotEmpty && who.join().length > 1) {
      final a = who.join(), b = named.join(), all = '$b|${title.join()}|${mWords(path).join()}';
      if (!all.contains(a) && !a.contains(b) && !mWords(s.artist).any((w) => w.length > 2 && named.contains(w))) return Verdict.wrong;
    }
    // The name on the inside is another song's altogether, and the length doesn't say otherwise.
    if (title.isNotEmpty && (off < 0 || off > 6000)) {
      final want = titleWays(s.title).expand((w) => w).where((w) => w.length > 2).toSet(), have = title.join();
      final real = title.any((w) => w.length > 2 && !_nobody.contains(w) && !RegExp(r'^\d+$|www|\.com$|^com$|http').hasMatch(w));
      if (want.isNotEmpty && real && off > 6000 && !want.any(have.contains)) return Verdict.wrong;
    }
    return off > math.max(20000, s.ms * 0.1) ? Verdict.close : Verdict.fine;
  }

  static Future<SongFacts?> file(File f) async {
    try {
      final size = await f.length(), r = await f.open();
      try {
        return await read((at, n) async {
          await r.setPosition(at);
          return r.read(n);
        }, size);
      } finally {
        await r.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<SongFacts?> web(Uri u, int size) async {
    try {
      return await read((at, n) async {
        final r = await Net.client.send(http.Request('GET', u)..headers.addAll({...Net.ua, 'Range': 'bytes=$at-${at + n - 1}'})).timeout(const Duration(seconds: 15));
        if (r.statusCode != 206 && !(r.statusCode == 200 && at == 0)) {
          r.stream.listen((_) {}).cancel().ignore();
          throw Exception('HTTP ${r.statusCode}');
        }
        final out = <int>[];
        await for (final b in r.stream.timeout(const Duration(seconds: 15))) {
          out.addAll(b);
          if (out.length >= n) break;
        }
        return out.length > n ? out.sublist(0, n) : out;
      }, size);
    } catch (_) {
      return null;
    }
  }

  // ---- reading ----

  static Future<SongFacts?> read(Future<List<int>> Function(int at, int n) get, int size) async {
    final b = await get(0, 65536);
    if (b.length < 200) return null;
    if (b[0] == 0x66 && b[1] == 0x4c && b[2] == 0x61 && b[3] == 0x43) return _flac(b);
    if (_text(b, 4, 4) == 'ftyp') return _mp4(b);
    var tags = const SongFacts();
    var at = 0;
    if (_text(b, 0, 3) == 'ID3') {
      at = 10 + ((b[6] & 127) << 21 | (b[7] & 127) << 14 | (b[8] & 127) << 7 | (b[9] & 127));
      tags = _id3(b, math.min(at, b.length));
    }
    var head = at + 4096 <= b.length ? b.sublist(at) : (at < size ? await get(at, 8192) : const <int>[]);
    final ms = tags.ms > 0 ? tags.ms : _mp3(head, size - at);
    head = const [];
    return SongFacts(title: tags.title, artist: tags.artist, album: tags.album, ms: ms);
  }

  static int _be(List<int> b, int at, int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = v << 8 | (at + i < b.length ? b[at + i] : 0);
    }
    return v;
  }

  static String _text(List<int> b, int at, int n) => at + n > b.length ? '' : String.fromCharCodes(b.sublist(at, at + n));

  static String _words(List<int> b) {
    if (b.isEmpty) return '';
    final e = b[0], t = b.sublist(1);
    String two(List<int> x, bool little) => String.fromCharCodes([for (var i = 0; i + 1 < x.length; i += 2) little ? x[i] | x[i + 1] << 8 : x[i] << 8 | x[i + 1]]);
    final s = switch (e) {
      1 => t.length > 1 && t[0] == 0xff && t[1] == 0xfe ? two(t.sublist(2), true) : (t.length > 1 && t[0] == 0xfe && t[1] == 0xff ? two(t.sublist(2), false) : two(t, true)),
      2 => two(t, false),
      3 => utf8.decode(t, allowMalformed: true),
      _ => latin1.decode(t, allowInvalid: true),
    };
    return s.split('\u0000').firstWhere((x) => x.trim().isNotEmpty, orElse: () => '').trim();
  }

  static SongFacts _id3(List<int> b, int end) {
    final v = b[3], old = v < 3;
    var i = 10, title = '', artist = '', band = '', album = '', ms = 0;
    while (i + (old ? 6 : 10) < end) {
      final id = _text(b, i, old ? 3 : 4);
      if (!RegExp(r'^[A-Z0-9]+$').hasMatch(id)) break;
      final n = old ? _be(b, i + 3, 3) : (v >= 4 ? (b[i + 4] & 127) << 21 | (b[i + 5] & 127) << 14 | (b[i + 6] & 127) << 7 | (b[i + 7] & 127) : _be(b, i + 4, 4));
      final at = i + (old ? 6 : 10);
      if (n <= 0 || n > 16000000) break;
      if (at + n <= end && n < 4000) {
        final d = b.sublist(at, at + n);
        switch (id) {
          case 'TIT2' || 'TT2':
            title = _words(d);
          case 'TPE1' || 'TP1':
            artist = _words(d);
          case 'TPE2' || 'TP2':
            band = _words(d);
          case 'TALB' || 'TAL':
            album = _words(d);
          case 'TLEN' || 'TLE':
            ms = int.tryParse(_words(d)) ?? 0;
        }
      }
      i = at + n;
    }
    return SongFacts(title: title, artist: '$artist $band'.trim(), album: album, ms: ms > 20000 ? ms : 0);
  }

  static SongFacts _flac(List<int> b) {
    var i = 4, ms = 0;
    final t = <String, String>{};
    while (i + 4 <= b.length) {
      final kind = b[i] & 127, last = b[i] & 128 != 0, n = _be(b, i + 1, 3), at = i + 4;
      if (kind == 0 && at + 18 <= b.length) {
        final rate = _be(b, at + 10, 3) >> 4, all = (b[at + 13] & 15) * 4294967296 + _be(b, at + 14, 4);
        if (rate > 0) ms = all * 1000 ~/ rate;
      } else if (kind == 4 && at + n <= b.length) {
        int le(int p) => b[p] | b[p + 1] << 8 | b[p + 2] << 16 | b[p + 3] << 24;
        var p = at + 4 + le(at);
        if (p + 4 <= at + n) {
          final c = le(p);
          p += 4;
          for (var k = 0; k < c && p + 4 <= at + n; k++) {
            final len = le(p);
            p += 4;
            if (len < 0 || p + len > at + n) break;
            final x = utf8.decode(b.sublist(p, p + len), allowMalformed: true), eq = x.indexOf('=');
            if (eq > 0) t.putIfAbsent(x.substring(0, eq).toUpperCase(), () => x.substring(eq + 1).trim());
            p += len;
          }
        }
      }
      if (last) break;
      i = at + n;
    }
    return SongFacts(title: t['TITLE'] ?? '', artist: '${t['ARTIST'] ?? ''} ${t['ALBUMARTIST'] ?? ''}'.trim(), album: t['ALBUM'] ?? '', ms: ms);
  }

  static SongFacts _mp4(List<int> b) {
    // The part with the names may be at the end of the file, out of reach here: then nothing is known, and that's fine.
    String tag(String id) {
      for (var i = 4; i + 24 < b.length; i++) {
        if (b[i] == 0xa9 && b[i + 1] == id.codeUnitAt(0) && b[i + 2] == id.codeUnitAt(1) && b[i + 3] == id.codeUnitAt(2) && _text(b, i + 8, 4) == 'data') {
          final n = _be(b, i + 4, 4) - 16, at = i + 20;
          if (n > 0 && n < 2000 && at + n <= b.length) return utf8.decode(b.sublist(at, at + n), allowMalformed: true).trim();
        }
      }
      return '';
    }

    var ms = 0;
    for (var i = 4; i + 32 < b.length; i++) {
      if (_text(b, i, 4) != 'mvhd') continue;
      final long = b[i + 4] == 1, scale = _be(b, i + (long ? 24 : 16), 4), n = _be(b, i + (long ? 28 : 20), long ? 8 : 4);
      if (scale > 0) ms = n * 1000 ~/ scale;
      break;
    }
    return SongFacts(title: tag('nam'), artist: tag('ART'), album: tag('alb'), ms: ms > 20000 ? ms : 0);
  }

  static const _rates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];

  /// How long an MP3 is: from the count of frames most encoders write down, else from its size when the rate is fixed.
  static int _mp3(List<int> b, int size) {
    for (var i = 0; i + 200 < b.length && i < 4000; i++) {
      if (b[i] != 0xff || b[i + 1] & 0xfe != 0xfa) continue; // MPEG 1, layer 3
      final kbps = _rates[b[i + 2] >> 4], r = b[i + 2] >> 2 & 3;
      if (kbps == 0 || r == 3) continue;
      final hz = const [44100, 48000, 32000][r];
      for (var k = i + 4; k < i + 60; k++) {
        final m = _text(b, k, 4);
        if ((m == 'Xing' || m == 'Info') && b[k + 7] & 1 != 0) return _be(b, k + 8, 4) * 1152 * 1000 ~/ hz;
      }
      // A second frame right where it should be, at the same rate: then it's really sound, and likely the same throughout.
      final next = i + 144 * kbps * 1000 ~/ hz + (b[i + 2] >> 1 & 1);
      if (next + 2 < b.length && b[next] == 0xff && b[next + 2] >> 4 == b[i + 2] >> 4 && kbps >= 128 && size > 0) return size * 8 ~/ kbps;
      return 0;
    }
    return 0;
  }
}
