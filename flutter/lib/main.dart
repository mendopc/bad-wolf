import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'data.dart';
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
        home: const Shell(),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;
  static const names = ['Home', 'Search', 'Library', 'Settings'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(children: [
              for (var i = 0; i < names.length; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: SizedBox(
                      height: 42,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          backgroundColor: i == tab ? C.accent : C.card,
                          foregroundColor: i == tab ? Colors.black : Colors.white,
                          shape: const StadiumBorder(),
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: () => setState(() => tab = i),
                        child: Text(names[i]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: appChanged,
              builder: (_, __, ___) => switch (tab) {
                0 => const HomeScreen(),
                1 => const SearchScreen(),
                2 => const LibraryScreen(),
                _ => const SettingsScreen(),
              },
            ),
          ),
          const SafeArea(top: false, child: MiniPlayer()),
        ]),
      ),
    );
  }
}
