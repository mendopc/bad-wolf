import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'data.dart';

/// What a look inside an .m4b/.m4a found.
class Mp4Scan {
  final List<(String, int)> marks;
  final int totalMs;
  /// A plain-language line about what was found (shown on the player screen when there are no chapters).
  final String note;
  /// True when the file's header was really read, so the answer (even "no chapters") can be remembered.
  final bool done;
  const Mp4Scan(this.marks, this.totalMs, this.note, this.done);
}

class _Box {
  final String type;
  final int b, e;
  const _Box(this.type, this.b, this.e);
}

class _Trak {
  int id = 0;
  List<int> chap = [];
  int timescale = 0;
  List<(int, int)> stts = [];
  List<int> sizes = [];
  List<(int, int)> stsc = [];
  List<int> offsets = [];
}

/// Reads the chapter list of an audiobook (.m4b) without downloading the whole file: it asks the server for a few
/// small byte ranges, finds the "moov" header, and looks for chapters in the two ways audiobooks store them:
///  1. the "chpl" marker list (ffmpeg, most converters), and
///  2. a QuickTime chapter text track (Audible-style files, Apple Books).
/// Anything unexpected gives no chapters and the book plays as one, as before.
class Mp4Chapters {
  /// Chapters for a remote file, remembered after the first lookup. [diag] (like "usenet:12") also stores a note about
  /// what was found, and which cache entry to clear for a recheck.
  static Future<List<Chapter>> cached(String key, String url, {String? diag}) async {
    final k = 'mp4c2_$key';
    if (diag != null) Store.p.setString('mp4key_$diag', key);
    final saved = Store.p.getString(k);
    if (saved != null) return _fromJson(saved, url);
    Mp4Scan s;
    try {
      s = await fromUrl(url).timeout(const Duration(seconds: 45));
    } catch (e) {
      s = Mp4Scan(const [], 0, "Couldn't read the file's header (${e.toString().split('\n').first}).", false);
    }
    if (diag != null) Store.p.setString('mp4note_$diag', s.note);
    if (s.marks.length < 2) Problems.add('Chapters', s.note);
    if (!s.done) return const [];
    if (s.marks.length < 2 || s.totalMs <= 0) {
      Store.p.setString(k, '[]');
      return const [];
    }
    final rows = <List<Object>>[for (final m in s.marks) <Object>[m.$1, m.$2]];
    rows.add(<Object>[s.totalMs.toString(), -1]);
    Store.p.setString(k, jsonEncode(rows));
    return _build(s.marks, s.totalMs, url);
  }

  /// The note saved for a download ("kind:id"), or ''.
  static String note(String diag) => Store.p.getString('mp4note_$diag') ?? '';

  /// Forgets what was found for a download so the next lookup reads the file again.
  static void forget(String diag) {
    final key = Store.p.getString('mp4key_$diag');
    if (key != null) Store.p.remove('mp4c2_$key');
    Store.p.remove('mp4note_$diag');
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
      final start = i == 0 ? 0 : marks[i].$2;
      final end = i + 1 < marks.length ? marks[i + 1].$2 : totalMs;
      if (end <= start) continue;
      final t = stripAsin(marks[i].$1).trim();
      out.add(Chapter(t.isEmpty ? 'Chapter ${i + 1}' : t, url, startMs: start, endMs: end));
    }
    return out.length >= 2 ? out : const [];
  }

  static Future<Mp4Scan> fromUrl(String url) async {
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

    return _scan(read, () => total);
  }

  static Future<Mp4Scan> fromFile(File f) async {
    final raf = await f.open();
    try {
      final len = await raf.length();
      Future<Uint8List?> read(int off, int n) async {
        await raf.setPosition(off);
        return Uint8List.fromList(await raf.read(n));
      }

      return await _scan(read, () => len);
    } finally {
      await raf.close();
    }
  }

  static Future<Mp4Scan> _scan(Future<Uint8List?> Function(int, int) read, int? Function() total) async {
    final found = await _findMoov(read, total);
    final moov = found.moov;
    if (moov == null) return Mp4Scan(const [], 0, found.note, found.retry == false);
    final info = _parseMoov(moov);
    var marks = info.chpl;
    var how = 'chapter list (chpl)';
    var qtNote = 'none';
    if (marks.length < 2) {
      final qt = await _quicktimeChapters(info.traks, read);
      qtNote = qt.note;
      if (qt.marks.length >= 2) {
        marks = qt.marks;
        how = 'QuickTime chapter track';
      }
    }
    final len = Duration(milliseconds: info.totalMs);
    final lenText = info.totalMs > 0
        ? '${len.inHours}:${(len.inMinutes % 60).toString().padLeft(2, '0')}:${(len.inSeconds % 60).toString().padLeft(2, '0')}'
        : 'unknown';
    final note = 'Header read OK · length $lenText · chapter list (chpl): ${info.chpl.length} · QuickTime chapter track: $qtNote'
        '${marks.length >= 2 ? ' · using $how' : ''}';
    return Mp4Scan(marks.length >= 2 ? marks : const [], info.totalMs, note, true);
  }

  static Future<({Uint8List? moov, String note, bool? retry})> _findMoov(
      Future<Uint8List?> Function(int, int) read, int? Function() total) async {
    var off = 0;
    for (var hop = 0; hop < 40; hop++) {
      final h = await read(off, 16);
      if (h == null) {
        return (moov: null, note: "The server wouldn't send just part of the file, so chapters can't be read without downloading it all.", retry: true);
      }
      if (h.length < 8) return (moov: null, note: 'The file ended before its header was found.', retry: false);
      final bd = ByteData.sublistView(h);
      var size = bd.getUint32(0);
      final type = String.fromCharCodes(h.sublist(4, 8));
      if (off == 0 && type != 'ftyp') {
        return (moov: null, note: "This doesn't look like an MP4/M4B file (it starts with '${type.replaceAll(RegExp(r'[^ -~]'), '?')}').", retry: false);
      }
      var head = 8;
      if (size == 1 && h.length >= 16) {
        size = bd.getUint64(8);
        head = 16;
      } else if (size == 0) {
        final t = total();
        if (t == null) return (moov: null, note: "Couldn't work out the file's size.", retry: true);
        size = t - off;
      }
      if (size < head) return (moov: null, note: 'The file header is damaged.', retry: false);
      if (type == 'moov') {
        if (size > 48 * 1024 * 1024) return (moov: null, note: 'The file header is unusually large.', retry: false);
        final body = await read(off + head, size - head);
        if (body == null) return (moov: null, note: "Couldn't read the file header.", retry: true);
        return (moov: body, note: '', retry: false);
      }
      off += size;
      final t = total();
      if (t != null && off >= t) break;
    }
    return (moov: null, note: 'No header box (moov) found in the file.', retry: false);
  }

  static List<_Box> _kids(Uint8List d, int start, int end) {
    final out = <_Box>[];
    final bd = ByteData.sublistView(d);
    var p = start;
    while (p + 8 <= end) {
      var size = bd.getUint32(p);
      final type = String.fromCharCodes(d.sublist(p + 4, p + 8));
      var head = 8;
      if (size == 1 && p + 16 <= end) {
        size = bd.getUint64(p + 8);
        head = 16;
      } else if (size == 0) {
        size = end - p;
      }
      if (size < head || p + size > end) break;
      out.add(_Box(type, p + head, p + size));
      p += size;
    }
    return out;
  }

  static ({int totalMs, List<(String, int)> chpl, List<_Trak> traks}) _parseMoov(Uint8List d) {
    final bd = ByteData.sublistView(d);
    var totalMs = 0;
    var chpl = <(String, int)>[];
    final traks = <_Trak>[];
    for (final box in _kids(d, 0, d.length)) {
      if (box.type == 'mvhd' && box.e - box.b >= 20) {
        final v = d[box.b];
        if (v == 1 && box.e - box.b >= 32) {
          final scale = bd.getUint32(box.b + 20);
          final dur = bd.getUint64(box.b + 24);
          if (scale > 0) totalMs = dur * 1000 ~/ scale;
        } else {
          final scale = bd.getUint32(box.b + 12);
          final dur = bd.getUint32(box.b + 16);
          if (scale > 0) totalMs = dur * 1000 ~/ scale;
        }
      } else if (box.type == 'udta') {
        for (final k in _kids(d, box.b, box.e)) {
          if (k.type == 'chpl') chpl = _chpl(d, k.b, k.e);
        }
      } else if (box.type == 'trak') {
        try {
          traks.add(_trak(d, box));
        } catch (_) {}
      }
    }
    return (totalMs: totalMs, chpl: chpl, traks: traks);
  }

  static _Trak _trak(Uint8List d, _Box trak) {
    final bd = ByteData.sublistView(d);
    final t = _Trak();
    for (final k in _kids(d, trak.b, trak.e)) {
      if (k.type == 'tkhd' && k.e - k.b >= 24) {
        t.id = d[k.b] == 1 ? bd.getUint32(k.b + 20) : bd.getUint32(k.b + 12);
      } else if (k.type == 'tref') {
        for (final r in _kids(d, k.b, k.e)) {
          if (r.type == 'chap') {
            for (var i = r.b; i + 4 <= r.e; i += 4) {
              t.chap.add(bd.getUint32(i));
            }
          }
        }
      } else if (k.type == 'mdia') {
        for (final m in _kids(d, k.b, k.e)) {
          if (m.type == 'mdhd' && m.e - m.b >= 24) {
            t.timescale = d[m.b] == 1 ? bd.getUint32(m.b + 20) : bd.getUint32(m.b + 12);
          } else if (m.type == 'minf') {
            for (final s in _kids(d, m.b, m.e)) {
              if (s.type != 'stbl') continue;
              for (final x in _kids(d, s.b, s.e)) {
                _stbl(d, bd, x, t);
              }
            }
          }
        }
      }
    }
    return t;
  }

  static void _stbl(Uint8List d, ByteData bd, _Box x, _Trak t) {
    final n = x.e - x.b >= 8 ? bd.getUint32(x.b + 4) : 0;
    if (n > 200000) return;
    switch (x.type) {
      case 'stts':
        for (var i = 0; i < n && x.b + 8 + i * 8 + 8 <= x.e; i++) {
          t.stts.add((bd.getUint32(x.b + 8 + i * 8), bd.getUint32(x.b + 12 + i * 8)));
        }
      case 'stsz':
        if (x.e - x.b < 12) return;
        final fixed = bd.getUint32(x.b + 4);
        final count = bd.getUint32(x.b + 8);
        if (count > 200000) return;
        for (var i = 0; i < count; i++) {
          if (fixed != 0) {
            t.sizes.add(fixed);
          } else if (x.b + 12 + i * 4 + 4 <= x.e) {
            t.sizes.add(bd.getUint32(x.b + 12 + i * 4));
          }
        }
      case 'stsc':
        for (var i = 0; i < n && x.b + 8 + i * 12 + 12 <= x.e; i++) {
          t.stsc.add((bd.getUint32(x.b + 8 + i * 12), bd.getUint32(x.b + 12 + i * 12)));
        }
      case 'stco':
        for (var i = 0; i < n && x.b + 8 + i * 4 + 4 <= x.e; i++) {
          t.offsets.add(bd.getUint32(x.b + 8 + i * 4));
        }
      case 'co64':
        for (var i = 0; i < n && x.b + 8 + i * 8 + 8 <= x.e; i++) {
          t.offsets.add(bd.getUint64(x.b + 8 + i * 8));
        }
    }
  }

  /// Chapters stored as a QuickTime text track that the audio track points to with a "chap" reference.
  static Future<({List<(String, int)> marks, String note})> _quicktimeChapters(
      List<_Trak> traks, Future<Uint8List?> Function(int, int) read) async {
    final ids = <int>{for (final t in traks) ...t.chap};
    if (ids.isEmpty) return (marks: const <(String, int)>[], note: 'none (no chapter track in the file)');
    _Trak? ct;
    for (final t in traks) {
      if (ids.contains(t.id)) ct = t;
    }
    if (ct == null) return (marks: const <(String, int)>[], note: 'none (the chapter track is missing)');
    final c = ct;
    final n = c.sizes.length;
    if (n < 2 || c.timescale <= 0 || c.offsets.isEmpty || c.stsc.isEmpty || c.stts.isEmpty) {
      return (marks: const <(String, int)>[], note: "found, but it's empty or unreadable");
    }
    // When each chapter starts.
    final starts = <int>[];
    var tick = 0;
    for (final e in c.stts) {
      for (var i = 0; i < e.$1 && starts.length < n; i++) {
        starts.add(tick * 1000 ~/ c.timescale);
        tick += e.$2;
      }
    }
    // Where each chapter's text sits in the file, chunk by chunk.
    final spans = <(int, int, int, int)>[]; // file offset, byte length, first sample, sample count
    var s = 0;
    for (var ci = 0; ci < c.offsets.length && s < n; ci++) {
      var per = c.stsc.first.$2;
      for (final e in c.stsc) {
        if (e.$1 <= ci + 1) per = e.$2;
      }
      var len = 0;
      final first = s;
      for (var k = 0; k < per && s < n; k++) {
        len += c.sizes[s];
        s++;
      }
      if (spans.isNotEmpty && spans.last.$1 + spans.last.$2 == c.offsets[ci]) {
        final p = spans.removeLast();
        spans.add((p.$1, p.$2 + len, p.$3, p.$4 + (s - first)));
      } else {
        spans.add((c.offsets[ci], len, first, s - first));
      }
    }
    if (s < n || spans.length > 80) return (marks: const <(String, int)>[], note: 'found, but laid out in a way this app cannot read');
    final titles = <String>[];
    for (final sp in spans) {
      if (sp.$2 <= 0 || sp.$2 > 4 * 1024 * 1024) return (marks: const <(String, int)>[], note: 'found, but too big to read');
      final data = await read(sp.$1, sp.$2);
      if (data == null || data.length < sp.$2) return (marks: const <(String, int)>[], note: "found, but the server wouldn't give its text");
      var p = 0;
      for (var k = 0; k < sp.$4; k++) {
        final size = c.sizes[sp.$3 + k];
        titles.add(_sampleText(data.sublist(p, p + size)));
        p += size;
      }
    }
    final out = <(String, int)>[for (var i = 0; i < n; i++) (titles[i], starts[i])];
    for (var i = 1; i < out.length; i++) {
      if (out[i].$2 <= out[i - 1].$2) return (marks: const <(String, int)>[], note: 'found, but its times are out of order');
    }
    return (marks: out, note: '$n chapters');
  }

  /// A QuickTime text sample: a 2-byte length, then the text (UTF-8, or UTF-16 with a byte-order mark).
  static String _sampleText(Uint8List s) {
    if (s.length < 2) return '';
    final len = (s[0] << 8) | s[1];
    final end = (2 + len).clamp(2, s.length).toInt();
    final b = s.sublist(2, end);
    if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
      final u = <int>[for (var i = 2; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1]];
      return String.fromCharCodes(u);
    }
    return utf8.decode(b, allowMalformed: true);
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
