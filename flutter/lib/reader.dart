import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdfx/pdfx.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'comfort.dart';
import 'data.dart';
import 'importer.dart';
import 'pdftoc.dart';
import 'readerjs.dart';
import 'sync.dart';
import 'ui.dart';

// Reading choices shared by the reader and the Reading settings.
const readerSpacings = [('Tight', '1.35'), ('Normal', '1.6'), ('Loose', '1.9')];
// The name, what the page asks for, and the lettering inside the app ('' for the phone's own). A book remembers its font by
// the place in this list: new ones go at the end.
const readerFonts = [
  ('Serif', 'Georgia,serif', 'Georgia'),
  ('Sans', 'Roboto,Helvetica,Arial,sans-serif', ''),
  ('Literata', 'Literata,Georgia,serif', 'Literata'),
  ('Bitter', 'Bitter,Georgia,serif', 'Bitter'),
  ('Merriweather', 'Merriweather,Georgia,serif', 'Merriweather'),
  ('Atkinson', 'Atkinson,Helvetica,Arial,sans-serif', 'Atkinson'),
  ('OpenDyslexic', 'OpenDyslexic,Helvetica,Arial,sans-serif', 'OpenDyslexic'),
];
const fontWords = ['Classic book lettering', 'Plain, like the rest of the app', 'Made for reading on screens', 'Sturdy, with thicker strokes', 'Wide and a little bold', 'Letters that are hard to mix up', 'Heavier at the bottom, for dyslexia'];

/// Text in one of the reading fonts, for a preview.
TextStyle fontStyle(int i, TextStyle s) {
  final f = readerFonts[i % readerFonts.length].$3;
  return f.isEmpty ? s : s.copyWith(fontFamily: f, fontFamilyFallback: const ['Times New Roman', 'serif']);
}

/// Every reading font by name, each written in itself.
class FontList extends StatelessWidget {
  final int picked;
  final ValueChanged<int> onPick;
  const FontList(this.picked, this.onPick, {super.key});
  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, f) in readerFonts.indexed)
          Semantics(
            button: true,
            selected: i == picked,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onPick(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(f.$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: fontStyle(i, TextStyle(color: i == picked ? C.accent : C.text, fontSize: 18, height: 1.3))),
                      Text(fontWords[i], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                    ]),
                  ),
                  if (i == picked) const Icon(Icons.check_circle, color: C.accent, size: 22),
                ]),
              ),
            ),
          ),
      ]);
}
const readerMargins = [('Narrow', 12), ('Normal', 22), ('Wide', 36)];
const pageModes = ['Screen pages', 'Print pages', 'Match print'];
Future<void> openReader(BuildContext context, Ebook e, {bool showBookmarks = false}) {
  Store.addEbook(e);
  Store.markOpened(e.id);
  Widget page;
  if (e.url.startsWith('pdf:')) {
    page = PdfReader(e);
  } else if (e.url.startsWith('cbz:')) {
    page = ComicReader(e);
  } else {
    page = EpubReader(e, showBookmarks: showBookmarks);
  }
  return Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)).then((_) {
    refreshApp();
    // The reader saves your place as it closes: look again a moment later so the Home tiles never show a stale count.
    Future.delayed(const Duration(milliseconds: 700), refreshApp);
  });
}

bool isMarked(Ebook e, double frac, int total) {
  final span = (total - 1).clamp(1, 1 << 30).toInt();
  return Store.bookmarks(e.id).any((m) => (m * span - frac * span).abs() < 0.5);
}

void toggleMark(BuildContext context, Ebook e, double frac, int total) {
  final span = (total - 1).clamp(1, 1 << 30).toInt();
  final marks = Store.bookmarks(e.id);
  if (isMarked(e, frac, total)) {
    Store.setBookmarks(e.id, marks.where((m) => (m * span - frac * span).abs() >= 0.5).toList());
    toast(context, 'Bookmark removed');
  } else {
    Store.setBookmarks(e.id, [...marks, frac]);
    toast(context, 'Bookmarked');
  }
}

Future<void> showBookmarks(BuildContext context, Ebook e, int total, void Function(double) jump) async {
  final marks = Store.bookmarks(e.id);
  if (marks.isEmpty) {
    toast(context, 'No bookmarks yet. Tap Bookmark at the top to mark a page.');
    return;
  }
  await showModalBottomSheet(
    context: context,
    backgroundColor: C.panel,
    builder: (ctx) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        const Padding(
            padding: EdgeInsets.all(16), child: Text('Bookmarks', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold))),
        for (final m in marks)
          ListTile(
            leading: const Icon(Icons.bookmark, color: C.accent),
            title: Text(total > 1 ? 'Page ${(m * (total - 1)).round() + 1} of $total' : '${(m * 100).round()}%',
                style: const TextStyle(color: Colors.white)),
            onTap: () {
              Navigator.pop(ctx);
              jump(m);
            },
          ),
        ListTile(
          leading: const Icon(Icons.delete_outline, color: C.muted),
          title: const Text('Clear all bookmarks', style: TextStyle(color: C.muted)),
          onTap: () {
            Store.setBookmarks(e.id, []);
            Navigator.pop(ctx);
          },
        ),
      ]),
    ),
  );
}

/// The book's chapters (label, level, page), opened at the one you're in.
void showChapterSheet(BuildContext context, List<(String, int, int)> list, int page, void Function(int page) go) {
  var current = 0;
  for (var i = 0; i < list.length; i++) {
    if (list[i].$3 <= page) current = i;
  }
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.sizeOf(ctx).height * 0.75,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        sheetHead('Chapters'),
        Expanded(
          child: ListView.builder(
            controller: ScrollController(initialScrollOffset: ((current - 2) * 52.0).clamp(0, double.infinity).toDouble()),
            itemExtent: 52,
            itemCount: list.length,
            itemBuilder: (_, i) {
              final c = list[i];
              final on = i == current;
              return ListTile(
                contentPadding: EdgeInsets.only(left: 20 + (c.$2 - 1).clamp(0, 4) * 16.0, right: 20),
                title: Text(c.$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.text, fontSize: 15, fontWeight: on ? FontWeight.w700 : FontWeight.w400)),
                trailing: Text('${c.$3 + 1}', style: const TextStyle(color: C.muted)),
                onTap: () {
                  Navigator.pop(ctx);
                  go(c.$3);
                },
              );
            },
          ),
        ),
      ]),
    ),
  );
}

// Top and bottom bars that slide in when the top or middle of a page is tapped. Only what you need while reading: how the page
// looks is behind Look.
class ReaderChrome extends StatefulWidget {
  final Ebook book;
  final bool visible;
  final String chapter, place, note;
  final double position; // 0..1
  final ValueChanged<double> onSeek;
  final bool marked;
  final VoidCallback onMark, onBookmarks, onLook;
  final VoidCallback? onChapters, onBack, onListen; // null: this book has none, or there's nowhere to go back to
  const ReaderChrome({
    super.key,
    required this.book,
    required this.visible,
    required this.chapter,
    required this.place,
    this.note = '',
    required this.position,
    required this.onSeek,
    required this.marked,
    required this.onMark,
    required this.onBookmarks,
    required this.onLook,
    this.onChapters,
    this.onBack,
    this.onListen,
  });

  @override
  State<ReaderChrome> createState() => _ReaderChromeState();
}

class _ReaderChromeState extends State<ReaderChrome> {
  double? dragging;

  Widget _tool(IconData icon, String name, VoidCallback? go) => Expanded(
        child: Semantics(
          button: true,
          enabled: go != null,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: go,
            child: Opacity(
              opacity: go == null ? 0.35 : 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, color: C.text, size: 23),
                  const SizedBox(height: 4),
                  FittedBox(fit: BoxFit.scaleDown, child: Text(name, maxLines: 1, style: const TextStyle(color: C.text, fontSize: 12.5, fontWeight: FontWeight.w600))),
                ]),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    const barColor = Color(0xF512161D);
    const line = BorderSide(color: C.stroke);
    final small = [
      if (Stats.timeLeft(widget.book.id) case final ms?) 'About ${fmtDuration(ms)} left',
      if (widget.note.isNotEmpty) widget.note,
    ].join('  \u00b7  ');
    return IgnorePointer(
      ignoring: !widget.visible,
      child: AnimatedOpacity(
        opacity: widget.visible ? 1 : 0,
        duration: Duration(milliseconds: Power.saving ? 0 : 160),
        child: Column(children: [
          Container(
            decoration: const BoxDecoration(color: barColor, border: Border(bottom: line)),
            padding: EdgeInsets.fromLTRB(4, MediaQuery.of(context).padding.top + 4, 4, 6),
            child: Row(children: [
              IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.of(context).maybePop()),
              Expanded(
                  child: Text(widget.book.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
              IconButton(
                  tooltip: Power.saving ? 'Battery saver is on' : 'Battery saver',
                  isSelected: Power.saving,
                  icon: Icon(Power.saving ? Icons.battery_saver : Icons.battery_std, color: Power.saving ? C.accent : Colors.white),
                  onPressed: () => setState(() {
                        setBatterySaver(!Power.saving, reading: true);
                        stayAwake(true);
                      })),
              IconButton(tooltip: 'Night: warmth and dimming', icon: Icon(Icons.nightlight_round, color: Comfort.warmth > 0 || Comfort.dim > 0 ? const Color(0xFFF0A445) : Colors.white), onPressed: () => showNightSheet(context)),
              IconButton(tooltip: widget.marked ? 'Remove the bookmark' : 'Bookmark this page', icon: Icon(widget.marked ? Icons.bookmark : Icons.bookmark_border, color: widget.marked ? C.accent : Colors.white), onPressed: widget.onMark),
            ]),
          ),
          const Spacer(),
          Container(
            decoration: const BoxDecoration(color: barColor, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
            padding: EdgeInsets.fromLTRB(14, 14, 14, MediaQuery.of(context).padding.bottom + 6),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(children: [
                  Expanded(child: Text(widget.chapter.isEmpty ? 'Page' : widget.chapter, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w700))),
                  const SizedBox(width: 12),
                  Text(widget.place, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600)),
                ]),
              ),
              if (small.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(8, 3, 8, 0), child: Text(small, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5))),
              Semantics(
                label: 'Page',
                child: Slider(
                  value: (dragging ?? widget.position).clamp(0.0, 1.0).toDouble(),
                  onChanged: (v) => setState(() => dragging = v),
                  onChangeEnd: (v) {
                    setState(() => dragging = null);
                    widget.onSeek(v);
                  },
                ),
              ),
              if (widget.onListen case final go?)
                Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 6), child: SizedBox(width: double.infinity, child: PillButton('Listen from here', icon: Icons.headphones, height: 42, onTap: go))),
              Row(children: [
                if (widget.onChapters != null) _tool(Icons.format_list_bulleted, 'Chapters', widget.onChapters),
                _tool(Icons.bookmarks_outlined, 'Bookmarks', widget.onBookmarks),
                _tool(Icons.undo, 'Go back', widget.onBack),
                _tool(Icons.text_format, 'Look', widget.onLook),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// How the page looks, over the lower part of the screen: the page above shows every change right away.
void showLook(BuildContext context, List<Widget> Function(VoidCallback again) rows) => unawaited(showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      barrierColor: Colors.transparent,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.6),
          child: SafeArea(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                sheetHead('Look'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows(() {
                    if (c.mounted) set(() {});
                  })),
                ),
              ]),
            ),
          ),
        ),
      ),
    ));

/// A name with its control next to it, or above it when the phone's text is large.
class LookRow extends StatelessWidget {
  final String name;
  final Widget child;
  const LookRow(this.name, this.child, {super.key});
  @override
  Widget build(BuildContext context) {
    final t = Text(name, style: const TextStyle(color: C.muted, fontSize: 14, fontWeight: FontWeight.w600));
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: MediaQuery.textScalerOf(context).scale(14) > 17
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [t, const SizedBox(height: 6), child])
          : Row(children: [SizedBox(width: 76, child: t), Expanded(child: child)]),
    );
  }
}

/// Every page colour at once; a tap picks it.
class ThemeDots extends StatelessWidget {
  final bool onlyDark;
  const ThemeDots({super.key, this.onlyDark = false});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Comfort.changed,
        builder: (_, __) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(children: [
            for (final (i, t) in readerThemes.indexed)
              if (!onlyDark || Store.isDarkTheme(i))
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == Comfort.theme,
                    label: '${t.$1} page',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Comfort.pick(i),
                      child: SizedBox(
                        height: 46,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: hexColor(t.$2), shape: BoxShape.circle, border: Border.all(color: i == Comfort.theme ? C.accent : const Color(0xFF3A4555), width: i == Comfort.theme ? 3 : 1)),
                            child: ExcludeSemantics(child: Text('A', textScaler: TextScaler.noScaling, style: TextStyle(color: hexColor(t.$3), fontSize: 16, fontWeight: FontWeight.w700))),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
          ]),
        ),
      );
}

class BrightnessRow extends StatefulWidget {
  const BrightnessRow({super.key});
  @override
  State<BrightnessRow> createState() => _BrightnessRowState();
}

class _BrightnessRowState extends State<BrightnessRow> {
  void _set(double v) {
    setState(() => Store.brightness = v);
    applyBrightness(v);
  }

  @override
  Widget build(BuildContext context) {
    final b = Store.brightness;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LookRow(
        'Brightness',
        Row(children: [
          Expanded(child: Slider(value: (b < 0 ? 0.5 : b).clamp(0.01, 1.0).toDouble(), min: 0.01, onChanged: _set)),
          TextButton(onPressed: () => _set(-1), child: Text(b < 0 ? 'Auto \u2713' : 'Auto', style: TextStyle(color: b < 0 ? C.accent : C.text))),
        ]),
      ),
      if (b >= 0.75) Text('Brightness is locked at ${(b * 100).round()}%. Auto follows your phone and uses less battery.', style: const TextStyle(color: Color(0xFFE8A33D), fontSize: 12.5)),
    ]);
  }
}

// ---------- EPUB, HTML and online Gutenberg books ----------

class EpubReader extends StatefulWidget {
  final Ebook book;
  final bool showBookmarks;
  const EpubReader(this.book, {super.key, this.showBookmarks = false});
  @override
  State<EpubReader> createState() => _EpubReaderState();
}

class _EpubReaderState extends State<EpubReader> {
  static const spacings = readerSpacings;
  static const fonts = readerFonts;

  late final WebViewController web;
  int page = 0, total = 1;
  bool menu = false;
  String printLabel = '', printLast = '';
  int target = 0; // printed page count used by Match print
  double? fitted; // text size that matches the printed book
  bool fitAsked = false;
  bool marksShown = false;
  DateTime lastTurn = DateTime.now();

  // The page stays covered until the layout is right and the last page is open, so the unfinished first layout
  // (wrong dimensions, stretched cover) is never seen. A layout that came out the same last time shows at once.
  bool _ready = false;
  final DateTime _opened = DateTime.now();
  Timer? _revealT, _capT;
  Size _scr = Size.zero;
  void _reveal() {
    if (_ready || !mounted) return;
    setState(() => _ready = true);
  }

  // The book's own table of contents, with each chapter's page on this screen. Empty (and no button) unless the
  // book has one and nearly all of it could be matched to the text.
  List<ChapterRef> _toc = const [];
  int _tocTotal = 0;
  List<(String, int, int)> chapterList = const []; // label, level, page

  Ebook get e => widget.book;

  // Each book keeps its own text size, font, spacing, margins and page style, all of them from the first time it's opened.
  int get fontSize => Store.bookInt(e.id, 'size', Store.fontSize);
  int get fontIdx => Store.bookInt(e.id, 'font', Store.font);
  int get spacingIdx => Store.bookInt(e.id, 'spacing', Store.spacing);
  int get marginIdx => Store.bookInt(e.id, 'margin', Store.margin);
  int get pageMode => Store.bookInt(e.id, 'pagemode', Store.pageMode);

  // The page turns pages itself on a tap (instant); it only asks the app when the menu is open.
  void _setMenu(bool v) {
    stayAwake(true);
    setState(() => menu = v);
    web.runJavaScript('window.bwMenu = $v;');
  }
  double get frac => total > 1 ? page / (total - 1) : 0;

  // Colours, warmth and battery use changed: only the paint, so nothing moves on the page. A slider sends many at once.
  Timer? _paintT;
  void _recolor() {
    if (mounted) setState(() {});
    _paintT?.cancel();
    _paintT = Timer(const Duration(milliseconds: 90), () {
      if (!mounted) return;
      web.setBackgroundColor(hexColor(Comfort.page));
      web.runJavaScript('window.bwBattery && window.bwBattery(${Power.saving});$_paint');
    });
  }

  String get _paint => "window.bwColors && window.bwColors('${Comfort.page}','${Comfort.ink}',${Comfort.warmth.toStringAsFixed(2)});";

  @override
  void initState() {
    super.initState();
    Store.lockBook(e.id);
    applyBrightness(Store.brightness);
    stayAwake(true);
    _capT = Timer(const Duration(seconds: 4), _reveal); // never keep the book hidden longer than this
    Comfort.changed.addListener(_recolor);
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(hexColor(Comfort.page))
      ..addJavaScriptChannel('BWC', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) async {
          _given.clear();
          await web.runJavaScript(readerJs);
          await web.runJavaScript('window.bwBattery && window.bwBattery(${Power.saving});');
          if (_toc.isNotEmpty) await web.runJavaScript('window.bwToc && window.bwToc(${jsonEncode([for (final c in _toc) [c.section, c.frag]])})');
          _restyle();
        },
      ));
    if (e.url.startsWith('local:')) {
      final f = Store.path(e.url.substring(6));
      if (f.endsWith('/book.html')) {
        // (A book cut out of a bigger file has its own page file, and the chapter positions would not line up.)
        final toc = Chapters.read(f.substring(0, f.lastIndexOf('/')));
        _toc = toc.$1;
        _tocTotal = toc.$2;
      }
      web.loadFile(f);
    } else {
      web.loadRequest(Uri.parse(e.url));
    }
  }

  void _onMessage(String m) {
    if (m.startsWith('p:')) {
      final parts = m.split(':');
      setState(() {
        page = int.tryParse(parts[1]) ?? 0;
        total = int.tryParse(parts[2]) ?? 1;
        printLabel = parts.length > 3 ? Uri.decodeComponent(parts[3]) : '';
        printLast = parts.length > 4 ? Uri.decodeComponent(parts[4]) : '';
      });
      Store.setProgress(e.id, frac);
      stayAwake(true);
      final layoutNow = '${_scr.width.round()}x${_scr.height.round()}:$total:${fontSize}_${fontIdx}_${spacingIdx}_${marginIdx}_$pageMode';
      if (!_ready) {
        if (Store.p.getString('lay_${e.id}') == layoutNow) {
          _reveal();
        } else {
          _revealT ??= Timer(const Duration(milliseconds: 1500), _reveal);
        }
      }
      if (_ready || DateTime.now().difference(_opened) > const Duration(milliseconds: 1800)) Store.p.setString('lay_${e.id}', layoutNow);
      if (widget.showBookmarks && !marksShown && total > 1) {
        marksShown = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showBookmarks(context, e, total, (f) => _go((f * (total - 1)).round()));
        });
      }
      final now = DateTime.now();
      Stats.addReading(now.difference(lastTurn), e.id);
      lastTurn = now;
      Stats.reachedPage(e.id, page, total);
      if (pageMode == 2 && !fitAsked) {
        fitAsked = true;
        _matchPrint();
      }
    } else if (m.startsWith('c:')) {
      final pages = (jsonDecode(m.substring(2)) as List).map((x) => (x as num).toInt()).toList();
      final found = <(String, int, int)>[
        for (var i = 0; i < pages.length && i < _toc.length; i++)
          if (pages[i] >= 0) (_toc[i].label, _toc[i].level, pages[i]),
      ];
      // Only show the selector when the list can be trusted: at least two chapters, and nearly every entry the book lists was found.
      final ok = found.length >= 2 && found.length * 10 >= _tocTotal * 7;
      setState(() => chapterList = ok ? found : const []);
    } else if (m.startsWith('f:')) {
      fitted = double.tryParse(m.substring(2));
    } else if (m.startsWith('t:')) {
      final zone = m.substring(2);
      if (menu) {
        _setMenu(false);
      } else if (zone == 'prev') {
        web.runJavaScript('window.bwStep && window.bwStep(-1)');
      } else if (zone == 'next') {
        web.runJavaScript('window.bwStep && window.bwStep(1)');
      } else {
        _setMenu(true);
      }
    }
  }

  // Match print: size the text so the screen has as many pages as the printed book.
  Future<void> _matchPrint() async {
    var n = int.tryParse(printLast) ?? 0;
    if (n < 20) n = Store.printPages(e.id);
    if (n < 20) {
      try {
        n = await OL.printedPages(Meta.clean(e.title), e.author).timeout(const Duration(seconds: 20));
      } catch (_) {
        n = 0;
      }
      if (n > 0) Store.setPrintPages(e.id, n);
    }
    if (!mounted) return;
    if (n < 20) {
      toast(context, "Couldn't find how many pages the printed book has, so this shows screen pages.");
      return;
    }
    setState(() => target = n);
    web.runJavaScript('window.bwFit && window.bwFit($n)');
  }

  // Fonts that come with the app are handed to the page the first time they're used in it.
  final _given = <String>{};
  Future<void> _giveFont(String family) async {
    if (family.isEmpty || family == 'Georgia' || !_given.add(family)) return;
    final ext = family == 'OpenDyslexic' ? 'otf' : 'ttf';
    for (final (file, weight, style) in const [('Regular', 400, 'normal'), ('Italic', 400, 'italic'), ('Bold', 700, 'normal'), ('BoldItalic', 700, 'italic')]) {
      try {
        final d = await rootBundle.load('assets/fonts/$family-$file.$ext');
        if (!mounted) return;
        await web.runJavaScript("window.bwFont && window.bwFont('$family','$weight','$style','${base64Encode(d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes))}');");
      } catch (e) {
        Problems.add('Reader', 'The font $family $file could not be used: $e');
      }
    }
  }

  Future<void> _fontSheet() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        barrierColor: Colors.transparent, // the page stays visible while you try them
        builder: (c) => StatefulBuilder(
          builder: (c, set) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.55),
              child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 12), children: [
                sheetHead('Font for this book'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: FontList(fontIdx % fonts.length, (i) {
                    Store.setBookInt(e.id, 'font', i);
                    set(() {});
                    _restyle();
                  }),
                ),
              ]),
            ),
          ),
        ),
      );

  /// How the page looks. The menu makes way, so every change shows on the page behind.
  void _look() {
    _setMenu(false);
    showLook(context, (again) {
      void put(String key, int v) {
        Store.setBookInt(e.id, key, v);
        _restyle();
        again();
      }

      final match = pageMode % pageModes.length == 2;
      return [
        const ThemeDots(),
        LookRow(
          'Font',
          PillButton(fonts[fontIdx % fonts.length].$1, icon: Icons.font_download_outlined, height: 46, onTap: () => _fontSheet().then((_) => again())),
        ),
        LookRow(
          'Text size',
          match
              ? const Text('Match print sets the size', style: TextStyle(color: C.muted, fontSize: 13.5))
              : Row(children: [
                  IconBox(Icons.remove, tip: 'Smaller text', onTap: () => put('size', (fontSize - 1).clamp(12, 36).toInt())),
                  Expanded(child: Text('$fontSize', textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.w700))),
                  IconBox(Icons.add, tip: 'Bigger text', onTap: () => put('size', (fontSize + 1).clamp(12, 36).toInt())),
                ]),
        ),
        LookRow('Spacing', Segments([for (final x in spacings) x.$1], spacingIdx % spacings.length, (i) => put('spacing', i))),
        LookRow('Margins', Segments([for (final x in readerMargins) x.$1], marginIdx % readerMargins.length, (i) => put('margin', i))),
        LookRow('Pages', Segments(const ['Screen', 'Print', 'Match'], pageMode % pageModes.length, (i) {
          fitted = null;
          target = 0;
          put('pagemode', i);
        })),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
              const ['Counts pages as they fit this screen.', "Shows the printed book's page numbers when the book has them.", 'Sizes the text so pages match the printed book.'][pageMode % pageModes.length],
              style: const TextStyle(color: C.muted, fontSize: 12.5)),
        ),
        const BrightnessRow(),
      ];
    });
  }

  Future<void> _restyle() async {
    final family = fonts[fontIdx % fonts.length].$3;
    if (family.isNotEmpty && family != 'Georgia' && !_given.contains(family)) {
      await _giveFont(family);
      if (!mounted) return;
    }
    web.setBackgroundColor(hexColor(Comfort.page));
    fitAsked = false;
    web.runJavaScript("${_paint}window.bwSetup && window.bwSetup(${pageMode == 2 && fitted != null ? fitted : fontSize},'${Comfort.page}','${Comfort.ink}',"
        "${Store.progress(e.id)},${spacings[spacingIdx % spacings.length].$2},'${fonts[fontIdx % fonts.length].$2}',"
        "${readerMargins[marginIdx % readerMargins.length].$2})");
    setState(() {});
  }

  /// What the printed book would say, when that's known.
  String get _note {
    if (pageMode == 0) return '';
    if (printLabel.isNotEmpty) return 'Print page $printLabel${printLast.isNotEmpty ? ' of $printLast' : ''}';
    if (pageMode == 2 && target > 0) return 'Print page ${(frac * (target - 1)).round() + 1} of $target';
    return pageMode == 1 ? 'No print page numbers in this book' : '';
  }

  String get _chapter {
    var label = '';
    for (final c in chapterList) {
      if (c.$3 <= page) label = c.$1;
    }
    return label;
  }

  double? _from; // where you were before the last jump
  void _go(int p) {
    if (p != page) _from = frac;
    web.runJavaScript('window.bwGo && window.bwGo($p)');
  }

  void _goBack() {
    final f = _from;
    if (f == null) return;
    setState(() => _from = null);
    web.runJavaScript('window.bwGo && window.bwGo(${(f * (total - 1)).round()})');
  }

  void _showChapters() => showChapterSheet(context, chapterList, page, (p) {
        _setMenu(false);
        _go(p);
      });

  @override
  void dispose() {
    Comfort.changed.removeListener(_recolor);
    _paintT?.cancel();
    stayAwake(false);
    applyBrightness(-1);
    Stats.addReading(DateTime.now().difference(lastTurn), e.id);
    _revealT?.cancel();
    _capT?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scr = MediaQuery.of(context).size;
    return Scaffold(
      backgroundColor: hexColor(Comfort.page),
      body: ComfortLayer(menu: menu, child: Stack(children: [
        SafeArea(child: WebViewWidget(controller: web, gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer())})),
        if (!_ready)
          Positioned.fill(
            child: Container(
              color: hexColor(Comfort.page),
              alignment: Alignment.center,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Cover(e.cover, width: 110, height: 160),
                const SizedBox(height: 16),
                const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
            ),
          ),
        Positioned.fill(
          child: ReaderChrome(
            book: e,
            visible: menu,
            chapter: _chapter,
            place: '${page + 1} of $total',
            note: _note,
            position: frac,
            onSeek: (v) => _go((v * (total - 1)).round()),
            marked: isMarked(e, frac, total),
            onMark: () => setState(() => toggleMark(context, e, frac, total)),
            onChapters: chapterList.isEmpty ? null : _showChapters,
            onBookmarks: () => showBookmarks(context, e, total, (f) => _go((f * (total - 1)).round())),
            onBack: _from == null ? null : _goBack,
            onLook: _look,
            onListen: Sync.audioFor(e) == null ? null : () => Sync.listen(context, e, frac, chapterLabel: _chapter),
          ),
        ),
      ])),
    );
  }
}

// ---------- shared page-by-page viewer for PDFs and comics ----------

mixin PagedReader<T extends StatefulWidget> on State<T> {
  Ebook get book;
  int page = 0, total = 1;
  bool menu = false;
  bool get dark => Comfort.dark;
  List<(String, int, int)> chapters = const []; // label, level, page; empty hides the button
  DateTime lastTurn = DateTime.now();
  // How much to enlarge each page so book margins are trimmed and the text fills the screen.
  static const zooms = [(1.0, 'Fit page'), (1.12, 'Trim margins'), (1.25, 'Zoom in')];
  // Zoom is remembered per book. A book you haven't opened gets a sensible zoom from checking its pages (PDFs) or Fit page (comics).
  late int zoom = Store.bookInt(book.id, 'zoom', 0);

  double get frac => total > 1 ? page / (total - 1) : 0;
  void goTo(int p);
  void step(int d);

  void pageChanged(int p) {
    stayAwake(true);
    setState(() => page = p);
    Store.setProgress(book.id, frac);
    final now = DateTime.now();
    Stats.addReading(now.difference(lastTurn), book.id);
    lastTurn = now;
    Stats.reachedPage(book.id, page, total);
  }

  void _comfort() {
    if (mounted) setState(() {});
  }

  void readerOpened() {
    Comfort.changed.addListener(_comfort);
    applyBrightness(Store.brightness);
    stayAwake(true);
    lastTurn = DateTime.now();
  }

  void readerClosed() {
    Comfort.changed.removeListener(_comfort);
    stayAwake(false);
    applyBrightness(-1);
    Stats.addReading(DateTime.now().difference(lastTurn), book.id);
  }

  void onTap(TapUpDetails d, Size size) {
    final x = d.localPosition.dx / size.width, y = d.localPosition.dy / size.height;
    if (menu) {
      setState(() => menu = false);
    } else if (y < 0.18) {
      setState(() => menu = true);
    } else if (x < 0.35) {
      step(-1);
    } else if (x > 0.65) {
      step(1);
    } else {
      setState(() => menu = true);
    }
  }

  Widget frame(Widget pages, {bool allowDark = false}) {
    final filter = Comfort.filter(pages: allowDark);
    return Scaffold(
      backgroundColor: Colors.black,
      body: ComfortLayer(menu: menu, child: LayoutBuilder(
        builder: (context, box) => Stack(children: [
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: (d) => onTap(d, box.biggest),
            child: SafeArea(
              child: ClipRect(
                child: Transform.scale(
                  scale: zooms[zoom % zooms.length].$1,
                  child: filter == null ? pages : ColorFiltered(colorFilter: filter, child: pages),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: ReaderChrome(
              book: book,
              visible: menu,
              chapter: _chapter,
              place: '${page + 1} of $total',
              position: frac,
              onSeek: (v) => _jump((v * (total - 1)).round()),
              marked: isMarked(book, frac, total),
              onMark: () => setState(() => toggleMark(context, book, frac, total)),
              onChapters: chapters.isEmpty
                  ? null
                  : () => showChapterSheet(context, chapters, page, (p) {
                        setState(() => menu = false);
                        _jump(p);
                      }),
              onBookmarks: () => showBookmarks(context, book, total, (f) => _jump((f * (total - 1)).round())),
              onBack: _from == null
                  ? null
                  : () {
                      final p = _from!;
                      setState(() => _from = null);
                      goTo(p);
                    },
              onLook: () => _look(allowDark),
            ),
          ),
        ]),
      )),
    );
  }

  int? _from; // where you were before the last jump
  void _jump(int p) {
    if (p != page) setState(() => _from = page);
    goTo(p);
  }

  String get _chapter {
    var label = '';
    for (final c in chapters) {
      if (c.$3 <= page) label = c.$1;
    }
    return label;
  }

  void _look(bool allowDark) {
    setState(() => menu = false);
    showLook(
        context,
        (again) => [
              if (allowDark)
                LookRow('Pages', Segments(const ['Light', 'Dark'], dark ? 1 : 0, (i) {
                  Comfort.pick(i == 1 ? Store.lastDarkTheme : Store.lastLightTheme);
                  again();
                })),
              if (allowDark && dark) const ThemeDots(onlyDark: true),
              LookRow('Zoom', Segments(const ['Fit page', 'Trim', 'Zoom in'], zoom % zooms.length, (i) {
                setState(() => zoom = i);
                Store.setBookInt(book.id, 'zoom', i);
                again();
              })),
              const BrightnessRow(),
            ]);
  }
}

List<(String, int, int)> _pdfChapters(String path) => PdfToc.read(File(path).readAsBytesSync());

class PdfReader extends StatefulWidget {
  final Ebook book;
  const PdfReader(this.book, {super.key});
  @override
  State<PdfReader> createState() => _PdfReaderState();
}

class _PdfReaderState extends State<PdfReader> with PagedReader<PdfReader> {
  PdfController? ctl;
  String? error;

  @override
  Ebook get book => widget.book;

  @override
  void initState() {
    super.initState();
    readerOpened();
    _open();
  }

  Future<void> _open() async {
    try {
      final doc = await PdfDocument.openFile(Store.path(book.url.substring(4)));
      total = doc.pagesCount;
      page = (Store.progress(book.id) * (total - 1)).round().clamp(0, total - 1).toInt();
      if (!Store.hasBookSetting(book.id, 'zoom')) {
        // First time in this PDF: measure the blank margins on a few pages and zoom just enough to trim them.
        final z = await _autoZoom(doc).timeout(const Duration(seconds: 8)).catchError((_) => -1);
        if (z >= 0) {
          zoom = z;
          Store.setBookInt(book.id, 'zoom', z);
        }
      }
      if (!mounted) return;
      setState(() => ctl = PdfController(document: Future.value(doc), initialPage: page + 1));
      // The chapter list the PDF carries, read off to the side so the book opens right away.
      final file = File(Store.path(book.url.substring(4)));
      if (await file.length() < 250 * 1024 * 1024) {
        final l = await compute(_pdfChapters, file.path);
        if (mounted && l.isNotEmpty && l.every((c) => c.$3 < total)) setState(() => chapters = l);
      }
    } catch (x) {
      if (mounted && ctl == null) setState(() => error = "Couldn't open this PDF");
    }
  }

  // Looks at a handful of pages, finds how much blank margin every one of them has, and picks the biggest zoom
  // that still keeps all the printed content on screen. -1 if it couldn't tell.
  Future<int> _autoZoom(PdfDocument doc) async {
    final n = doc.pagesCount;
    final picks = <int>{for (final f in [0.2, 0.35, 0.5, 0.65, 0.8]) (1 + (n - 1) * f).round().clamp(1, n).toInt()};
    var l = 1.0, r = 1.0, t = 1.0, b = 1.0;
    var seen = 0;
    for (final pn in picks) {
      final pg = await doc.getPage(pn);
      try {
        const w = 180.0;
        final img = await pg.render(width: w, height: w * pg.height / pg.width, format: PdfPageImageFormat.png, backgroundColor: '#FFFFFF');
        if (img == null) continue;
        final codec = await ui.instantiateImageCodec(img.bytes);
        final frame = await codec.getNextFrame();
        final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final iw = frame.image.width, ih = frame.image.height;
        if (bd == null || iw < 20 || ih < 20) continue;
        final px = bd.buffer.asUint8List();
        int at(int x, int y, int c) => px[(y * iw + x) * 4 + c];
        // Background = the page's corner colour; content = anything clearly different from it.
        final bg = [for (var c = 0; c < 3; c++) at(1, 1, c)];
        bool ink(int x, int y) => [for (var c = 0; c < 3; c++) (at(x, y, c) - bg[c]).abs()].any((d) => d > 40);
        var minX = iw, maxX = -1, minY = ih, maxY = -1;
        final colHits = List<int>.filled(iw, 0), rowHits = List<int>.filled(ih, 0);
        for (var y = 0; y < ih; y++) {
          for (var x = 0; x < iw; x++) {
            if (ink(x, y)) {
              colHits[x]++;
              rowHits[y]++;
            }
          }
        }
        // Ignore specks: a column or row only counts if a few pixels in it are ink.
        for (var x = 0; x < iw; x++) {
          if (colHits[x] >= 3) {
            if (x < minX) minX = x;
            maxX = x;
          }
        }
        for (var y = 0; y < ih; y++) {
          if (rowHits[y] >= 3) {
            if (y < minY) minY = y;
            maxY = y;
          }
        }
        if (maxX < 0 || maxY < 0) continue; // blank page
        seen++;
        l = l < minX / iw ? l : minX / iw;
        r = r < (iw - 1 - maxX) / iw ? r : (iw - 1 - maxX) / iw;
        t = t < minY / ih ? t : minY / ih;
        b = b < (ih - 1 - maxY) / ih ? b : (ih - 1 - maxY) / ih;
      } finally {
        await pg.close();
      }
    }
    if (seen < 2) return -1;
    // Zooming about the centre keeps content inside while the zoom is at most 1 / (1 - 2 x smallest margin) per direction.
    final mx = l < r ? l : r, my = t < b ? t : b;
    final limit = 0.97 * (1 / (1 - 2 * (mx < my ? mx : my)).clamp(0.2, 1.0));
    var best = 0;
    for (var i = 0; i < PagedReader.zooms.length; i++) {
      if (PagedReader.zooms[i].$1 <= limit) best = i;
    }
    return best;
  }

  @override
  void goTo(int p) => ctl?.jumpToPage(p.clamp(0, total - 1).toInt() + 1);

  @override
  void step(int d) => Power.saving ? goTo(page + d) : d > 0
      ? ctl?.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic)
      : ctl?.previousPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);

  @override
  void dispose() {
    readerClosed();
    ctl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) return Scaffold(appBar: AppBar(), body: Center(child: Text(error!)));
    final c = ctl;
    if (c == null) return const Scaffold(backgroundColor: Colors.black, body: Center(child: CircularProgressIndicator()));
    return frame(
      PdfView(
        controller: c,
        scrollDirection: Axis.horizontal,
        pageSnapping: true,
        // Dark pages inverts the whole viewer, so a white background turns black.
        backgroundDecoration: BoxDecoration(color: dark ? Colors.white : Colors.black),
        onPageChanged: (p) => pageChanged(p - 1),
      ),
      allowDark: true,
    );
  }
}

class ComicReader extends StatefulWidget {
  final Ebook book;
  const ComicReader(this.book, {super.key});
  @override
  State<ComicReader> createState() => _ComicReaderState();
}

class _ComicReaderState extends State<ComicReader> with PagedReader<ComicReader> {
  late final List<File> images;
  late final PageController ctl;

  @override
  Ebook get book => widget.book;

  @override
  void initState() {
    super.initState();
    readerOpened();
    final dir = Directory(Store.path(book.url.substring(4)));
    images = dir.existsSync() ? (dir.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path))) : <File>[];
    total = images.isEmpty ? 1 : images.length;
    page = (Store.progress(book.id) * (total - 1)).round().clamp(0, total - 1).toInt();
    ctl = PageController(initialPage: page);
  }

  @override
  void goTo(int p) => ctl.jumpToPage(p.clamp(0, total - 1).toInt());

  @override
  void step(int d) => Power.saving ? goTo(page + d) : d > 0
      ? ctl.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic)
      : ctl.previousPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);

  @override
  void dispose() {
    readerClosed();
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return Scaffold(appBar: AppBar(), body: const Center(child: Text('This book has no pages')));
    return frame(PageView.builder(
      controller: ctl,
      itemCount: images.length,
      onPageChanged: pageChanged,
      itemBuilder: (_, i) => Image.file(images[i], fit: BoxFit.contain),
    ));
  }
}
