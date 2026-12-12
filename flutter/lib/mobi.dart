// Kindle books (MOBI, AZW, AZW3) turned into an EPUB on the phone, so the normal reader opens them.
//
// Handles all three layouts Kindle files come in:
//   - old MOBI (Mobipocket): one HTML stream, links by byte position (filepos), pictures by record number
//   - KF8 / AZW3: HTML split into skeletons and fragments, links and pictures as kindle:pos / kindle:embed
//   - combined .mobi files that carry both (the KF8 copy is used)
// Text compression: none, PalmDOC, or HUFF/CDIC. DRM-protected books can't be opened.
//
// Byte positions matter throughout, so the raw text is handled as a latin1 string (one char per byte)
// and only turned into real text at the end.

import 'dart:convert';
import 'dart:typed_data';

class KindleError implements Exception {
  final String message;
  KindleError(this.message);
  @override
  String toString() => message;
}

class Mobi {
  static const _null = 0xFFFFFFFF;

  static bool isMobi(List<int> b) => b.length > 68 && String.fromCharCodes(b.sublist(60, 68)) == 'BOOKMOBI';

  /// The files of an EPUB (path -> bytes) made from a Kindle book. Runs fine in a background isolate.
  static Map<String, Uint8List> toEpubFiles(List<int> bytes) {
    final book = _convert(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    String esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
    final files = <String, Uint8List>{};
    void put(String name, String text) => files[name] = Uint8List.fromList(utf8.encode(text));
    put('mimetype', 'application/epub+zip');
    put('META-INF/container.xml',
        '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>');
    final man = StringBuffer('<item id="book" href="book.xhtml" media-type="application/xhtml+xml"/>');
    var i = 0;
    for (final name in book.images.keys) {
      final ext = name.split('.').last;
      final type = ext == 'jpg' ? 'jpeg' : ext;
      man.write('<item id="img${i++}" href="images/$name" media-type="image/$type"${name == book.cover ? ' properties="cover-image"' : ''}/>');
    }
    var spineAttr = '';
    if (book.toc.length >= 2) {
      final ncx = StringBuffer('<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>${esc(book.title)}</text></docTitle><navMap>');
      var open = 0, n = 0;
      for (final (label, depth, id) in book.toc) {
        final d = depth < 1 ? 1 : depth;
        while (open >= d) {
          ncx.write('</navPoint>');
          open--;
        }
        while (open < d - 1) {
          open++; // a skipped level is treated as the next one down
        }
        n++;
        ncx.write('<navPoint id="n$n" playOrder="$n"><navLabel><text>${esc(label)}</text></navLabel><content src="book.xhtml#${esc(id)}"/>');
        open = d;
      }
      while (open > 0) {
        ncx.write('</navPoint>');
        open--;
      }
      ncx.write('</navMap></ncx>');
      put('OEBPS/toc.ncx', ncx.toString());
      man.write('<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>');
      spineAttr = ' toc="ncx"';
    }
    final meta = StringBuffer('<dc:title>${esc(book.title)}</dc:title>');
    for (final a in book.authors) {
      meta.write('<dc:creator>${esc(a)}</dc:creator>');
    }
    put('OEBPS/content.opf',
        '<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">badwolf</dc:identifier>$meta<dc:language>en</dc:language></metadata><manifest>$man</manifest><spine$spineAttr><itemref idref="book"/></spine></package>');
    put('OEBPS/book.xhtml',
        '<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><meta charset="utf-8"/><title>${esc(book.title)}</title></head><body>${book.body}</body></html>');
    book.images.forEach((name, data) => files['OEBPS/images/$name'] = data);
    return files;
  }

  // ---------- reading the file ----------

  static int _u16(Uint8List b, int o) => (b[o] << 8) | b[o + 1];
  static int _u32(Uint8List b, int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

  static List<Uint8List> _records(Uint8List data) {
    final n = _u16(data, 76);
    final offs = [for (var i = 0; i < n; i++) _u32(data, 78 + i * 8), data.length];
    final out = <Uint8List>[];
    for (var i = 0; i < n; i++) {
      final a = offs[i].clamp(0, data.length).toInt();
      final b = offs[i + 1].clamp(a, data.length).toInt();
      out.add(Uint8List.sublistView(data, a, b));
    }
    return out;
  }

  static String _ascii(Uint8List b, int start, int end) => end > b.length ? '' : String.fromCharCodes(b.sublist(start, end));

  static _Book _convert(Uint8List data) {
    if (!isMobi(data)) throw KindleError("That isn't a Kindle book");
    final recs = _records(data);
    var h = _Header(recs[0]);
    if (h.encryption != 0) throw KindleError('This Kindle book is DRM-protected, so it can\'t be opened. Pick another copy.');
    var base = 0;
    // A combined .mobi carries a KF8 (AZW3) copy after a BOUNDARY record: use that one, it's better.
    final boundary = h.exth[121];
    if (h.version < 8 && boundary != null && boundary.first.length >= 4) {
      final b = _u32(boundary.first, 0);
      if (b != _null && b > 0 && b < recs.length && _ascii(recs[b - 1], 0, 8) == 'BOUNDARY' && _ascii(recs[b], 16, 20) == 'MOBI') {
        final k = _Header(recs[b]);
        if (k.exth.isEmpty) k.exth.addAll(h.exth);
        // Its pictures live in the first part, counted from that part's first resource.
        k.firstResource = h.firstResource;
        h = k;
        base = b;
      }
    }

    final images = <int, String>{};
    final imageData = <String, Uint8List>{};
    if (h.firstResource != _null) {
      for (var i = 0; h.firstResource + i < recs.length; i++) {
        final r = recs[h.firstResource + i];
        final tag = _ascii(r, 0, 4);
        if (const {'FLIS', 'FCIS', 'SRCS', 'BOUN', 'DATP'}.contains(tag) || (r.length >= 4 && r[0] == 0xe9 && r[1] == 0x8e && r[2] == 13 && r[3] == 10)) break;
        final ext = _imageExt(r);
        if (ext != null) {
          final name = 'image${(i + 1).toString().padLeft(5, '0')}.$ext';
          images[i] = name;
          imageData[name] = r;
        }
      }
    }

    final utf = h.encoding == 65001 || h.version >= 8;
    String text(Uint8List b) => utf ? utf8.decode(b, allowMalformed: true) : _cp1252(b);
    final title = text(h.exth[503]?.first ?? h.name).trim();
    final authors = [for (final a in h.exth[100] ?? const <Uint8List>[]) text(a).trim()];
    String? cover;
    final c = h.exth[201];
    if (c != null && c.first.length >= 4) cover = images[_u32(c.first, 0)];

    final ncx = _readNcx(recs, base, h);
    final r = h.version >= 8 && h.skel != _null && h.frag != _null ? _kf8(recs, base, h, images, ncx) : _mobi6(recs, base, h, images, ncx);
    return _Book(title.isEmpty ? 'Untitled' : title, authors, cover, r.$1, imageData, r.$2);
  }

  static String? _imageExt(Uint8List b) {
    if (b.length < 8) return null;
    if (b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return 'jpg';
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47) return 'png';
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) return 'gif';
    if (b[0] == 0x42 && b[1] == 0x4d) return 'bmp';
    return null;
  }

  // ---------- text ----------

  static Uint8List _text(List<Uint8List> recs, int base, _Header h) {
    _Huff? huff;
    if (h.compression == 17480) {
      huff = _Huff([for (var i = 0; i < h.huffCount; i++) recs[base + h.huffOff + i]]);
    } else if (h.compression != 1 && h.compression != 2) {
      throw KindleError("This Kindle book uses a kind of compression Bad Wolf doesn't know");
    }
    final out = BytesBuilder(copy: false);
    for (var i = 1; i <= h.textRecords && base + i < recs.length; i++) {
      var rec = recs[base + i];
      rec = Uint8List.sublistView(rec, 0, (rec.length - _trailing(rec, h.extraFlags)).clamp(0, rec.length).toInt());
      if (h.compression == 2) {
        out.add(_palmdoc(rec));
      } else if (huff != null) {
        out.add(huff.unpack(rec));
      } else {
        out.add(rec);
      }
    }
    final all = out.takeBytes();
    return h.textLength > 0 && h.textLength < all.length ? Uint8List.sublistView(all, 0, h.textLength) : all;
  }

  static Uint8List _palmdoc(Uint8List data) {
    final out = <int>[];
    var i = 0;
    while (i < data.length) {
      var c = data[i++];
      if (c >= 1 && c <= 8) {
        for (var k = 0; k < c && i < data.length; k++) {
          out.add(data[i++]);
        }
      } else if (c < 128) {
        out.add(c);
      } else if (c >= 192) {
        out
          ..add(32)
          ..add(c ^ 0x80);
      } else {
        if (i < data.length) c = (c << 8) | data[i++];
        final m = (c >> 3) & 0x7ff;
        final n = (c & 7) + 3;
        for (var k = 0; k < n; k++) {
          final at = out.length - m;
          out.add(at >= 0 && at < out.length ? out[at] : 32);
        }
      }
    }
    return Uint8List.fromList(out);
  }

  // Extra bytes at the end of each text record (flags from the header) that aren't part of the text.
  static int _trailing(Uint8List rec, int flags) {
    var num = 0;
    final size = rec.length;
    var f = flags >> 1;
    while (f != 0) {
      if (f & 1 != 0) {
        var bitpos = 0, result = 0, s = size - num;
        while (s > 0) {
          final v = rec[s - 1];
          result |= (v & 0x7f) << bitpos;
          bitpos += 7;
          s--;
          if (v & 0x80 != 0 || bitpos >= 28) break;
        }
        num += result;
      }
      f >>= 1;
    }
    if (flags & 1 != 0 && size - num - 1 >= 0) num += (rec[size - num - 1] & 3) + 1;
    return num;
  }

  static String _cp1252(List<int> b) {
    const high = {
      0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030,
      0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022,
      0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    };
    return String.fromCharCodes([for (final c in b) high[c] ?? c]);
  }

  static String _decode(String raw, bool utf) {
    final bytes = latin1.encode(raw);
    return utf ? utf8.decode(bytes, allowMalformed: true) : _cp1252(bytes);
  }

  static final _bodyRe = RegExp(r'<body[^>]*>([\s\S]*)</body>', caseSensitive: false);

  // ---------- old MOBI ----------

  static (String, List<(String, int, String)>) _mobi6(List<Uint8List> recs, int base, _Header h, Map<int, String> images, List<_NcxEntry> ncx) {
    var raw = latin1.decode(_text(recs, base, h));
    // Links point at byte positions: put an anchor at each one (from the end, so earlier positions stay right).
    final positions = {
      ...RegExp(r'''filepos=["']?0*(\d+)''').allMatches(raw).map((m) => int.parse(m.group(1)!)),
      for (final n in ncx) if (n.pos != null) n.pos!, // chapter starts get an anchor too
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    for (final p in positions) {
      if (p <= raw.length) raw = '${raw.substring(0, p)}<a id="filepos$p"></a>${raw.substring(p)}';
    }
    raw = raw.replaceAllMapped(RegExp(r'''filepos=["']?0*(\d+)["']?'''), (m) => 'href="#filepos${m.group(1)}"');
    raw = raw.replaceAllMapped(RegExp(r'''(?:hi|lo)?recindex=["']?(\d+)["']?'''), (m) {
      final name = images[int.parse(m.group(1)!) - 1];
      return name == null ? '' : 'src="images/$name"';
    });
    raw = raw.replaceAll(RegExp(r'<mbp:pagebreak[^>]*>', caseSensitive: false), '<div style="page-break-after:always"></div>');
    raw = raw.replaceAll(RegExp(r'</?mbp:[^>]*>', caseSensitive: false), '');
    final body = _bodyRe.firstMatch(raw)?.group(1) ?? raw;
    // The book's own chapter list: every entry must point inside the text, in reading order.
    final toc = <(String, int, String)>[];
    var last = -1, okToc = ncx.length >= 2;
    for (final n in ncx) {
      final pos = n.pos;
      if (pos == null || pos > raw.length || pos < last) {
        okToc = false;
        break;
      }
      last = pos;
      toc.add((n.label, n.depth, 'filepos$pos'));
    }
    return (_decode(body, h.encoding == 65001), okToc ? toc : const <(String, int, String)>[]);
  }

  // ---------- KF8 / AZW3 ----------

  static (String, List<(String, int, String)>) _kf8(List<Uint8List> recs, int base, _Header h, Map<int, String> images, List<_NcxEntry> ncx) {
    final all = _text(recs, base, h);
    var flow0 = all;
    if (h.fdst != _null && base + h.fdst < recs.length) {
      final f = recs[base + h.fdst];
      if (_ascii(f, 0, 4) == 'FDST' && _u32(f, 8) > 0) {
        final s = _u32(f, 12), e = _u32(f, 16);
        if (s <= e && e <= all.length) flow0 = Uint8List.sublistView(all, s, e);
      }
    }
    final text = latin1.decode(flow0);
    final skels = [
      for (final e in _index(recs, base + h.skel)) (count: e.$2[1]![0], start: e.$2[6]![0], length: e.$2[6]![1]),
    ];
    final frags = [
      for (final e in _index(recs, base + h.frag)) (insert: int.parse(e.$1), start: e.$2[6]![0], length: e.$2[6]![1]),
    ];

    // Each part = its skeleton with its fragments inserted, in order.
    final parts = <({int start, String text})>[];
    var fp = 0;
    for (final s in skels) {
      var ptr = s.start + s.length;
      var part = _slice(text, s.start, ptr);
      for (var k = 0; k < s.count && fp < frags.length; k++) {
        final f = frags[fp++];
        final at = (f.insert - s.start).clamp(0, part.length).toInt();
        part = part.substring(0, at) + _slice(text, ptr, ptr + f.length) + part.substring(at);
        ptr += f.length;
      }
      parts.add((start: s.start, text: part));
    }

    final tagRe = RegExp(r'<[^>/!?][^>]*>');
    final idRe = RegExp(r'''\sid=["']([^"']+)["']''');
    final aidAttrRe = RegExp(r'''\said=["']([^"']+)["']''');
    final hasId = RegExp(r'\sid=');
    // Where each element that can be linked to starts, per part (built once, on first use).
    final anchors = <int, List<(int, String)>>{};
    List<(int, String)> anchorsOf(int i) => anchors.putIfAbsent(i, () {
          final list = <(int, String)>[];
          for (final t in tagRe.allMatches(parts[i].text)) {
            final tag = t.group(0)!;
            final real = idRe.firstMatch(tag);
            final aid = real == null ? aidAttrRe.firstMatch(tag) : null;
            if (real != null) {
              list.add((t.start, real.group(1)!));
            } else if (aid != null) {
              list.add((t.start, 'aid-${aid.group(1)}'));
            }
          }
          return list;
        });
    // The id of the last element starting at or before this spot, and how far (in characters) before it that element starts.
    (String, int)? anchorAt(int fid, int off) {
      if (fid >= frags.length) return null;
      final pos = frags[fid].insert + off;
      for (var i = 0; i < parts.length; i++) {
        final p = parts[i];
        if (pos >= p.start && pos < p.start + p.text.length) {
          final at = pos - p.start;
          final list = anchorsOf(i);
          var lo = 0, hi = list.length - 1, found = -1;
          while (lo <= hi) {
            final mid = (lo + hi) >> 1;
            if (list[mid].$1 <= at) {
              found = mid;
              lo = mid + 1;
            } else {
              hi = mid - 1;
            }
          }
          return found < 0 ? null : (list[found].$2, at - list[found].$1);
        }
      }
      return null;
    }

    // kindle:pos:fid:XXXX:off:YYYYYYYYYY -> "#id" of the last element starting at or before that spot
    String resolve(Match m) {
      final a = anchorAt(int.parse(m.group(1)!, radix: 32), int.parse(m.group(2)!, radix: 32));
      return a == null ? '#' : '#${a.$1}';
    }

    final posRe = RegExp(r'kindle:pos:fid:([0-9A-Va-v]{4}):off:([0-9A-Va-v]{10})');
    final aidRe = RegExp(r'''<[a-zA-Z][^>]*?\said=["']([^"']+)["'][^>]*>''');
    final embedRe = RegExp(r'''kindle:embed:([0-9A-Va-v]{4})(?:\?mime=[^"')\s]*)?''');
    final out = StringBuffer();
    for (final p in parts) {
      var part = p.text.replaceAllMapped(posRe, resolve);
      // Elements that links can point at get a real id.
      part = part.replaceAllMapped(aidRe, (m) {
        final tag = m.group(0)!;
        if (hasId.hasMatch(tag)) return tag;
        return tag.replaceFirst(RegExp(r'\said='), ' id="aid-${m.group(1)}" data-aid=');
      });
      part = part.replaceAllMapped(embedRe, (m) {
        final name = images[int.parse(m.group(1)!, radix: 32) - 1];
        return name == null ? '' : 'images/$name';
      });
      out.write('<div class="bw-part">${_bodyRe.firstMatch(part)?.group(1) ?? part}</div>\n');
    }
    // The book's own chapter list. Each entry has to start right at an element with an id and the entries have to run in
    // reading order; if anything doesn't fit, the book gets no chapter list rather than a wrong one.
    final toc = <(String, int, String)>[];
    var okToc = ncx.length >= 2, last = -1;
    for (final n in ncx) {
      final fid = n.fid, off = n.off;
      if (fid == null || off == null || fid >= frags.length) {
        okToc = false;
        break;
      }
      final pos = frags[fid].insert + off;
      final a = anchorAt(fid, off);
      if (a == null || a.$2 > 64 || pos < last) {
        okToc = false;
        break;
      }
      last = pos;
      toc.add((n.label, n.depth, a.$1));
    }
    return (_decode(out.toString(), true), okToc ? toc : const <(String, int, String)>[]);
  }

  static String _slice(String s, int a, int b) {
    final x = a.clamp(0, s.length).toInt(), y = b.clamp(0, s.length).toInt();
    return y > x ? s.substring(x, y) : '';
  }

  // ---------- the book's own table of contents (NCX index) ----------

  static List<_NcxEntry> _readNcx(List<Uint8List> recs, int base, _Header h) {
    if (h.ncx == _null || h.ncx == 0) return const [];
    final idx = base + h.ncx;
    if (idx <= 0 || idx >= recs.length) return const [];
    try {
      final hdr = recs[idx];
      final count = _u32(hdr, 24), cncxCount = _u32(hdr, 52);
      final entries = _index(recs, idx);
      final cncx = <Uint8List>[
        for (var i = 0; i < cncxCount; i++)
          if (idx + count + 1 + i < recs.length) recs[idx + count + 1 + i],
      ];
      String label(int off) {
        final r = off >> 16, o = off & 0xFFFF;
        if (r >= cncx.length || o >= cncx[r].length) return '';
        final (len, n) = _vwi(cncx[r], o);
        final end = o + n + len;
        if (end > cncx[r].length) return '';
        return utf8.decode(cncx[r].sublist(o + n, end), allowMalformed: true).replaceAll(RegExp(r'\s+'), ' ').trim();
      }

      final out = <_NcxEntry>[];
      for (final e in entries) {
        final t = e.$2;
        final lab = t[3]?.isNotEmpty == true ? label(t[3]!.first) : '';
        if (lab.isEmpty) return const []; // can't read a label: don't half-read the list
        final pf = t[6];
        out.add(_NcxEntry(lab, t[4]?.isNotEmpty == true ? t[4]!.first + 1 : 1, t[1]?.isNotEmpty == true ? t[1]!.first : null,
            pf != null && pf.length >= 2 ? pf[0] : null, pf != null && pf.length >= 2 ? pf[1] : null));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  // ---------- MOBI index tables (INDX / TAGX / IDXT) ----------

  static (int, int) _vwi(Uint8List b, int p) {
    var v = 0, n = 0;
    while (p + n < b.length) {
      final c = b[p + n];
      v = (v << 7) | (c & 0x7f);
      n++;
      if (c & 0x80 != 0) break;
    }
    return (v, n);
  }

  static int _bits(int x) {
    var n = 0;
    while (x != 0) {
      n += x & 1;
      x >>= 1;
    }
    return n;
  }

  /// Entries of an index as (name, tag -> values).
  static List<(String, Map<int, List<int>>)> _index(List<Uint8List> recs, int idx) {
    final hdr = recs[idx];
    if (_ascii(hdr, 0, 4) != 'INDX') throw KindleError('This Kindle book is damaged (index missing)');
    final hl = _u32(hdr, 4), count = _u32(hdr, 24);
    if (_ascii(hdr, hl, hl + 4) != 'TAGX') throw KindleError('This Kindle book is damaged (tag table missing)');
    final tlen = _u32(hdr, hl + 4), cbc = _u32(hdr, hl + 8);
    final table = [
      for (var i = 0; i < (tlen - 12) ~/ 4; i++)
        (tag: hdr[hl + 12 + i * 4], per: hdr[hl + 13 + i * 4], mask: hdr[hl + 14 + i * 4], end: hdr[hl + 15 + i * 4]),
    ];
    final out = <(String, Map<int, List<int>>)>[];
    for (var r = 1; r <= count; r++) {
      final rec = recs[idx + r];
      final idxt = _u32(rec, 20), n = _u32(rec, 24);
      for (var i = 0; i < n; i++) {
        final s = _u16(rec, idxt + 4 + i * 2);
        final nl = rec[s];
        final name = String.fromCharCodes(rec.sublist(s + 1, s + 1 + nl));
        final cb = rec.sublist(s + 1 + nl, s + 1 + nl + cbc);
        var p = s + 1 + nl + cbc;
        final tags = <(int tag, int? count, int? bytes, int per)>[];
        var ci = 0;
        for (final t in table) {
          if (t.end == 1) {
            ci++;
            continue;
          }
          var v = cb[ci] & t.mask;
          if (v == 0) continue;
          if (v == t.mask) {
            if (_bits(t.mask) > 1) {
              final (cnt, k) = _vwi(rec, p);
              p += k;
              tags.add((t.tag, null, cnt, t.per));
            } else {
              tags.add((t.tag, 1, null, t.per));
            }
          } else {
            var m = t.mask;
            while (m & 1 == 0) {
              m >>= 1;
              v >>= 1;
            }
            tags.add((t.tag, v, null, t.per));
          }
        }
        final values = <int, List<int>>{};
        for (final (tag, cnt, nbytes, per) in tags) {
          final list = <int>[];
          if (cnt != null) {
            for (var k = 0; k < cnt * per; k++) {
              final (x, used) = _vwi(rec, p);
              p += used;
              list.add(x);
            }
          } else {
            var used = 0;
            while (used < nbytes! && p < rec.length) {
              final (x, k) = _vwi(rec, p);
              p += k;
              used += k;
              list.add(x);
            }
          }
          values[tag] = list;
        }
        out.add((name, values));
      }
    }
    return out;
  }
}

class _NcxEntry {
  final String label;
  final int depth; // 1 = top level
  final int? pos; // character position in the text (older Kindle books)
  final int? fid, off; // fragment number and offset in it (AZW3)
  const _NcxEntry(this.label, this.depth, this.pos, this.fid, this.off);
}

class _Book {
  final String title;
  final List<String> authors;
  final String? cover;
  final String body;
  final Map<String, Uint8List> images;
  final List<(String, int, String)> toc; // label, depth, id of the element it starts at
  _Book(this.title, this.authors, this.cover, this.body, this.images, [this.toc = const []]);
}

class _Header {
  late final int compression, textLength, textRecords, encryption, hlen, encoding, version;
  late final int huffOff, huffCount, extraFlags, fdst, frag, skel, ncx;
  late int firstResource;
  late final Uint8List name;
  final exth = <int, List<Uint8List>>{};

  _Header(Uint8List r) {
    int u16(int o) => o + 2 <= r.length ? (r[o] << 8) | r[o + 1] : 0;
    int u32(int o) => o + 4 <= r.length ? (r[o] << 24) | (r[o + 1] << 16) | (r[o + 2] << 8) | r[o + 3] : 0xFFFFFFFF;
    if (r.length < 24 || String.fromCharCodes(r.sublist(16, 20)) != 'MOBI') throw KindleError('This Kindle book is damaged (no header)');
    compression = u16(0);
    textLength = u32(4);
    textRecords = u16(8);
    encryption = u16(12);
    hlen = u32(20);
    encoding = u32(28);
    version = u32(36);
    final nameOff = u32(84), nameLen = u32(88);
    name = nameOff + nameLen <= r.length ? r.sublist(nameOff, nameOff + nameLen) : Uint8List(0);
    firstResource = u32(0x6C);
    huffOff = u32(0x70);
    huffCount = u32(0x74);
    final exthFlags = u32(0x80);
    extraFlags = hlen >= 0xE4 ? u16(0xF2) : 0;
    fdst = version >= 8 ? u32(0xC0) : 0xFFFFFFFF;
    ncx = hlen >= 0xF8 ? u32(0xF4) : 0xFFFFFFFF;
    frag = version >= 8 ? u32(0xF8) : 0xFFFFFFFF;
    skel = version >= 8 ? u32(0xFC) : 0xFFFFFFFF;
    final o = 16 + hlen;
    if (exthFlags != 0xFFFFFFFF && exthFlags & 0x40 != 0 && o + 12 <= r.length && String.fromCharCodes(r.sublist(o, o + 4)) == 'EXTH') {
      final count = u32(o + 8);
      var p = o + 12;
      for (var i = 0; i < count && p + 8 <= r.length; i++) {
        final t = u32(p), l = u32(p + 4);
        if (l < 8 || p + l > r.length) break;
        exth.putIfAbsent(t, () => []).add(r.sublist(p + 8, p + l));
        p += l;
      }
    }
  }
}

/// HUFF/CDIC decompression (older Mobipocket books).
class _Huff {
  final dict1 = <(int, bool, int)>[];
  final mincode = List<int>.filled(33, 0);
  final maxcode = List<int>.filled(33, 0);
  final dictionary = <(Uint8List, bool)>[];

  _Huff(List<Uint8List> recs) {
    final huff = recs.first;
    if (String.fromCharCodes(huff.sublist(0, 4)) != 'HUFF') throw KindleError('This Kindle book is damaged (HUFF)');
    final bd = ByteData.sublistView(huff);
    final off1 = bd.getUint32(8), off2 = bd.getUint32(12);
    for (var i = 0; i < 256; i++) {
      final v = bd.getUint32(off1 + i * 4, Endian.little);
      final codelen = v & 0x1f, term = v & 0x80 != 0;
      var max = v >> 8;
      if (codelen <= 8) max = ((max + 1) << (32 - codelen)) - 1;
      dict1.add((codelen, term, max));
    }
    final dict2 = [0, for (var i = 0; i < 64; i++) bd.getUint32(off2 + i * 4)];
    for (var codelen = 1; codelen <= 32; codelen++) {
      mincode[codelen] = dict2[codelen * 2 - 1] << (32 - codelen);
      maxcode[codelen] = ((dict2[codelen * 2] + 1) << (32 - codelen)) - 1;
    }
    for (final cdic in recs.skip(1)) {
      if (String.fromCharCodes(cdic.sublist(0, 4)) != 'CDIC') throw KindleError('This Kindle book is damaged (CDIC)');
      final cd = ByteData.sublistView(cdic);
      final phrases = cd.getUint32(8), bits = cd.getUint32(12);
      final n = (1 << bits) < phrases - dictionary.length ? (1 << bits) : phrases - dictionary.length;
      for (var i = 0; i < n; i++) {
        final off = cd.getUint16(16 + i * 2);
        final blen = cd.getUint16(16 + off);
        dictionary.add((Uint8List.sublistView(cdic, 18 + off, 18 + off + (blen & 0x7fff)), blen & 0x8000 != 0));
      }
    }
  }

  Uint8List unpack(Uint8List input) {
    var bitsleft = input.length * 8;
    final data = Uint8List(input.length + 8)..setRange(0, input.length, input);
    final bd = ByteData.sublistView(data);
    var pos = 0;
    var x = bd.getUint64(pos);
    var n = 32;
    final out = BytesBuilder(copy: false);
    while (true) {
      if (n <= 0) {
        if (pos + 12 > data.length) break;
        pos += 4;
        x = bd.getUint64(pos);
        n += 32;
      }
      final code = (x >> n) & 0xFFFFFFFF;
      var (codelen, term, max) = dict1[code >> 24];
      if (!term) {
        while (codelen < 32 && code < mincode[codelen]) {
          codelen++;
        }
        max = maxcode[codelen];
      }
      n -= codelen;
      bitsleft -= codelen;
      if (bitsleft < 0) break;
      final r = (max - code) >> (32 - codelen);
      if (r < 0 || r >= dictionary.length) break;
      var (slice, done) = dictionary[r];
      if (!done) {
        dictionary[r] = (Uint8List(0), true); // guards against loops while expanding
        slice = unpack(slice);
        dictionary[r] = (slice, true);
      }
      out.add(slice);
    }
    return out.takeBytes();
  }
}
