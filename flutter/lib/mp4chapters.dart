import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'data.dart';

/// Reads the chapter list (the "chpl" marker list that most .m4b audiobooks carry) without downloading the whole file:
/// it asks the server for a few small byte ranges to find the "moov" box, then reads that. Anything unexpected returns
/// an empty list and the book plays as one chapter, as before.
class Mp4Chapters {
  /// Chapters for a remote file, remembered after the first lookup. A miss is remembered too (as an empty list).
  static Future<List<Chapter>> cached(String key, String url) async {
    final k = 'mp4ch_$key';
    final saved = Store.p.getString(k);
    if (saved != null) return _fromJson(saved, url);
    try {
      final r = await fromUrl(url).timeout(const Duration(seconds: 25));
      if (r == null) {
        Store.p.setString(k, '[]');
        return const [];
      }
      final rows = <List<Object>>[for (final m in r.marks) <Object>[m.$1, m.$2]];
      rows.add(<Object>[r.totalMs.toString(), -1]);
      Store.p.setString(k, jsonEncode(rows));
      return _build(r.marks, r.totalMs, url);
    } catch (_) {
      return const [];
    }
  }

  static List<Chapter> _fromJson(String s, String url) {
    try {
      final l = (jsonDecode(s) as List).cast<List>();
      if (l.length < 3) return const [];
      final total = int.parse('${l.last[0]}');
      final marks = [for (final m in l.sublist(0, l.length - 1)) ('${m[0]}', (m[1] as num).toInt())];
      return _build(marks, total, url);
    } catch (_) {
      return const [];
    }
  }

  static List<Chapter> _build(List<(String, int)> marks, int totalMs, String url) {
    if (marks.length < 2) return const [];
    final out = <Chapter>[];
    for (var i = 0; i < marks.length; i++) {
      final start = marks[i].$2;
      final end = i + 1 < marks.length ? marks[i + 1].$2 : totalMs;
      if (end <= start) continue;
      final t = stripAsin(marks[i].$1).trim();
      out.add(Chapter(t.isEmpty ? 'Chapter ${i + 1}' : t, url, startMs: start, endMs: end));
    }
    return out.length >= 2 ? out : const [];
  }

  static Future<({List<(String, int)> marks, int totalMs})?> fromUrl(String url) async {
    int? total;
    Future<Uint8List?> read(int off, int len) async {
      final req = http.Request('GET', Uri.parse(url))
        ..headers.addAll(Net.ua)
        ..headers['Range'] = 'bytes=$off-${off + len - 1}';
      final r = await Net.client.send(req);
      if (r.statusCode != 206) {
        // The server ignored the range and would send the whole file: hang up.
        final sub = r.stream.listen((_) {});
        await sub.cancel();
        return null;
      }
      final cr = RegExp(r'/(\d+)$').firstMatch(r.headers['content-range'] ?? '');
      if (cr != null) total = int.parse(cr.group(1)!);
      final b = BytesBuilder(copy: false);
      await for (final c in r.stream) {
        b.add(c);
      }
      return b.takeBytes();
    }

    return _find(read, () => total);
  }

  static Future<({List<(String, int)> marks, int totalMs})?> fromFile(File f) async {
    final raf = await f.open();
    try {
      final len = await raf.length();
      Future<Uint8List?> read(int off, int n) async {
        await raf.setPosition(off);
        return Uint8List.fromList(await raf.read(n));
      }

      return await _find(read, () => len);
    } finally {
      await raf.close();
    }
  }

  static Future<({List<(String, int)> marks, int totalMs})?> _find(Future<Uint8List?> Function(int, int) read, int? Function() total) async {
    var off = 0;
    for (var hop = 0; hop < 40; hop++) {
      final h = await read(off, 16);
      if (h == null || h.length < 8) return null;
      final bd = ByteData.sublistView(h);
      var size = bd.getUint32(0);
      final type = String.fromCharCodes(h.sublist(4, 8));
      var head = 8;
      if (size == 1 && h.length >= 16) {
        size = bd.getUint64(8);
        head = 16;
      } else if (size == 0) {
        final t = total();
        if (t == null) return null;
        size = t - off;
      }
      if (size < head) return null;
      if (type == 'moov') {
        if (size > 48 * 1024 * 1024) return null;
        final body = await read(off + head, size - head);
        if (body == null) return null;
        return _parseMoov(body);
      }
      off += size;
      final t = total();
      if (t != null && off >= t) return null;
    }
    return null;
  }

  static ({List<(String, int)> marks, int totalMs})? _parseMoov(Uint8List moov) {
    var totalMs = 0;
    List<(String, int)> marks = [];
    void walk(int start, int end, int depth) {
      var p = start;
      while (p + 8 <= end) {
        final bd = ByteData.sublistView(moov);
        var size = bd.getUint32(p);
        final type = String.fromCharCodes(moov.sublist(p + 4, p + 8));
        var head = 8;
        if (size == 1 && p + 16 <= end) {
          size = bd.getUint64(p + 8);
          head = 16;
        } else if (size == 0) {
          size = end - p;
        }
        if (size < head || p + size > end) return;
        final b = p + head;
        final e = p + size;
        if (type == 'mvhd' && e - b >= 20) {
          final v = moov[b];
          if (v == 1 && e - b >= 32) {
            final scale = bd.getUint32(b + 20);
            final dur = bd.getUint64(b + 24);
            if (scale > 0) totalMs = (dur * 1000 ~/ scale);
          } else {
            final scale = bd.getUint32(b + 12);
            final dur = bd.getUint32(b + 16);
            if (scale > 0) totalMs = (dur * 1000 ~/ scale);
          }
        } else if (type == 'chpl') {
          marks = _chpl(moov, b, e);
        } else if ((type == 'udta' || type == 'moov') && depth < 4) {
          walk(b, e, depth + 1);
        }
        p += size;
      }
    }

    walk(0, moov.length, 0);
    if (marks.length < 2 || totalMs <= 0) return null;
    return (marks: marks, totalMs: totalMs);
  }

  static List<(String, int)> _chpl(Uint8List d, int b, int e) {
    final bd = ByteData.sublistView(d);
    final version = d[b];
    var p = b + 4;
    if (version == 1) p += 4;
    if (p >= e) return const [];
    final count = d[p++];
    final out = <(String, int)>[];
    for (var i = 0; i < count; i++) {
      if (p + 9 > e) break;
      final t100ns = bd.getUint64(p);
      p += 8;
      final n = d[p++];
      if (p + n > e) break;
      final title = utf8.decode(d.sublist(p, p + n), allowMalformed: true);
      p += n;
      out.add((title, t100ns ~/ 10000));
    }
    // Starts must grow; otherwise this isn't a real chapter list.
    for (var i = 1; i < out.length; i++) {
      if (out[i].$2 <= out[i - 1].$2) return const [];
    }
    return out;
  }
}
