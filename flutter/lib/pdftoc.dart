// Reads the chapter list (the "outline") a PDF carries inside itself, with the page each entry opens.
//
// Nothing is guessed: a PDF without an outline, one that's encrypted, or one whose entries can't be tied to real
// pages in reading order gives an empty list, and the reader then shows no Chapters button.

import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

class _Name {
  final String v;
  const _Name(this.v);
}

class _Ref {
  final int n;
  const _Ref(this.n);
}

class _Stream {
  final Map<String, Object?> dict;
  final int start;
  const _Stream(this.dict, this.start);
}

class _Word {
  final String v;
  const _Word(this.v);
}

class _Lexer {
  final Uint8List b;
  int p;
  _Lexer(this.b, this.p);

  static bool _ws(int c) => c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0;
  static bool _delim(int c) => c == 40 || c == 41 || c == 60 || c == 62 || c == 91 || c == 93 || c == 123 || c == 125 || c == 47 || c == 37;

  void skip() {
    while (p < b.length) {
      if (_ws(b[p])) {
        p++;
      } else if (b[p] == 37) {
        while (p < b.length && b[p] != 10 && b[p] != 13) {
          p++;
        }
      } else {
        return;
      }
    }
  }

  String _run() {
    final s = p;
    while (p < b.length && !_ws(b[p]) && !_delim(b[p])) {
      p++;
    }
    return String.fromCharCodes(b, s, p);
  }

  /// One object. A number followed by "0 R" is a reference; anything unknown comes back as a [_Word].
  Object? read([int depth = 0]) {
    if (depth > 60) throw const FormatException('too deep');
    skip();
    if (p >= b.length) throw const FormatException('end');
    final c = b[p];
    if (c == 47) {
      p++;
      return _Name(_run().replaceAllMapped(RegExp(r'#([0-9a-fA-F]{2})'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16))));
    }
    if (c == 40) return _string();
    if (c == 60) {
      if (p + 1 < b.length && b[p + 1] == 60) {
        p += 2;
        final d = <String, Object?>{};
        while (true) {
          skip();
          if (p + 1 < b.length && b[p] == 62 && b[p + 1] == 62) {
            p += 2;
            return d;
          }
          final k = read(depth + 1);
          if (k is! _Name) throw const FormatException('dict');
          d[k.v] = read(depth + 1);
        }
      }
      p++;
      final hex = StringBuffer();
      while (p < b.length && b[p] != 62) {
        if (!_ws(b[p])) hex.writeCharCode(b[p]);
        p++;
      }
      p++;
      var h = hex.toString();
      if (h.length.isOdd) h += '0';
      return Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
    }
    if (c == 91) {
      p++;
      final l = <Object?>[];
      while (true) {
        skip();
        if (p < b.length && b[p] == 93) {
          p++;
          return l;
        }
        l.add(read(depth + 1));
      }
    }
    final w = _run();
    if (w.isEmpty) {
      p++;
      return const _Word('');
    }
    if (w == 'true') return true;
    if (w == 'false') return false;
    if (w == 'null') return null;
    final n = num.tryParse(w);
    if (n == null) return _Word(w);
    if (n is int && n >= 0) {
      final back = p;
      skip();
      final gen = _run();
      if (gen.isNotEmpty && int.tryParse(gen) != null) {
        skip();
        if (_run() == 'R') return _Ref(n);
      }
      p = back;
    }
    return n;
  }

  Uint8List _string() {
    p++;
    final out = <int>[];
    var open = 1;
    while (p < b.length) {
      var c = b[p++];
      if (c == 40) {
        open++;
      } else if (c == 41) {
        if (--open == 0) break;
      } else if (c == 92 && p < b.length) {
        c = b[p++];
        if (c >= 48 && c <= 55) {
          var v = c - 48;
          for (var k = 0; k < 2 && p < b.length && b[p] >= 48 && b[p] <= 55; k++) {
            v = v * 8 + b[p++] - 48;
          }
          out.add(v & 255);
          continue;
        }
        if (c == 13 || c == 10) {
          if (c == 13 && p < b.length && b[p] == 10) p++;
          continue;
        }
        c = switch (c) { 110 => 10, 114 => 13, 116 => 9, 98 => 8, 102 => 12, _ => c };
      }
      out.add(c);
    }
    return Uint8List.fromList(out);
  }
}

class PdfToc {
  final Uint8List _b;
  final _xref = <int, (int, int, int)>{}; // object -> (1, offset, 0) or (2, object stream, index)
  Map<String, Object?> _trailer = {};
  final _objs = <int, Object?>{};
  final _packs = <int, (Uint8List, List<int>)>{};
  PdfToc._(this._b);

  /// (label, level from 1, page from 0) for each entry, or an empty list when it can't be trusted.
  static List<(String, int, int)> read(Uint8List bytes) {
    try {
      return PdfToc._(bytes)._outline();
    } catch (_) {
      return const [];
    }
  }

  // ---------- the file's object table ----------

  void _load() {
    const key = 'startxref';
    var at = -1;
    for (var i = _b.length - key.length; i >= 0 && i > _b.length - 4096; i--) {
      if (String.fromCharCodes(_b, i, i + key.length) == key) {
        at = i + key.length;
        break;
      }
    }
    if (at < 0) throw const FormatException('no startxref');
    final todo = <int>[_Lexer(_b, at).read() as int];
    final seen = <int>{};
    while (todo.isNotEmpty) {
      final off = todo.removeAt(0);
      if (off < 0 || off >= _b.length || !seen.add(off)) continue;
      final x = _Lexer(_b, off)..skip();
      final Map<String, Object?> d;
      if (_b[x.p] == 120) {
        x._run(); // "xref"
        while (true) {
          x.skip();
          final back = x.p;
          final w = x._run();
          final first = int.tryParse(w);
          if (first == null) {
            x.p = back;
            break;
          }
          x.skip();
          final count = int.parse(x._run());
          for (var i = 0; i < count; i++) {
            x.skip();
            final o = int.parse(x._run());
            x.skip();
            x._run();
            x.skip();
            if (x._run() == 'n') _xref.putIfAbsent(first + i, () => (1, o, 0));
          }
        }
        x.skip();
        if (x._run() != 'trailer') throw const FormatException('trailer');
        d = x.read() as Map<String, Object?>;
        if (d['XRefStm'] is int) todo.add(d['XRefStm'] as int);
      } else {
        final s = _indirect(off);
        if (s is! _Stream) throw const FormatException('xref stream');
        d = s.dict;
        _xrefStream(s);
      }
      if (_trailer.isEmpty) _trailer = d;
      if (d['Prev'] is num) todo.add((d['Prev'] as num).toInt());
    }
  }

  void _xrefStream(_Stream s) {
    final data = _data(s);
    final w = [for (final x in s.dict['W'] as List) x as int];
    final index = s.dict['Index'] is List ? [for (final x in s.dict['Index'] as List) x as int] : [0, s.dict['Size'] as int];
    var p = 0;
    int num(int n) {
      var v = 0;
      for (var i = 0; i < n; i++) {
        v = v << 8 | data[p++];
      }
      return v;
    }

    for (var k = 0; k + 1 < index.length; k += 2) {
      for (var i = 0; i < index[k + 1] && p + w[0] + w[1] + w[2] <= data.length; i++) {
        final t = w[0] == 0 ? 1 : num(w[0]);
        final a = num(w[1]), c = num(w[2]);
        if (t == 1 || t == 2) _xref.putIfAbsent(index[k] + i, () => (t, a, c));
      }
    }
  }

  Object? _indirect(int off) {
    final x = _Lexer(_b, off);
    x.read(); // number
    x.read(); // generation
    x.skip();
    if (x._run() != 'obj') throw const FormatException('obj');
    final o = x.read();
    if (o is Map<String, Object?>) {
      x.skip();
      if (x.p + 6 < _b.length && String.fromCharCodes(_b, x.p, x.p + 6) == 'stream') {
        var p = x.p + 6;
        if (_b[p] == 13) p++;
        if (_b[p] == 10) p++;
        return _Stream(o, p);
      }
    }
    return o;
  }

  Uint8List _data(_Stream s) {
    final len = _get(s.dict['Length']) as int;
    final raw = Uint8List.sublistView(_b, s.start, (s.start + len).clamp(s.start, _b.length).toInt());
    var f = _get(s.dict['Filter']);
    var parms = _get(s.dict['DecodeParms']);
    if (f is List) {
      if (f.length > 1) throw const FormatException('filters');
      f = f.isEmpty ? null : _get(f.first);
      if (parms is List) parms = parms.isEmpty ? null : _get(parms.first);
    }
    if (f == null) return raw;
    if (f is! _Name || f.v != 'FlateDecode') throw const FormatException('filter');
    final out = Uint8List.fromList(ZLibDecoder().convert(raw));
    final pred = parms is Map<String, Object?> ? (_get(parms['Predictor']) as int? ?? 1) : 1;
    if (pred < 2) return out;
    if (pred < 10) throw const FormatException('predictor');
    final cols = (parms as Map<String, Object?>)['Columns'] as int? ?? 1;
    final rows = out.length ~/ (cols + 1);
    final res = Uint8List(rows * cols);
    for (var r = 0; r < rows; r++) {
      final t = out[r * (cols + 1)];
      for (var c = 0; c < cols; c++) {
        final v = out[r * (cols + 1) + 1 + c];
        final left = c > 0 ? res[r * cols + c - 1] : 0;
        final up = r > 0 ? res[(r - 1) * cols + c] : 0;
        final ul = c > 0 && r > 0 ? res[(r - 1) * cols + c - 1] : 0;
        final int add;
        switch (t) {
          case 0:
            add = 0;
          case 1:
            add = left;
          case 2:
            add = up;
          case 3:
            add = (left + up) >> 1;
          default:
            final q = left + up - ul;
            final pa = (q - left).abs(), pb = (q - up).abs(), pc = (q - ul).abs();
            add = pa <= pb && pa <= pc ? left : (pb <= pc ? up : ul);
        }
        res[r * cols + c] = (v + add) & 255;
      }
    }
    return res;
  }

  Object? _get(Object? o) {
    var x = o;
    for (var i = 0; x is _Ref && i < 20; i++) {
      x = _obj(x.n);
    }
    return x;
  }

  Object? _obj(int n) {
    if (_objs.containsKey(n)) return _objs[n];
    final e = _xref[n];
    Object? o;
    if (e != null && e.$1 == 1) {
      o = _indirect(e.$2);
    } else if (e != null) {
      final pack = _packs[e.$2] ??= () {
        final s = _obj(e.$2) as _Stream;
        final d = _data(s);
        final x = _Lexer(d, 0);
        final first = _get(s.dict['First']) as int, count = _get(s.dict['N']) as int;
        final offs = <int>[];
        for (var i = 0; i < count; i++) {
          x.skip();
          x._run();
          x.skip();
          offs.add(first + int.parse(x._run()));
        }
        return (d, offs);
      }();
      if (e.$3 < pack.$2.length) o = _Lexer(pack.$1, pack.$2[e.$3]).read();
    }
    return _objs[n] = o;
  }

  Map<String, Object?>? _dict(Object? o) {
    final x = _get(o);
    return x is Map<String, Object?> ? x : null;
  }

  // ---------- the outline ----------

  static const _doc = {
    0x80: 0x2022, 0x81: 0x2020, 0x82: 0x2021, 0x83: 0x2026, 0x84: 0x2014, 0x85: 0x2013, 0x88: 0x2039, 0x89: 0x203A, 0x8A: 0x2212, //
    0x8C: 0x201E, 0x8D: 0x201C, 0x8E: 0x201D, 0x8F: 0x2018, 0x90: 0x2019, 0x91: 0x201A, 0x92: 0x2122, 0x93: 0xFB01, 0x94: 0xFB02, 0xA0: 0x20AC,
  };

  static String _text(Object? o) {
    if (o is! Uint8List) return '';
    String s;
    if (o.length >= 2 && o[0] == 0xFE && o[1] == 0xFF) {
      s = String.fromCharCodes([for (var i = 2; i + 1 < o.length; i += 2) o[i] << 8 | o[i + 1]]);
    } else if (o.length >= 3 && o[0] == 0xEF && o[1] == 0xBB && o[2] == 0xBF) {
      s = utf8.decode(o.sublist(3), allowMalformed: true);
    } else {
      s = String.fromCharCodes([for (final c in o) _doc[c] ?? c]);
    }
    return s.replaceAll(RegExp(r'[\x00-\x1F\s]+'), ' ').trim();
  }

  List<(String, int, int)> _outline() {
    _load();
    if (_trailer['Encrypt'] != null) return const [];
    final root = _dict(_trailer['Root']);
    final outline = _dict(root?['Outlines']);
    if (root == null || outline == null || outline['First'] == null) return const [];

    // Which page each page object is.
    final pages = <int, int>{};
    var count = 0;
    final seenPages = <int>{};
    void walk(Object? o, int depth) {
      if (depth > 60) return;
      final ref = o is _Ref ? o.n : null;
      if (ref != null && !seenPages.add(ref)) return;
      final d = _dict(o);
      if (d == null) return;
      final kids = _get(d['Kids']);
      if (kids is List) {
        for (final k in kids) {
          walk(k, depth + 1);
        }
      } else {
        if (ref != null) pages[ref] = count;
        count++;
      }
    }

    walk(root['Pages'], 0);
    if (count < 2) return const [];

    // Destinations by name: an old-style dictionary, or a tree of names.
    Map<String, Object?>? named;
    Map<String, Object?> names() {
      if (named != null) return named!;
      final m = <String, Object?>{};
      final old = _dict(root['Dests']);
      if (old != null) m.addAll(old);
      final seen = <int>{};
      void tree(Object? o, int depth) {
        if (depth > 40 || m.length > 100000 || (o is _Ref && !seen.add(o.n))) return;
        final d = _dict(o);
        if (d == null) return;
        final l = _get(d['Names']);
        if (l is List) {
          for (var i = 0; i + 1 < l.length; i += 2) {
            final k = _get(l[i]);
            if (k is Uint8List) m[String.fromCharCodes(k)] = l[i + 1];
          }
        }
        final kids = _get(d['Kids']);
        if (kids is List) {
          for (final k in kids) {
            tree(k, depth + 1);
          }
        }
      }

      tree(_dict(root['Names'])?['Dests'], 0);
      return named = m;
    }

    int? pageOf(Object? dest) {
      var d = _get(dest);
      if (d is _Name) d = _get(names()[d.v]);
      if (d is Uint8List) d = _get(names()[String.fromCharCodes(d)]);
      if (d is Map<String, Object?>) d = _get(d['D']);
      if (d is! List || d.isEmpty) return null;
      final t = d.first;
      if (t is _Ref) return pages[t.n];
      if (t is int && t >= 0 && t < count) return t;
      return null;
    }

    final out = <(String, int, int)>[];
    var listed = 0;
    final seen = <int>{};
    void items(Object? first, int level) {
      var o = first;
      while (o != null && listed < 5000 && level < 12) {
        if (o is _Ref && !seen.add(o.n)) return;
        final d = _dict(o);
        if (d == null) return;
        final label = _text(_get(d['Title']));
        if (label.isNotEmpty) {
          listed++;
          final a = _dict(d['A']);
          final s = _get(a?['S']);
          final pg = d['Dest'] != null ? pageOf(d['Dest']) : (s is _Name && s.v == 'GoTo' ? pageOf(a!['D']) : null);
          if (pg != null) out.add((label, level, pg));
        }
        if (d['First'] != null) items(d['First'], level + 1);
        o = d['Next'];
      }
    }

    items(outline['First'], 1);

    // Only trust a list that reads like a real one: at least two entries on different pages, nearly all of them found,
    // and going forwards through the book.
    if (out.length < 2 || out.length * 10 < listed * 7 || {for (final x in out) x.$3}.length < 2) return const [];
    var back = 0;
    for (var i = 1; i < out.length; i++) {
      if (out[i].$3 < out[i - 1].$3) back++;
    }
    return back * 10 > out.length ? const [] : out;
  }
}
