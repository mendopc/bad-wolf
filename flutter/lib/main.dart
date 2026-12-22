import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'data.dart';
import 'find.dart';
import 'menu.dart';
import 'pages.dart';
import 'player.dart';
import 'screens.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.init();
  // Lock screen, notification, headphone and car controls for audiobooks.
  await JustAudioBackground.init(
    androidNotificationChannelId: 'app.badwolf.audio',
    androidNotificationChannelName: 'Audiobook playback',
    androidNotificationOngoing: true,
    fastForwardInterval: Duration(seconds: Store.skipSeconds),
    rewindInterval: Duration(seconds: Store.skipSeconds),
  );
  await Audio.init();
  runApp(const BadWolfApp());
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
        builder: (context, child) => MediaQuery.withClampedTextScaling(maxScaleFactor: 1.25, child: child!),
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
  final _seen = <int>{0};
  int _downloading = 0;

  @override
  void initState() {
    super.initState();
    shellTab.addListener(_moved);
    _count();
  }

  @override
  void dispose() {
    shellTab.removeListener(_moved);
    super.dispose();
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
    return Scaffold(
      drawer: const SideMenu(),
      drawerEdgeDragWidth: 28,
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: Row(children: [
              Builder(builder: (c) => IconBox(Icons.menu, tip: 'Menu', onTap: () => Scaffold.of(c).openDrawer())),
              const SizedBox(width: 14),
              Expanded(
                  child: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 25, fontWeight: FontWeight.w800, letterSpacing: -0.6))),
              if (tab == 2) ...[
                IconBox(Icons.add, tip: 'Add books', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()))),
                const SizedBox(width: 8),
              ],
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
          const MiniPlayer(),
        ]),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(color: Color(0xFF0E1117), border: Border(top: BorderSide(color: C.stroke))),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 58,
            child: Row(children: [
              for (var i = 0; i < _tabs.length; i++)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == tab,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => shellTab.value = i,
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOut,
                          padding: EdgeInsets.symmetric(horizontal: i == tab ? 18 : 8, vertical: 4),
                          decoration: BoxDecoration(color: i == tab ? C.accentDim : Colors.transparent, borderRadius: BorderRadius.circular(14)),
                          child: Icon(i == tab ? _tabs[i].$3 : _tabs[i].$2, size: 23, color: i == tab ? C.accent : C.muted),
                        ),
                        const SizedBox(height: 2),
                        Text(_tabs[i].$1, style: TextStyle(color: i == tab ? C.accent : C.muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
