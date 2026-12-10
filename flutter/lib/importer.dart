import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart';
import 'package:xml/xml.dart';

import 'data.dart';
import 'mobi.dart';

// Turns a file the user owns (EPUB, PDF, CBZ, Kindle MOBI/AZW3, TXT or HTML) into a book on the shelf.
// Everything is stored under imports/bookN inside the app's own folder.
class Importer {
  static int _newId() => -(DateTime.now().millisecondsSinceEpoch ~/ 1000 % 2000000000);

  static Future<Ebook> importBytes(List<int> bytes, String fileName) async {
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
    for (final f in zip.files) {
      if (!f.isFile) continue;
      final norm = p.normalize(f.name);
      if (norm.startsWith('..') || p.isAbsolute(norm)) continue;
      final out = File(p.join(dir.path, norm));
      await out.parent.create(recursive: true);
      await out.writeAsBytes(f.content as List<int>);
    }
    String read(String r) => utf8.decode(File(p.join(dir.path, r)).readAsBytesSync(), allowMalformed: true);

    final container = XmlDocument.parse(read('META-INF/container.xml'));
    final opfPath = container.descendants.whereType<XmlElement>().firstWhere((e) => e.name.local == 'rootfile').getAttribute('full-path');
    if (opfPath == null) throw Exception('Broken EPUB (no package file)');
    final opfDir = p.dirname(opfPath) == '.' ? '' : p.dirname(opfPath);
    final opf = XmlDocument.parse(read(opfPath));
    final els = opf.descendants.whereType<XmlElement>().toList();
    final manifest = <String, (String, String)>{};
    final spine = <String>[];
    var title = '', author = '';
    String? coverId;
    for (final e in els) {
      switch (e.name.local) {
        case 'item':
          manifest[e.getAttribute('id') ?? ''] = (e.getAttribute('href') ?? '', e.getAttribute('properties') ?? '');
        case 'itemref':
          final r = e.getAttribute('idref');
          if (r != null) spine.add(r);
        case 'meta':
          if (e.getAttribute('name') == 'cover') coverId = e.getAttribute('content');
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
    for (final idref in spine) {
      final href = manifest[idref]?.$1;
      if (href == null) continue;
      final chapterRel = p.normalize(p.join(opfDir, Uri.decodeFull(href.split('#').first)));
      if (!File(p.join(dir.path, chapterRel)).existsSync()) continue;
      final html = read(chapterRel);
      final body = (bodyRe.firstMatch(html)?.group(1) ?? html).replaceAll(scriptRe, '');
      final chapterDir = p.dirname(chapterRel);
      final fixed = body.replaceAllMapped(attrRe, (m) {
        final v = m.group(2)!;
        if (v.isEmpty || v.startsWith('#') || v.contains(':')) return m.group(0)!;
        final target = p.normalize(p.join(chapterDir, Uri.decodeFull(v)));
        return '${m.group(1)}="${target.split('/').map(Uri.encodeComponent).join('/')}"';
      });
      sb.write("<section class='bw-chapter'>$fixed</section>");
    }
    sb.write('</body></html>');
    await File('${dir.path}/book.html').writeAsString(sb.toString());

    String? coverHref;
    for (final v in manifest.values) {
      if (v.$2.contains('cover-image')) coverHref = v.$1;
    }
    coverHref ??= coverId != null ? manifest[coverId]?.$1 : null;
    final cover = coverHref != null ? 'file:$rel/${p.normalize(p.join(opfDir, Uri.decodeFull(coverHref)))}' : '';
    return Ebook(id, title.isEmpty ? (fallbackName.isEmpty ? 'Untitled' : fallbackName) : title, author, cover, 'local:$rel/book.html');
  }
}
