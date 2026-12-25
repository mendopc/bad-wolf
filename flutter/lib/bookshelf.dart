import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter, HapticFeedback;

import 'catalog.dart';
import 'covers.dart';
import 'data.dart';
import 'library.dart';
import 'pages.dart';
import 'readlog.dart';
import 'screens.dart';
import 'stats.dart';
import 'ui.dart';

// ---------- books read: a bookshelf ----------
//
// Every spine is drawn here, in the colours of the book's own cover: one height for all, thicker for longer books, and
// one design per series. Tapping one takes it off the shelf and opens it to its stats.

const spineHeight = 184.0;
const _serif = TextStyle(fontFamily: 'Georgia', fontFamilyFallback: ['Noto Serif', 'serif', 'Roboto']);

/// How thick a book is: a page is a page, within reason. Books whose length isn't known get a middling one.
double spineWidth(int pages) => pages <= 0 ? 38 : (22 + pages / 17).clamp(30, 70).toDouble();

/// What the shelves are made of.
class ShelfLook {
  final String name;
  final Color back, backLow, top, mid, low, text;
  const ShelfLook(this.name, this.back, this.backLow, this.top, this.mid, this.low, this.text);
}

const shelfLooks = [
  ShelfLook('Dark wood', Color(0xFF150D08), Color(0xFF2B1C12), Color(0xFFA9774A), Color(0xFF7B5030), Color(0xFF46301D), Color(0xFFE9D3B4)),
  ShelfLook('Light wood', Color(0xFF4A3724), Color(0xFF6B5136), Color(0xFFE2C296), Color(0xFFC39B69), Color(0xFF8B6840), Color(0xFFF3E3CB)),
  ShelfLook('Black', Color(0xFF08090C), Color(0xFF14171D), Color(0xFF3A414D), Color(0xFF242932), Color(0xFF14171C), Color(0xFFDDE3EC)),
];

int get _lookAt => (Store.p.getInt('shelf_look') ?? 0).clamp(0, shelfLooks.length - 1).toInt();
ShelfLook get shelfLook => shelfLooks[_lookAt];

int _hash(String s) => s.codeUnits.fold(7, (h, c) => (h * 31 + c) & 0x3fffffff);
const _cloth = [Color(0xFF2F4F6F), Color(0xFF6F332B), Color(0xFF2F5F4B), Color(0xFF7A5524), Color(0xFF4B3E72), Color(0xFF703552), Color(0xFF2A5E68), Color(0xFF55552F)];

/// Any colour as book cloth: dark enough for light lettering, never garish.
Color asCloth(Color c) {
  final h = HSLColor.fromColor(c);
  return h.withSaturation(h.saturation < 0.08 ? h.saturation : h.saturation.clamp(0.25, 0.62).toDouble()).withLightness(h.lightness.clamp(0.2, 0.36).toDouble()).toColor();
}

Color spineColor(ReadBook b) => b.color != 0 ? Color(b.color) : _cloth[_hash(b.series.isEmpty ? b.title : b.series) % _cloth.length];

/// The colour a cover is mostly in, leaving out near-white and near-black unless there's nothing else.
Color? mainColor(List<int> rgba) {
  final weight = <int, double>{}, sum = <int, List<double>>{};
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final h = HSLColor.fromColor(Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]));
    final grey = h.saturation < 0.15 || h.lightness < 0.1 || h.lightness > 0.92;
    final k = grey ? 99 : h.hue ~/ 30;
    final w = grey ? 0.12 : 0.4 + h.saturation;
    weight[k] = (weight[k] ?? 0) + w;
    final s = sum[k] ??= [0, 0, 0, 0];
    for (var c = 0; c < 3; c++) {
      s[c] += rgba[i + c] * w;
    }
    s[3] += w;
  }
  if (weight.isEmpty) return null;
  final best = sum[weight.entries.reduce((a, b) => a.value >= b.value ? a : b).key]!;
  return Color.fromARGB(255, (best[0] / best[3]).round(), (best[1] / best[3]).round(), (best[2] / best[3]).round());
}

final _colorAsked = <String>{};

/// Works out the spine colours that aren't known yet, from the covers.
Future<bool> colorSpines(List<ReadBook> l) async {
  var changed = false;
  for (final b in l) {
    if (b.color != 0 || b.cover.isEmpty || !_colorAsked.add('${b.id}|${b.cover}')) continue;
    try {
      final f = b.cover.startsWith('http') ? await CoverFiles.get(b.cover) : File(Store.path(b.cover.substring(5)));
      if (f == null || !await f.exists()) continue;
      final codec = await ui.instantiateImageCodec(await f.readAsBytes(), targetWidth: 24);
      final img = (await codec.getNextFrame()).image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      codec.dispose();
      final c = data == null ? null : mainColor(data.buffer.asUint8List());
      if (c == null) continue;
      b.color = asCloth(c).toARGB32();
      changed = true;
    } catch (_) {}
  }
  if (changed) Log.save();
  return changed;
}

/// One book on the shelf, from the side.
class Spine extends StatelessWidget {
  final ReadBook b;
  const Spine(this.b, {super.key});

  @override
  Widget build(BuildContext context) {
    final w = spineWidth(b.pages);
    return SizedBox(
      width: w,
      height: spineHeight,
      child: MediaQuery.withNoTextScaling(
        child: CustomPaint(
          painter: _SpinePaint(spineColor(b), b.series.isEmpty ? 0 : 1 + _hash(seriesKey(b.series)) % 4),
          child: Stack(alignment: Alignment.center, children: [
            Positioned(
              top: 7,
              left: 2,
              right: 2,
              child: b.number == null
                  ? const SizedBox(height: 16)
                  : FittedBox(fit: BoxFit.scaleDown, child: Text(b.label.substring(1), style: _serif.copyWith(color: const Color(0xFFF6DFA9), fontSize: 14, height: 1.15, fontWeight: FontWeight.w700))),
            ),
            Positioned(top: 34, bottom: 34, left: 3, right: 3, child: RotatedBox(quarterTurns: 1, child: _SpineTitle(b.title))),
            Positioned(
              bottom: 7,
              child: Icon(b.format == 'audio' ? Icons.headphones : (b.format == 'ebook' ? Icons.phone_iphone : Icons.menu_book), size: 14, color: const Color(0xCCF6DFA9)),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The title along a spine, as large as fits: one line on a thin book, two or three on a thick one.
class _SpineTitle extends StatelessWidget {
  final String title;
  const _SpineTitle(this.title);

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        // "Percy Jackson: The Lightning Thief" and notes in brackets are too long for a spine: the part that names the book is enough.
        final t = title.replaceAll(RegExp(r'\s*[(\[][^)\]]*[)\]]\s*$'), '').trim();
        TextStyle at(double s) => _serif.copyWith(color: const Color(0xFFFFF4DF), fontSize: s, height: 1.12, fontWeight: FontWeight.w600);
        var size = 15.0, lines = 1;
        for (; size >= 9.5; size -= 0.5) {
          lines = math.max(1, (box.maxHeight / (size * 1.12)).floor()).clamp(1, 3);
          final p = TextPainter(text: TextSpan(text: t, style: at(size)), maxLines: lines, textAlign: TextAlign.center, textDirection: TextDirection.ltr)..layout(maxWidth: box.maxWidth);
          // A word broken in the middle would count as fitting: every word has to fit a line by itself.
          final word = t.split(' ').fold<double>(0, (m, w) {
            final q = TextPainter(text: TextSpan(text: w, style: at(size)), textDirection: TextDirection.ltr)..layout();
            final v = math.max(m, q.width);
            q.dispose();
            return v;
          });
          final ok = !p.didExceedMaxLines && word <= box.maxWidth;
          p.dispose();
          if (ok) break;
        }
        return Center(child: Text(t, maxLines: lines, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: at(math.max(size, 9.5))));
      });
}

class _SpinePaint extends CustomPainter {
  final Color c;
  final int design; // 0 a book on its own, 1 to 4 per series
  const _SpinePaint(this.c, this.design);

  @override
  void paint(Canvas canvas, Size s) {
    final r = RRect.fromRectAndCorners(Offset.zero & s, topLeft: const Radius.circular(3), topRight: const Radius.circular(3), bottomLeft: const Radius.circular(1), bottomRight: const Radius.circular(1));
    canvas.save();
    canvas.clipRRect(r);
    canvas.drawRRect(r, Paint()..color = c);
    final gold = Paint()
      ..color = const Color(0xB3EBCB86)
      ..strokeWidth = 1.4;
    void line(double y, [double inset = 0]) => canvas.drawLine(Offset(inset, y), Offset(s.width - inset, y), gold);
    final dark = Paint()..color = const Color(0x55000000);
    switch (design) {
      case 1: // double gold rules
        for (final y in [27.0, 31.0, s.height - 31, s.height - 27]) {
          line(y);
        }
      case 2: // a darker block at each end
        canvas.drawRect(Rect.fromLTWH(0, 0, s.width, 29), dark);
        canvas.drawRect(Rect.fromLTWH(0, s.height - 29, s.width, 29), dark);
        line(29);
        line(s.height - 29);
      case 3: // raised bands, like old leather
        for (final y in [27.0, s.height - 31]) {
          canvas.drawRect(Rect.fromLTWH(0, y + 4, s.width, 2.5), dark);
          canvas.drawRect(Rect.fromLTWH(0, y, s.width, 4), Paint()..color = Color.lerp(c, Colors.white, 0.22)!);
          line(y - 3);
        }
      case 4: // a gold frame
        canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTRB(3.5, 29, s.width - 3.5, s.height - 29), const Radius.circular(2)),
            Paint()
              ..color = const Color(0xB3EBCB86)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2);
      default:
        line(29, 5);
        line(s.height - 29, 5);
    }
    // Round like a real spine: lit left of the middle, dark at the edges.
    canvas.drawRect(
        Offset.zero & s,
        Paint()
          ..shader = ui.Gradient.linear(Offset.zero, Offset(s.width, 0), const [Color(0x8C000000), Color(0x33FFFFFF), Color(0x14FFFFFF), Color(0x1A000000), Color(0x99000000)], const [0, 0.2, 0.42, 0.66, 1]));
    canvas.drawRect(Rect.fromLTWH(0, 0, s.width, 1.5), Paint()..color = const Color(0x44FFFFFF));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SpinePaint old) => old.c != c || old.design != design;
}

/// The place of a book you haven't read, in a series where you've read others.
class _Gap extends StatelessWidget {
  final SeriesBook x;
  const _Gap(this.x);
  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _GapPaint(shelfLook.text.withValues(alpha: 0.34)),
        child: SizedBox(
          width: 30,
          height: spineHeight,
          child: Center(
              child: Text(x.number == null ? '?' : '${x.number == x.number!.roundToDouble() ? x.number!.round() : x.number}',
                  textScaler: TextScaler.noScaling, style: _serif.copyWith(color: shelfLook.text.withValues(alpha: 0.6), fontSize: x.number != null && x.number! >= 100 ? 12 : 15))),
        ),
      );
}

class _GapPaint extends CustomPainter {
  final Color c;
  const _GapPaint(this.c);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(2, 2, s.width - 4, s.height - 2), const Radius.circular(3)));
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, d + 5), p);
      }
    }
  }

  @override
  bool shouldRepaint(_GapPaint old) => old.c != c;
}

/// Holds up the end of a finished series.
class _Bookend extends StatelessWidget {
  const _Bookend();
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 34,
        height: spineHeight,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            width: 30,
            height: 78,
            margin: const EdgeInsets.only(left: 4),
            decoration: const BoxDecoration(
              borderRadius: BorderRadius.vertical(top: Radius.circular(15), bottom: Radius.circular(2)),
              gradient: LinearGradient(colors: [Color(0xFF8A6A22), Color(0xFFF2D27A), Color(0xFFB98D31), Color(0xFF6E5218)], stops: [0, 0.3, 0.65, 1]),
              boxShadow: [BoxShadow(color: Color(0x88000000), blurRadius: 5, offset: Offset(2, 1))],
            ),
            child: const Icon(Icons.emoji_events, size: 18, color: Color(0xFF4A3508)),
          ),
        ),
      );
}

class _WoodPaint extends CustomPainter {
  final ShelfLook look;
  final int seed;
  const _WoodPaint(this.look, this.seed);
  static const plank = 17.0;

  @override
  void paint(Canvas canvas, Size s) {
    final back = Rect.fromLTWH(0, 0, s.width, s.height - plank);
    canvas.drawRect(back, Paint()..shader = ui.Gradient.linear(back.topCenter, back.bottomCenter, [look.back, look.backLow]));
    // The shelf above throws a shadow, and so do the sides.
    canvas.drawRect(Rect.fromLTWH(0, 0, s.width, 18), Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, 18), const [Color(0x99000000), Color(0x00000000)]));
    canvas.drawRect(back, Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(s.width, 0), const [Color(0x77000000), Color(0x00000000), Color(0x00000000), Color(0x77000000)], const [0, 0.05, 0.95, 1]));
    final p = Rect.fromLTWH(0, s.height - plank, s.width, plank);
    canvas.drawRect(p, Paint()..shader = ui.Gradient.linear(p.topCenter, p.bottomCenter, [look.top, look.mid, look.low], const [0, 0.4, 1]));
    canvas.save();
    canvas.clipRect(p);
    final rnd = math.Random(seed);
    final grain = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (var i = 0; i < 7; i++) {
      final y = p.top + 2 + rnd.nextDouble() * (plank - 4), sway = rnd.nextDouble() * 3 - 1.5;
      grain.color = (i.isEven ? Colors.black : look.top).withValues(alpha: 0.12 + rnd.nextDouble() * 0.12);
      canvas.drawPath(
          Path()
            ..moveTo(0, y)
            ..cubicTo(s.width * 0.3, y + sway, s.width * 0.6, y - sway, s.width, y + sway),
          grain);
    }
    canvas.restore();
    canvas.drawRect(Rect.fromLTWH(0, p.top, s.width, 1), Paint()..color = const Color(0x55FFFFFF));
  }

  @override
  bool shouldRepaint(_WoodPaint old) => old.look != look || old.seed != seed;
}

// ---------- the page ----------

class BooksReadPage extends StatefulWidget {
  const BooksReadPage({super.key});
  @override
  State<BooksReadPage> createState() => _BooksReadPageState();
}

/// One line of the page: a shelf's name, or a shelf with things on it.
class _Line {
  final String title, sub;
  final bool whole;
  final List<Object> things; // ReadBook, SeriesBook (not read) or 'end'
  const _Line.name(this.title, this.sub, {this.whole = false}) : things = const [];
  const _Line.shelf(this.things)
      : title = '',
        sub = '',
        whole = false;
}

int _byPlace(ReadBook a, ReadBook b) {
  if (a.number != null && b.number != null && a.number != b.number) return a.number!.compareTo(b.number!);
  if ((a.number == null) != (b.number == null)) return a.number == null ? 1 : -1;
  return a.last != b.last ? a.last.compareTo(b.last) : a.title.compareTo(b.title);
}

class _BooksReadPageState extends State<BooksReadPage> {
  static int get _by => (Store.p.getInt('shelf_by') ?? 0).clamp(0, 2).toInt();
  static bool get _covers => Store.p.getBool('shelf_covers') ?? false;

  @override
  void initState() {
    super.initState();
    Log.tidy();
    _color();
    Log.fill().then((_) => _color());
  }

  Future<void> _color() async {
    if (await colorSpines(Log.all().toList()) && mounted) setState(() {});
  }

  /// The books in groups, each with its shelf's name, and what's missing from a series.
  List<(String, String, bool, List<Object>)> _groups(List<ReadBook> all) {
    String count(int n) => '$n ${n == 1 ? 'book' : 'books'}';
    if (_by == 1) {
      final years = {for (final b in all) b.year}.toList()..sort((a, b) => b.compareTo(a));
      return [
        for (final y in years)
          if (all.where((b) => b.year == y).toList() case final l) (y == 0 ? 'Date not known' : '$y', count(l.length), false, l..sort((a, b) => b.last.compareTo(a.last))),
      ];
    }
    final m = <String, List<ReadBook>>{}, alone = <ReadBook>[];
    for (final b in all) {
      final k = _by == 2 ? b.author.toLowerCase() : (b.series.isEmpty ? '' : seriesKey(b.series));
      k.isEmpty ? alone.add(b) : (m[k] ??= []).add(b);
    }
    final out = <(int, (String, String, bool, List<Object>))>[];
    for (final l in m.values) {
      final last = l.fold<int>(0, (n, b) => math.max(n, b.last));
      if (_by == 2) {
        l.sort((a, b) => a.series != b.series ? a.series.compareTo(b.series) : _byPlace(a, b));
        out.add((last, (l.first.author, count(l.length), false, l)));
        continue;
      }
      final name = l.first.series;
      final known = SeriesLists.of(name).where((x) => !isBoxSet(x.book.title)).toList();
      final gaps = known.where((x) => !Log.has(x.book.title, x.book.author, name) && !l.any((b) => b.number != null && b.number == x.number)).toList();
      if (l.length == 1 && known.length < 2) {
        alone.addAll(l); // the only one there is, as far as anyone knows: it doesn't need a shelf of its own
        continue;
      }
      final whole = known.isNotEmpty && gaps.isEmpty;
      final show = gaps.length <= 24 ? gaps : const <SeriesBook>[];
      double? at(Object x) => x is ReadBook ? x.number : (x as SeriesBook).number;
      final things = <Object>[...l..sort(_byPlace), ...show];
      if (things.every((x) => at(x) != null)) things.sort((a, b) => at(a)!.compareTo(at(b)!));
      out.add((last, (name, whole ? 'All ${l.length} read' : (known.isEmpty ? count(l.length) : '${l.length} of ${l.length + gaps.length} read'), whole, [...things, if (whole) 'end'])));
    }
    out.sort((a, b) => b.$1.compareTo(a.$1));
    alone.sort((a, b) => b.last.compareTo(a.last));
    return [for (final x in out) x.$2, if (alone.isNotEmpty) (out.isEmpty ? 'All books' : (_by == 2 ? 'Author not known' : 'Other books'), count(alone.length), false, alone)];
  }

  static double _wide(Object x) => x is ReadBook ? spineWidth(x.pages) + 1.5 : (x is SeriesBook ? 31.5 : 34);

  List<_Line> _lines(List<ReadBook> all, double width) {
    final out = <_Line>[];
    for (final (name, sub, whole, things) in _groups(all)) {
      out.add(_Line.name(name, sub, whole: whole));
      var row = <Object>[], used = 0.0;
      for (final x in things) {
        if (used + _wide(x) > width && row.isNotEmpty) {
          out.add(_Line.shelf(row));
          row = [];
          used = 0;
        }
        row.add(x);
        used += _wide(x);
      }
      if (row.isNotEmpty) out.add(_Line.shelf(row));
    }
    return out;
  }

  void _open(BuildContext at, ReadBook b, List<ReadBook> order) {
    HapticFeedback.selectionClick();
    final box = at.findRenderObject() as RenderBox?;
    final from = box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
    openBook(context, order, order.indexOf(b), from: from).then((_) {
      if (mounted) setState(() {});
    });
  }

  void _add() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddReadPage()));

  void _look() => showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            sheetHead('Shelves'),
            for (final (i, l) in shelfLooks.indexed)
              ListTile(
                leading: Container(width: 34, height: 24, decoration: BoxDecoration(borderRadius: BorderRadius.circular(5), gradient: LinearGradient(colors: [l.top, l.mid, l.low], begin: Alignment.topCenter, end: Alignment.bottomCenter))),
                title: Text(l.name, style: const TextStyle(color: C.text)),
                trailing: i == _lookAt ? const Icon(Icons.check, color: C.accent) : null,
                onTap: () {
                  Store.p.setInt('shelf_look', i);
                  Navigator.pop(ctx);
                  setState(() {});
                },
              ),
            const SizedBox(height: 10),
          ]),
        ),
      );

  Widget _gapped(SeriesBook x, String series) => Builder(
        builder: (c) => Semantics(
          button: true,
          label: '${x.book.title}, not read yet',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showModalBottomSheet<void>(
              context: context,
              builder: (ctx) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  sheetHead(x.book.title),
                  const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Align(alignment: Alignment.centerLeft, child: Text('Not on your shelf yet', style: TextStyle(color: C.muted)))),
                  ListTile(
                      leading: const Icon(Icons.check_circle_outline, color: C.accent),
                      title: const Text('I\u2019ve read this one', style: TextStyle(color: C.text)),
                      onTap: () {
                        Navigator.pop(ctx);
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditReadPage(draft: ReadBook(Log.newId(), x.book.title, x.book.author, series: series, number: x.number, cover: x.book.cover, own: true))));
                      }),
                  ListTile(
                      leading: const Icon(Icons.search, color: C.muted),
                      title: const Text('Find a copy', style: TextStyle(color: C.text)),
                      onTap: () {
                        Navigator.pop(ctx);
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => EbookDetail(x.book, series: series, number: x.number)));
                      }),
                  const SizedBox(height: 10),
                ]),
              ),
            ),
            child: Padding(padding: const EdgeInsets.only(right: 1.5), child: _Gap(x)),
          ),
        ),
      );

  Widget _shelf(_Line l, int seed, String series, List<ReadBook> order) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _WoodPaint(shelfLook, seed),
            child: Container(
              height: spineHeight + 14 + _WoodPaint.plank,
              padding: const EdgeInsets.fromLTRB(9, 0, 9, _WoodPaint.plank),
              alignment: Alignment.bottomLeft,
              child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final x in l.things)
                  if (x is ReadBook)
                    Builder(
                      builder: (c) => Semantics(
                        button: true,
                        label: '${x.title}${x.author.isEmpty ? '' : ' by ${x.author}'}',
                        excludeSemantics: true,
                        child: Pressable(onTap: () => _open(c, x, order), onLongPress: () => _edit(x), child: Padding(padding: const EdgeInsets.only(right: 1.5), child: Spine(x))),
                      ),
                    )
                  else if (x is SeriesBook)
                    _gapped(x, series)
                  else
                    const _Bookend(),
              ]),
            ),
          ),
        ),
      );

  void _edit(ReadBook b) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditReadPage(book: b)));

  Widget _head(List<ReadBook> all) {
    final pages = all.fold<int>(0, (n, b) => n + b.pages), time = all.fold<int>(0, (n, b) => n + b.time);
    Widget one(String big, String small) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(big, style: const TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.6))),
            Text(small, style: const TextStyle(color: C.muted, fontSize: 12.5)),
          ]),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [one('${all.length}', all.length == 1 ? 'book read' : 'books read'), one(grouped(pages), 'pages'), one(fmtDuration(time * 1000), 'on these books')]),
        const SizedBox(height: 14),
        GoalCard(onChanged: () => setState(() {})),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: Segments(const ['Series', 'Year', 'Author'], _by, (i) {
              Store.p.setInt('shelf_by', i);
              setState(() {});
            }),
          ),
          const SizedBox(width: 8),
          IconBox(_covers ? Icons.shelves : Icons.grid_view, tip: _covers ? 'Show the shelves' : 'Show covers', onTap: () {
            Store.p.setBool('shelf_covers', !_covers);
            setState(() {});
          }),
        ]),
        if (Log.lost > 0)
          Container(
            margin: const EdgeInsets.only(top: 14),
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            decoration: BoxDecoration(color: const Color(0xFF1D1810), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF3B2F14))),
            child: Row(children: [
              Expanded(
                  child: Text(
                      '${Log.lost == 1 ? 'A finished book was' : '${Log.lost} finished books were'} deleted before this shelf existed, so ${Log.lost == 1 ? 'its name is' : 'their names are'} gone. Tap + to add ${Log.lost == 1 ? 'it' : 'them'} back.',
                      style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.35))),
              IconButton(tooltip: 'Hide this', icon: const Icon(Icons.close, size: 18, color: C.muted), onPressed: () => setState(() => Log.lost = 0)),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: appChanged,
        builder: (context, _, __) {
          final all = Log.all();
          return Scaffold(
            appBar: AppBar(title: const Text('Books read'), actions: [
              IconButton(tooltip: 'Change the shelves', icon: const Icon(Icons.palette_outlined), onPressed: _look),
              IconButton(tooltip: 'Add a book you\u2019ve read', icon: const Icon(Icons.add), onPressed: _add),
            ]),
            body: LayoutBuilder(builder: (context, box) {
              final bottom = 32 + MediaQuery.paddingOf(context).bottom;
              if (all.isEmpty) {
                return ListView(children: [
                  _head(all),
                  EmptyNote(Icons.shelves, 'Your shelf is empty', 'Books you finish land here by themselves and stay, even when you delete them. Books you read somewhere else belong here too.',
                      action: PillButton('Add a book', primary: true, icon: Icons.add, onTap: _add)),
                ]);
              }
              if (_covers) return _coverView(all, box.maxWidth, bottom);
              final lines = _lines(all, box.maxWidth - 18);
              final order = [for (final l in lines) ...l.things.whereType<ReadBook>()];
              var name = '';
              final names = [for (final l in lines) l.things.isEmpty ? name = l.title : name];
              return ListView.builder(
                padding: EdgeInsets.only(bottom: bottom),
                itemCount: lines.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) return _head(all);
                  final l = lines[i - 1];
                  if (l.things.isNotEmpty) return _shelf(l, i, names[i - 1], order);
                  return _name(l.title, l.sub, l.whole);
                },
              );
            }),
          );
        },
      );

  Widget _name(String t, String sub, bool whole) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: Text(t, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -0.2))),
          const SizedBox(width: 10),
          Text(sub, style: TextStyle(color: whole ? C.amber : C.muted, fontSize: 13, fontWeight: whole ? FontWeight.w700 : FontWeight.w400)),
        ]),
      );

  Widget _coverView(List<ReadBook> all, double width, double bottom) {
    final groups = _groups(all);
    final order = [for (final g in groups) ...g.$4.whereType<ReadBook>()];
    final n = ((width - 32 + 12) / 116).floor().clamp(2, 8).toInt(), w = (width - 32 - 12 * (n - 1)) / n;
    return ListView.builder(
      padding: EdgeInsets.only(bottom: bottom),
      itemCount: groups.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) return _head(all);
        final (t, sub, whole, things) = groups[i - 1];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _name(t, sub, whole),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(spacing: 12, runSpacing: 14, children: [
              for (final b in things.whereType<ReadBook>())
                Builder(
                  builder: (c) => Pressable(
                    onTap: () => _open(c, b, order),
                    onLongPress: () => _edit(b),
                    child: SizedBox(
                      width: w,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Cover(b.cover, width: w, height: w * 1.5, radius: 10, audio: b.format == 'audio'),
                        const SizedBox(height: 6),
                        Text(b.number == null || _by != 0 ? b.title : '${b.label}  ${b.title}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13, height: 1.25, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ]);
      },
    );
  }
}

// ---------- a book taken off the shelf, open at its stats ----------

Future<void> openBook(BuildContext context, List<ReadBook> l, int i, {Rect? from}) => Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: const Color(0xE6050608),
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, __, ___) => OpenBookPage(l, i < 0 ? 0 : i, from: from),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    ));

class OpenBookPage extends StatefulWidget {
  final List<ReadBook> books;
  final int at;
  final Rect? from; // where its spine is on the screen
  const OpenBookPage(this.books, this.at, {super.key, this.from});
  @override
  State<OpenBookPage> createState() => _OpenBookPageState();
}

const _ink = Color(0xFF35271A), _faded = Color(0xFF7A6650), _paper = Color(0xFFF6EDDB), _paperEdge = Color(0xFFE4D7BD);

class _OpenBookPageState extends State<OpenBookPage> with TickerProviderStateMixin {
  late final _open = AnimationController(vsync: this, duration: const Duration(milliseconds: 1050));
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 620));
  late int _i = widget.at;
  bool _closing = false, _moved = false;
  ReadBook get b => widget.books[_i];
  bool get _still => Lite.of(context) || MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_open.value == 0 && !_open.isAnimating && !_closing) _still ? _open.value = 1 : _open.forward();
  }

  @override
  void dispose() {
    _open.dispose();
    _turn.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    if (!_still) await _open.animateBack(0, duration: const Duration(milliseconds: 620));
    if (mounted) Navigator.of(context).pop();
  }

  void _page(bool on) {
    if (_open.value < 1 || _turn.isAnimating) return;
    HapticFeedback.selectionClick();
    if (_still) {
      setState(() => _turn.value = on ? 1 : 0);
    } else {
      on ? _turn.forward() : _turn.reverse();
    }
  }

  void _go(int by) {
    if (_open.isAnimating) return;
    setState(() {
      _i = (_i + by) % widget.books.length;
      _moved = true;
      _turn.value = 0;
      _open.value = _still ? 1 : 0.34; // the next one starts closed, in the middle
    });
    if (!_still) _open.forward();
  }

  Future<void> _edit() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditReadPage(book: b)));
    if (!mounted) return;
    if (!Log.all().any((x) => x.id == b.id)) {
      Navigator.of(context).pop(); // taken off the shelf
    } else {
      setState(() {});
    }
  }

  void _get() {
    final e = Store.ebooks().where((x) => b.keys.contains('e${x.id}')).firstOrNull;
    final a = Store.library().where((x) => b.keys.contains('a${x.id}')).firstOrNull;
    if (e != null) return openItem(context, Item.e(e));
    if (a != null) return openItem(context, Item.a(a));
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => EbookDetail(Ebook(-_hash(b.id), b.title, b.author, b.cover, 'apple:0'), series: b.series, number: b.number)));
  }

  bool get _have => Store.ebooks().any((x) => b.keys.contains('e${x.id}')) || Store.library().any((x) => b.keys.contains('a${x.id}'));

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (did, _) {
          if (!did) _close();
        },
        child: Material(
          type: MaterialType.transparency,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close,
            child: SafeArea(
              child: LayoutBuilder(builder: (context, box) {
                final pw = math.min(math.min(box.maxWidth - 20, 620.0) / 2, (box.maxHeight - 190) / 1.66).clamp(90.0, 320.0).toDouble(), ph = pw * 1.66;
                return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  GestureDetector(
                    onTap: () {},
                    onHorizontalDragEnd: (d) {
                      final v = d.primaryVelocity ?? 0;
                      if (v.abs() > 150) _page(v < 0);
                    },
                    child: MediaQuery.withNoTextScaling(child: AnimatedBuilder(animation: Listenable.merge([_open, _turn]), builder: (context, _) => _book(pw, ph))),
                  ),
                  const SizedBox(height: 26),
                  FadeTransition(opacity: _open, child: GestureDetector(onTap: () {}, child: _buttons(pw * 2))),
                ]);
              }),
            ),
          ),
        ),
      );

  Widget _buttons(double w) => SizedBox(
        width: math.max(w, 300),
        child: Column(children: [
          AnimatedBuilder(
            animation: _turn,
            builder: (context, _) => Row(children: [
              IconBox(Icons.chevron_left, tip: 'The book before', onTap: widget.books.length < 2 ? null : () => _go(-1)),
              const SizedBox(width: 10),
              Expanded(child: PillButton(_turn.value > 0.5 ? 'Back to the stats' : 'Turn the page', icon: Icons.auto_stories, height: 44, onTap: () => _page(_turn.value < 0.5))),
              const SizedBox(width: 10),
              IconBox(Icons.chevron_right, tip: 'The next book', onTap: widget.books.length < 2 ? null : () => _go(1)),
            ]),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: PillButton('Edit', icon: Icons.edit, height: 44, onTap: _edit)),
            const SizedBox(width: 10),
            Expanded(child: PillButton(_have ? 'Open' : 'Get it again', icon: _have ? Icons.menu_book : Icons.search, height: 44, onTap: _get)),
            const SizedBox(width: 10),
            IconBox(Icons.close, tip: 'Put it back', onTap: _close),
          ]),
        ]),
      );

  Widget _book(double pw, double ph) {
    final v = _open.value;
    final fly = Curves.easeOutCubic.transform((v / 0.34).clamp(0.0, 1.0).toDouble());
    final o = v >= 1 ? 1.0 : Curves.easeInOutCubic.transform(((v - 0.34) / 0.66).clamp(0.0, 1.0).toDouble()); // the front cover
    final t = Curves.easeInOutCubic.transform(_turn.value); // the page
    // From its place on the shelf to the middle of the screen, unless it's the next one while a book is open.
    var shift = Offset.zero, scale = 1.0;
    final from = widget.from;
    if (from != null && !_moved && fly < 1) {
      final screen = MediaQuery.sizeOf(context);
      shift = (from.center - Offset(screen.width / 2, screen.height / 2 - 60)) * (1 - fly);
      scale = ui.lerpDouble((from.height / ph).clamp(0.2, 1.0), 1, fly)!;
    }
    Widget left(Widget child) => Positioned(left: 0, top: 0, width: pw, height: ph, child: child);
    Widget right(Widget child) => Positioned(left: pw, top: 0, width: pw, height: ph, child: child);
    return Transform.translate(
      offset: shift + Offset(-pw / 2 * (1 - o), 0),
      child: Transform.scale(
        scale: scale,
        child: SizedBox(
          width: pw * 2,
          height: ph + 6,
          child: Stack(clipBehavior: Clip.none, children: [
            // The boards of the cover stick out a little around the pages.
            if (o >= 1)
              Positioned(left: -4, top: -4, width: pw * 2 + 8, height: ph + 8, child: DecoratedBox(decoration: BoxDecoration(color: spineColor(b), borderRadius: BorderRadius.circular(6), boxShadow: const [BoxShadow(color: Color(0xCC000000), blurRadius: 26, offset: Offset(0, 14))])))
            else
              Positioned(left: pw, top: -4, width: pw + 4, height: ph + 8, child: DecoratedBox(decoration: BoxDecoration(color: spineColor(b), borderRadius: const BorderRadius.horizontal(right: Radius.circular(6)), boxShadow: const [BoxShadow(color: Color(0xCC000000), blurRadius: 22, offset: Offset(4, 12))]))),
            right(_leafSide(t > 0 ? _notes() : _stats(), rightSide: true)),
            if (o >= 1) left(_leafSide(t >= 1 ? _days() : _titlePage())),
            if (o >= 1 && t > 0 && t < 1) right(_leaf(t, pw, ph, _leafSide(_stats(), rightSide: true), _leafSide(_days()))),
            if (o < 1) right(_leaf(o, pw, ph, _front(pw, ph), _leafSide(_titlePage()))),
          ]),
        ),
      ),
    );
  }

  /// A page or cover part of the way over: [t] 0 lies right, 1 lies left.
  Widget _leaf(double t, double pw, double ph, Widget front, Widget back) {
    final a = t * math.pi, over = a > math.pi / 2;
    return Transform(
      alignment: Alignment.centerLeft,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 0.0011)
        ..rotateY(a),
      child: Stack(fit: StackFit.expand, children: [
        over ? Transform(alignment: Alignment.center, transform: Matrix4.rotationY(math.pi), child: back) : front,
        IgnorePointer(child: ColoredBox(color: Colors.black.withValues(alpha: 0.28 * math.sin(a).abs()))),
      ]),
    );
  }

  Widget _front(double pw, double ph) => ClipRRect(
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(2), right: Radius.circular(6)),
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(color: spineColor(b)),
          if (b.cover.isNotEmpty)
            Cover(b.cover, width: pw, height: ph, radius: 0)
          else
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(b.title, textAlign: TextAlign.center, maxLines: 6, overflow: TextOverflow.ellipsis, style: _serif.copyWith(color: const Color(0xFFFFF4DF), fontSize: 20, height: 1.2, fontWeight: FontWeight.w700)),
                const SizedBox(height: 14),
                Text(b.author, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: _serif.copyWith(color: const Color(0xFFF6DFA9), fontSize: 13)),
              ]),
            ),
          const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0x99000000), Color(0x33FFFFFF), Color(0x55000000), Color(0x00000000)], stops: [0, 0.035, 0.07, 0.12]))),
        ]),
      );

  /// One page of paper, darker towards the fold. What's on it is drawn at one size and scaled to the page.
  Widget _leafSide(Widget child, {bool rightSide = false}) => Container(
        decoration: BoxDecoration(
          borderRadius: rightSide ? const BorderRadius.horizontal(right: Radius.circular(4)) : const BorderRadius.horizontal(left: Radius.circular(4)),
          gradient: LinearGradient(
              begin: rightSide ? Alignment.centerLeft : Alignment.centerRight, end: rightSide ? Alignment.centerRight : Alignment.centerLeft, //
              colors: const [Color(0xFFB9A98B), Color(0xFFE6DAC1), _paper, _paper, _paperEdge], stops: const [0, 0.07, 0.2, 0.94, 1]),
        ),
        child: FittedBox(fit: BoxFit.contain, child: SizedBox(width: 190, height: 190 * 1.66, child: Padding(padding: EdgeInsets.fromLTRB(rightSide ? 18 : 14, 18, rightSide ? 13 : 18, 14), child: child))),
      );

  static TextStyle _t(double size, {Color color = _ink, FontWeight w = FontWeight.w400}) => _serif.copyWith(color: color, fontSize: size, height: 1.25, fontWeight: w);

  Widget _heading(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Text(t, style: _t(15, w: FontWeight.w700)), const SizedBox(height: 5), Container(height: 1, color: const Color(0x667A6650))]),
      );

  Widget _titlePage() => Column(children: [
        const Spacer(),
        Text(b.title, textAlign: TextAlign.center, maxLines: 5, overflow: TextOverflow.ellipsis, style: _t(b.title.length > 40 ? 16 : 19, w: FontWeight.w700)),
        Container(width: 40, height: 1.2, margin: const EdgeInsets.symmetric(vertical: 11), color: _faded),
        if (b.author.isNotEmpty) Text(b.author, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: _t(12.5)),
        if (b.series.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(b.number == null ? b.series : '${b.series}, book ${b.label.substring(1)}', textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: _t(11.5, color: _faded).copyWith(fontStyle: FontStyle.italic))),
        const Spacer(),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 1; i <= 5; i++)
            Semantics(
              button: true,
              label: 'Rate $i of 5',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => b.rating = b.rating == i ? 0 : i);
                  Log.save();
                },
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6), child: Icon(i <= b.rating ? Icons.star : Icons.star_border, size: 25, color: i <= b.rating ? const Color(0xFFC98A1B) : const Color(0xFFA5927A))),
              ),
            ),
        ]),
        Text(b.rating == 0 ? 'Tap a star to rate it' : 'Your rating', style: _t(10.5, color: _faded)),
        const SizedBox(height: 6),
      ]);

  Widget _fact(String a, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5.2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(a, style: _t(11.5, color: _faded)),
          const SizedBox(width: 6),
          Expanded(child: Text(v, textAlign: TextAlign.right, maxLines: 2, overflow: TextOverflow.ellipsis, style: _t(12, w: FontWeight.w700))),
        ]),
      );

  Widget _stats() {
    final time = b.time, took = b.took, days = b.byDay.length;
    final speed = b.format != 'audio' && time >= 900 && b.pages > 0 ? (b.pages * 3600 / time).round() : 0;
    final when = b.dates.where((d) => d > 0).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Your stats'),
      _fact('Finished', when.isEmpty ? 'Date not known' : niceDay(when.last)),
      _fact(b.format == 'audio' ? 'Listened' : 'Time', time == 0 ? 'Not tracked' : fmtDuration(time * 1000)),
      _fact('Pages', b.pages == 0 ? 'Not known' : grouped(b.pages)),
      _fact('Took', took == 0 ? 'Not tracked' : '$took ${took == 1 ? 'day' : 'days'}'),
      if (days > 0) _fact('Days with it', '$days'),
      if (speed > 0) _fact('Speed', '$speed pages an hour'),
      _fact('Read as', const {'ebook': 'Ebook', 'audio': 'Audiobook'}[b.format] ?? 'Paper book'),
      if (when.length > 1) _fact('Times read', '${when.length}'),
      const Spacer(),
      Align(alignment: Alignment.bottomRight, child: Text('1', style: _t(10, color: _faded))),
    ]);
  }

  Widget _days() {
    final d = b.byDay.entries.toList()..sort((a, x) => a.key.compareTo(x.key));
    final l = d.length > 14 ? d.sublist(d.length - 14) : d;
    final most = d.fold<int>(1, (m, e) => math.max(m, e.value));
    final best = d.where((e) => e.value == most).firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Day by day'),
      if (l.isEmpty) ...[
        const Spacer(),
        Icon(Icons.auto_stories, size: 30, color: _faded.withValues(alpha: 0.6)),
        const SizedBox(height: 10),
        Text(b.own && b.keys.isEmpty ? 'You read this one somewhere else, so its days weren\u2019t counted.' : 'Read before the app counted time for each book.', textAlign: TextAlign.center, style: _t(11.5, color: _faded)),
        const Spacer(flex: 2),
      ] else ...[
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final e in l)
              Expanded(
                child: FractionallySizedBox(
                  heightFactor: (e.value / most).clamp(0.03, 1.0).toDouble(),
                  child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 1.2),
                      constraints: const BoxConstraints(maxWidth: 16),
                      decoration: BoxDecoration(color: e.value == most ? const Color(0xFFC98A1B) : const Color(0xFF8C6B45), borderRadius: const BorderRadius.vertical(top: Radius.circular(2)))),
                ),
              ),
          ]),
        ),
        Container(height: 1, color: _faded),
        const SizedBox(height: 4),
        Row(children: [
          Text(niceDay(DateTime.parse(l.first.key).millisecondsSinceEpoch, year: false), style: _t(10, color: _faded)),
          const Spacer(),
          if (l.length > 1) Text(niceDay(DateTime.parse(l.last.key).millisecondsSinceEpoch, year: false), style: _t(10, color: _faded)),
        ]),
        const SizedBox(height: 8),
        if (best != null) Text('Most in a day: ${fmtDuration(most * 1000)}, ${niceDay(DateTime.parse(best.key).millisecondsSinceEpoch, year: false)}', style: _t(11)),
        if (d.length > l.length) Text('The last ${l.length} of ${d.length} days.', style: _t(10, color: _faded)),
      ],
      const SizedBox(height: 4),
      Text('2', style: _t(10, color: _faded)),
    ]);
  }

  Widget _notes() {
    final marks = [for (final k in b.keys) if (k.startsWith('e')) ...Store.bookmarks(int.tryParse(k.substring(1)) ?? 0)].length;
    final when = b.dates.where((d) => d > 0).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Your notes'),
      Expanded(
        child: b.note.isEmpty
            ? Text('Nothing written yet. Tap Edit to add what you thought of it.', style: _t(11.5, color: _faded).copyWith(fontStyle: FontStyle.italic))
            : SingleChildScrollView(child: Text(b.note, style: _t(12))),
      ),
      if (marks > 0) _fact('Bookmarks', '$marks'),
      if (when.length > 1) ...[
        Text('Read on', style: _t(11, color: _faded)),
        Text(when.reversed.take(4).map((d) => niceDay(d)).join('\n'), style: _t(11)),
      ],
      Align(alignment: Alignment.bottomRight, child: Text('3', style: _t(10, color: _faded))),
    ]);
  }
}

// ---------- add and edit ----------

/// Finds a book you read somewhere else, so its cover, author, pages and series fill themselves in.
class AddReadPage extends StatefulWidget {
  const AddReadPage({super.key});
  @override
  State<AddReadPage> createState() => _AddReadPageState();
}

class _AddReadPageState extends State<AddReadPage> {
  final _q = TextEditingController();
  CatalogSearch? _s;

  @override
  void dispose() {
    _s?.dispose();
    _q.dispose();
    super.dispose();
  }

  void _search() {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final old = _s;
    setState(() => _s = CatalogSearch(q)..addListener(_changed));
    old?.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _edit(ReadBook b) => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => EditReadPage(draft: b)));

  @override
  Widget build(BuildContext context) {
    final s = _s, l = s?.books ?? const <CatBook>[];
    return Scaffold(
      appBar: AppBar(title: const Text('Add a book you\u2019ve read')),
      body: ListView(padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + MediaQuery.paddingOf(context).bottom), children: [
        TextField(
          controller: _q,
          autofocus: true,
          autocorrect: false,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(hintText: 'Title or author', prefixIcon: const Icon(Icons.search, color: C.muted), suffixIcon: IconButton(tooltip: 'Search', icon: const Icon(Icons.arrow_forward, color: C.accent), onPressed: _search)),
        ),
        const SizedBox(height: 10),
        PillButton('Type it in myself', icon: Icons.edit, onTap: () => _edit(ReadBook(Log.newId(), _q.text.trim(), '', own: true))),
        const SizedBox(height: 12),
        if (s != null && s.pending > 0) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator(minHeight: 3)),
        if (s != null && s.pending == 0 && l.isEmpty) const EmptyNote(Icons.search_off, 'Nothing found', 'Try fewer words, or type the book in yourself.'),
        for (final c in l)
          InkWell(
            onTap: () => _edit(ReadBook(Log.newId(), Meta.clean(c.title), mainAuthor(c.author), series: c.series, number: c.number?.toDouble(), cover: c.e.cover, pages: c.pages, own: true)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                coverWithCheck(Item.e(c.e), width: 50, height: 75, radius: 8, mark: true),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, height: 1.25, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 3),
                    Text([if (c.author.isNotEmpty) c.author, if (c.series.isNotEmpty) '${c.series}${c.number == null ? '' : ' #${c.number}'}', if (c.pages > 0) '${c.pages} pages'].join('  \u00b7  '),
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
                  ]),
                ),
                const Icon(Icons.add_circle_outline, color: C.accent),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Every detail of a book on the shelf. [draft] is a new one that isn't on it yet.
class EditReadPage extends StatefulWidget {
  final ReadBook? book, draft;
  const EditReadPage({super.key, this.book, this.draft});
  @override
  State<EditReadPage> createState() => _EditReadPageState();
}

class _EditReadPageState extends State<EditReadPage> {
  late final ReadBook b = widget.book ?? widget.draft!;
  bool get _new => widget.book == null;
  static String _num(double? n) => n == null ? '' : (n == n.roundToDouble() ? '${n.round()}' : '$n');
  late final _title = TextEditingController(text: b.title), _author = TextEditingController(text: b.author), _series = TextEditingController(text: b.series);
  late final _number = TextEditingController(text: _num(b.number)), _pages = TextEditingController(text: b.pages == 0 ? '' : '${b.pages}'), _note = TextEditingController(text: b.note);
  late final _hours = TextEditingController(text: b.time == 0 ? '' : _short(b.time));
  late final String _hoursWas;
  late String _format = b.format, _cover = b.cover;
  late int _rating = b.rating;
  late List<int> _dates = [for (final d in b.dates) if (d > 0) d];
  late bool _known = !_new && _dates.isEmpty ? false : true;
  String _error = '';

  static String _short(int secs) {
    final h = secs / 3600;
    return h == h.roundToDouble() ? '${h.round()}' : h.toStringAsFixed(1);
  }

  @override
  void initState() {
    super.initState();
    _hoursWas = _hours.text;
    if (_new && _dates.isEmpty) _dates = [DateTime.now().millisecondsSinceEpoch];
  }

  @override
  void dispose() {
    for (final c in [_title, _author, _series, _number, _pages, _note, _hours]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _date([int? i]) async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: i == null ? now : DateTime.fromMillisecondsSinceEpoch(_dates[i]), firstDate: DateTime(1930), lastDate: now, helpText: 'When did you finish it?');
    if (d == null || !mounted) return;
    setState(() {
      final at = DateTime(d.year, d.month, d.day, 12).millisecondsSinceEpoch;
      _dates = [for (var k = 0; k < _dates.length; k++) if (k != i) _dates[k], at]..sort();
      _known = true;
    });
  }

  void _save() {
    final t = _title.text.trim();
    if (t.isEmpty) return setState(() => _error = 'Give the book a title first');
    double? dbl(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));
    final series = _series.text.trim(), number = dbl(_number);
    if (t != b.title || _author.text.trim() != b.author || series != b.series || number != b.number || _cover != b.cover) b.own = true;
    b
      ..title = t
      ..author = _author.text.trim()
      ..series = series
      ..number = series.isEmpty ? null : number
      ..pages = int.tryParse(_pages.text.trim()) ?? 0
      ..note = _note.text.trim()
      ..format = _format
      ..rating = _rating
      ..dates = _known ? (_dates.toList()..sort()) : [0];
    if (_cover != b.cover) {
      b.cover = _cover;
      b.color = 0;
    }
    if (_hours.text.trim() != _hoursWas) {
      final h = dbl(_hours) ?? 0;
      b.typed = h > 0;
      if (h > 0) b.secs = (h * 3600).round();
    }
    if (_new) {
      final twin = Log.all().where((x) => Log.same(x, b.title, b.author, b.number)).firstOrNull;
      if (twin != null) {
        // The same book again is another time you read it, not a second spine.
        twin.dates = {...twin.dates.where((d) => d > 0), ...b.dates.where((d) => d > 0)}.toList()..sort();
        if (twin.dates.isEmpty) twin.dates = [0];
        if (b.rating > 0) twin.rating = b.rating;
        if (b.note.isNotEmpty && !twin.note.contains(b.note)) twin.note = [twin.note, b.note].where((x) => x.isNotEmpty).join('\n\n');
        if (twin.pages == 0) twin.pages = b.pages;
        Log.save();
        toast(context, 'It was on your shelf already. I added the date to it.');
      } else {
        Log.add(b);
        toast(context, '${b.title} is on your shelf');
      }
      if (Log.lost > 0) Log.lost = Log.lost - 1;
    } else {
      Log.save();
    }
    refreshApp();
    Navigator.of(context).pop();
    Log.fill();
    colorSpines(Log.all().toList()).then((c) {
      if (c) refreshApp();
    });
  }

  Future<void> _remove() async {
    if (!await confirm(context, 'Take it off your shelf?', '${b.title}\n\nIts dates, rating and notes go too, and it stops counting in your stats. You can\u2019t undo this.')) return;
    Log.remove(b);
    refreshApp();
    if (mounted) Navigator.of(context).pop();
  }

  Widget _field(TextEditingController c, String label, {bool number = false, int lines = 1, String? hint, bool decimal = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          maxLines: lines == 1 ? 1 : null,
          minLines: lines,
          keyboardType: number ? TextInputType.numberWithOptions(decimal: decimal) : (lines > 1 ? TextInputType.multiline : TextInputType.text),
          inputFormatters: number ? [FilteringTextInputFormatter.allow(RegExp(decimal ? r'[0-9.,]' : r'[0-9]'))] : null,
          textCapitalization: number ? TextCapitalization.none : (lines > 1 ? TextCapitalization.sentences : TextCapitalization.words),
          onChanged: (_) => _error.isEmpty ? null : setState(() => _error = ''),
          decoration: InputDecoration(labelText: label, hintText: hint),
        ),
      );

  Widget _label(String t) => Padding(padding: const EdgeInsets.fromLTRB(2, 10, 0, 8), child: Text(t, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(_new ? 'Add to your shelf' : 'Edit book'), actions: [TextButton(onPressed: _save, child: const Text('Save', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)))]),
        body: ListView(padding: EdgeInsets.fromLTRB(16, 10, 16, 32 + MediaQuery.paddingOf(context).bottom), children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Column(children: [
              Cover(_cover, width: 92, height: 138, radius: 10, audio: _format == 'audio'),
              TextButton(
                  onPressed: () async {
                    final c = await pickCover(context, _title.text.trim(), _author.text.trim(), audio: _format == 'audio');
                    if (c != null && mounted) setState(() => _cover = c);
                  },
                  child: const Text('Change')),
            ]),
            const SizedBox(width: 14),
            Expanded(child: Column(children: [_field(_title, 'Title'), _field(_author, 'Author')])),
          ]),
          if (_error.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error, style: const TextStyle(color: C.red, fontSize: 13.5))),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 5, child: _field(_series, 'Series')),
            const SizedBox(width: 10),
            Expanded(flex: 3, child: _field(_number, 'Number', number: true, decimal: true)),
          ]),
          _label('Read as'),
          Segments(const ['Paper', 'Ebook', 'Audiobook'], const ['paper', 'ebook', 'audio'].indexOf(_format).clamp(0, 2).toInt(), (i) => setState(() => _format = const ['paper', 'ebook', 'audio'][i])),
          const SizedBox(height: 14),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _field(_pages, 'Pages', number: true)),
            const SizedBox(width: 10),
            Expanded(child: _field(_hours, 'Hours', number: true, decimal: true)),
          ]),
          _label('When you finished it'),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (_known)
              for (final (i, d) in _dates.indexed)
                InputChip(
                  label: Text(niceDay(d), style: const TextStyle(color: C.text)),
                  onPressed: () => _date(i),
                  deleteIconColor: C.muted,
                  onDeleted: () => setState(() {
                    _dates = [for (var k = 0; k < _dates.length; k++) if (k != i) _dates[k]];
                    _known = _dates.isNotEmpty;
                  }),
                ),
            if (!_known) const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Text('Date not known', style: TextStyle(color: C.muted))),
            ActionChip(avatar: const Icon(Icons.add, size: 18, color: C.accent), label: Text(_known ? 'Read again' : 'Add a date', style: const TextStyle(color: C.text)), onPressed: _date),
          ]),
          _label('Your rating'),
          Row(children: [
            for (var i = 1; i <= 5; i++)
              IconButton(tooltip: '$i of 5', icon: Icon(i <= _rating ? Icons.star : Icons.star_border, size: 32, color: i <= _rating ? C.amber : C.muted), onPressed: () => setState(() => _rating = _rating == i ? 0 : i)),
          ]),
          _label('Your notes'),
          _field(_note, 'What did you think of it?', lines: 4),
          const SizedBox(height: 4),
          PillButton(_new ? 'Put it on the shelf' : 'Save', primary: true, onTap: _save),
          if (!_new) ...[
            const SizedBox(height: 10),
            TextButton(onPressed: _remove, child: const Text('Take it off the shelf', style: TextStyle(color: C.red))),
          ],
          const SizedBox(height: 8),
          const Text('Hours you type count for this book. Your total reading time and streak only count what the app measured.', style: TextStyle(color: C.muted, fontSize: 13, height: 1.4)),
        ]),
      );
}
