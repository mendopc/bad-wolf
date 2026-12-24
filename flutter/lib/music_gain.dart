import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'data.dart';

// ---------- even volume ----------
//
// Most music files say how loud they are: in a ReplayGain tag, or in the note the LAME encoder leaves in an MP3. Loud
// songs are turned down to match, nothing is ever turned up past what the file holds.

class Loudness {
  static Map<String, double>? _kept;
  static Map<String, double> get _known {
    if (_kept != null) return _kept!;
    try {
      _kept = {for (final e in (jsonDecode(Store.p.getString('mu_gain') ?? '{}') as Map).entries) '${e.key}': (e.value as num).toDouble()};
    } catch (_) {
      _kept = {};
    }
    return _kept!;
  }

  static const _unknown = 99.0;

  /// How far to turn the song, 0 to 1. A file that doesn't say is taken for an ordinary modern one.
  static double volume(String id) {
    final g = _known[id];
    return level(g == null || g == _unknown ? -7.5 : g);
  }

  static double level(double gain) => math.pow(10, (gain + 4) / 20).toDouble().clamp(0.2, 1.0).toDouble();

  static bool knows(String id) => _known.containsKey(id);

  /// Reads a song's loudness from its file or stream, once.
  static Future<void> learn(String id, Uri uri) async {
    if (knows(id)) return;
    try {
      final g = await read(uri.isScheme('file') ? (a, n) => _file(File.fromUri(uri), a, n) : (a, n) => _web(uri, a, n));
      _known[id] = g ?? _unknown;
      if (_known.length > 4000) _known.remove(_known.keys.first);
      Store.p.setString('mu_gain', jsonEncode(_known));
    } catch (_) {}
  }

  static Future<List<int>> _file(File f, int at, int n) async {
    final r = await f.open();
    try {
      await r.setPosition(at);
      return await r.read(n);
    } finally {
      await r.close();
    }
  }

  static Future<List<int>> _web(Uri u, int at, int n) async {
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
  }

  /// The gain in dB a file asks for, or null when it doesn't say.
  static Future<double?> read(Future<List<int>> Function(int at, int n) get) async {
    var b = await get(0, 65536);
    if (b.length < 200) return null;
    var g = _tag(b);
    if (g != null) return g;
    var at = 0;
    if (b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) {
      at = 10 + ((b[6] & 127) << 21 | (b[7] & 127) << 14 | (b[8] & 127) << 7 | (b[9] & 127));
      if (at + 2048 > b.length) {
        b = await get(at, 4096);
        at = 0;
      }
    }
    return _lame(b, at);
  }

  static double? _tag(List<int> b) {
    // Written in one or two bytes a letter, depending on the program: without the zeros both read the same.
    final t = latin1.decode([for (final x in b) if (x != 0) x], allowInvalid: true);
    final m = RegExp(r'replaygain_track_gain[^-+\d]{0,6}([-+]?\d{1,2}[.,]\d{1,2})', caseSensitive: false).firstMatch(t);
    final g = m == null ? null : double.tryParse(m.group(1)!.replaceAll(',', '.'));
    return g != null && g.abs() < 30 ? g : null;
  }

  static double? _lame(List<int> b, int from) {
    for (var i = from; i < math.min(from + 1500, b.length - 140); i++) {
      final xing = b[i] == 0x58 && b[i + 1] == 0x69 && b[i + 2] == 0x6e && b[i + 3] == 0x67, info = b[i] == 0x49 && b[i + 1] == 0x6e && b[i + 2] == 0x66 && b[i + 3] == 0x6f;
      if (!xing && !info) continue;
      if (b[i + 7] & 15 != 15 || b[i + 120] != 0x4c) return null; // not a full header, or not by LAME
      final v = b[i + 135] << 8 | b[i + 136];
      if (v >> 13 != 1) return null;
      final g = (v & 511) / 10;
      return v & 512 != 0 ? -g : g;
    }
    return null;
  }
}
