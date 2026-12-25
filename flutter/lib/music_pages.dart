import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, HapticFeedback;
import 'package:just_audio/just_audio.dart' show PlayerState, ProcessingState;

import 'data.dart';
import 'menu.dart';
import 'music.dart';
import 'music_bits.dart';
import 'music_find.dart';
import 'music_fresh.dart';
import 'music_names.dart';
import 'music_player.dart';
import 'music_web.dart';
import 'player.dart';
import 'screens.dart' show confirm;
import 'ui.dart';

/// 0 Home, 1 Search, 2 Library: the same places as in the books part.
final musicTab = ValueNotifier<int>(0);
final musicNav = GlobalKey<NavigatorState>();
final _shellKey = GlobalKey<ScaffoldState>();
BuildContext? get musicContext => musicNav.currentContext;

/// Opens a page inside the music part, so the player and the buttons at the bottom stay.
Future<void> openMusic(BuildContext context, Widget page) {
  final nav = musicNav.currentState ?? Navigator.of(context);
  return nav.push(MaterialPageRoute(builder: (_) => page));
}

Future<void> openArtist(BuildContext context, Song s) async {
  if (s.artistId.isNotEmpty) {
    await openMusic(context, ArtistPage(Artist(s.artistId, leadArtist(s.artist), art: s.art)));
    return;
  }
  try {
    final l = await MusicWeb.songs('${leadArtist(s.artist)} ${s.title}', limit: 10);
    final x = l.where((x) => mWords(x.artist).join(' ').contains(mWords(leadArtist(s.artist)).join(' '))).firstOrNull;
    if (!context.mounted) return;
    x == null ? say(context, "Couldn't find that artist") : await openMusic(context, ArtistPage(Artist(x.artistId, leadArtist(x.artist), art: x.art)));
  } catch (_) {
    if (context.mounted) say(context, "Couldn't reach Apple's catalog right now");
  }
}

/// Redraws whenever a song, a playlist or what's playing changes.
class MuWatch extends StatelessWidget {
  final Widget Function(BuildContext) build_;
  const MuWatch(this.build_, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([Mu.changed, Tunes.now, Tunes.starting]), builder: (c, _) => build_(c));
}

// ---------- the frame ----------

class MusicShell extends StatefulWidget {
  const MusicShell({super.key});
  @override
  State<MusicShell> createState() => _MusicShellState();
}

class _MusicShellState extends State<MusicShell> {
  static const _tabs = [('Home', Icons.home_outlined, Icons.home), ('Search', Icons.search, Icons.search), ('Library', Icons.library_music_outlined, Icons.library_music)];

  @override
  void initState() {
    super.initState();
    Mu.load();
    musicTab.addListener(_moved);
    // The addon on the PC may have learned to find music since it was added.
    Addons.renew().then((c) {
      if (c) Finder.trouble = '';
      Mu.poke();
    }).catchError((_) {});
    Keeper.sync();
    unawaited(MusicWeb.fillCovers());
    Names.start();
    Mu.news.addListener(_tell);
    if (Mu.news.value.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _tell());
  }

  void _tell() {
    final t = Mu.news.value;
    if (t.isEmpty || !mounted) return;
    Mu.news.value = '';
    say(context, t);
  }

  @override
  void dispose() {
    Mu.news.removeListener(_tell);
    musicTab.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {});
  }

  void _back() {
    final nav = musicNav.currentState;
    if (nav != null && nav.canPop()) {
      nav.pop();
    } else if (musicTab.value != 0) {
      musicTab.value = 0;
    } else {
      inMusic.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tab = musicTab.value;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (!did) _back();
      },
      child: Scaffold(
        key: _shellKey,
        drawer: const SideMenu(),
        drawerEdgeDragWidth: 24,
        extendBody: true,
        body: Navigator(key: musicNav, onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => const _Tabs())),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.paddingOf(context).bottom > 0 ? MediaQuery.paddingOf(context).bottom - 8 : 12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const MusicMini(),
            const MiniPlayer(),
            ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: BackdropFilter(
                enabled: !Lite.of(context),
                filter: ui.ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                child: Container(
                  height: 62,
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(color: Color(Lite.of(context) ? 0xFF161C26 : 0xD9161C26), borderRadius: BorderRadius.circular(30), border: Border.all(color: const Color(0x22FFFFFF))),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (var i = 0; i < 3; i++)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: i == tab,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              musicNav.currentState?.popUntil((r) => r.isFirst);
                              musicTab.value = i;
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              decoration: BoxDecoration(color: i == tab ? const Color(0x2634D399) : Colors.transparent, borderRadius: BorderRadius.circular(25)),
                              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                                Icon(i == tab ? _tabs[i].$3 : _tabs[i].$2, size: 23, color: i == tab ? C.accent : C.muted),
                                const SizedBox(height: 2),
                                Text(_tabs[i].$1, style: TextStyle(color: i == tab ? C.accent : C.muted, fontSize: 11.5, height: 1.2, fontWeight: FontWeight.w600)),
                              ]),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Tabs extends StatefulWidget {
  const _Tabs();
  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final _seen = <int>{musicTab.value};
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: musicTab,
        builder: (_, t, __) {
          _seen.add(t);
          return IndexedStack(index: t, sizing: StackFit.expand, children: [
            _seen.contains(0) ? const ListenPage() : const SizedBox.shrink(),
            _seen.contains(1) ? const MusicSearch() : const SizedBox.shrink(),
            _seen.contains(2) ? const MusicLibrary() : const SizedBox.shrink(),
          ]);
        },
      );
}

/// Every page's background: the colours of a cover, melting into black.
class _Page extends StatefulWidget {
  final String art;
  final List<Widget> slivers;
  final Future<void> Function()? onRefresh;
  const _Page({this.art = '', required this.slivers, this.onRefresh});
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  final _down = ValueNotifier<bool>(false); // scrolled: the clock gets a background of its own

  @override
  void dispose() {
    _down.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final art = widget.art, onRefresh = widget.onRefresh, top = MediaQuery.paddingOf(context).top;
    final scroll = NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical) _down.value = n.metrics.pixels > 8;
        return false;
      },
      child: CustomScrollView(physics: onRefresh == null ? null : const AlwaysScrollableScrollPhysics(), keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, slivers: [
        SliverPadding(padding: EdgeInsets.only(top: top + 6)),
        ...widget.slivers,
        SliverPadding(padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 30)),
      ]),
    );
    return Material(
      color: C.bg,
      child: Stack(children: [
        if (!Lite.of(context))
          IgnorePointer(
            child: SizedBox(
              height: 400,
              width: double.infinity,
              child: Stack(fit: StackFit.expand, children: [
                if (art.isEmpty)
                  const Aurora()
                else
                  RepaintBoundary(child: ClipRect(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 44, sigmaY: 44, tileMode: TileMode.clamp), child: FittedBox(fit: BoxFit.cover, child: Art(art, size: 60, radius: 0))))),
                const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x7707090D), Color(0xBB07090D), C.bg], stops: [0, 0.55, 1]))),
              ]),
            ),
          ),
        onRefresh == null ? scroll : RefreshIndicator(onRefresh: onRefresh, child: scroll),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top + 10,
          child: IgnorePointer(
            child: ValueListenableBuilder<bool>(
              valueListenable: _down,
              builder: (_, d, __) => AnimatedOpacity(
                opacity: d ? 1 : 0,
                duration: const Duration(milliseconds: 160),
                child: const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [C.bg, Color(0xF207090D), Color(0x0007090D)], stops: [0, 0.8, 1]))),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

Widget _box(Widget w) => SliverToBoxAdapter(child: w);

Widget _title(BuildContext context, String t) => _box(Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 6),
      child: Row(children: [
        IconBox(Icons.menu, tip: 'Menu', onTap: () => _shellKey.currentState?.openDrawer()),
        const SizedBox(width: 14),
        Expanded(child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 29, fontWeight: FontWeight.w800, letterSpacing: -0.9))),
        IconButton(tooltip: 'Add music', icon: const Icon(Icons.add, size: 27), onPressed: () => plusSheet(context)),
        IconButton(tooltip: 'Music settings', icon: const Icon(Icons.tune, size: 24), onPressed: () => openMusic(context, const MusicSettings())),
      ]),
    ));

Widget _head(String t, {String sub = '', String act = '', VoidCallback? onAct}) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 26, 12, 10),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t, style: const TextStyle(color: C.text, fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: -0.4)),
            if (sub.isNotEmpty) Text(sub, style: dim),
          ]),
        ),
        if (act.isNotEmpty) TextButton(onPressed: onAct, child: Text(act)),
      ]),
    );

/// One line at the top when something stands in the way: offline mode, or the PC can't be reached.
class _Notice extends StatelessWidget {
  const _Notice();
  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final off = Mu.offline, t = Finder.trouble;
        if (!off && t.isEmpty && Store.apiKey.isNotEmpty) return const SizedBox.shrink();
        final key = Store.apiKey.isEmpty;
        final color = off ? C.accent : C.amber;
        return Container(
          margin: const EdgeInsets.fromLTRB(20, 6, 20, 8),
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(15)),
          child: Row(children: [
            Icon(off ? Icons.airplanemode_active : (key ? Icons.cloud_off : Icons.computer), color: color, size: 21),
            const SizedBox(width: 11),
            Expanded(
                child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Text(off ? 'Offline mode: only songs on this phone play' : (key ? 'Connect TorBox in the menu to play music' : t), style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.3)),
            )),
            if (off)
              TextButton(onPressed: () => Mu.offline = false, child: const Text('Turn off'))
            else if (!key)
              TextButton(
                  onPressed: () async {
                    Finder.trouble = '';
                    Mu.poke();
                    await Addons.renew().catchError((_) => false);
                    Keeper.again();
                  },
                  child: const Text('Try again')),
          ]),
        );
      });
}

// ---------- Listen ----------

class ListenPage extends StatefulWidget {
  const ListenPage({super.key});
  @override
  State<ListenPage> createState() => _ListenPageState();
}

class _ListenPageState extends State<ListenPage> {
  List<WebList> _popular = const [], _you = const [];
  List<Song> _top = const [];
  bool _busy = true;
  String _why = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var bad = 0;
    Future<void> go(Future<void> f) => f.then((_) {
          if (mounted) setState(() {});
        }, onError: (Object e) {
          bad++;
          _why = '$e';
        });
    final who = _artists().take(4).toList();
    await Future.wait([
      go(MusicWeb.popularLists().then((l) => _popular = l)),
      go(MusicWeb.topSongs().then((l) => _top = l)),
      go(() async {
        final out = <WebList>[];
        final have = {for (final p in Mu.lists) p.link};
        for (final a in who) {
          final l = await MusicWeb.searchLists(a.name).catchError((_) => const <WebList>[]);
          out.addAll(l.where((w) => !have.contains(w.link) && !out.any((x) => x.link == w.link)).take(3));
        }
        _you = out;
      }()),
    ]);
    if (mounted) setState(() => _busy = false);
    if (bad < 2) _why = '';
  }

  /// The artists you have and play the most.
  static List<Artist> _artists() {
    final n = <String, (Song, int)>{};
    for (final s in Mu.all()) {
      final k = mWords(leadArtist(s.artist)).join(' ');
      final h = n[k];
      n[k] = (h == null || (h.$1.artistId.isEmpty && s.artistId.isNotEmpty) ? s : h.$1, (h?.$2 ?? 0) + 1 + 2 * (Mu.plays[s.id]?.$1 ?? 0));
    }
    final l = n.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final x in l.take(15)) Artist(x.$1.artistId, leadArtist(x.$1.artist), art: x.$1.art)];
  }

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final now = Tunes.now.value, lists = [...Mu.lists]..sort((a, b) => (Mu.recent.contains(b.id) ? -Mu.recent.indexOf(b.id) : -99) - (Mu.recent.contains(a.id) ? -Mu.recent.indexOf(a.id) : -99));
        final fresh = _top.where((s) => Mu.holding(s).isEmpty).take(12).toList(), mixes = Mu.mixes(), who = _artists();
        return _Page(art: now?.art ?? '', onRefresh: _load, slivers: [
          _title(context, 'Home'),
          _box(const _Notice()),
          if (now != null) _box(const _Resume()),
          if (now == null && Mu.lists.isEmpty)
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(color: const Color(0xB3141A23), borderRadius: BorderRadius.circular(22), border: Border.all(color: C.stroke)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Your music starts here', style: TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  const Text('Search for a song or a playlist, or bring one in from Apple Music, Spotify or YouTube.', style: TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: PillButton('Search', primary: true, icon: Icons.search, height: 46, onTap: () => musicTab.value = 1)),
                    const SizedBox(width: 10),
                    Expanded(child: PillButton('Paste a link', icon: Icons.link, height: 46, onTap: () => importSheet(context))),
                  ]),
                ]),
              ),
            )),
          if (lists.isNotEmpty)
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: LayoutBuilder(
                  builder: (_, b) => Wrap(spacing: 10, runSpacing: 10, children: [
                        for (final p in lists.take(6))
                          SizedBox(
                            width: (b.maxWidth - 10) / 2,
                            height: 56,
                            child: Material(
                              color: const Color(0xCC1C232E),
                              borderRadius: BorderRadius.circular(12),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () => openMusic(context, ListPage(p)),
                                onLongPress: () => listMenu(context, p),
                                child: Row(children: [
                                  ListArt(p, size: 56, radius: 0),
                                  const SizedBox(width: 10),
                                  Expanded(child: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.15))),
                                  if (p.keep) const Padding(padding: EdgeInsets.only(right: 8), child: Icon(Icons.check_circle, color: C.accent, size: 16)),
                                ]),
                              ),
                            ),
                          ),
                      ])),
            )),
          if (_you.isNotEmpty) ...[_box(_head('Playlists for you', sub: 'From the artists you play')), _box(_Cards(_you, size: 176))],
          if (mixes.isNotEmpty) ...[
            _box(_head('Mixes from your songs')),
            _box(SizedBox(
              height: 128,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: mixes.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, i) {
                  final (n, sub, l) = mixes[i];
                  return Pressable(
                    onTap: () => Tunes.play(l, name: n, mix: true),
                    child: Container(
                      width: 196,
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(color: const [Color(0xFF7A2E55), Color(0xFF34448F), Color(0xFF82421F)][i % 3], borderRadius: BorderRadius.circular(18)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Icon(Icons.shuffle, size: 22),
                        const Spacer(),
                        Text(n, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w700)),
                        Text('$sub  \u00b7  ${many(l.length)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xDDF2F5F8), fontSize: 12.5)),
                      ]),
                    ),
                  );
                },
              ),
            )),
          ],
          if (_popular.isNotEmpty) ...[_box(_head('Popular playlists', sub: 'From Apple Music, played from your sources')), _box(_Cards(_popular.take(25).toList(), size: 150))],
          if (fresh.isNotEmpty) ...[
            _box(_head('Popular songs', sub: 'Not in your playlists yet')),
            SliverList.builder(itemCount: fresh.length, itemBuilder: (_, i) => SongRow(fresh[i], onTap: () => Tunes.play(fresh, first: fresh[i], name: 'Popular songs'))),
          ],
          if (who.length > 2) ...[
            _box(_head('Artists you play', act: 'Your stats', onAct: () => openMusic(context, const MusicStats()))),
            _box(SizedBox(
              height: 142,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: who.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => _Face(who[i], 104),
              ),
            )),
          ],
          if (_busy && _popular.isEmpty)
            _box(const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())))
          else if (_popular.isEmpty && _top.isEmpty && _why.isNotEmpty)
            _box(EmptyNote(Icons.cloud_off, 'Suggestions couldn\u2019t load', 'Your own music is still here. Pull down to try again.', action: PillButton('Try again', onTap: () {
              setState(() => _busy = true);
              _load();
            }))),
        ]);
      });
}

class _Resume extends StatelessWidget {
  const _Resume();
  @override
  Widget build(BuildContext context) {
    final s = Tunes.now.value!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Pressable(
        onTap: () => openPlayer(context),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: const Color(0x99141A23), borderRadius: BorderRadius.circular(22), border: Border.all(color: const Color(0x22FFFFFF))),
          child: Row(children: [
            Art(s.art, size: 104, radius: 14),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(Tunes.on.value ? 'Playing now' : 'Where you left off', style: dim),
                const SizedBox(height: 2),
                Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700)),
                Text([s.artist, if (Tunes.from.isNotEmpty) Tunes.from].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
                const SizedBox(height: 10),
                Row(children: [
                  PlayPause(builder: (playing, busy) => PillButton(busy ? 'Finding' : (playing ? 'Pause' : 'Play'), primary: true, height: 42, icon: busy ? Icons.search : (playing ? Icons.pause : Icons.play_arrow), onTap: Tunes.toggle)),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Tells its child whether music is playing, and whether the next song is still being found.
class PlayPause extends StatelessWidget {
  final Widget Function(bool playing, bool busy) builder;
  const PlayPause({super.key, required this.builder});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Tunes.on, Tunes.starting]),
        builder: (_, __) => StreamBuilder<PlayerState>(
          stream: Tunes.player.playerStateStream,
          builder: (_, s) {
            final st = s.data;
            final wait = Tunes.starting.value || (Tunes.on.value && (st?.playing ?? false) && (st?.processingState == ProcessingState.loading || st?.processingState == ProcessingState.buffering));
            return builder(Tunes.on.value && (st?.playing ?? false) && st?.processingState != ProcessingState.completed, wait);
          },
        ),
      );
}

class _Cards extends StatelessWidget {
  final List<WebList> l;
  final double size;
  const _Cards(this.l, {required this.size});
  @override
  Widget build(BuildContext context) => SizedBox(
        height: size + 52,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: l.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (_, i) => Pressable(
            onTap: () => openMusic(context, ListPage.web(l[i])),
            onLongPress: () {
              HapticFeedback.mediumImpact();
              webMenu(context, l[i]);
            },
            child: SizedBox(
              width: size,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Stack(children: [
                  Art(l[i].art, size: size, radius: 14, icon: Icons.queue_music),
                  if (ownCopy(l[i].link) != null) const Positioned(top: 8, right: 8, child: Icon(Icons.check_circle, color: C.accent, size: 24)),
                ]),
                const SizedBox(height: 8),
                Text(l[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600, height: 1.2)),
                Text(l[i].by.isEmpty ? 'Playlist' : l[i].by, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5, height: 1.25)),
              ]),
            ),
          ),
        ),
      );
}

class _Face extends StatelessWidget {
  final Artist a;
  final double size;
  const _Face(this.a, this.size);
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: () => openArtist(context, Song('', '', a.name, artistId: a.id, art: a.art)),
        child: SizedBox(
          width: size,
          child: Column(children: [
            Art(a.art, size: size, radius: size / 2, icon: Icons.person),
            const SizedBox(height: 8),
            Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
          ]),
        ),
      );
}

// ---------- Library ----------

class MusicLibrary extends StatefulWidget {
  const MusicLibrary({super.key});
  @override
  State<MusicLibrary> createState() => _MusicLibraryState();
}

class _MusicLibraryState extends State<MusicLibrary> {
  int _what = 0;

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final mine = Mu.all(), saved = [for (final s in mine) if (Mu.files.containsKey(s.id)) s];
        final left = Keeper.left;
        Widget songs(List<Song> l, String name) => SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => SongRow(l[i], onTap: () => Tunes.play(l, first: l[i], name: name)));
        final artists = {for (final s in mine) mWords(leadArtist(s.artist)).join(' '): s}.values.toList()..sort((a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()));
        return _Page(slivers: [
          _title(context, 'Library'),
          _box(const _Notice()),
          _box(chipRow([
            for (final (i, n) in ['Playlists', 'On this phone', 'Songs', 'Artists'].indexed) pickChip(n, _what == i, () => setState(() => _what = i), icon: i == 1 ? Icons.check_circle : null),
          ], padding: const EdgeInsets.fromLTRB(20, 4, 20, 14))),
          if (_what == 0) ...[
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(children: [
                Expanded(child: PillButton('New', icon: Icons.add, height: 46, onTap: () => newList(context, const []))),
                const SizedBox(width: 10),
                Expanded(child: PillButton('Import', icon: Icons.link, height: 46, onTap: () => importSheet(context))),
                if (Mu.lists.length > 1) ...[const SizedBox(width: 10), Expanded(child: PillButton('Combine', height: 46, onTap: () => openMusic(context, const CombinePage())))],
              ]),
            )),
            if (Mu.lists.isEmpty) _box(EmptyNote(Icons.queue_music, 'No playlists yet', 'Search for one, bring one in with a link, or start your own.', action: PillButton('Find playlists', primary: true, icon: Icons.search, onTap: () => musicTab.value = 1))),
            SliverList.builder(itemCount: Mu.lists.length, itemBuilder: (_, i) => ListRow(Mu.lists[i])),
            if (mine.isNotEmpty) ...[
              _box(_head('Smart playlists', sub: 'These fill themselves')),
              SliverList.builder(itemCount: Mu.smartNames.length, itemBuilder: (_, i) => _SmartRow(i)),
            ],
          ],
          if (_what == 1) ...[
            if (left > 0)
              _box(Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: C.purple.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(16)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Saving ${many(left)}', style: const TextStyle(color: C.text, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(minHeight: 7, color: C.purple, value: saved.isEmpty ? null : saved.length / math.max(1, Mu.wanted().length))),
                    const SizedBox(height: 7),
                    const Text('Keep Bad Wolf open, or music playing, until it\u2019s done.', style: dim),
                  ]),
                ),
              )),
            if (saved.isNotEmpty)
              _box(Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(children: [
                  Expanded(child: Text('${many(saved.length)} play with no signal', style: dim)),
                  PillButton('Shuffle', icon: Icons.shuffle, primary: true, height: 42, onTap: () => Tunes.play(saved, name: 'On this phone', mix: true)),
                ]),
              ))
            else if (left == 0)
              _box(const EmptyNote(Icons.arrow_circle_down, 'Nothing saved yet', 'Tap the arrow next to a playlist to keep it on this phone.')),
            songs(saved, 'On this phone'),
          ],
          if (_what == 2) ...[
            if (mine.isEmpty) _box(const EmptyNote(Icons.music_note, 'No songs yet', 'Songs you add to a playlist or save show up here.')),
            songs(mine, 'Your songs'),
          ],
          if (_what == 3)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 16, crossAxisSpacing: 14, childAspectRatio: 0.74),
                itemCount: artists.length,
                itemBuilder: (_, i) => LayoutBuilder(builder: (_, b) => _Face(Artist(artists[i].artistId, leadArtist(artists[i].artist), art: artists[i].art), b.maxWidth)),
              ),
            ),
        ]);
      });
}

/// One of your playlists in a list, with how much of it is ready or saved.
class ListRow extends StatelessWidget {
  final Playlist p;
  const ListRow(this.p, {super.key});
  @override
  Widget build(BuildContext context) {
    final l = Mu.of(p), n = l.length, saved = l.where((s) => Mu.files.containsKey(s.id)).length;
    final missing = l.where((s) => Mu.step(s).$1 == Stage.missing).length;
    final done = p.keep && n > 0 && saved >= n - missing;
    return InkWell(
      onTap: () => openMusic(context, ListPage(p)),
      onLongPress: () {
        HapticFeedback.mediumImpact();
        listMenu(context, p);
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
        child: Row(children: [
          ListArt(p, size: 64),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16, fontWeight: FontWeight.w600)),
              Text([many(n), if (p.by.isNotEmpty) p.by].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
              if (p.keep && !done && n > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 7, right: 6),
                  child: Row(children: [Expanded(child: bar(saved / n, C.purple)), const SizedBox(width: 8), Text('$saved of $n', style: const TextStyle(color: C.purple, fontSize: 12, fontWeight: FontWeight.w700))]),
                )
              else if (done)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(children: [const Icon(Icons.check_circle, size: 14, color: C.accent), const SizedBox(width: 4), Text(missing > 0 ? 'On phone, $missing not found' : 'On phone', style: const TextStyle(color: C.accent, fontSize: 12.5, fontWeight: FontWeight.w600))]),
                ),
            ]),
          ),
          keepButton(context, p),
          SizedBox(width: 36, child: IconButton(padding: EdgeInsets.zero, tooltip: 'More', icon: const Icon(Icons.more_vert, color: C.muted, size: 21), onPressed: () => listMenu(context, p))),
        ]),
      ),
    );
  }
}

class _WebRow extends StatelessWidget {
  final WebList w;
  const _WebRow(this.w);
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => openMusic(context, ListPage.web(w)),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          webMenu(context, w);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 7, 8, 7),
          child: Row(children: [
            Art(w.art, size: 60, radius: 11, icon: Icons.queue_music),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(w.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                Text(w.by.isEmpty ? 'Playlist' : w.by, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
              ]),
            ),
            webKeep(context, w),
            SizedBox(width: 36, child: IconButton(padding: EdgeInsets.zero, tooltip: 'More', icon: const Icon(Icons.more_vert, color: C.muted, size: 21), onPressed: () => webMenu(context, w))),
          ]),
        ),
      );
}

/// "8 of 12 yours", from the songs of yours that name this album.
String haveOf(Album a) {
  final name = mWords(plainName(a.name)).join(' '), who = mWords(leadArtist(a.artist)).join(' ');
  final n = {
    for (final s in Mu.all())
      if ((s.albumId.isNotEmpty && s.albumId == a.id) || (s.album.isNotEmpty && mWords(plainName(s.album)).join(' ') == name && mWords(leadArtist(s.artist)).join(' ') == who)) s.key,
  }.length;
  return n == 0 ? '' : (a.count > 0 ? '${math.min(n, a.count)} of ${a.count} yours' : '$n yours');
}

class _AlbumRow extends StatelessWidget {
  final Album a;
  const _AlbumRow(this.a);
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => openMusic(context, AlbumPage(a)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 7, 16, 7),
          child: Row(children: [
            Art(a.art, size: 60, radius: 11, icon: Icons.album),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                Text([a.artist, if (a.year.isNotEmpty) a.year, if (haveOf(a) case final h when h.isNotEmpty) h].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
              ]),
            ),
            const Icon(Icons.chevron_right, color: C.muted),
          ]),
        ),
      );
}

// ---------- Search ----------

class MusicSearch extends StatefulWidget {
  const MusicSearch({super.key});
  @override
  State<MusicSearch> createState() => _MusicSearchState();
}

class _MusicSearchState extends State<MusicSearch> {
  final _t = TextEditingController();
  Timer? _wait;
  String _q = '';
  Found? _f;
  bool _busy = false;
  String _bad = '';
  int _what = 0;

  static const _tiles = [
    ('Pop punk', Color(0xFFB8386C), Icons.bolt), ('Emo', Color(0xFF4353C9), Icons.favorite), ('Hip-hop', Color(0xFF7A48BF), Icons.graphic_eq), ('Rock', Color(0xFFB9561A), Icons.whatshot), //
    ('Road trip', Color(0xFF1E7F87), Icons.directions_car), ('Hits', Color(0xFF2F6FC0), Icons.trending_up), ('Country', Color(0xFF55781F), Icons.landscape), ('Throwbacks', Color(0xFF9A7A12), Icons.history),
    ('Workout', Color(0xFFB03A3A), Icons.fitness_center), ('Chill', Color(0xFF3C6A74), Icons.nightlight_round), ('Party', Color(0xFFA23CA0), Icons.celebration), ('Alternative', Color(0xFF4A5B78), Icons.album),
  ];

  @override
  void dispose() {
    _wait?.cancel();
    _t.dispose();
    super.dispose();
  }

  void _typed(String v) {
    _wait?.cancel();
    if (v.trim().isEmpty) {
      setState(() {
        _q = '';
        _f = null;
        _busy = false;
      });
      return;
    }
    if (MusicWeb.isLink(v)) {
      _t.clear();
      importLink(context, v.trim());
      return;
    }
    setState(() {});
    _wait = Timer(const Duration(milliseconds: 450), () => _go(v.trim()));
  }

  Future<void> _go(String q, {bool enter = false}) async {
    _wait?.cancel();
    if (q.isEmpty || (q == _q && _f != null && !enter)) return;
    setState(() {
      _q = q;
      _f = null;
      _busy = true;
      _bad = '';
      _what = 0;
    });
    try {
      final f = await MusicWeb.search(q, (f) {
        if (mounted && _q == q) setState(() => _f = f);
      });
      if (!mounted || _q != q) return;
      setState(() => _f = f);
      if (!f.isEmpty) {
        final r = [q, for (final x in Store.p.getStringList('mu_searches') ?? const <String>[]) if (x.toLowerCase() != q.toLowerCase() && !q.toLowerCase().startsWith(x.toLowerCase())) x];
        Store.p.setStringList('mu_searches', r.take(12).toList());
      }
      // Say which of the first songs can be had right now.
      Finder.lookNoMore();
      Finder.lookAll(f.songs.take(6));
    } catch (e) {
      if (mounted && _q == q) setState(() => _bad = '$e');
    } finally {
      if (mounted && _q == q) setState(() => _busy = false);
    }
  }

  void _pick(String q) {
    _t.text = q;
    FocusManager.instance.primaryFocus?.unfocus();
    _go(q, enter: true);
  }

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final f = _f, past = Store.p.getStringList('mu_searches') ?? const <String>[];
        List<T> cut<T>(List<T> l, int n) => _what == 0 ? l.take(n).toList() : l;
        bool on(int i) => _what == 0 || _what == i;
        final songs = f == null ? const <Song>[] : cut(f.songs, 6);
        final mine = _q.isEmpty ? const <Playlist>[] : Mu.lists.where((p) => p.name.toLowerCase().contains(_q.toLowerCase())).toList();
        return _Page(slivers: [
          _title(context, 'Search'),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
            child: TextField(
              controller: _t,
              onChanged: _typed,
              onSubmitted: (v) => _go(v.trim(), enter: true),
              textInputAction: TextInputAction.search,
              autocorrect: false,
              style: const TextStyle(fontSize: 16.5),
              decoration: InputDecoration(
                hintText: 'Songs, playlists, artists, albums',
                prefixIcon: const Icon(Icons.search, color: C.accent),
                suffixIcon: _t.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close, color: C.muted),
                        onPressed: () {
                          _t.clear();
                          _typed('');
                        }),
              ),
            ),
          )),
          if (_busy) _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 10), child: ClipRRect(borderRadius: BorderRadius.all(Radius.circular(3)), child: LinearProgressIndicator(minHeight: 4)))),
          _box(const _Notice()),
          if (_q.isEmpty) ...[
            if (past.isNotEmpty) ...[
              _box(_head('Recent', act: 'Clear', onAct: () => setState(() => Store.p.remove('mu_searches')))),
              _box(chipRow([for (final x in past) pickChip(x, false, () => _pick(x), icon: Icons.history)], padding: const EdgeInsets.symmetric(horizontal: 20))),
            ],
            _box(_head('Browse')),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, mainAxisExtent: 92),
                itemCount: _tiles.length,
                itemBuilder: (_, i) => Pressable(
                  onTap: () => _pick(_tiles[i].$1),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(color: _tiles[i].$2, borderRadius: BorderRadius.circular(17)),
                    child: Stack(children: [
                      Positioned(right: -10, bottom: -12, child: Transform.rotate(angle: 0.3, child: Icon(_tiles[i].$3, size: 72, color: const Color(0x44FFFFFF)))),
                      Padding(padding: const EdgeInsets.all(13), child: Text(_tiles[i].$1, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700))),
                    ]),
                  ),
                ),
              ),
            ),
          ] else ...[
            _box(chipRow([for (final (i, n) in ['All', 'Songs', 'Playlists', 'Artists', 'Albums'].indexed) pickChip(n, _what == i, () => setState(() => _what = i))], padding: const EdgeInsets.fromLTRB(20, 0, 20, 4))),
            if (f == null && _busy)
              _box(Shimmer(
                child: Column(children: [
                  for (var i = 0; i < 6; i++)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                      child: Row(children: [
                        Container(width: 52, height: 52, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(9))),
                        const SizedBox(width: 13),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Container(height: 13, width: 170, color: C.card), const SizedBox(height: 8), Container(height: 11, width: 100, color: C.card)])),
                      ]),
                    ),
                ]),
              )),
            if (f != null) ...[
              if (on(2) && mine.isNotEmpty) ...[_box(_head('In your library')), SliverList.builder(itemCount: mine.length, itemBuilder: (_, i) => ListRow(mine[i]))],
              if (on(1) && songs.isNotEmpty) ...[
                _box(_head('Songs', act: _what == 0 && f.songs.length > 6 ? 'See all' : '', onAct: () => setState(() => _what = 1))),
                SliverList.builder(itemCount: songs.length, itemBuilder: (_, i) => SongRow(songs[i], onTap: () => Tunes.play(f.songs, first: songs[i], name: 'Search: $_q'))),
              ],
              if (on(2) && f.lists.isNotEmpty) ...[
                _box(_head('Playlists', act: _what == 0 && f.lists.length > 5 ? 'See all' : '', onAct: () => setState(() => _what = 2))),
                SliverList.builder(itemCount: cut(f.lists, 5).length, itemBuilder: (_, i) => _WebRow(f.lists[i])),
              ],
              if (on(3) && f.artists.isNotEmpty) ...[
                _box(_head('Artists')),
                _box(SizedBox(
                  height: 142,
                  child: ListView.separated(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20), itemCount: f.artists.length, separatorBuilder: (_, __) => const SizedBox(width: 14), itemBuilder: (_, i) => _Face(f.artists[i], 104)),
                )),
              ],
              if (on(4) && f.albums.isNotEmpty) ...[
                _box(_head('Albums', act: _what == 0 && f.albums.length > 4 ? 'See all' : '', onAct: () => setState(() => _what = 4))),
                SliverList.builder(itemCount: cut(f.albums, 4).length, itemBuilder: (_, i) => _AlbumRow(f.albums[i])),
              ],
              if (!_busy && f.isEmpty && mine.isEmpty) _box(EmptyNote(Icons.search_off, 'Nothing found', 'Nothing matches "$_q". Try fewer words.')),
            ],
            if (_bad.isNotEmpty) _box(EmptyNote(Icons.cloud_off, "Couldn't search", 'Check your connection and try again.', action: PillButton('Try again', onTap: () => _go(_q, enter: true)))),
          ],
        ]);
      });
}

// ---------- a playlist ----------

class ListPage extends StatefulWidget {
  final Playlist? own;
  final WebList? web;
  const ListPage(Playlist this.own, {super.key}) : web = null;
  const ListPage.web(WebList this.web, {super.key}) : own = null;
  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  List<Song>? _songs;
  String _name = '', _by = '', _art = '', _note = '', _bad = '';
  Set<String>? _sel;
  bool _tools = false;
  String _find = '';
  int _only = 0, _sort = 0;

  /// What the list shows: searched, filtered and sorted.
  List<Song> _view(List<Song> l) {
    if (!_tools) return l;
    final q = mWords(_find).join(' ');
    final out = [
      for (final s in l)
        if ((q.isEmpty || '${mWords(s.title).join(' ')} ${mWords(s.artist).join(' ')}'.contains(q)) &&
            switch ((_only, Mu.step(s).$1)) {
              (0, _) => true,
              (1, Stage.ready || Stage.saved || Stage.saving) => true,
              (2, Stage.saved) => true,
              (3, Stage.slow || Stage.getting || Stage.queued) => true,
              (4, Stage.missing) => true,
              _ => false,
            })
          s,
    ];
    int by(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    if (_sort == 1) out.sort((a, b) => by(a.title, b.title));
    if (_sort == 2) out.sort((a, b) => by(a.artist, b.artist) != 0 ? by(a.artist, b.artist) : by(a.title, b.title));
    if (_sort == 3) return out.reversed.toList();
    return out;
  }

  Playlist? get own => widget.own != null ? Mu.list(widget.own!.id) : ownCopy(widget.web!.link);

  @override
  void initState() {
    super.initState();
    final w = widget.web;
    if (w != null) {
      _name = w.name;
      _by = w.by;
      _art = w.art;
      _load();
    } else {
      final p = widget.own!;
      Mu.recent = [p.id, ...Mu.recent.where((x) => x != p.id)].take(20).toList();
      Store.p.setStringList('mu_recent', Mu.recent);
      WidgetsBinding.instance.addPostFrameCallback((_) => _look());
    }
  }

  @override
  void dispose() {
    Finder.lookNoMore();
    super.dispose();
  }

  void _look() {
    Finder.lookNoMore();
    Finder.lookAll(_list().take(150));
  }

  Future<void> _load() async {
    setState(() => _bad = '');
    try {
      final (n, by, art, l, note) = await MusicWeb.open(widget.web!.link);
      if (!mounted) return;
      setState(() {
        _songs = l;
        if (_name.isEmpty) _name = n;
        if (_by.isEmpty) _by = by;
        if (_art.isEmpty) _art = art;
        _note = note;
      });
      _look();
    } catch (e) {
      if (mounted) setState(() => _bad = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  List<Song> _list() => own != null ? Mu.of(own!) : (_songs ?? const []);

  void _pickOne(Song s) => setState(() {
        final x = _sel ??= {};
        if (!x.remove(s.id)) x.add(s.id);
      });

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final p = own;
        if (widget.own != null && p == null) {
          return const _Page(slivers: [SliverToBoxAdapter(child: EmptyNote(Icons.queue_music, 'This playlist is gone', 'It was deleted.'))]);
        }
        final l = _list(), v = _view(l), name = p?.name ?? _name, by = p?.by ?? _by, art = p?.art.isNotEmpty == true ? p!.art : _art;
        // With Enhance on, new songs stand between yours. Not while you filter, sort or pick.
        final rows = p != null && !_tools && _sel == null && Fresh.on(p.id) ? Fresh.mixed(p) : [for (final s in v) (s, false)];
        final fresh = {for (final (s, isNew) in rows) if (isNew) s.id}, all = fresh.isEmpty ? v : [for (final (s, _) in rows) s];
        final saved = l.where((s) => Mu.files.containsKey(s.id)).length;
        final saving = saved < l.where((s) => Mu.step(s).$1 != Stage.missing).length;
        final mins = l.fold<int>(0, (n, s) => n + s.ms) ~/ 60000;
        final picked = [for (final s in l) if (_sel?.contains(s.id) ?? false) s];
        return PopScope(
          canPop: _sel == null,
          onPopInvokedWithResult: (did, _) {
            if (!did && _sel != null) setState(() => _sel = null);
          },
          child: Stack(children: [
            _Page(art: art.isNotEmpty ? art : (l.firstOrNull?.art ?? ''), slivers: [
              _box(Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(children: [
                  IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop()),
                  const Spacer(),
                  if (_sel != null) ...[
                    TextButton(onPressed: () => setState(() => _sel = picked.length >= v.length ? {} : {for (final s in v) s.id}), child: Text(picked.length >= v.length ? 'None' : 'All')),
                    TextButton(onPressed: () => setState(() => _sel = null), child: const Text('Done')),
                  ] else ...[
                    if (l.length > 5)
                      IconButton(
                          tooltip: 'Search, filter and sort',
                          icon: Icon(Icons.filter_list, color: _tools ? C.accent : C.text),
                          onPressed: () => setState(() {
                                _tools = !_tools;
                                _find = '';
                                _only = _sort = 0;
                              })),
                    if (l.isNotEmpty) TextButton(onPressed: () => setState(() => _sel = {}), child: const Text('Select')),
                    IconButton(
                        tooltip: 'More',
                        icon: const Icon(Icons.more_horiz),
                        onPressed: () => p != null
                            ? listMenu(context, p, onSelect: () => setState(() => _sel = {}), onGone: () {
                                if (mounted) Navigator.of(this.context).maybePop();
                              })
                            : webMenu(context, widget.web!)),
                  ],
                ]),
              )),
              _box(Center(child: art.isEmpty && p != null ? ListArt(p, size: 212, radius: 18) : Art(art, size: 212, radius: 18, icon: Icons.queue_music))),
              _box(Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                child: Column(children: [
                  Text(name, textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 25, fontWeight: FontWeight.w800, letterSpacing: -0.6, height: 1.15)),
                  const SizedBox(height: 5),
                  Text([if (by.isNotEmpty) by, if (l.isNotEmpty) many(l.length), if (mins > 0) mins >= 60 ? '${mins ~/ 60} h ${mins % 60} m' : '$mins min'].join('  \u00b7  '), textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 14)),
                ]),
              )),
              if (l.isNotEmpty) ...[
                _box(Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: Row(children: [
                    Expanded(child: PillButton('Play', primary: true, icon: Icons.play_arrow, onTap: () => Tunes.play(fresh.isEmpty ? l : all, name: name, id: p?.id ?? '', mix: false, fresh: fresh))),
                    const SizedBox(width: 11),
                    Expanded(child: PillButton('Shuffle', icon: Icons.shuffle, onTap: () => Tunes.play(l, name: name, id: p?.id ?? '', mix: true))),
                  ]),
                )),
                _box(Padding(
                  padding: const EdgeInsets.fromLTRB(20, 11, 20, 0),
                  child: Row(children: [
                    Expanded(
                      child: _Tile(p?.keep != true ? Icons.arrow_circle_down : (saving ? Icons.downloading : Icons.check_circle), p?.keep != true ? 'Save offline' : (saving ? 'Saving $saved/${l.length}' : 'On this phone'), p?.keep != true ? C.text : (saving ? C.purple : C.accent), () => p != null ? toggleKeep(context, p) : saveWeb(context, widget.web!, true)),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                        child: p != null
                            ? _Tile(Icons.add, 'Add songs', C.text, () {
                                Mu.lastList = p.id;
                                musicNav.currentState?.popUntil((r) => r.isFirst);
                                musicTab.value = 1;
                              })
                            : _Tile(Icons.library_add_outlined, 'Add to Library', C.text, () => saveWeb(context, widget.web!, false))),
                    const SizedBox(width: 9),
                    Expanded(
                      child: p != null
                          ? _Tile(Icons.auto_awesome, Fresh.on(p.id) ? 'Enhance is on' : 'Enhance', Fresh.on(p.id) ? C.amber : C.text, () => toggleFresh(context, p), on: Fresh.on(p.id))
                          : _Tile(Icons.playlist_add, 'Add all to\u2026', C.text, () => addSheet(context, l)),
                    ),
                  ]),
                )),
                if (p != null) _box(FreshLine(p)),
                _box(Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 6), child: ListProgress(l, keep: p?.keep ?? false))),
                if (p != null) _box(NamesLine(l)),
                if (p != null) _box(MissingLine(p.id, l)),
                if (p?.keep != true) _box(ReadyAll(l, name: name)),
              ],
              if (_tools) ...[
                _box(Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                  child: TextField(onChanged: (x) => setState(() => _find = x), autocorrect: false, decoration: const InputDecoration(hintText: 'Search in this playlist', prefixIcon: Icon(Icons.search, color: C.accent))),
                )),
                _box(chipRow([
                  for (final (i, n) in ['All', 'Ready', 'On phone', 'Slow', 'Not found'].indexed) pickChip(n, _only == i, () => setState(() => _only = i)),
                ], padding: const EdgeInsets.fromLTRB(20, 0, 20, 8))),
                _box(chipRow([
                  for (final (i, n) in ['Playlist order', 'Title', 'Artist', 'Newest first'].indexed) pickChip(n, _sort == i, () => setState(() => _sort = i), icon: i == _sort ? Icons.sort : null),
                ], padding: const EdgeInsets.fromLTRB(20, 0, 20, 8))),
                if (v.isEmpty && l.isNotEmpty) _box(const Padding(padding: EdgeInsets.all(28), child: Center(child: Text('No songs match', style: dim)))),
              ],
              _box(const _Notice()),
              if (_note.isNotEmpty) _box(Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text(_note, style: dim))),
              if (p == null && _songs == null && _bad.isEmpty) _box(const Padding(padding: EdgeInsets.all(44), child: Center(child: CircularProgressIndicator()))),
              if (_bad.isNotEmpty) _box(EmptyNote(Icons.cloud_off, "Couldn't open this playlist", _bad, action: PillButton('Try again', onTap: _load))),
              if (p != null && l.isEmpty)
                _box(EmptyNote(Icons.music_note, 'Nothing in here yet', 'Search for songs and tap the add button next to them.', action: PillButton('Find songs', primary: true, icon: Icons.search, onTap: () {
                  Mu.lastList = p.id;
                  musicNav.currentState?.popUntil((r) => r.isFirst);
                  musicTab.value = 1;
                }))),
              SliverList.builder(
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final (s, isNew) = rows[i];
                  void go() => Tunes.play(all, first: s, name: name, id: p?.id ?? '', mix: false, fresh: fresh);
                  return isNew ? FreshRow(p!, s, key: ValueKey('new ${s.id}'), onTap: go) : SongRow(s, inList: p, picked: _sel?.contains(s.id), onPick: () => _pickOne(s), onTap: go);
                },
              ),
              if (_sel != null) _box(const SizedBox(height: 70)),
            ]),
            if (_sel != null)
              Positioned(
                left: 12,
                right: 12,
                bottom: MediaQuery.paddingOf(context).bottom + 8,
                child: Material(
                  color: C.accent,
                  borderRadius: BorderRadius.circular(20),
                  child: SizedBox(
                    height: 58,
                    child: Row(children: [
                      const SizedBox(width: 16),
                      Expanded(child: Text(picked.isEmpty ? 'Pick songs' : '${picked.length} picked', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700))),
                      for (final (icon, tip, go) in <(IconData, String, VoidCallback)>[
                        (Icons.playlist_add, 'Add to a playlist', () => addSheet(context, picked)),
                        (Icons.playlist_play, 'Play next', () {
                          Tunes.playNext(picked);
                          say(context, '${many(picked.length)} play next');
                        }),
                        (Icons.arrow_circle_down, 'Save to this phone', () {
                          for (final s in picked) {
                            Mu.keepSong(s, true);
                          }
                          say(context, 'Saving ${many(picked.length)} to this phone');
                        }),
                        if (p != null)
                          (Icons.delete_outline, 'Remove from this playlist', () {
                            final before = List<String>.from(p.songs);
                            Mu.drop(p, [for (final s in picked) s.id]);
                            say(context, '${many(picked.length)} removed', undo: () {
                              p.songs = before;
                              Mu.save(['lists']);
                              Mu.onKeep();
                            });
                          }),
                      ])
                        IconButton(
                            tooltip: tip,
                            icon: Icon(icon, color: Colors.black, size: 27),
                            onPressed: picked.isEmpty
                                ? null
                                : () {
                                    go();
                                    setState(() => _sel = null);
                                  }),
                      const SizedBox(width: 6),
                    ]),
                  ),
                ),
              ),
          ]),
        );
      });
}

class _Tile extends StatelessWidget {
  final IconData icon;
  final String name;
  final Color color;
  final VoidCallback onTap;
  final bool? on; // for one that's a switch
  const _Tile(this.icon, this.name, this.color, this.onTap, {this.on});
  @override
  Widget build(BuildContext context) => Semantics(button: true, toggled: on, child: _body());
  Widget _body() => Material(
        color: on == true ? color.withValues(alpha: 0.2) : const Color(0xB31C232E),
        borderRadius: BorderRadius.circular(15),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: SizedBox(
            height: 62,
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 4),
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );
}

// ---------- new songs picked for a playlist ----------

class FreshPage extends StatelessWidget {
  final Playlist list;
  const FreshPage(this.list, {super.key});
  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final all = Fresh.pool(list.id), l = [...all.where(Tunes.playable), ...all.where((s) => !Tunes.playable(s))];
        return _Page(art: list.art.isNotEmpty ? list.art : (l.firstOrNull?.art ?? ''), slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('New for you', style: TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)),
              Text('Picked to go with "${list.name}". Tap one to hear it, + to keep it. Hold one for more.', style: dim),
              const SizedBox(height: 14),
              const Text('How often in the playlist', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              const SizedBox(height: 8),
              Segments(const ['Every 2', 'Every 3', 'Every 5', 'Every 10'], math.max(0, const [2, 3, 5, 10].indexOf(Fresh.everyOf(list.id))), (i) => Fresh.setEvery(list, const [2, 3, 5, 10][i])),
              const SizedBox(height: 12),
              Wrap(spacing: 10, runSpacing: 10, children: [
                if (l.where(Tunes.playable).length case final n when n > 1)
                  PillButton('Add all $n that are ready', icon: Icons.playlist_add, height: 44, onTap: () => addTo(context, list, l.where(Tunes.playable).toList())),
                if (Fresh.on(list.id)) PillButton(Fresh.busy(list.id) ? 'Looking\u2026' : 'Pick other songs', icon: Icons.refresh, height: 44, onTap: () => unawaited(Fresh.others(list))),
              ]),
            ]),
          )),
          if (l.isEmpty) _box(const EmptyNote(Icons.auto_awesome, 'Nothing picked yet', 'It looks for new songs while you play the playlist.')),
          SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => FreshRow(list, l[i], onTap: () => Tunes.play(l, first: l[i], name: 'New for ${list.name}', mix: false))),
        ]);
      });
}

// ---------- an album, an artist ----------

class AlbumPage extends StatefulWidget {
  final Album album;
  const AlbumPage(this.album, {super.key});
  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  List<Song>? _l;
  bool _bad = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    Finder.lookNoMore();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _bad = false);
    try {
      final l = await MusicWeb.albumSongs(widget.album.id);
      if (!mounted) return;
      setState(() => _l = l);
      Finder.lookNoMore();
      Finder.lookAll(l);
    } catch (_) {
      if (mounted) setState(() => _bad = true);
    }
  }

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final a = widget.album, l = _l ?? const <Song>[];
        final kept = l.isNotEmpty && l.every((s) => Mu.singles.contains(s.id));
        return _Page(art: a.art, slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(Center(child: Art(a.art, size: 212, radius: 18, icon: Icons.album))),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Column(children: [
              Text(a.name, textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.6, height: 1.15)),
              TextButton(onPressed: () => openArtist(context, Song('', '', a.artist, artistId: a.artistId, art: a.art)), child: Text(a.artist, style: const TextStyle(fontSize: 16))),
              Text([if (a.year.isNotEmpty) a.year, if (l.isNotEmpty) many(l.length), if (Mu.yours(l) case final n when n > 0) n == l.length ? 'All in your library' : '$n of ${l.length} in your library'].join('  \u00b7  '), textAlign: TextAlign.center, style: dim),
            ]),
          )),
          if (l.isNotEmpty) ...[
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(children: [
                Expanded(child: PillButton('Play', primary: true, icon: Icons.play_arrow, onTap: () => Tunes.play(l, name: a.name, mix: false))),
                const SizedBox(width: 11),
                Expanded(child: PillButton('Shuffle', icon: Icons.shuffle, onTap: () => Tunes.play(l, name: a.name, mix: true))),
              ]),
            )),
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 11, 20, 0),
              child: Row(children: [
                Expanded(
                    child: _Tile(kept ? Icons.check_circle : Icons.arrow_circle_down, kept ? 'On this phone' : 'Save offline', kept ? C.accent : C.text, () async {
                  if (!kept && !await askSize(context, l)) return;
                  if (!context.mounted) return;
                  for (final s in l) {
                    Mu.keepSong(s, !kept);
                  }
                  say(context, kept ? 'Removed from this phone' : 'Saving ${many(l.length)} to this phone');
                })),
                const SizedBox(width: 9),
                Expanded(child: _Tile(Icons.playlist_add, 'Add all to\u2026', C.text, () => addSheet(context, l))),
                const SizedBox(width: 9),
                Expanded(child: _Tile(Icons.library_add_outlined, 'New playlist', C.text, () => newList(context, l, name: a.name))),
              ]),
            )),
            _box(Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 6), child: ListProgress(l))),
            if (!kept) _box(ReadyAll(l, name: a.name, album: true)),
          ] else if (_bad)
            _box(EmptyNote(Icons.cloud_off, "Couldn't open this album", 'Check your connection.', action: PillButton('Try again', onTap: _load)))
          else
            _box(const Padding(padding: EdgeInsets.all(44), child: Center(child: CircularProgressIndicator()))),
          SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => SongRow(l[i], showArt: false, number: i + 1, onTap: () => Tunes.play(l, first: l[i], name: a.name, mix: false))),
        ]);
      });
}

class ArtistPage extends StatefulWidget {
  final Artist artist;
  const ArtistPage(this.artist, {super.key});
  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  List<Song> _songs = const [];
  List<Album> _albums = const [];
  List<WebList> _lists = const [];
  bool _busy = true, _all = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    Finder.lookNoMore();
    super.dispose();
  }

  Future<void> _load() async {
    final a = widget.artist;
    Future<void> go(Future<void> f) => f.then((_) {
          if (mounted) setState(() {});
        }, onError: (_) {});
    await Future.wait([
      go(MusicWeb.artistSongs(a.id).then((l) {
        _songs = l;
        Finder.lookNoMore();
        Finder.lookAll(l.take(6));
        unawaited(Finder.warm(l.take(5).toList()).catchError((_) {}));
      })),
      go(MusicWeb.artistAlbums(a.id).then((l) => _albums = l)),
      go(MusicWeb.searchLists(a.name).then((l) => _lists = l.take(12).toList())),
    ]);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final a = widget.artist, art = a.art.isNotEmpty ? a.art : (_songs.firstOrNull?.art ?? ''), l = _all ? _songs : _songs.take(6).toList();
        final mine = [for (final s in Mu.all()) if (mWords(leadArtist(s.artist)).join(' ') == mWords(a.name).join(' ')) s];
        return _Page(art: art, slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(Center(child: Art(art, size: 170, radius: 85, icon: Icons.person))),
          _box(Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 0), child: Text(a.name, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.8)))),
          if (_songs.isNotEmpty)
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(children: [
                Expanded(child: PillButton('Play', primary: true, icon: Icons.play_arrow, onTap: () => Tunes.play(_songs, name: a.name, mix: false))),
                const SizedBox(width: 11),
                Expanded(child: PillButton('Shuffle', icon: Icons.shuffle, onTap: () => Tunes.play(_songs, name: a.name, mix: true))),
              ]),
            )),
          _box(const _Notice()),
          if (_busy && _songs.isEmpty) _box(const Padding(padding: EdgeInsets.all(44), child: Center(child: CircularProgressIndicator()))),
          if (!_busy && _songs.isEmpty && _albums.isEmpty) _box(const EmptyNote(Icons.cloud_off, 'Nothing to show', 'Apple\u2019s catalog didn\u2019t answer. Go back and try again.')),
          if (l.isNotEmpty) ...[
            _box(_head('Top songs', act: _songs.length > 6 ? (_all ? 'Show less' : 'See all') : '', onAct: () => setState(() => _all = !_all))),
            SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => SongRow(l[i], onTap: () => Tunes.play(_songs, first: l[i], name: a.name, mix: false))),
          ],
          if (mine.isNotEmpty) ...[_box(_head('In your library')), SliverList.builder(itemCount: mine.length, itemBuilder: (_, i) => SongRow(mine[i], onTap: () => Tunes.play(mine, first: mine[i], name: a.name, mix: false)))],
          if (_albums.isNotEmpty) ...[
            _box(_head('Albums')),
            _box(SizedBox(
              height: 204,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: _albums.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => Pressable(
                  onTap: () => openMusic(context, AlbumPage(_albums[i])),
                  child: SizedBox(
                    width: 150,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Art(_albums[i].art, size: 150, radius: 14, icon: Icons.album),
                      const SizedBox(height: 8),
                      Text(_albums[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600, height: 1.2)),
                      Text([_albums[i].year, if (haveOf(_albums[i]) case final h when h.isNotEmpty) h].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5, height: 1.25)),
                    ]),
                  ),
                ),
              ),
            )),
          ],
          if (_lists.isNotEmpty) ...[_box(_head('Playlists')), _box(_Cards(_lists, size: 150))],
        ]);
      });
}

// ---------- changing playlists ----------

class OrderPage extends StatefulWidget {
  final Playlist p;
  const OrderPage(this.p, {super.key});
  @override
  State<OrderPage> createState() => _OrderPageState();
}

class _OrderPageState extends State<OrderPage> {
  @override
  Widget build(BuildContext context) {
    final p = widget.p, l = Mu.of(p);
    return Scaffold(
      appBar: AppBar(title: Text(p.name)),
      body: ReorderableListView.builder(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 30),
        itemCount: l.length,
        onReorder: (a, b) {
          final ids = [for (final s in l) s.id];
          final x = ids.removeAt(a);
          ids.insert(b > a ? b - 1 : b, x);
          setState(() => p.songs = ids);
          Mu.save(['lists']);
        },
        itemBuilder: (_, i) => ListTile(
          key: ValueKey('$i${l[i].id}'),
          leading: Art(l[i].art, size: 46),
          title: Text(l[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(l[i].artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.remove_circle_outline, color: C.red),
                onPressed: () {
                  Mu.drop(p, [l[i].id]);
                  setState(() {});
                }),
            ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle, color: C.muted))),
          ]),
        ),
      ),
    );
  }
}

class CombinePage extends StatefulWidget {
  final String? first;
  const CombinePage({super.key, this.first});
  @override
  State<CombinePage> createState() => _CombinePageState();
}

class _CombinePageState extends State<CombinePage> {
  late final _on = <String>[if (widget.first != null) widget.first!];
  bool _drop = false;

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final l = [for (final id in _on) if (Mu.list(id) != null) Mu.list(id)!];
        final (songs, twice) = Mu.combined(l);
        return _Page(slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Combine playlists', style: TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)))),
          _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 10), child: Text('Pick two or more. Songs that are in both come in once.', style: TextStyle(color: C.muted, fontSize: 14)))),
          if (l.length > 1)
            _box(Container(
              margin: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(color: C.accentDim, borderRadius: BorderRadius.circular(20)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('${songs.length} songs', style: const TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)),
                Text('${l.map((p) => p.songs.length).join(' + ')} songs, ${twice == 0 ? 'no duplicates' : '${many(twice, 'duplicate')} left out'}', style: const TextStyle(color: Color(0xFFBFF3DD), fontSize: 14)),
                const SizedBox(height: 6),
                SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Delete the old playlists after', style: TextStyle(fontSize: 14.5)), value: _drop, onChanged: (v) => setState(() => _drop = v)),
                PillButton('Combine them', primary: true, icon: Icons.merge, onTap: () async {
                  final n = await askName(context, 'Name the new playlist', text: l.take(2).map((p) => p.name).join(' + '));
                  if (n == null || !context.mounted) return;
                  final keep = l.any((p) => p.keep), old = List.of(Mu.lists);
                  final p = Mu.create(n, songs, keep: keep);
                  if (_drop) {
                    for (final x in l) {
                      Mu.delete(x);
                    }
                  }
                  Navigator.of(context).pop();
                  final to = musicContext;
                  if (to == null || !to.mounted) return;
                  unawaited(openMusic(to, ListPage(p)));
                  say(to, 'Combined into "${p.name}"', undo: () {
                    Mu.lists = old;
                    Mu.save(['lists']);
                    Mu.onKeep();
                  });
                }),
              ]),
            )),
          SliverList.builder(
            itemCount: Mu.lists.length,
            itemBuilder: (_, i) {
              final p = Mu.lists[i], on = _on.contains(p.id);
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
                leading: ListArt(p, size: 54),
                title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(many(p.songs.length), style: dim),
                trailing: Icon(on ? Icons.check_circle : Icons.circle_outlined, color: on ? C.accent : C.muted, size: 28),
                onTap: () => setState(() => on ? _on.remove(p.id) : _on.add(p.id)),
              );
            },
          ),
        ]);
      });
}

// ---------- bringing playlists in ----------

void plusSheet(BuildContext context) => sheet(context, (c) {
      Widget it(IconData i, String n, String s, VoidCallback go) => ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          leading: iconTile(i, C.accent, size: 40),
          title: Text(n, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(s, style: dim),
          onTap: () {
            Navigator.of(c).pop();
            go();
          });
      return [
        sheetHead('Add music'),
        it(Icons.search, 'Find songs and playlists', 'Search, then add or save', () {
          musicNav.currentState?.popUntil((r) => r.isFirst);
          musicTab.value = 1;
        }),
        it(Icons.link, 'Paste a playlist link', 'From Apple Music, Spotify or YouTube', () => importSheet(context)),
        it(Icons.upload_file, 'Import from a file', 'A playlist you exported, of any length', () => importFile(context)),
        it(Icons.playlist_add, 'New playlist', 'Start with an empty one', () => newList(context, const [])),
        it(Icons.downloading, 'Downloads', 'What\u2019s on its way', () => openMusic(context, const MusicDownloads())),
        if (Mu.lists.length > 1) it(Icons.merge, 'Combine playlists', 'Without the duplicates', () => openMusic(context, const CombinePage())),
      ];
    });

Future<void> importSheet(BuildContext context) async {
  var had = '';
  try {
    had = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
  } catch (_) {}
  if (!context.mounted) return;
  final t = TextEditingController(text: RegExp(r'(music\.apple|spotify|youtu)').hasMatch(had) && MusicWeb.isLink(had) ? had : '');
  final v = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Paste a playlist link'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('In Apple Music, Spotify or YouTube, tap Share on a playlist and copy its link. The playlist has to be public.', style: TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
        const SizedBox(height: 14),
        TextField(controller: t, autofocus: t.text.isEmpty, autocorrect: false, keyboardType: TextInputType.url, decoration: const InputDecoration(hintText: 'https://\u2026'), onSubmitted: (x) => Navigator.pop(c, x)),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), TextButton(onPressed: () => Navigator.pop(c, t.text), child: const Text('Open'))],
    ),
  );
  if (v == null || v.trim().isEmpty || !context.mounted) return;
  importLink(context, v.trim());
}

/// A playlist exported to a file (.csv, .txt or .m3u).
Future<void> importFile(BuildContext context) async {
  try {
    final f = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'Playlist', extensions: ['csv', 'tsv', 'txt', 'm3u', 'm3u8'], mimeTypes: ['text/*', 'audio/x-mpegurl', 'application/vnd.ms-excel'], uniformTypeIdentifiers: ['public.text', 'public.m3u-playlist', 'public.data']),
    ]);
    if (f == null) return;
    final l = MusicWeb.readListFile(utf8.decode(await f.readAsBytes(), allowMalformed: true));
    if (!context.mounted) return;
    if (l.isEmpty) return say(context, 'No songs in that file. It needs a name and an artist for each song.');
    openMusic(context, ImportPage('', name: f.name.replaceAll(RegExp(r'\.[^.]+$'), '').replaceAll('_', ' '), songs: l));
  } catch (e) {
    if (context.mounted) say(context, 'That file could not be read');
  }
}

void importLink(BuildContext context, String link) {
  final l = RegExp(r'https?://\S+|spotify:\S+').firstMatch(link)?.group(0) ?? link;
  openMusic(context, RegExp(r'music\.apple\.com/.*/playlist/').hasMatch(l) ? ListPage.web(WebList('', l.split('?').first)) : ImportPage(l));
}

/// Shows what a link holds and matches every song with Apple's catalog, before it becomes a playlist.
class ImportPage extends StatefulWidget {
  final String link;

  /// What a file held, when it isn't a link.
  final String name;
  final List<Song>? songs;
  const ImportPage(this.link, {super.key, this.name = '', this.songs});
  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  List<Song> _raw = const [];
  final _done = <int, Song?>{}, _out = <int>{};
  String _name = '', _by = '', _art = '', _note = '', _bad = '';
  bool _busy = true, _gone = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _bad = '';
    });
    try {
      final (n, by, art, l, note) = widget.songs != null ? (widget.name, '', '', widget.songs!, '') : await MusicWeb.open(widget.link);
      if (!mounted) return;
      setState(() {
        _name = n;
        _by = by;
        _art = art;
        _raw = l;
        _note = note;
      });
      for (var i = 0; i < l.length && !_gone; i++) {
        final x = await Names.right(l[i], l);
        if (!mounted) return;
        if (x.id != l[i].id) setState(() => _raw = [..._raw]..[i] = x);
        final s = x.id.startsWith('a') ? x : await MusicWeb.polish(x);
        if (!mounted) return;
        setState(() => _done[i] = s);
      }
    } catch (e) {
      if (mounted) setState(() => _bad = '$e'.replaceFirst('Exception: ', ''));
    }
    if (mounted) setState(() => _busy = false);
  }

  Song _at(int i) => _done[i] ?? _raw[i];
  List<Song> get _take => MusicWeb.once([for (var i = 0; i < _raw.length; i++) if (!_out.contains(i)) _at(i)]);

  void _make(bool keep) {
    final p = Mu.create(_name, _take, by: _by, art: _art, keep: keep);
    unawaited(MusicWeb.fillCovers());
    Navigator.of(context).pop();
    final to = musicContext;
    if (to == null) return;
    openMusic(to, ListPage(p));
    say(to, keep ? 'Saving "${p.name}" to this phone' : '"${p.name}" is in your library');
  }

  @override
  Widget build(BuildContext context) {
    final unsure = [for (final e in _done.entries) if (e.value == null) e.key].length;
    return _Page(art: _art, slivers: [
      _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
      if (_bad.isNotEmpty)
        _box(EmptyNote(Icons.link_off, "Couldn't open that link", _bad, action: PillButton('Try again', onTap: _load)))
      else if (_raw.isEmpty)
        _box(const Padding(padding: EdgeInsets.all(60), child: Center(child: Column(children: [CircularProgressIndicator(), SizedBox(height: 16), Text('Reading the playlist', style: dim)]))))
      else ...[
        _box(Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_name, style: const TextStyle(color: C.text, fontSize: 27, fontWeight: FontWeight.w800, letterSpacing: -0.7)),
            const SizedBox(height: 4),
            Text('${many(_raw.length - _out.length)}${_note.isEmpty ? '' : '. $_note'}', style: const TextStyle(color: C.muted, fontSize: 14, height: 1.35)),
            const SizedBox(height: 14),
            if (_busy) ...[
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(minHeight: 7, value: _done.length / _raw.length)),
              const SizedBox(height: 7),
              Text('Matching ${_done.length} of ${_raw.length}. You don\u2019t have to wait for it.', style: dim),
            ] else
              Row(children: [
                Icon(unsure == 0 ? Icons.check_circle : Icons.info_outline, size: 17, color: unsure == 0 ? C.accent : C.amber),
                const SizedBox(width: 7),
                Expanded(child: Text(unsure == 0 ? 'Every song matched' : '$unsure to check: tap a song to leave it out', style: TextStyle(color: unsure == 0 ? C.accent : C.amber, fontSize: 13.5, fontWeight: FontWeight.w600))),
              ]),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: PillButton('Add to Library', primary: true, icon: Icons.library_add, onTap: () => _make(false))),
              const SizedBox(width: 10),
              Expanded(child: PillButton('Save offline', icon: Icons.arrow_circle_down, onTap: () => _make(true))),
            ]),
            const SizedBox(height: 10),
          ]),
        )),
        SliverList.builder(
          itemCount: _raw.length,
          itemBuilder: (_, i) {
            final s = _at(i), out = _out.contains(i), known = _done.containsKey(i), bad = known && _done[i] == null;
            return Opacity(
              opacity: out ? 0.4 : 1,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: Art(s.art, size: 48),
                title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(bad ? '${s.artist.isEmpty ? 'Unknown artist' : s.artist}  \u00b7  not sure about this one' : s.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: bad ? const TextStyle(color: C.amber, fontSize: 13) : dim),
                trailing: out
                    ? const Icon(Icons.remove_circle_outline, color: C.muted)
                    : !known
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(bad ? Icons.help_outline : Icons.check_circle, color: bad ? C.amber : C.accent),
                onTap: () => setState(() => out ? _out.remove(i) : _out.add(i)),
              ),
            );
          },
        ),
      ],
    ]);
  }
}

// ---------- the players ----------

void openPlayer(BuildContext context) => Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const MusicPlayerPage()));

class MusicMini extends StatelessWidget {
  const MusicMini({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Tunes.now, Tunes.on, Tunes.starting, Tunes.note, inMusic, Mu.changed]),
        builder: (context, _) {
          final s = Tunes.now.value;
          if (s == null || (!inMusic.value && !Tunes.on.value)) return const SizedBox(width: double.infinity);
          final loose = Mu.holding(s).isEmpty, note = Tunes.note.value;
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Dismissible(
              key: const ValueKey('music mini'),
              confirmDismiss: (d) async {
                d == DismissDirection.endToStart ? Tunes.skip() : Tunes.back();
                return false;
              },
              child: Material(
                color: const Color(0xF21C232E),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: const BorderSide(color: Color(0x22FFFFFF))),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => openPlayer(context),
                  onLongPress: () => songMenu(context, s),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 4, 7),
                      child: Row(children: [
                        Art(s.art, size: 44, radius: 10),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              if (Tunes.isNew(s)) const Padding(padding: EdgeInsets.only(right: 5), child: newMark),
                              Flexible(child: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600))),
                            ]),
                            Text(note ?? (Tunes.starting.value ? 'Finding the best copy\u2026' : s.artist), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: note != null ? C.amber : C.muted, fontSize: 12.5)),
                          ]),
                        ),
                        if (loose)
                          TextButton(
                            style: TextButton.styleFrom(backgroundColor: C.accent, foregroundColor: Colors.black, minimumSize: const Size(0, 32), padding: const EdgeInsets.symmetric(horizontal: 13), tapTargetSize: MaterialTapTargetSize.padded, shape: const StadiumBorder()),
                            onPressed: () => Tunes.isNew(s) ? keepFresh(context, Mu.list(Tunes.fromId)!, s) : addSheet(context, [s]),
                            child: const Text('Add', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        PlayPause(
                          builder: (playing, busy) => busy
                              ? const SizedBox(width: 48, height: 48, child: Padding(padding: EdgeInsets.all(13), child: CircularProgressIndicator(strokeWidth: 2.6)))
                              : IconButton(tooltip: playing ? 'Pause' : 'Play', icon: Icon(playing ? Icons.pause : Icons.play_arrow, color: C.text, size: 31), onPressed: Tunes.toggle),
                        ),
                        IconButton(tooltip: 'Next', icon: const Icon(Icons.skip_next, color: C.text, size: 27), onPressed: Tunes.skip),
                      ]),
                    ),
                    if (Tunes.on.value)
                      StreamBuilder<Duration>(
                        stream: Tunes.player.positionStream,
                        builder: (_, p) {
                          final d = Tunes.player.duration?.inMilliseconds ?? 0;
                          return LinearProgressIndicator(minHeight: 2.5, value: d > 0 ? ((p.data?.inMilliseconds ?? 0) / d).clamp(0.0, 1.0).toDouble() : 0, backgroundColor: Colors.transparent);
                        },
                      ),
                  ]),
                ),
              ),
            ),
          );
        },
      );
}

class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key});
  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  bool _queue = false;
  double? _drag;

  void _sleep() => sheet(context, (c) {
        Widget it(String n, VoidCallback go, bool on) => ListTile(
            title: Text(n, style: const TextStyle(fontWeight: FontWeight.w600)),
            trailing: on ? const Icon(Icons.check, color: C.accent) : null,
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            onTap: () {
              Navigator.of(c).pop();
              setState(go);
            });
        return [
          sheetHead('Sleep timer'),
          it('Off', () {
            Audio.setSleep(0);
            Tunes.stopAfter = false;
          }, Audio.sleepAt == null && !Tunes.stopAfter),
          it('End of this song', () {
            Audio.setSleep(0);
            Tunes.stopAfter = true;
          }, Tunes.stopAfter),
          for (final m in const [15, 30, 45, 60, 90]) it('$m minutes', () => Audio.setSleep(m), false),
        ];
      });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Tunes.now, Tunes.line, Tunes.on, Tunes.starting, Tunes.note, Mu.changed]),
        builder: (context, _) {
          final s = Tunes.now.value;
          if (s == null) return Scaffold(appBar: AppBar(), body: const EmptyNote(Icons.music_note, 'Nothing playing', 'Pick a song to start.'));
          final (st, _) = Mu.step(s);
          final own = Mu.holding(s), kept = Mu.singles.contains(s.id) || Mu.wanted().contains(s.id);
          const soft = Color(0xFFD5DBE5);
          Widget small(IconData i, String tip, VoidCallback f, {bool on = false}) => IconButton(tooltip: tip, iconSize: 25, padding: const EdgeInsets.all(12), icon: Icon(i, color: on ? C.accent : C.text), onPressed: f);
          return Scaffold(
            backgroundColor: const Color(0xFF0B0E13),
            body: Stack(fit: StackFit.expand, children: [
              if (!Lite.of(context)) RepaintBoundary(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 60, sigmaY: 60, tileMode: TileMode.clamp), child: FittedBox(fit: BoxFit.cover, child: Art(s.art, size: 60, radius: 0)))),
              const ColoredBox(color: Color(0x99060810)),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final art = math.min(box.maxWidth - 60, box.maxHeight * 0.40);
                    return Column(children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(children: [
                          IconButton(tooltip: 'Close', icon: const Icon(Icons.keyboard_arrow_down, size: 32), onPressed: () => Navigator.of(context).maybePop()),
                          Expanded(
                            child: Column(children: [
                              Text(Tunes.from.isEmpty ? 'Playing' : 'Playing from', style: const TextStyle(color: soft, fontSize: 12)),
                              if (Tunes.from.isNotEmpty) Text(Tunes.from, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontWeight: FontWeight.w600)),
                            ]),
                          ),
                          IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () => songMenu(context, s)),
                        ]),
                      ),
                      Expanded(
                        child: _queue
                            ? const _UpNext()
                            : Center(
                                child: GestureDetector(
                                  onHorizontalDragEnd: (d) {
                                    final v = d.primaryVelocity ?? 0;
                                    if (v < -250) Tunes.skip();
                                    if (v > 250) Tunes.back();
                                  },
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 260),
                                    child: Container(
                                      key: ValueKey(s.id),
                                      decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Color(0x80000000), blurRadius: 44, offset: Offset(0, 18))]),
                                      child: Art(s.art, size: art, radius: 18),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(26, 6, 26, 0),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 23, fontWeight: FontWeight.w700, letterSpacing: -0.4)),
                                Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: soft, fontSize: 16.5)),
                              ]),
                            ),
                            const SizedBox(width: 10),
                            if (st != Stage.none) StageBadge(s),
                          ]),
                          const SizedBox(height: 12),
                          Material(
                            color: own.isEmpty ? C.accent : const Color(0x22FFFFFF),
                            borderRadius: BorderRadius.circular(16),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => Tunes.isNew(s) ? keepFresh(context, Mu.list(Tunes.fromId)!, s) : addSheet(context, [s]),
                              onLongPress: () => addSheet(context, [s]),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
                                child: Row(children: [
                                  Icon(Tunes.isNew(s) ? Icons.auto_awesome : (own.isEmpty ? Icons.playlist_add : Icons.playlist_add_check), color: own.isEmpty ? Colors.black : C.text),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(Tunes.isNew(s) ? 'New song. Add it to ${Mu.list(Tunes.fromId)?.name ?? 'the playlist'}' : own.isEmpty ? 'Add to a playlist' : 'In ${own.first.name}${own.length > 1 ? ' and ${own.length - 1} more' : ''}',
                                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: own.isEmpty ? Colors.black : C.text, fontWeight: FontWeight.w700, fontSize: 15)),
                                  ),
                                  if (Tunes.isNew(s))
                                    InkResponse(
                                      onTap: () {
                                        final p = Mu.list(Tunes.fromId)!;
                                        Tunes.skip();
                                        dropFresh(context, p, s);
                                      },
                                      child: const Tooltip(message: 'Not for me', child: Icon(Icons.close, color: Colors.black, size: 23)),
                                    ),
                                ]),
                              ),
                            ),
                          ),
                          if (Tunes.note.value != null) Padding(padding: const EdgeInsets.only(top: 9), child: Text(Tunes.note.value!, style: const TextStyle(color: C.amber, fontSize: 13.5, height: 1.3))),
                          StreamBuilder<Duration>(
                            stream: Tunes.player.positionStream,
                            builder: (_, p) {
                              final live = Tunes.on.value;
                              final d = (live ? Tunes.player.duration?.inMilliseconds : null) ?? s.ms, at = live ? (p.data ?? Tunes.player.position).inMilliseconds : Tunes.startMs;
                              final v = _drag ?? (d > 0 ? (at / d).clamp(0.0, 1.0).toDouble() : 0.0);
                              return Column(children: [
                                if (Tunes.starting.value)
                                  const Padding(padding: EdgeInsets.symmetric(vertical: 21), child: ClipRRect(borderRadius: BorderRadius.all(Radius.circular(3)), child: LinearProgressIndicator(minHeight: 5)))
                                else
                                  SliderTheme(
                                    data: SliderTheme.of(context).copyWith(activeTrackColor: C.text, inactiveTrackColor: const Color(0x44FFFFFF), overlayShape: const RoundSliderOverlayShape(overlayRadius: 0), trackShape: const RectangularSliderTrackShape()),
                                    child: SizedBox(
                                      height: 42,
                                      child: Slider(
                                        value: v,
                                        onChanged: live && d > 0 ? (x) => setState(() => _drag = x) : null,
                                        onChangeEnd: (x) {
                                          Tunes.player.seek(Duration(milliseconds: (x * d).round()));
                                          setState(() => _drag = null);
                                        },
                                      ),
                                    ),
                                  ),
                                Row(children: [
                                  Text(Tunes.starting.value ? 'Finding the best copy' : fmtMs((v * d).round()), style: const TextStyle(color: soft, fontSize: 12.5)),
                                  const Spacer(),
                                  Text(d > 0 ? fmtMs(d) : '', style: const TextStyle(color: soft, fontSize: 12.5)),
                                ]),
                              ]);
                            },
                          ),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          IconButton(tooltip: 'Previous', iconSize: 46, icon: const Icon(Icons.skip_previous), onPressed: Tunes.back),
                          const SizedBox(width: 22),
                          PlayPause(
                            builder: (playing, busy) => Material(
                              color: C.text,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: Tunes.toggle,
                                child: SizedBox(width: 74, height: 74, child: busy ? const Padding(padding: EdgeInsets.all(22), child: CircularProgressIndicator(color: Colors.black, strokeWidth: 3.2)) : Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.black, size: 44)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 22),
                          IconButton(tooltip: 'Next', iconSize: 46, icon: const Icon(Icons.skip_next), onPressed: Tunes.skip),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                          small(Icons.shuffle, 'Shuffle', () => Tunes.setShuffle(!Tunes.shuffle), on: Tunes.shuffle),
                          small(Tunes.repeat == 2 ? Icons.repeat_one : Icons.repeat, 'Repeat', () => Tunes.setRepeat((Tunes.repeat + 1) % 3), on: Tunes.repeat > 0),
                          small(st == Stage.saved ? Icons.check_circle : Icons.arrow_circle_down, kept ? 'On this phone' : 'Save to this phone', () {
                            if (kept && !Mu.singles.contains(s.id)) {
                              say(context, 'It\u2019s saved as part of a playlist');
                              return;
                            }
                            Mu.keepSong(s, !kept);
                            say(context, kept ? 'Removed from this phone' : 'Saving "${s.title}" to this phone');
                          }, on: kept),
                          small(Icons.bedtime_outlined, 'Sleep timer', _sleep, on: Audio.sleepAt != null || Tunes.stopAfter),
                          small(Icons.queue_music, 'Up next', () => setState(() => _queue = !_queue), on: _queue),
                        ]),
                      ),
                    ]);
                  },
                ),
              ),
            ]),
          );
        },
      );
}

class _UpNext extends StatelessWidget {
  const _UpNext();
  @override
  Widget build(BuildContext context) {
    final l = Tunes.next.take(100).toList();
    if (l.isEmpty) return const Center(child: Text('Nothing after this song', style: dim));
    return ReorderableListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      header: const Padding(padding: EdgeInsets.fromLTRB(20, 4, 20, 8), child: Text('Up next', style: TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700))),
      itemCount: l.length,
      onReorder: (a, b) => Tunes.moveNext(a, b > a ? b - 1 : b),
      itemBuilder: (_, i) => Material(
        key: ValueKey('$i ${l[i].id}'),
        color: Colors.transparent,
        child: ListTile(
          contentPadding: const EdgeInsets.only(left: 20, right: 6),
          leading: Art(l[i].art, size: 46),
          title: Row(children: [
            if (Tunes.isNew(l[i])) const Padding(padding: EdgeInsets.only(right: 6), child: newMark),
            Flexible(child: Text(l[i].title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          subtitle: Row(children: [
            Flexible(child: Text(l[i].artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFD5DBE5), fontSize: 13))),
            const SizedBox(width: 8),
            Flexible(child: StageBadge(l[i])),
          ]),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Remove', icon: const Icon(Icons.close, size: 20), onPressed: () => Tunes.dropNext(i)),
            ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle))),
          ]),
          onTap: () => Tunes.jump(i),
        ),
      ),
    );
  }
}

/// Big buttons for the car.
class CarPage extends StatelessWidget {
  const CarPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Tunes.now, Tunes.on, Audio.current]),
        builder: (context, _) {
          final b = Audio.current.value, s = Tunes.now.value, book = b != null, other = Tunes.lastBook();
          Widget big(IconData i, String tip, Color c, Color f, VoidCallback go, double h, double size) => Semantics(
              button: true,
              label: tip,
              child: Material(color: c, borderRadius: BorderRadius.circular(28), child: InkWell(borderRadius: BorderRadius.circular(28), onTap: go, child: SizedBox(height: h, width: double.infinity, child: Icon(i, color: f, size: size)))));
          final p = Tunes.player;
          return Scaffold(
            backgroundColor: C.bg,
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.directions_car, color: C.accent, size: 27),
                    const SizedBox(width: 10),
                    const Expanded(child: Text('Car mode', style: TextStyle(color: C.accent, fontSize: 16, fontWeight: FontWeight.w700))),
                    PillButton('Exit', height: 48, onTap: () => Navigator.of(context).maybePop()),
                  ]),
                  const Spacer(),
                  Text(book ? Store.named(b).title : (s?.title ?? 'Nothing playing'), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: -0.9, height: 1.1)),
                  const SizedBox(height: 5),
                  Text(book ? b.author : (s?.artist ?? ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 20)),
                  const SizedBox(height: 18),
                  StreamBuilder<PlayerState>(
                    stream: p.playerStateStream,
                    builder: (_, st) {
                      final on = st.data?.playing ?? p.playing;
                      return big(on ? Icons.pause : Icons.play_arrow, on ? 'Pause' : 'Play', C.accent, Colors.black, () => book ? (on ? p.pause() : p.play()) : Tunes.toggle(), 150, 92);
                    },
                  ),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: big(book ? skipBackIcon(Store.skipSeconds) : Icons.skip_previous, 'Back', C.card, C.text, () => book ? p.seek(p.position - Duration(seconds: Store.skipSeconds)) : Tunes.back(), 112, 58)),
                    const SizedBox(width: 14),
                    Expanded(child: big(book ? skipAheadIcon(Store.skipSeconds) : Icons.skip_next, 'Next', C.card, C.text, () => book ? p.seek(p.position + Duration(seconds: Store.skipSeconds)) : Tunes.skip(), 112, 58)),
                  ]),
                  const SizedBox(height: 14),
                  if (book ? s != null : other != null)
                    SizedBox(width: double.infinity, child: PillButton(book ? 'Switch to my music' : 'Switch to my audiobook', height: 66, icon: book ? Icons.music_note : Icons.headphones, onTap: () => book ? Tunes.resume() : Tunes.playBook(other!))),
                ]),
              ),
            ),
          );
        },
      );
}

// ---------- downloads ----------

class MusicDownloads extends StatefulWidget {
  const MusicDownloads({super.key});
  @override
  State<MusicDownloads> createState() => _MusicDownloadsState();
}

class _MusicDownloadsState extends State<MusicDownloads> {
  List<(String, int, String)>? _stuck;
  bool _cleaning = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (Store.apiKey.isEmpty) return;
    try {
      final l = await Finder.leftovers();
      if (mounted) setState(() => _stuck = l);
    } catch (_) {}
  }

  Future<void> _clean() async {
    final l = _stuck ?? const [];
    if (!await confirm(context, 'Remove ${many(l.length, 'stuck download')}?', '${l.take(6).map((x) => x.$3).join('\n')}${l.length > 6 ? '\nand ${l.length - 6} more' : ''}\n\nThese aren\u2019t getting anywhere. Your books and finished downloads stay.', yes: 'Remove')) return;
    setState(() => _cleaning = true);
    final n = await Finder.cleanUp(l);
    if (!mounted) return;
    setState(() {
      _cleaning = false;
      _stuck = null;
    });
    say(context, '${many(n, 'stuck download')} removed from TorBox');
    await _check();
  }

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final now = Finder.fetching, line = Finder.inTheLine, saving = [for (final e in Mu.live.entries) if (e.value.$1 == Stage.saving && Mu.songs[e.key] != null) Mu.songs[e.key]!];
        final left = Finder.timeLeft, stuck = _stuck ?? const [];
        final time = left == null ? '' : (left.inMinutes < 2 ? 'Almost done' : (left.inMinutes < 90 ? 'About ${left.inMinutes} minutes left' : 'About ${(left.inMinutes / 60).round()} hours left'));
        Widget rows(List<Song> l) => SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => SongRow(l[i], onTap: () => songMenu(context, l[i])));
        return _Page(slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Downloads', style: TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)))),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
                [
                  if (Finder.paused) 'Paused' else if (now.isEmpty && line.isEmpty && saving.isEmpty) 'Nothing on its way' else '${now.length} being fetched, ${line.length} in line',
                  if (!Finder.paused && time.isNotEmpty) time,
                ].join('  \u00b7  '),
                style: const TextStyle(color: C.muted, fontSize: 14)),
          )),
          _box(const _Notice()),
          if (Keeper.full) _box(Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Saved songs have reached your ${Mu.cap} GB limit. Raise it in Music settings to save more.', style: const TextStyle(color: C.amber, fontSize: 13.5)))),
          if (line.isNotEmpty || now.isNotEmpty || Finder.paused)
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
              child: Row(children: [
                Expanded(child: PillButton(Finder.paused ? 'Go on' : 'Pause', icon: Finder.paused ? Icons.play_arrow : Icons.pause, height: 46, primary: Finder.paused, onTap: () => Finder.paused = !Finder.paused)),
                if (line.isNotEmpty) ...[const SizedBox(width: 10), Expanded(child: PillButton('Clear the line', icon: Icons.close, height: 46, onTap: () => Finder.stopReady(line)))],
              ]),
            )),
          if (stuck.isNotEmpty)
            _box(Container(
              margin: const EdgeInsets.fromLTRB(20, 6, 20, 8),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: C.amber.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(18)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('${many(stuck.length, 'stuck download')} in TorBox', style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text('Music nobody is sharing, or left in TorBox\u2019s queue. It only takes up room for songs that do work.', style: TextStyle(color: C.muted, fontSize: 13.5, height: 1.35)),
                const SizedBox(height: 12),
                PillButton(_cleaning ? 'Cleaning up' : 'Clean up', icon: Icons.cleaning_services, primary: true, height: 46, onTap: _cleaning ? () {} : _clean),
              ]),
            )),
          if (saving.isNotEmpty) ...[_box(_head('Saving to this phone')), rows(saving)],
          if (now.isNotEmpty) ...[_box(_head('Being fetched', sub: 'TorBox is getting these')), rows(now)],
          if (line.isNotEmpty) ...[_box(_head('In line', sub: Finder.pcHelps ? 'Your PC works through these' : 'Long-press a song to move it to the top')), rows(line)],
          if (now.isEmpty && line.isEmpty && saving.isEmpty && stuck.isEmpty) _box(const EmptyNote(Icons.check_circle_outline, 'All done', 'Songs that TorBox has to fetch first show up here.')),
        ]);
      });
}

// ---------- playlists that fill themselves ----------

const _smartLook = [(Icons.new_releases_outlined, Color(0xFF34448F)), (Icons.history, Color(0xFF7A2E55)), (Icons.star_outline, Color(0xFF82421F)), (Icons.search_off, Color(0xFF3B4454))];

class _SmartRow extends StatelessWidget {
  final int i;
  const _SmartRow(this.i);
  @override
  Widget build(BuildContext context) {
    final name = Mu.smartNames[i], n = Mu.smart(name).length;
    return InkWell(
      onTap: () => openMusic(context, SmartPage(i)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(children: [
          Container(width: 54, height: 54, decoration: BoxDecoration(color: _smartLook[i].$2, borderRadius: BorderRadius.circular(12)), child: Icon(_smartLook[i].$1, color: C.text)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16, fontWeight: FontWeight.w600)),
              Text(n == 0 ? 'Nothing right now' : many(n), style: dim),
            ]),
          ),
          const Icon(Icons.chevron_right, color: C.muted),
        ]),
      ),
    );
  }
}

class SmartPage extends StatelessWidget {
  final int i;
  const SmartPage(this.i, {super.key});
  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final name = Mu.smartNames[i], l = Mu.smart(name);
        const what = ['Everything you added in the last 30 days', 'Songs of yours you haven\u2019t heard for a month', 'Your most played songs, first one on top', 'Looked for again every three days, by itself'];
        return _Page(slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)),
              Text('${what[i]}${l.isEmpty ? '' : '  \u00b7  ${many(l.length)}'}', style: dim),
            ]),
          )),
          if (l.isEmpty)
            _box(EmptyNote(_smartLook[i].$1, 'Nothing right now', i == 3 ? 'Every song of yours has a copy, or is still being looked up.' : 'It fills itself as you add and play songs.'))
          else ...[
            if (i != 3)
              _box(Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Row(children: [
                  Expanded(child: PillButton('Play', primary: true, icon: Icons.play_arrow, onTap: () => Tunes.play(l, name: name, mix: false))),
                  const SizedBox(width: 11),
                  Expanded(child: PillButton('Shuffle', icon: Icons.shuffle, onTap: () => Tunes.play(l, name: name, mix: true))),
                ]),
              )),
            if (i == 3) ...[
              _box(MissingLine('all', l)),
              for (final (k, t, sub) in const [
                ('d', 'Nobody is sharing it', 'There are copies, but nobody to get them from right now. It can come back.'),
                ('w', 'Only wrong copies', 'What there is turned out to be another song or version.'),
                ('n', 'On none of your sites', 'Try another version, or use your own file.'),
                ('', 'Not found', 'Tap a song for what you can do.'),
              ])
                if ([for (final s in l) if ((Mu.whys[s.id] ?? '') == k) s] case final part when part.isNotEmpty) ...[
                  _box(_head('$t  \u00b7  ${part.length}', sub: sub)),
                  SliverList.builder(itemCount: part.length, itemBuilder: (_, x) => SongRow(part[x], onTap: () => songMenu(context, part[x]))),
                ],
            ] else ...[
              _box(ReadyAll(l, name: name)),
              SliverList.builder(itemCount: l.length, itemBuilder: (_, k) => SongRow(l[k], onTap: () => Tunes.play(l, first: l[k], name: name, mix: false))),
            ],
          ],
        ]);
      });
}

// ---------- what you listened to ----------

class MusicStats extends StatefulWidget {
  const MusicStats({super.key});
  @override
  State<MusicStats> createState() => _MusicStatsState();
}

class _MusicStatsState extends State<MusicStats> {
  int _span = 0;

  @override
  Widget build(BuildContext context) => MuWatch((c) {
        final d = DateTime.now(), heard = Mu.heard(['${d.year}-${d.month.toString().padLeft(2, '0')}', '${d.year}-01', ''][_span]);
        final songs = heard.entries.toList()..sort((a, b) => b.value.$1 != a.value.$1 ? b.value.$1.compareTo(a.value.$1) : b.value.$2.compareTo(a.value.$2));
        final who = <String, (Song, int, int)>{};
        var secs = 0, times = 0;
        for (final e in songs) {
          final s = Mu.songs[e.key]!, k = mWords(leadArtist(s.artist)).join(' '), h = who[k];
          who[k] = (h?.$1 ?? s, (h?.$2 ?? 0) + e.value.$1, (h?.$3 ?? 0) + e.value.$2);
          secs += e.value.$2;
          times += e.value.$1;
        }
        final artists = who.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
        final time = secs < 3600 ? '${(secs / 60).round()} min' : '${(secs / 3600).toStringAsFixed(secs < 36000 ? 1 : 0)} hours';
        Widget number(String n, String t) => Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(16)),
                child: Column(children: [
                  FittedBox(child: Text(n, style: const TextStyle(color: C.text, fontSize: 21, fontWeight: FontWeight.w800))),
                  Text(t, style: dim, textAlign: TextAlign.center),
                ]),
              ),
            );
        return _Page(slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 12), child: Text('Your music stats', style: TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)))),
          _box(Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 14), child: Segments(const ['This month', 'This year', 'All time'], _span, (i) => setState(() => _span = i)))),
          if (songs.isEmpty)
            _box(const EmptyNote(Icons.bar_chart, 'Nothing played yet', 'Songs count once you\u2019ve listened for half a minute.'))
          else ...[
            _box(Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(children: [number(time, 'listened'), const SizedBox(width: 9), number('$times', 'plays'), const SizedBox(width: 9), number('${artists.length}', artists.length == 1 ? 'artist' : 'artists')]),
            )),
            _box(_head('Top artists')),
            SliverList.builder(
              itemCount: math.min(10, artists.length),
              itemBuilder: (_, i) {
                final (s, n, _) = artists[i];
                return InkWell(
                  onTap: () => openArtist(context, s),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
                    child: Row(children: [
                      SizedBox(width: 26, child: Text('${i + 1}', style: dim)),
                      Art(s.art, size: 44, radius: 22, icon: Icons.person),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(leadArtist(s.artist), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 5),
                          ClipRRect(borderRadius: BorderRadius.circular(3), child: LinearProgressIndicator(minHeight: 5, value: n / artists.first.$2, color: C.accent, backgroundColor: const Color(0xFF263040))),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      Text(many(n, 'play'), style: dim),
                    ]),
                  ),
                );
              },
            ),
            _box(_head('Top songs')),
            SliverList.builder(
              itemCount: math.min(20, songs.length),
              itemBuilder: (_, i) {
                final l = [for (final e in songs.take(20)) Mu.songs[e.key]!];
                return SongRow(l[i], number: i + 1, onTap: () => Tunes.play(l, first: l[i], name: 'Your top songs', mix: false));
              },
            ),
          ],
        ]);
      });
}

// ---------- settings ----------

class MusicSettings extends StatefulWidget {
  const MusicSettings({super.key});
  @override
  State<MusicSettings> createState() => _MusicSettingsState();
}

class _MusicSettingsState extends State<MusicSettings> {
  @override
  Widget build(BuildContext context) => MuWatch((c) {
        Widget sw(IconData i, String t, String s, bool v, ValueChanged<bool> f) => SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
            secondary: Icon(i, color: C.muted),
            title: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(s, style: dim),
            value: v,
            onChanged: (x) => setState(() => f(x)));
        final gone = [for (final s in Mu.all()) if (Mu.step(s).$1 == Stage.missing) s];
        return _Page(slivers: [
          _box(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 8), child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_ios_new, size: 21), onPressed: () => Navigator.of(context).maybePop())))),
          _box(const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Music settings', style: TextStyle(color: C.text, fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.8)))),
          _box(sw(Icons.airplanemode_active, 'Offline mode', 'Plays only what\u2019s on this phone. For bad signal, or to save data.', Mu.offline, (v) {
            Mu.offline = v;
            if (!v) Keeper.sync();
          })),
          _box(sw(Icons.fast_forward, 'Save the next songs ahead', 'Keeps the next 10 ready, so a bad signal doesn\u2019t stop the music', Mu.ahead, (v) => Mu.ahead = v)),
          _box(sw(Icons.high_quality, 'Best quality', 'Prefers lossless copies. They\u2019re about four times bigger.', Mu.best, (v) => Mu.best = v)),
          _box(sw(Icons.volume_up, 'Even volume', 'Turns loud songs down to match the rest', Mu.even, (v) {
            Mu.even = v;
            Tunes.soundChanged();
          })),
          _box(sw(Icons.blur_on, 'Fade between songs', 'Eases out of one song and into the next', Mu.fade, (v) {
            Mu.fade = v;
            Tunes.soundChanged();
          })),
          _box(sw(Icons.label_outline, 'Quiet badges', 'Only labels songs that need attention', Mu.quiet, (v) => Mu.quiet = v)),
          _box(_head('Downloads and storage', sub: '${gb(Keeper.bytes)} of music on this phone')),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Room for saved songs', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5)),
              const SizedBox(height: 10),
              Segments(const ['No limit', '2 GB', '5 GB', '10 GB', '20 GB'], const [0, 2, 5, 10, 20].indexOf(Mu.cap).clamp(0, 4).toInt(), (i) => setState(() => Mu.cap = const [0, 2, 5, 10, 20][i])),
            ]),
          )),
          _box(Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Keep the songs you play most', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5)),
              Text(Mu.fav == 0 ? 'Off' : 'Saved by themselves once you\u2019ve played them three times. ${many(Mu.favs().length)} now.', style: dim),
              const SizedBox(height: 10),
              Segments(const ['Off', '1 GB', '2 GB', '5 GB'], const [0, 1, 2, 5].indexOf(Mu.fav).clamp(0, 3).toInt(), (i) => setState(() => Mu.fav = const [0, 1, 2, 5][i])),
            ]),
          )),
          _box(ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Icon(Icons.computer, color: Finder.pcHelps ? C.accent : C.muted),
            title: Text(Finder.pcHelps ? 'Your PC fetches slow songs' : 'Let your PC fetch slow songs', style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(Finder.pcHelps ? 'Also while this phone sleeps' : 'Double-click "Add TorBox key" in the BadWolfAddon folder on your PC. Then songs keep coming while this phone sleeps.', style: dim),
          )),
          _box(Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 0), child: PillButton('See downloads', icon: Icons.downloading, onTap: () => openMusic(context, const MusicDownloads())))),
          _box(Padding(padding: const EdgeInsets.fromLTRB(20, 10, 20, 0), child: PillButton('Your music stats', icon: Icons.bar_chart, onTap: () => openMusic(context, const MusicStats())))),
          _box(_head('In the car')),
          _box(sw(Icons.bluetooth, 'Start when Bluetooth connects', 'Picks up where you left off', Mu.autoCar, (v) => Mu.autoCar = v)),
          if (Mu.autoCar)
            _box(Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
              child: Segments(const ['Last played', 'Music', 'Audiobook'], Mu.carWhat, (i) => setState(() => Mu.carWhat = i)),
            )),
          if (Mu.autoCar && Platform.isIOS)
            _box(const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(
                  'iPhones don\u2019t let an app wake itself up. For it to start every time, set this up once: open Apple\u2019s Shortcuts app, tap Automation, then +, then Bluetooth. Pick your car and Run Immediately, tap Next, search for Bad Wolf and pick Resume. It works best when Bad Wolf hasn\u2019t been swiped away.',
                  style: TextStyle(color: C.muted, fontSize: 13.5, height: 1.45)),
            )),
          _box(Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 0), child: PillButton('Open the car screen', icon: Icons.directions_car, onTap: () => Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const CarPage()))))),
          if (gone.isNotEmpty || Finder.hunts['all']?.over == false) ...[
            _box(_head('Not found', sub: 'Looked for again every few days')),
            _box(MissingLine('all', gone)),
            SliverList.builder(itemCount: gone.length, itemBuilder: (_, i) => SongRow(gone[i], onTap: () => songMenu(context, gone[i]))),
          ],
        ]);
      });
}
