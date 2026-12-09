import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'data.dart';
import 'readerjs.dart';
import 'ui.dart';

Future<void> openReader(BuildContext context, Ebook e) {
  Store.addEbook(e);
  Widget page;
  if (e.url.startsWith('pdf:')) {
    page = PdfReader(e);
  } else if (e.url.startsWith('cbz:')) {
    page = ComicReader(e);
  } else {
    page = EpubReader(e);
  }
  return Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)).then((_) => refreshApp());
}

void applyBrightness(double v) {
  try {
    if (v < 0) {
      ScreenBrightness().resetScreenBrightness();
    } else {
      ScreenBrightness().setScreenBrightness(v);
    }
  } catch (_) {}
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

// Top and bottom bars that slide in when the top or middle of a page is tapped.
class ReaderChrome extends StatefulWidget {
  final Ebook book;
  final bool visible;
  final String pageLabel;
  final double position; // 0..1
  final ValueChanged<double> onSeek;
  final bool marked;
  final VoidCallback onMark;
  final List<List<Widget>> buttonRows;
  const ReaderChrome({
    super.key,
    required this.book,
    required this.visible,
    required this.pageLabel,
    required this.position,
    required this.onSeek,
    required this.marked,
    required this.onMark,
    required this.buttonRows,
  });

  @override
  State<ReaderChrome> createState() => _ReaderChromeState();
}

class _ReaderChromeState extends State<ReaderChrome> {
  double? dragging;
  double bright = Store.brightness;

  @override
  Widget build(BuildContext context) {
    const barColor = Color(0xF21E1E1E);
    return IgnorePointer(
      ignoring: !widget.visible,
      child: AnimatedOpacity(
        opacity: widget.visible ? 1 : 0,
        duration: const Duration(milliseconds: 160),
        child: Column(children: [
          Container(
            color: barColor,
            padding: EdgeInsets.fromLTRB(4, MediaQuery.of(context).padding.top + 4, 8, 6),
            child: Row(children: [
              IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.of(context).maybePop()),
              Expanded(
                  child: Text(widget.book.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
              TextButton.icon(
                onPressed: widget.onMark,
                icon: Icon(widget.marked ? Icons.bookmark : Icons.bookmark_border, color: widget.marked ? C.accent : Colors.white),
                label: Text(widget.marked ? 'Bookmarked' : 'Bookmark', style: const TextStyle(color: Colors.white)),
              ),
            ]),
          ),
          const Spacer(),
          Container(
            color: barColor,
            padding: EdgeInsets.fromLTRB(12, 8, 12, MediaQuery.of(context).padding.bottom + 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(widget.pageLabel, style: const TextStyle(color: C.muted, fontSize: 13)),
              Slider(
                value: (dragging ?? widget.position).clamp(0.0, 1.0).toDouble(),
                onChanged: (v) => setState(() => dragging = v),
                onChangeEnd: (v) {
                  setState(() => dragging = null);
                  widget.onSeek(v);
                },
              ),
              Row(children: [
                const SizedBox(width: 80, child: Text('Brightness', style: TextStyle(color: C.muted, fontSize: 13))),
                Expanded(
                  child: Slider(
                    value: bright < 0 ? 0.5 : bright,
                    min: 0.02,
                    onChanged: (v) {
                      setState(() => bright = v);
                      Store.brightness = v;
                      applyBrightness(v);
                    },
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() => bright = -1);
                    Store.brightness = -1;
                    applyBrightness(-1);
                  },
                  child: Text(bright < 0 ? 'Auto ✓' : 'Auto', style: const TextStyle(color: Colors.white)),
                ),
              ]),
              for (final row in widget.buttonRows)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    for (final b in row)
                      Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: b)),
                  ]),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------- EPUB, HTML and online Gutenberg books ----------

class EpubReader extends StatefulWidget {
  final Ebook book;
  const EpubReader(this.book, {super.key});
  @override
  State<EpubReader> createState() => _EpubReaderState();
}

class _EpubReaderState extends State<EpubReader> {
  static const themes = [('Dark', '#121212', '#E6E6E6'), ('Sepia', '#F4ECD8', '#3B2F2F'), ('Light', '#FFFFFF', '#111111')];
  static const spacings = [('Tight', '1.35'), ('Normal', '1.6'), ('Loose', '1.9')];
  static const fonts = [('Serif', 'Georgia,serif'), ('Sans', 'Roboto,Helvetica,Arial,sans-serif')];

  late final WebViewController web;
  int page = 0, total = 1;
  bool menu = false;

  Ebook get e => widget.book;
  double get frac => total > 1 ? page / (total - 1) : 0;

  Color _hex(String h) => Color(int.parse('FF${h.substring(1)}', radix: 16));

  @override
  void initState() {
    super.initState();
    applyBrightness(Store.brightness);
    final t = themes[Store.theme % themes.length];
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(_hex(t.$2))
      ..addJavaScriptChannel('BWC', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) async {
          await web.runJavaScript(readerJs);
          _restyle();
        },
      ));
    if (e.url.startsWith('local:')) {
      web.loadFile(Store.path(e.url.substring(6)));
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
      });
      Store.setProgress(e.id, frac);
    } else if (m.startsWith('t:')) {
      final zone = m.substring(2);
      if (menu) {
        setState(() => menu = false);
      } else if (zone == 'prev') {
        web.runJavaScript('window.bwStep && window.bwStep(-1)');
      } else if (zone == 'next') {
        web.runJavaScript('window.bwStep && window.bwStep(1)');
      } else {
        setState(() => menu = true);
      }
    }
  }

  void _restyle() {
    final t = themes[Store.theme % themes.length];
    web.setBackgroundColor(_hex(t.$2));
    web.runJavaScript("window.bwSetup && window.bwSetup(${Store.fontSize},'${t.$2}','${t.$3}',${Store.progress(e.id)},"
        "${spacings[Store.spacing % spacings.length].$2},'${fonts[Store.font % fonts.length].$2}')");
    setState(() {});
  }

  @override
  void dispose() {
    applyBrightness(-1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = themes[Store.theme % themes.length];
    return Scaffold(
      backgroundColor: _hex(t.$2),
      body: Stack(children: [
        SafeArea(child: WebViewWidget(controller: web)),
        Positioned.fill(
          child: ReaderChrome(
            book: e,
            visible: menu,
            pageLabel: 'Page ${page + 1} of $total',
            position: frac,
            onSeek: (v) => web.runJavaScript('window.bwGo && window.bwGo(${(v * (total - 1)).round()})'),
            marked: isMarked(e, frac, total),
            onMark: () => setState(() => toggleMark(context, e, frac, total)),
            buttonRows: [
              [
                PillButton('A-', onTap: () {
                  Store.fontSize = (Store.fontSize - 2).clamp(12, 36).toInt();
                  _restyle();
                }),
                PillButton('A+', onTap: () {
                  Store.fontSize = (Store.fontSize + 2).clamp(12, 36).toInt();
                  _restyle();
                }),
                PillButton(t.$1, onTap: () {
                  Store.theme = (Store.theme + 1) % themes.length;
                  _restyle();
                }),
                PillButton(fonts[Store.font % fonts.length].$1, onTap: () {
                  Store.font = (Store.font + 1) % fonts.length;
                  _restyle();
                }),
              ],
              [
                PillButton('Spacing: ${spacings[Store.spacing % spacings.length].$1}', onTap: () {
                  Store.spacing = (Store.spacing + 1) % spacings.length;
                  _restyle();
                }),
                PillButton('Bookmarks', onTap: () {
                  showBookmarks(context, e, total, (f) => web.runJavaScript('window.bwGo && window.bwGo(${(f * (total - 1)).round()})'));
                }),
              ],
            ],
          ),
        ),
      ]),
    );
  }
}

// ---------- shared page-by-page viewer for PDFs and comics ----------

mixin PagedReader<T extends StatefulWidget> on State<T> {
  Ebook get book;
  int page = 0, total = 1;
  bool menu = false;
  bool dark = Store.theme == 0;
  // How much to enlarge each page so book margins are trimmed and the text fills the screen.
  static const zooms = [(1.0, 'Fit page'), (1.12, 'Trim margins'), (1.25, 'Zoom in')];
  int zoom = Store.p.getInt('page_zoom') ?? 1;

  double get frac => total > 1 ? page / (total - 1) : 0;
  void goTo(int p);
  void step(int d);

  void pageChanged(int p) {
    setState(() => page = p);
    Store.setProgress(book.id, frac);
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
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, box) => Stack(children: [
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: (d) => onTap(d, box.biggest),
            child: SafeArea(
              child: ClipRect(
                child: Transform.scale(
                  scale: zooms[zoom % zooms.length].$1,
                  child: dark && allowDark
                      ? ColorFiltered(
                          colorFilter: const ColorFilter.matrix([-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0]),
                          child: pages)
                      : pages,
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: ReaderChrome(
              book: book,
              visible: menu,
              pageLabel: 'Page ${page + 1} of $total',
              position: frac,
              onSeek: (v) => goTo((v * (total - 1)).round()),
              marked: isMarked(book, frac, total),
              onMark: () => setState(() => toggleMark(context, book, frac, total)),
              buttonRows: [
                [
                  if (allowDark)
                    PillButton(dark ? 'Dark pages' : 'Light pages', onTap: () {
                      setState(() => dark = !dark);
                      Store.theme = dark ? 0 : 2;
                    }),
                  PillButton('Bookmarks', onTap: () => showBookmarks(context, book, total, (f) => goTo((f * (total - 1)).round()))),
                ],
                [
                  PillButton(zooms[zoom % zooms.length].$2, onTap: () {
                    setState(() => zoom = (zoom + 1) % zooms.length);
                    Store.p.setInt('page_zoom', zoom);
                  }),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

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
    applyBrightness(Store.brightness);
    _open();
  }

  Future<void> _open() async {
    try {
      final doc = await PdfDocument.openFile(Store.path(book.url.substring(4)));
      total = doc.pagesCount;
      page = (Store.progress(book.id) * (total - 1)).round().clamp(0, total - 1).toInt();
      setState(() => ctl = PdfController(document: Future.value(doc), initialPage: page + 1));
    } catch (x) {
      setState(() => error = "Couldn't open this PDF");
    }
  }

  @override
  void goTo(int p) => ctl?.jumpToPage(p.clamp(0, total - 1).toInt() + 1);

  @override
  void step(int d) => d > 0
      ? ctl?.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic)
      : ctl?.previousPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);

  @override
  void dispose() {
    applyBrightness(-1);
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
    applyBrightness(Store.brightness);
    final dir = Directory(Store.path(book.url.substring(4)));
    images = dir.existsSync() ? (dir.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path))) : <File>[];
    total = images.isEmpty ? 1 : images.length;
    page = (Store.progress(book.id) * (total - 1)).round().clamp(0, total - 1).toInt();
    ctl = PageController(initialPage: page);
  }

  @override
  void goTo(int p) => ctl.jumpToPage(p.clamp(0, total - 1).toInt());

  @override
  void step(int d) => d > 0
      ? ctl.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic)
      : ctl.previousPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);

  @override
  void dispose() {
    applyBrightness(-1);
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
