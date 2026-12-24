import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:just_audio_background/just_audio_background.dart';

import 'comfort.dart';
import 'covers.dart';
import 'data.dart';
import 'find.dart';
import 'library.dart';
import 'menu.dart';
import 'music.dart';
import 'music_find.dart';
import 'music_pages.dart';
import 'music_player.dart';
import 'pages.dart';
import 'player.dart';
import 'screens.dart';
import 'storage.dart';
import 'ui.dart';
import 'whole.dart';

/// Shown in place of a page (or part of one) that failed to draw, instead of a blank grey box with no way back.
class BrokenPage extends StatelessWidget {
  const BrokenPage({super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        // A small part of a page: one quiet line, so the rest stays usable.
        if (!box.hasBoundedHeight || box.maxHeight < 420) {
          return const Directionality(
            textDirection: TextDirection.ltr,
            child: Padding(padding: EdgeInsets.all(12), child: Text("This part couldn't be shown.", style: TextStyle(color: C.muted, fontSize: 13, decoration: TextDecoration.none))),
          );
        }
        final nav = Navigator.maybeOf(context);
        return Material(
          color: C.bg,
          child: Center(
            child: EmptyNote(Icons.error_outline, "This page couldn't open", 'Your books and progress are safe. The details are in the menu, under What went wrong.',
                action: nav != null && nav.canPop() ? PillButton('Go back', primary: true, icon: Icons.arrow_back, onTap: () => nav.maybePop()) : null),
          ),
        );
      });
}

void _catchErrors() {
  final before = FlutterError.onError;
  FlutterError.onError = (d) {
    before?.call(d);
    final where = '${d.stack ?? ''}'.split('\n').where((l) => l.contains('bad_wolf')).take(3).map((l) => l.trim()).join(' < ');
    try {
      Problems.add('Page', '${d.exceptionAsString().split('\n').first} $where');
    } catch (_) {}
  };
  ErrorWidget.builder = (_) => const BrokenPage();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.init();
  _catchErrors();
  // Lock screen, notification, headphone and car controls for audiobooks.
  await JustAudioBackground.init(
    androidNotificationChannelId: 'app.badwolf.audio',
    androidNotificationChannelName: 'Audiobook playback',
    androidNotificationOngoing: true,
    fastForwardInterval: Duration(seconds: Store.skipSeconds),
    rewindInterval: Duration(seconds: Store.skipSeconds),
  );
  await Audio.init();
  Tunes.init();
  AppLifecycleListener(onInactive: Mu.flush, onPause: () {
    Mu.flush();
    Mu.away = true;
  }, onResume: Mu.back);
  Finder.version = appVersion;
  Keeper.wake();
  SeriesGet.restore();
  CoverFiles.trim();
  runApp(const BadWolfApp());
  Power.start();
  // Books already in the library without a cover get one in the background.
  Covers.backfill().then((changed) {
    if (changed) refreshApp();
  }).catchError((_) {});
}

class BadWolfApp extends StatelessWidget {
  const BadWolfApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Bad Wolf',
        debugShowCheckedModeBanner: false,
        theme: appTheme(),
        // Very large phone text sizes would push covers and buttons off their rows.
        builder: (context, child) => ListenableBuilder(
          listenable: Comfort.changed,
          child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.25, child: child!),
          builder: (_, app) => Lite(on: Power.lite, child: app!),
        ),
        home: const Shell(),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  static const _tabs = [
    ('Home', Icons.home_outlined, Icons.home),
    ('Search', Icons.search, Icons.search),
    ('Library', Icons.library_books_outlined, Icons.library_books),
  ];
  // A tab is built the first time it's opened and then kept, so it's exactly where you left it.
  final _seen = <int>{0, shellTab.value};
  int _downloading = 0;

  @override
  void initState() {
    super.initState();
    shellTab.addListener(_moved);
    inMusic.addListener(_moved);
    Audio.finishedBook.addListener(_finished);
    _count();
  }

  @override
  void dispose() {
    shellTab.removeListener(_moved);
    inMusic.removeListener(_moved);
    Audio.finishedBook.removeListener(_finished);
    super.dispose();
  }

  void _finished() {
    final id = Audio.finishedBook.value;
    if (id == null || !mounted) return;
    Audio.finishedBook.value = null;
    offerCleanAudio(context, id);
  }

  void _moved() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _seen.add(shellTab.value));
    _count();
  }

  Future<void> _count() async {
    if (Store.apiKey.isEmpty) return;
    try {
      final d = await TorBox.downloads(Store.apiKey);
      if (mounted) setState(() => _downloading = d.where((x) => !x.finished && !x.failed).length);
    } catch (_) {}
  }

  String get _title {
    if (shellTab.value != 0) return _tabs[shellTab.value].$1;
    final h = DateTime.now().hour;
    return h < 5 ? 'Up late?' : (h < 12 ? 'Good morning' : (h < 17 ? 'Good afternoon' : 'Good evening'));
  }

  @override
  Widget build(BuildContext context) {
    final tab = shellTab.value;
    if (inMusic.value) return const MusicShell();
    return Scaffold(
      drawer: const SideMenu(),
      drawerEdgeDragWidth: 28,
      extendBody: true, // pages run on underneath the floating bar
      body: Stack(children: [
        const Aurora(),
        SafeArea(
        bottom: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: Row(children: [
              Builder(builder: (c) => IconBox(Icons.menu, tip: 'Menu', onTap: () => Scaffold.of(c).openDrawer())),
              const SizedBox(width: 14),
              Expanded(
                  child: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 29, fontWeight: FontWeight.w800, letterSpacing: -0.9))),
              if (tab == 2) ...[
                IconBox(Icons.search,
                    tip: 'Find in your library',
                    onTap: () {
                      LibView.searching = !LibView.searching;
                      LibView.changed();
                    }),
                const SizedBox(width: 8),
                ValueListenableBuilder<int>(
                    valueListenable: libraryView, builder: (context, _, __) => IconBox(Icons.tune, tip: 'View and filters', badge: LibView.filters, onTap: () => showLibraryView(context))),
                const SizedBox(width: 8),
                IconBox(Icons.add, tip: 'Add books', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()))),
              ] else
                IconBox(Icons.download_outlined,
                  tip: 'Downloads',
                  badge: _downloading,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DownloadsPage())).then((_) => _count())),
            ]),
          ),
          Expanded(
            child: IndexedStack(index: tab, sizing: StackFit.expand, children: [
              const HomeScreen(),
              _seen.contains(1) ? const SearchScreen() : const SizedBox.shrink(),
              _seen.contains(2) ? const LibraryScreen() : const SizedBox.shrink(),
            ]),
          ),
        ]),
      ),
      ]),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.paddingOf(context).bottom > 0 ? MediaQuery.paddingOf(context).bottom - 8 : 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SeriesGetBar(),
          const MusicMini(),
          const MiniPlayer(),
          ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: BackdropFilter(
              enabled: !Lite.of(context),
              filter: ui.ImageFilter.blur(sigmaX: 22, sigmaY: 22),
              child: Container(
                height: 64,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: Color(Lite.of(context) ? 0xFF141A23 : 0xC7141A23), borderRadius: BorderRadius.circular(26), border: Border.all(color: const Color(0x22FFFFFF))),
                child: Stack(fit: StackFit.expand, children: [
                  AnimatedAlign(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment(-1 + 2 * tab / (_tabs.length - 1), 0),
                    child: FractionallySizedBox(
                      widthFactor: 1 / _tabs.length,
                      heightFactor: 1,
                      child: DecoratedBox(decoration: BoxDecoration(color: const Color(0x2634D399), borderRadius: BorderRadius.circular(20))),
                    ),
                  ),
                  Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (var i = 0; i < _tabs.length; i++)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: i == tab,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (i != tab) HapticFeedback.selectionClick();
                              shellTab.value = i;
                            },
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(i == tab ? _tabs[i].$3 : _tabs[i].$2, size: 23, color: i == tab ? C.accent : C.muted),
                              const SizedBox(height: 2),
                              Text(_tabs[i].$1, style: TextStyle(color: i == tab ? C.accent : C.muted, fontSize: 11.5, height: 1.2, fontWeight: FontWeight.w600)),
                            ]),
                          ),
                        ),
                      ),
                  ]),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
