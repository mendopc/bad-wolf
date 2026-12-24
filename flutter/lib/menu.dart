import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'bookshelf.dart';
import 'comfort.dart';
import 'data.dart';
import 'music.dart';
import 'pages.dart';
import 'reader.dart';
import 'screens.dart';
import 'stats.dart';
import 'storage.dart';
import 'ui.dart';

/// The one menu: places to go, your collections, every setting, and the services the app is connected to.
class SideMenu extends StatefulWidget {
  const SideMenu({super.key});
  @override
  State<SideMenu> createState() => _SideMenuState();
}

class _SideMenuState extends State<SideMenu> {
  final _up = <String, bool>{}; // which addons answered

  @override
  void initState() {
    super.initState();
    for (final a in Addons.enabled()) {
      Addons.reachable(a).then((ok) {
        if (mounted) setState(() => _up[a.id] = ok);
      });
    }
  }

  // Settings open on top of the menu, so going back brings you here again.
  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)).then((_) {
        if (mounted) setState(() {});
      });

  void _tab(int t, {int? library}) {
    if (library != null) libraryKind.value = library;
    Scaffold.of(context).closeDrawer();
    shellTab.value = t;
    inMusic.value = false;
  }

  Widget _head(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 6), child: Text(t, style: const TextStyle(color: C.muted, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.6)));

  Widget _row(IconData icon, String title, VoidCallback onTap, {String sub = '', bool on = false, Widget? end}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5),
        child: Material(
          color: on ? C.accentDim : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: sub.isEmpty ? 12 : 8),
              child: Row(children: [
                Icon(icon, size: 22, color: on ? C.accent : C.muted),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                    if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  ]),
                ),
                if (end != null) ...[const SizedBox(width: 8), end],
              ]),
            ),
          ),
        ),
      );

  /// Rows that belong together, in one card.
  Widget _card(List<Widget> rows) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(20), border: Border.all(color: C.stroke)),
        child: Column(children: rows),
      );

  /// Something to switch right here, without opening its page.
  Widget _quick(IconData icon, String name, bool on, Color color, VoidCallback onTap) => Expanded(
        child: Semantics(
          button: true,
          selected: on,
          child: Pressable(
            onTap: () {
              HapticFeedback.selectionClick();
              setState(onTap);
              Comfort.touch();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.fromLTRB(6, 12, 6, 10),
              decoration: BoxDecoration(color: on ? color.withValues(alpha: 0.16) : C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: on ? color.withValues(alpha: 0.6) : C.stroke)),
              child: Column(children: [
                Icon(icon, size: 22, color: on ? color : C.muted),
                const SizedBox(height: 6),
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.text : C.muted, fontSize: 12, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      );

  String _musicSub() {
    Mu.load();
    final n = Mu.lists.length;
    return n == 0 ? 'Songs and playlists' : '$n ${n == 1 ? 'playlist' : 'playlists'}  \u00b7  ${Mu.files.length} on this phone';
  }

  Widget _dot(Color c) => Container(width: 9, height: 9, decoration: BoxDecoration(color: c, shape: BoxShape.circle));

  @override
  Widget build(BuildContext context) {
    final tab = shellTab.value, kind = libraryKind.value;
    final theme = readerThemes[Comfort.theme].$1;
    final problems = Problems.all().length;
    final addons = Addons.all();
    final connected = Store.apiKey.isNotEmpty;
    return Drawer(
      width: (MediaQuery.sizeOf(context).width * 0.84).clamp(260, 360).toDouble(),
      backgroundColor: const Color(0xFF0E1117),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(24))),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 12, 6),
            child: Row(children: [
              const Expanded(
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: 'Bad ', style: TextStyle(color: C.text)),
                  TextSpan(text: 'Wolf', style: TextStyle(color: C.accent)),
                ]), style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
              ),
              IconBox(Icons.close, tip: 'Close the menu', color: C.muted, onTap: () => Scaffold.of(context).closeDrawer()),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.only(top: 6, bottom: 12), children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                child: Row(children: [
                  _quick(Icons.local_fire_department_outlined, 'Warm', Store.warmth > 0, C.amber, () => Store.warmth = Store.warmth > 0 ? 0 : 0.5),
                  const SizedBox(width: 8),
                  _quick(Icons.nightlight_round, 'Night hours', Store.nightOn, C.purple, () => Store.nightOn = !Store.nightOn),
                  const SizedBox(width: 8),
                  _quick(Icons.battery_saver, 'Saver', Store.batterySaver, C.accent, () => setBatterySaver(!Store.batterySaver)),
                ]),
              ),
              _head('COLLECTIONS'),
              _card([
              if (inMusic.value) _row(Icons.home_outlined, 'Home', () => _tab(0)),
              _row(Icons.menu_book_outlined, 'Books', () => _tab(2, library: 1), on: !inMusic.value && tab == 2 && kind == 1),
              _row(Icons.headphones_outlined, 'Audiobooks', () => _tab(2, library: 2), on: !inMusic.value && tab == 2 && kind == 2),
              _row(Icons.music_note, 'Music', () {
                Scaffold.of(context).closeDrawer();
                inMusic.value = true;
              }, on: inMusic.value, sub: _musicSub()),
              _row(Icons.shelves, 'Books read', () => _open(const BooksReadPage()), sub: Stats.finished == 0 ? 'Your bookshelf' : '${Stats.finished} on your shelf${Stats.goal > 0 ? '  \u00b7  ${Stats.finishedThisYear} of ${Stats.goal} this year' : ''}'),
              _row(Icons.download_outlined, 'Downloads', () => _open(const DownloadsPage())),
              ]),
              _head('YOUR READING'),
              _card([
              _row(Icons.text_fields, 'Reading', () => _open(const ReadingSettings()),
                  sub: 'Text size ${Store.fontSize}  \u00b7  ${readerFonts[Store.font % readerFonts.length].$1}  \u00b7  ${pageModes[Store.pageMode % pageModes.length]}'),
              _row(Icons.brightness_6_outlined, 'Display', () => _open(const DisplaySettings()),
                  sub: '$theme theme  \u00b7  ${Comfort.night ? 'night schedule on' : 'brightness ${Store.brightness < 0 ? 'auto' : '${(Store.brightness * 100).round()}%'}'}${Power.saving ? '  \u00b7  saving battery' : ''}'),
              _row(Icons.graphic_eq, 'Audio', () => _open(const AudioSettings()), sub: 'Speed ${Store.speed}x  \u00b7  skip ${Store.skipSeconds}s'),
              _row(Icons.auto_awesome, 'Year in review', () => _open(const YearPage()), sub: 'Your ${DateTime.now().year} in books'),
              _row(Icons.bar_chart, 'Stats', () => _open(const StatsScreen()),
                  sub: '${fmtDuration(Stats.readMs + Stats.listenMs)} in all  \u00b7  ${Stats.streak > 0 ? '${Stats.streak}-day streak' : 'no streak yet'}'),
              ]),
              _head('SERVICES'),
              _card([
              _row(Icons.cloud_outlined, 'TorBox', () => _open(const TorBoxSettings()),
                  sub: connected ? 'Connected' : 'Not connected. Tap to add your key.', end: connected ? tag('Primary', bg: C.accentDim, fg: C.accent) : _dot(C.amber)),
              for (final a in addons)
                _row(Icons.extension_outlined, a.name, () => _open(const AddonSettings()),
                    sub: !a.on
                        ? 'Turned off'
                        : _up[a.id] == null
                            ? 'Checking\u2026'
                            : _up[a.id]!
                                ? 'Online'
                                : "Can't reach it. Is your PC on?",
                    end: _dot(!a.on || _up[a.id] == null ? const Color(0xFF4A5566) : (_up[a.id]! ? C.accent : C.red))),
              if (addons.isEmpty) _row(Icons.extension_outlined, 'Add an addon', () => _open(const AddonSettings()), sub: 'Where book copies are found'),
              ]),
              _head('MANAGE'),
              _card([
              _row(Icons.view_agenda_outlined, 'Home screen', () => _open(const HomeRowSettings()), sub: 'Choose which rows show'),
              _row(Icons.folder_outlined, 'Library & storage', () => _open(const StorageSettings()), sub: 'What takes up room, clear the cache'),
              _row(Icons.save_alt, 'Back up & restore', () => _open(const BackupSettings()), sub: 'Keep your stats and progress safe'),
              _row(Icons.bug_report_outlined, 'What went wrong', () => _open(const ProblemsPage()), sub: problems == 0 ? 'No recent problems' : '$problems recent ${problems == 1 ? 'problem' : 'problems'}'),
              _row(Icons.info_outline, 'About', () => _open(const AboutPage()), sub: 'Bad Wolf $appVersion'),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
