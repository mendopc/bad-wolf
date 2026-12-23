import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart';
import 'package:xml/xml.dart';

import 'data.dart';
import 'mobi.dart';

/// "Chapter%201.xhtml" -> "Chapter 1.xhtml". A stray % that isn't a code ("100%.jpg") is left alone.
String plainPath(String s) {
  try {
    return Uri.decodeFull(s);
  } catch (_) {
    return s;
  }
}

/// Reads a book's own XML, also when it isn't quite right: a bare "&" ("Orbit & Co"), web page codes like &nbsp;, or
/// something before the first tag.
XmlDocument looseXml(String s) {
  try {
    return XmlDocument.parse(s);
  } catch (_) {
    var t = s.replaceAll('\u0000', '');
    final from = t.indexOf('<');
    if (from > 0) t = t.substring(from);
    t = t.replaceAll(RegExp(r'<!DOCTYPE[^>\[]*(\[[\s\S]*?\])?\s*>', caseSensitive: false), '');
    t = t.replaceAll(RegExp(r'&(?!(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)'), '&amp;');
    t = t.replaceAll(RegExp(r'[\u0001-\u0008\u000b\u000c\u000e-\u001f]'), '');
    try {
      return XmlDocument.parse(t);
    } catch (_) {
      // Still broken somewhere: keep the parts that matter, one tag at a time.
      final out = StringBuffer('<package>');
      for (final m in RegExp(r'<(?:\w+:)?(item|itemref|rootfile|meta)\b[^<>]*?/?>|<(?:\w+:)?(title|creator)\b[^<>]*>([^<]*)</', caseSensitive: false).allMatches(t)) {
        if (m[2] != null) {
          out.write('<${m[2]!.toLowerCase()}>${m[3]}</${m[2]!.toLowerCase()}>');
          continue;
        }
        final had = <String>{};
        out.write('<${m[1]!.toLowerCase()}');
        for (final a in RegExp(r'''\s([\w-]+)\s*=\s*("[^"<]*"|'[^'<]*')''').allMatches(m[0]!)) {
          if (had.add(a[1]!)) out.write(' ${a[1]}=${a[2]}');
        }
        out.write('/>');
      }
      return XmlDocument.parse('$out</package>');
    }
  }
}

// Turns a file the user owns (EPUB, PDF, CBZ, Kindle MOBI/AZW3, TXT or HTML) into a book on the shelf.
// Everything is stored under imports/bookN inside the app's own folder.
class Importer {
  static int _lastId = 0;
  // Ids come from the clock, but two books imported in the same second must never share one.
  static int _newId() {
    var id = -(DateTime.now().millisecondsSinceEpoch ~/ 1000 % 2000000000);
    if (_lastId != 0 && id >= _lastId) id = _lastId - 1;
    _lastId = id;
    return id;
  }

  static Future<Ebook> importBytes(List<int> bytes, String fileName) async {
    final e = await _importBytes(bytes, fileName);
    try {
      // Many file names carry the series: "The Blood Traitor (The Prison Healer, #3) -- Lynette Noni -- ..."
      final h = SeriesHint.parse(p.basenameWithoutExtension(fileName));
      if (h != null && Store.ownSeries(e.id) == null) Store.setOwnSeries(e.id, h.series, h.number);
    } catch (_) {}
    return e;
  }

  static Future<Ebook> _importBytes(List<int> bytes, String fileName) async {
    if (bytes.length < 4) throw Exception('That file is empty');
    final head = String.fromCharCodes(bytes.take(4));
    // Turn file names like Harry_Potter_and_the_Book.pdf into a readable title.
    final baseName = Meta.clean(p.basenameWithoutExtension(fileName));
    if (head.startsWith('PK')) {
      final zip = ZipDecoder().decodeBytes(bytes);
      if (zip.findFile('META-INF/container.xml') != null) return _epub(zip, baseName);
      return _comic(zip, baseName);
    }
    if (head == '%PDF') return _pdf(bytes, baseName);
    if (Mobi.isMobi(bytes)) {
      // Kindle book: turn it into an EPUB in the background (big books take a moment), then import that.
      final files = await Isolate.run(() => Mobi.toEpubFiles(bytes));
      final zip = Archive();
      files.forEach((name, data) => zip.addFile(ArchiveFile(name, data.length, data)));
      return _epub(zip, baseName);
    }
    final magic = String.fromCharCodes(bytes.take(8));
    if (magic.startsWith('TPZ') || magic.startsWith('CONT') || magic.contains('DRMION')) {
      throw Exception("That's a Kindle KFX or Topaz book, which Bad Wolf can't open. Pick an EPUB, AZW3 or MOBI copy.");
    }
    final sample = bytes.take(4000);
    if (sample.where((b) => b == 0).length > 4) throw Exception("Bad Wolf can't open that kind of file");
    return _text(utf8.decode(bytes, allowMalformed: true), baseName, fileName.toLowerCase().contains('.htm'));
  }

  static Future<Ebook> importFile(String path) async => importBytes(await File(path).readAsBytes(), p.basename(path));

  static Future<(int, String, Directory)> _newDir() async {
    final id = _newId();
    final rel = 'imports/book${-id}';
    final dir = Directory(Store.path(rel));
    await dir.create(recursive: true);
    return (id, rel, dir);
  }

  static Future<Ebook> _pdf(List<int> bytes, String name) async {
    final (id, rel, dir) = await _newDir();
    final file = File('${dir.path}/book.pdf');
    await file.writeAsBytes(bytes);
    var cover = '';
    try {
      final doc = await PdfDocument.openFile(file.path);
      final page = await doc.getPage(1);
      final img = await page.render(width: 400, height: 400 * page.height / page.width, format: PdfPageImageFormat.png, backgroundColor: '#FFFFFF');
      await page.close();
      await doc.close();
      if (img != null) {
        await File('${dir.path}/cover.png').writeAsBytes(img.bytes);
        cover = 'file:$rel/cover.png';
      }
    } catch (_) {}
    return Ebook(id, name.isEmpty ? 'Untitled' : name, '', cover, 'pdf:$rel/book.pdf');
  }

  static Future<Ebook> _comic(Archive zip, String name) async {
    final (id, rel, dir) = await _newDir();
    final images = zip.files.where((f) => f.isFile && RegExp(r'\.(jpe?g|png|webp|gif)$', caseSensitive: false).hasMatch(f.name)).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    if (images.isEmpty) {
      await dir.delete(recursive: true);
      throw Exception('That zip has no EPUB or comic pages in it');
    }
    var i = 0;
    for (final f in images) {
      final ext = p.extension(f.name).toLowerCase();
      await File('${dir.path}/${(i++).toString().padLeft(5, '0')}$ext').writeAsBytes(f.content as List<int>);
    }
    final first = (await dir.list().toList()).whereType<File>().map((f) => p.basename(f.path)).toList()..sort();
    return Ebook(id, name.isEmpty ? 'Untitled' : name, '', 'file:$rel/${first.first}', 'cbz:$rel');
  }

  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  static Future<Ebook> _text(String text, String name, bool isHtml) async {
    final (id, rel, dir) = await _newDir();
    final looksHtml = isHtml || RegExp(r'<(html|body|p|div)[\s>]', caseSensitive: false).hasMatch(text.substring(0, text.length.clamp(0, 3000).toInt()));
    String body;
    if (looksHtml) {
      body = RegExp(r'<body[^>]*>([\s\S]*)</body>', caseSensitive: false).firstMatch(text)?.group(1) ?? text;
      body = body.replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), '');
    } else {
      body = text.split(RegExp(r'\r?\n\s*\r?\n')).map((para) => '<p>${_esc(para.trim()).replaceAll('\n', ' ')}</p>').join('\n');
    }
    await File('${dir.path}/book.html')
        .writeAsString("<!DOCTYPE html><html><head><meta charset='utf-8'><title>${_esc(name)}</title></head><body>$body</body></html>");
    return Ebook(id, name.isEmpty ? 'Untitled' : name, '', '', 'local:$rel/book.html');
  }

  static Future<Ebook> _epub(Archive zip, String fallbackName) async {
    final (id, rel, dir) = await _newDir();
    final names = [for (final f in zip.files) f.name];
    for (final f in zip.files) {
      if (!f.isFile) continue;
      // Some zips list a folder (like META-INF) as an empty entry without the trailing slash: that is a folder, not a file.
      if (!f.name.endsWith('/') && names.any((n) => n.startsWith('${f.name}/'))) continue;
      final norm = p.normalize(f.name);
      if (norm.startsWith('..') || p.isAbsolute(norm)) continue;
      final out = File(p.join(dir.path, norm));
      var up = out.parent;
      while (up.path.length > dir.path.length) {
        if (FileSystemEntity.typeSync(up.path) == FileSystemEntityType.file) File(up.path).deleteSync(); // a stray file where a folder belongs
        up = up.parent;
      }
      try {
        await out.parent.create(recursive: true);
        await out.writeAsBytes(f.content as List<int>);
      } catch (x) {
        // One damaged picture or font doesn't cost you the book. A damaged chapter is left out, and said so.
        Problems.add('Import', '${f.name} in $fallbackName is damaged and was left out: $x');
      }
    }
    // Files are looked up the way the book writes them, else ignoring capitals: some books get those wrong.
    final byLower = {for (final n in names) p.normalize(n).toLowerCase(): p.normalize(n)};
    String at(String r) => File(p.join(dir.path, r)).existsSync() ? r : (byLower[r.toLowerCase()] ?? r);
    String read(String r) => utf8.decode(File(p.join(dir.path, r)).readAsBytesSync(), allowMalformed: true);

    String? opfPath;
    try {
      opfPath = looseXml(read(at('META-INF/container.xml'))).descendants.whereType<XmlElement>().where((e) => e.name.local == 'rootfile').firstOrNull?.getAttribute('full-path');
    } catch (_) {}
    if (opfPath != null) opfPath = at(p.normalize(plainPath(opfPath)));
    if (opfPath == null || !File(p.join(dir.path, opfPath)).existsSync()) opfPath = names.where((n) => n.toLowerCase().endsWith('.opf')).map(p.normalize).firstOrNull;
    if (opfPath == null) throw Exception('Broken EPUB (no package file)');
    final opfDir = p.dirname(opfPath) == '.' ? '' : p.dirname(opfPath);
    final opf = looseXml(read(opfPath));
    final els = opf.descendants.whereType<XmlElement>().toList();
    final manifest = <String, (String, String)>{};
    final spine = <String>[];
    var title = '', author = '';
    String? coverId;
    var calSeries = '';
    double? calIndex;
    for (final e in els) {
      switch (e.name.local) {
        case 'item':
          manifest[e.getAttribute('id') ?? ''] = (e.getAttribute('href') ?? '', e.getAttribute('properties') ?? '');
        case 'itemref':
          final r = e.getAttribute('idref');
          if (r != null) spine.add(r);
        case 'meta':
          final mn = e.getAttribute('name');
          if (mn == 'cover') coverId = e.getAttribute('content');
          // The series, as Calibre (name/content) or EPUB 3 (property) write it.
          if (mn == 'calibre:series') calSeries = (e.getAttribute('content') ?? '').trim();
          if (mn == 'calibre:series_index') calIndex = double.tryParse((e.getAttribute('content') ?? '').trim());
          if (e.getAttribute('property') == 'belongs-to-collection' && calSeries.isEmpty) calSeries = e.innerText.trim();
          if (e.getAttribute('property') == 'group-position') calIndex ??= double.tryParse(e.innerText.trim());
        case 'title':
          if (title.isEmpty) title = e.innerText.trim();
        case 'creator':
          if (author.isEmpty) author = e.innerText.trim();
      }
    }
    if (spine.isEmpty) throw Exception('Broken EPUB (no chapters)');

    final bodyRe = RegExp(r'<body[^>]*>([\s\S]*)</body>', caseSensitive: false);
    final scriptRe = RegExp(r'<script[\s\S]*?</script>', caseSensitive: false);
    final attrRe = RegExp(r'(src|xlink:href)="([^"]*)"');
    final sb = StringBuffer("<!DOCTYPE html><html><head><meta charset='utf-8'><title>${_esc(title)}</title></head><body>");
    var chapters = 0;
    for (final idref in spine) {
      final href = manifest[idref]?.$1;
      if (href == null) continue;
      final chapterRel = at(p.normalize(p.join(opfDir, plainPath(href.split('#').first))));
      if (!File(p.join(dir.path, chapterRel)).existsSync()) continue;
      final html = read(chapterRel);
      final body = (bodyRe.firstMatch(html)?.group(1) ?? html).replaceAll(scriptRe, '');
      final chapterDir = p.dirname(chapterRel);
      final fixed = body.replaceAllMapped(attrRe, (m) {
        final v = m.group(2)!;
        if (v.isEmpty || v.startsWith('#') || v.contains(':')) return m.group(0)!;
        final target = p.normalize(p.join(chapterDir, plainPath(v)));
        return '${m.group(1)}="${target.split('/').map(Uri.encodeComponent).join('/')}"';
      });
      sb.write("<section class='bw-chapter'>$fixed</section>");
      chapters++;
    }
    if (chapters == 0) throw Exception('none of its chapters could be read');
    sb.write('</body></html>');
    await File('${dir.path}/book.html').writeAsString(sb.toString());

    String? coverHref;
    for (final v in manifest.values) {
      if (v.$2.contains('cover-image')) coverHref = v.$1;
    }
    coverHref ??= coverId != null ? manifest[coverId]?.$1 : null;
    final cover = coverHref != null ? 'file:$rel/${p.normalize(p.join(opfDir, plainPath(coverHref)))}' : '';
    if (calSeries.isNotEmpty) Store.setOwnSeries(id, calSeries, null, exact: calIndex);
    return Ebook(id, title.isEmpty ? (fallbackName.isEmpty ? 'Untitled' : fallbackName) : title, author, cover, 'local:$rel/book.html');
  }
}

/// Splits an EPUB that holds several books into one book each, cutting where the book's own table of contents starts
/// each known title. Returns null unless every cut falls cleanly at the start of a chapter file.
Future<List<Ebook>?> splitOmnibus(Ebook e, List<String> titles) async {
  if (!e.url.startsWith('local:') || !e.url.endsWith('/book.html')) return null;
  final path = Store.path(e.url.substring(6));
  final dir = path.substring(0, path.lastIndexOf('/'));
  final refs = Chapters.read(dir).$1;
  if (refs.length < 2) return null;
  String norm(String s) =>
      (Meta.words(s.replaceAll(RegExp(r'^\s*(book|part|volume)\s+\w+\s*[:.\-\u2013]\s*', caseSensitive: false), '')).toList()..sort()).join(' ');
  final want = {for (final t in titles) norm(t): t};
  final cuts = <(int, String)>[];
  var last = -1;
  for (final r in refs) {
    final t = want[norm(r.label)];
    if (t == null || cuts.any((c) => c.$2 == t)) continue;
    if (r.frag.isNotEmpty) return null; // starts mid-file: can't cut cleanly
    if (r.section <= last) continue;
    cuts.add((r.section, t));
    last = r.section;
  }
  return _writeParts(e, path, dir, cuts);
}

const _ordWords = {'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10};
const _roman = {'i': 1, 'ii': 2, 'iii': 3, 'iv': 4, 'v': 5, 'vi': 6, 'vii': 7, 'viii': 8, 'ix': 9, 'x': 10};

/// Splits an omnibus whose table of contents lists its books as a numbered run with one prefix ("Wool 1", "Wool 2"...,
/// "Part One", "Part Two"...). Only when the run is 1..n with no gaps, each entry starts a file of the book, and the
/// prefix is a word from the download's name (or the count matches a range in the name like "01-05").
Future<List<Ebook>?> splitNumbered(Ebook e, String downloadName) async {
  if (!e.url.startsWith('local:') || !e.url.endsWith('/book.html')) return null;
  final path = Store.path(e.url.substring(6));
  final dir = path.substring(0, path.lastIndexOf('/'));
  final refs = Chapters.read(dir).$1;
  if (refs.length < 2) return null;
  final nameWords = Meta.words(downloadName).toSet();
  final range = RegExp(r'(\d{1,2})\s*[-\u2013]\s*(\d{1,2})').firstMatch(downloadName);
  final rangeN = range == null ? null : (int.parse(range.group(2)!) - int.parse(range.group(1)!) + 1);
  final re = RegExp(r"^\s*([A-Za-z][A-Za-z' ]*?)\s*[#.]?\s*(\d{1,2}|[A-Za-z]+)\b(.*)$");
  const notBooks = {'chapter', 'ch', 'section', 'scene', 'act', 'page', 'track', 'part', 'episode'};
  final groups = <String, List<(ChapterRef, int)>>{};
  for (final r in refs) {
    final m = re.firstMatch(r.label.replaceAll('\u2019', "'"));
    if (m == null) continue;
    final prefix = m.group(1)!.trim().toLowerCase();
    final raw = m.group(2)!.toLowerCase();
    final n = int.tryParse(raw) ?? _ordWords[raw] ?? _roman[raw];
    if (n == null || prefix.isEmpty || prefix.split(' ').length > 3) continue;
    groups.putIfAbsent(prefix, () => []).add((r, n));
  }
  List<(ChapterRef, int)>? best;
  for (final g in groups.entries) {
    final l = g.value;
    if (l.length < 2 || l.length > 15) continue;
    if (g.key == 'chapter' || g.key == 'ch') continue;
    // numbers run 1..n (or 0..n) in order, each a start of a file, files increasing
    var ok = true;
    for (var i = 0; i < l.length; i++) {
      if (l[i].$2 != l.first.$2 + i || l[i].$1.frag.isNotEmpty || (i > 0 && l[i].$1.section <= l[i - 1].$1.section)) ok = false;
    }
    if (!ok || l.first.$2 > 1) continue;
    final inName = g.key.split(' ').any(nameWords.contains);
    final countOk = rangeN != null && rangeN == l.length;
    if (!(inName || countOk) || (notBooks.contains(g.key) && !countOk)) continue;
    if (best == null || l.length > best.length) best = l;
  }
  if (best == null) return null;
  String tidy(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return _writeParts(e, path, dir, [for (final x in best) (x.$1.section, tidy(x.$1.label))]);
}

Future<List<Ebook>?> _writeParts(Ebook e, String path, String dir, List<(int, String)> cuts) async {
  if (cuts.length < 2) return null;
  const marker = "<section class='bw-chapter'>";
  final html = File(path).readAsStringSync();
  final parts = html.split(marker);
  if (parts.length - 1 <= cuts.last.$1) return null;
  final head = parts.first;
  final secs = [
    for (var i = 1; i < parts.length; i++) i == parts.length - 1 ? parts[i].replaceFirst(RegExp(r'</body>\s*</html>\s*$'), '') : parts[i],
  ];
  final rel = e.url.substring(6, e.url.lastIndexOf('/'));
  final out = <Ebook>[];
  for (var i = 0; i < cuts.length; i++) {
    final from = i == 0 ? 0 : cuts[i].$1;
    final to = i + 1 < cuts.length ? cuts[i + 1].$1 : secs.length;
    final b = StringBuffer(head);
    for (var s = from; s < to && s < secs.length; s++) {
      b.write(marker);
      b.write(secs[s]);
    }
    b.write('</body></html>');
    final name = 'book_${i + 1}.html';
    await File('$dir/$name').writeAsString(b.toString());
    out.add(Ebook(Importer._newId(), cuts[i].$2, e.author, '', 'local:$rel/$name'));
  }
  return out;
}

/// A short description of an EPUB's contents list, for the problems log when a file can't be split.
String tocSummary(Ebook e) {
  try {
    if (!e.url.startsWith('local:') || !e.url.endsWith('/book.html')) return 'not an EPUB the app can read';
    final path = Store.path(e.url.substring(6));
    final dir = path.substring(0, path.lastIndexOf('/'));
    final (refs, total) = Chapters.read(dir);
    final b = StringBuffer('Contents list: ${refs.length} entries found of $total. ');
    for (final r in refs.take(40)) {
      final l = r.label.length > 40 ? r.label.substring(0, 40) : r.label;
      b.write('"$l" file ${r.section}${r.frag.isEmpty ? '' : ' #${r.frag}'}; ');
    }
    return b.toString();
  } catch (x) {
    return "couldn't read its contents list: $x";
  }
}

/// One entry of a book's own table of contents.
class ChapterRef {
  final String label;
  final int section; // which chapter file of the book, in reading order
  final String frag; // id inside that file ('' = its start)
  final int level; // 1 = top level
  const ChapterRef(this.label, this.section, this.frag, this.level);
}

/// Reads the table of contents the book itself carries (EPUB 3 nav or EPUB 2 NCX). Nothing is guessed: if the book has
/// none, or it can't be read, the list is empty. [total] counts every entry the book lists, found or not.
class Chapters {
  static (List<ChapterRef>, int) read(String dir) {
    try {
      return _read(dir);
    } catch (_) {
      return (const <ChapterRef>[], 0);
    }
  }

  static (List<ChapterRef>, int) _read(String dir) {
    String rd(String r) => utf8.decode(File(p.join(dir, r)).readAsBytesSync(), allowMalformed: true);
    final container = XmlDocument.parse(rd('META-INF/container.xml'));
    final opfPath = container.descendants.whereType<XmlElement>().firstWhere((e) => e.name.local == 'rootfile').getAttribute('full-path');
    if (opfPath == null) return (const <ChapterRef>[], 0);
    final opfDir = p.dirname(opfPath) == '.' ? '' : p.dirname(opfPath);
    final opf = XmlDocument.parse(rd(opfPath));
    final manifest = <String, XmlElement>{};
    final spine = <String>[];
    String? ncxId;
    for (final e in opf.descendants.whereType<XmlElement>()) {
      switch (e.name.local) {
        case 'item':
          manifest[e.getAttribute('id') ?? ''] = e;
        case 'itemref':
          final r = e.getAttribute('idref');
          if (r != null) spine.add(r);
        case 'spine':
          ncxId = e.getAttribute('toc');
      }
    }
    // The same numbering the importer uses when it joins the chapter files into one page.
    final index = <String, int>{};
    var n = 0;
    for (final idref in spine) {
      final href = manifest[idref]?.getAttribute('href');
      if (href == null) continue;
      final rel = p.normalize(p.join(opfDir, Uri.decodeFull(href.split('#').first)));
      if (!File(p.join(dir, rel)).existsSync()) continue;
      index.putIfAbsent(rel, () => n);
      n++;
    }

    (List<ChapterRef>, int) collect(List<(String, String, int)> raw, String baseDir) {
      final out = <ChapterRef>[];
      for (final (label, href, level) in raw) {
        if (label.isEmpty || href.isEmpty) continue;
        final parts = href.split('#');
        if (parts.first.isEmpty) continue;
        final i = index[p.normalize(p.join(baseDir, Uri.decodeFull(parts.first)))];
        if (i == null) continue;
        final frag = parts.length > 1 ? Uri.decodeFull(parts[1]) : '';
        if (out.isNotEmpty && out.last.section == i && out.last.frag == frag) continue;
        out.add(ChapterRef(label, i, frag, level));
      }
      return (out, raw.length);
    }

    String clean(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

    // EPUB 3: <nav epub:type="toc">
    (List<ChapterRef>, int) fromNav() {
      XmlElement? item;
      for (final e in manifest.values) {
        if ((e.getAttribute('properties') ?? '').split(' ').contains('nav')) item = e;
      }
      final href = item?.getAttribute('href');
      if (href == null) return (const <ChapterRef>[], 0);
      final navRel = p.normalize(p.join(opfDir, Uri.decodeFull(href.split('#').first)));
      final doc = XmlDocument.parse(rd(navRel));
      XmlElement? toc;
      for (final e in doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'nav')) {
        final t = e.attributes.where((a) => a.name.local == 'type').map((a) => a.value).join(' ');
        if (t.split(' ').contains('toc')) toc = e;
      }
      if (toc == null) return (const <ChapterRef>[], 0);
      final raw = <(String, String, int)>[];
      for (final a in toc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'a')) {
        final level = a.ancestors.whereType<XmlElement>().where((e) => e.name.local == 'ol').length;
        raw.add((clean(a.innerText), a.getAttribute('href') ?? '', level < 1 ? 1 : level));
      }
      return collect(raw, p.dirname(navRel) == '.' ? '' : p.dirname(navRel));
    }

    // EPUB 2: toc.ncx
    (List<ChapterRef>, int) fromNcx() {
      XmlElement? item = ncxId != null ? manifest[ncxId] : null;
      for (final e in manifest.values) {
        if (e.getAttribute('media-type') == 'application/x-dtbncx+xml') item ??= e;
      }
      final href = item?.getAttribute('href');
      if (href == null) return (const <ChapterRef>[], 0);
      final ncxRel = p.normalize(p.join(opfDir, Uri.decodeFull(href.split('#').first)));
      final doc = XmlDocument.parse(rd(ncxRel));
      final raw = <(String, String, int)>[];
      for (final np in doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'navPoint')) {
        XmlElement? text;
        for (final c in np.children.whereType<XmlElement>()) {
          if (c.name.local == 'navLabel') text = c.descendants.whereType<XmlElement>().where((e) => e.name.local == 'text').firstOrNull;
        }
        XmlElement? content;
        for (final c in np.children.whereType<XmlElement>()) {
          if (c.name.local == 'content') content = c;
        }
        final level = np.ancestors.whereType<XmlElement>().where((e) => e.name.local == 'navPoint').length + 1;
        raw.add((clean(text?.innerText ?? ''), content?.getAttribute('src') ?? '', level));
      }
      return collect(raw, p.dirname(ncxRel) == '.' ? '' : p.dirname(ncxRel));
    }

    var best = (const <ChapterRef>[], 0);
    for (final f in [fromNav, fromNcx]) {
      try {
        final r = f();
        if (r.$1.length > best.$1.length) best = r;
      } catch (_) {}
    }
    return best;
  }
}
