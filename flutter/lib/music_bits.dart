import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'music.dart';
import 'music_find.dart';
import 'music_fresh.dart';
import 'music_names.dart';
import 'music_pages.dart';
import 'music_player.dart';
import 'music_web.dart';
import 'screens.dart' show confirm;
import 'storage.dart' show PhoneSpace;
import 'ui.dart';

const dim = TextStyle(color: C.muted, fontSize: 13);
String many(int n, [String what = 'song']) => '$n $what${n == 1 ? '' : 's'}';

/// A square cover for songs, albums and playlists.
class Art extends StatelessWidget {
  final String src;
  final double size, radius;
  final IconData icon;
  const Art(this.src, {super.key, this.size = 50, this.radius = 9, this.icon = Icons.music_note});
  @override
  Widget build(BuildContext context) => Cover(src.isEmpty ? '' : Song('', '', '', art: src).cover(size > 160 ? 600 : 300), width: size, height: size, radius: radius, blank: icon);
}

/// A playlist's cover: its own, or the covers of its first songs.
class ListArt extends StatelessWidget {
  final Playlist list;
  final double size, radius;
  const ListArt(this.list, {super.key, this.size = 60, this.radius = 11});
  @override
  Widget build(BuildContext context) {
    if (list.art.isNotEmpty) return Art(list.art, size: size, radius: radius, icon: Icons.queue_music);
    final a = <String>{for (final s in Mu.of(list).take(30)) if (s.art.isNotEmpty) s.art}.take(4).toList();
    if (a.length < 4) return Art(a.firstOrNull ?? '', size: size, radius: radius, icon: Icons.queue_music);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Column(children: [
          for (var r = 0; r < 2; r++) Row(children: [for (var c = 0; c < 2; c++) Art(a[r * 2 + c], size: size / 2, radius: 0)]),
        ]),
      ),
    );
  }
}

/// Icon, words and colour for each thing a song can be.
(IconData, String, Color) stageLook(Stage s, double p) {
  final n = p > 0.005 && p < 1 ? ' ${(p * 100).round()}%' : '';
  return switch (s) {
    Stage.saved => (Icons.check_circle, 'On phone', C.accent),
    Stage.ready => (Icons.bolt, 'Ready', C.blue),
    Stage.saving => (Icons.arrow_downward, 'Saving$n', C.purple),
    Stage.getting => (Icons.cloud_download_outlined, 'Getting it$n', C.amber),
    Stage.queued => (Icons.schedule, 'In line', C.amber),
    Stage.looking => (Icons.search, 'Finding', C.blue),
    Stage.slow => (Icons.schedule, 'Takes a few minutes', C.amber),
    Stage.missing => (Icons.error_outline, 'Not found', C.red),
    Stage.none => (Icons.circle, '', C.muted),
  };
}

/// The badge on a song: what it says is always in words too, with a ring that fills while something is going on.
class StageBadge extends StatelessWidget {
  final Song song;
  const StageBadge(this.song, {super.key});
  @override
  Widget build(BuildContext context) {
    final (s, p) = Mu.step(song);
    if (s == Stage.none) return const SizedBox.shrink();
    var (icon, word, color) = stageLook(s, p);
    if (s == Stage.missing) word = Mu.why(song);
    final turning = s == Stage.looking || s == Stage.getting || s == Stage.saving;
    return Container(
      height: 21,
      constraints: const BoxConstraints(maxWidth: 200),
      padding: const EdgeInsets.fromLTRB(5, 0, 8, 0),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.17), borderRadius: BorderRadius.circular(11)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (turning)
          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2.2, color: color, backgroundColor: color.withValues(alpha: 0.25), value: s == Stage.looking || p <= 0.005 ? null : p))
        else
          Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Flexible(child: Text(word, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700, height: 1.1))),
      ]),
    );
  }
}

/// How a whole playlist is doing: one bar in three colours, and the same in words.
class ListProgress extends StatelessWidget {
  final List<Song> songs;
  final bool keep;
  const ListProgress(this.songs, {super.key, this.keep = false});
  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) return const SizedBox.shrink();
    var saved = 0, ready = 0, busy = 0, line = 0, missing = 0, looking = 0;
    var part = 0.0;
    for (final x in songs) {
      final (s, p) = Mu.step(x);
      switch (s) {
        case Stage.saved:
          saved++;
        case Stage.ready:
          ready++;
        case Stage.saving:
          ready++;
          part += p;
        case Stage.getting:
          busy++;
        case Stage.queued:
          line++;
        case Stage.looking:
          looking++;
        case Stage.missing:
          missing++;
        case Stage.slow || Stage.none:
      }
    }
    final n = songs.length;
    if (saved + ready + busy + line + missing + looking == 0) return const SizedBox.shrink();
    final done = saved == n;
    final words = [
      if (done) 'All $n songs are on this phone' else if (keep) '$saved of $n on this phone' else if (saved > 0) '$saved on phone',
      if (!done && ready > 0) '$ready ready',
      if (busy > 0) '$busy being fetched',
      if (line > 0) '$line in line',
      if (missing > 0) '$missing not found',
      if (looking > 0) 'checking the rest',
    ].join('  \u00b7  ');
    Widget piece(double v, Color c) => v <= 0 ? const SizedBox.shrink() : Expanded(flex: (v * 100).ceil(), child: ColoredBox(color: c));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: 7,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            piece(saved + part, C.accent),
            piece(ready - part, C.blue),
            piece(busy.toDouble(), C.amber),
            piece(line.toDouble(), C.amber.withValues(alpha: 0.38)),
            piece((n - saved - ready - busy - line).toDouble(), const Color(0xFF263040)),
          ]),
        ),
      ),
      const SizedBox(height: 7),
      Row(children: [
        if (done) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.check_circle, size: 16, color: C.accent)),
        if (looking > 0 || (keep && !done && Keeper.left > 0)) const Padding(padding: EdgeInsets.only(right: 7), child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))),
        Expanded(child: Text(words, style: TextStyle(color: done ? C.accent : C.muted, fontSize: 13, fontWeight: FontWeight.w600))),
        if (busy + line > 0) TextButton(onPressed: () => openMusic(context, const MusicDownloads()), child: const Text('See all')),
      ]),
    ]);
  }
}

/// "Get it all ready": has TorBox fetch the slow songs of a playlist ahead of time.
class ReadyAll extends StatelessWidget {
  final List<Song> songs;
  final String name;

  /// The songs are one album: it's fetched as a whole, in one download when there is one.
  final bool album;
  const ReadyAll(this.songs, {super.key, this.name = '', this.album = false});
  @override
  Widget build(BuildContext context) {
    final line = songs.where(Finder.inLine).length;
    final slow = songs.where((s) => Mu.step(s).$1 == Stage.slow || (album && Mu.step(s).$1 == Stage.none)).length;
    if (Mu.offline || (line == 0 && slow == 0)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      child: line > 0
          ? PillButton('Stop getting ${many(line, 'more song')} ready', icon: Icons.close, height: 46, onTap: () {
              Finder.stopReady(songs);
              say(context, 'Stopped. Songs already on their way still come in.');
            })
          : PillButton(album ? (slow == songs.length ? 'Get the whole album' : 'Get the rest of the album') : 'Get ${many(slow, 'slow song')} ready', icon: Icons.bolt, height: 46, onTap: () {
              final n = Finder.readyAll(songs, name: name);
              say(context, 'Getting ${many(n)} ready. ${Finder.pcHelps ? 'Your PC goes on while this phone sleeps.' : 'Keep Bad Wolf open or playing.'}');
            }),
    );
  }
}

/// The round save button: an arrow, a ring that fills, then a green check.
class SaveButton extends StatelessWidget {
  final bool on;
  final double? progress; // null when nothing is being saved
  final VoidCallback onTap;
  final String what;
  const SaveButton({super.key, required this.on, required this.onTap, required this.what, this.progress});
  @override
  Widget build(BuildContext context) {
    final p = progress;
    final done = on && p == null;
    return IconButton(
      tooltip: on ? 'Stop keeping $what on this phone' : 'Save $what to this phone',
      onPressed: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      icon: SizedBox(
        width: 32,
        height: 32,
        child: Stack(alignment: Alignment.center, children: [
          DecoratedBox(decoration: BoxDecoration(color: done ? C.accent : C.card, shape: BoxShape.circle), child: const SizedBox.expand()),
          if (on && p != null) SizedBox.expand(child: CircularProgressIndicator(strokeWidth: 2.6, color: C.purple, backgroundColor: C.card, value: p <= 0 ? null : p)),
          Icon(done ? Icons.check : Icons.arrow_downward, size: 18, color: done ? Colors.black : (on ? C.purple : C.text)),
        ]),
      ),
    );
  }
}

/// The save button for one of your playlists.
Widget keepButton(BuildContext context, Playlist p) {
  final l = Mu.of(p);
  final saved = l.where((s) => Mu.files.containsKey(s.id)).length;
  final open = l.any((s) => !Mu.files.containsKey(s.id) && Mu.step(s).$1 != Stage.missing);
  return SaveButton(on: p.keep, progress: p.keep && open && l.isNotEmpty ? saved / l.length : null, what: p.name, onTap: () => toggleKeep(context, p));
}

String gb(int bytes) => bytes >= 950000000 ? '${(bytes / 1e9).toStringAsFixed(1)} GB' : '${(bytes / 1e6).ceil()} MB';

/// Says how big it gets before a lot is saved. True when it may go ahead.
Future<bool> askSize(BuildContext context, List<Song> l) async {
  final more = l.where((s) => !Mu.files.containsKey(s.id)).length, size = Mu.sizeOf(l);
  if (more < 15) return true;
  final free = PhoneSpace.read()?.free;
  final over = Mu.cap > 0 && Keeper.bytes + size > Mu.cap * 1000000000;
  return confirm(
      context,
      'Save ${many(more)}?',
      'That\u2019s about ${gb(size)}.${free != null ? ' Your phone has ${gb(free)} free.' : ''}${over ? ' Your limit for music is ${Mu.cap} GB, so not all of it will fit.' : ''}',
      yes: 'Save');
}

Future<void> toggleKeep(BuildContext context, Playlist p) async {
  final on = !p.keep;
  if (on && !await askSize(context, Mu.of(p))) return;
  if (!context.mounted) return;
  Mu.keepList(p, on);
  if (on) Finder.job(p.name, Mu.of(p));
  say(context, on ? 'Saving "${p.name}" to this phone. Songs you add later are saved too.' : '"${p.name}" is no longer kept on this phone', undo: on ? null : () => Mu.keepList(p, true));
}

void say(BuildContext context, String msg, {VoidCallback? undo, String act = 'Undo'}) {
  final m = ScaffoldMessenger.maybeOf(context);
  m
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      persist: false, // one with a button would stay until it's tapped
      duration: Duration(milliseconds: undo == null ? 2600 : 5000),
      action: undo == null ? null : SnackBarAction(label: act, textColor: C.accent, onPressed: undo),
    ));
}

// ---------- one song in a list ----------

class SongRow extends StatelessWidget {
  final Song song;
  final VoidCallback onTap;
  final Playlist? inList;
  final bool showArt;
  final int? number;

  /// While several are being picked: whether this one is.
  final bool? picked;
  final VoidCallback? onPick;
  const SongRow(this.song, {super.key, required this.onTap, this.inList, this.showArt = true, this.number, this.picked, this.onPick});

  @override
  Widget build(BuildContext context) {
    final (st, p) = Mu.step(song);
    final playing = Tunes.now.value?.id == song.id;
    final mine = Mu.holding(song).isNotEmpty;
    final cant = st == Stage.missing || (Mu.offline && st != Stage.saved);
    final busy = st == Stage.getting || st == Stage.saving;
    final row = InkWell(
      onTap: picked != null ? onPick : onTap,
      onLongPress: picked != null
          ? null
          : () {
              HapticFeedback.mediumImpact();
              songMenu(context, song, inList: inList, onSelect: onPick);
            },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 7, 4, 7),
        child: Row(children: [
          if (picked != null) Padding(padding: const EdgeInsets.only(right: 12), child: Icon(picked! ? Icons.check_circle : Icons.circle_outlined, color: picked! ? C.accent : C.muted, size: 25)),
          Expanded(
            child: Opacity(
              opacity: cant ? 0.5 : 1,
              child: Row(children: [
                if (showArt)
                  Stack(alignment: Alignment.center, children: [
                    Art(song.art, size: 52),
                    if (playing) Container(width: 52, height: 52, decoration: BoxDecoration(color: const Color(0xA6000000), borderRadius: BorderRadius.circular(9)), child: const Icon(Icons.graphic_eq, color: C.accent)),
                  ])
                else
                  SizedBox(width: 30, child: playing ? const Icon(Icons.graphic_eq, color: C.accent, size: 20) : Text('${number ?? ''}', textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 15))),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: playing ? C.accent : C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 1),
                    Row(children: [
                      if (Mu.quiet && st == Stage.saved) const Padding(padding: EdgeInsets.only(right: 5), child: Icon(Icons.check_circle, size: 13, color: C.accent)),
                      Expanded(child: Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim)),
                    ]),
                    if (st != Stage.none && !(Mu.quiet && (st == Stage.ready || st == Stage.saved))) Padding(padding: const EdgeInsets.only(top: 4), child: StageBadge(song)),
                  ]),
                ),
              ]),
            ),
          ),
          if (picked == null) ...[
            IconButton(
              tooltip: mine ? 'In your playlists' : 'Add to a playlist',
              icon: Icon(mine ? Icons.playlist_add_check : Icons.playlist_add, color: mine ? C.accent : C.text, size: 26),
              onPressed: () => addSheet(context, [song]),
            ),
            SizedBox(
              width: 38,
              child: IconButton(padding: EdgeInsets.zero, tooltip: 'More', icon: const Icon(Icons.more_vert, color: C.muted, size: 21), onPressed: () => songMenu(context, song, inList: inList, onSelect: onPick)),
            ),
          ] else
            const SizedBox(width: 12),
        ]),
      ),
    );
    final whole = Stack(children: [
      row,
      if (busy) Positioned(left: 20, right: 20, bottom: 0, child: LinearProgressIndicator(minHeight: 2.5, value: p <= 0.005 ? null : p, color: st == Stage.saving ? C.purple : C.amber, backgroundColor: C.card)),
    ]);
    if (picked != null) return whole;
    Widget back(bool left) => Container(
          color: left ? C.blue : C.accent,
          alignment: left ? Alignment.centerLeft : Alignment.centerRight,
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(left ? Icons.playlist_play : Icons.playlist_add, color: Colors.black),
            const SizedBox(width: 8),
            Text(left ? 'Play next' : 'Add to playlist', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700)),
          ]),
        );
    return Dismissible(
      key: ValueKey('row ${song.id} ${inList?.id}'),
      dismissThresholds: const {DismissDirection.startToEnd: 0.3, DismissDirection.endToStart: 0.3},
      background: back(true),
      secondaryBackground: back(false),
      confirmDismiss: (d) async {
        HapticFeedback.mediumImpact();
        if (d == DismissDirection.startToEnd) {
          Tunes.playNext([song]);
          say(context, '"${song.title}" plays next');
        } else {
          quickAdd(context, [song]);
        }
        return false;
      },
      child: whole,
    );
  }
}

// ---------- adding to playlists ----------

void addTo(BuildContext context, Playlist p, List<Song> l) {
  final before = List<String>.from(p.songs);
  final n = Mu.add(p, l);
  if (n == 0) {
    say(context, l.length == 1 ? 'Already in "${p.name}"' : 'All of them are already in "${p.name}"');
    return;
  }
  final dup = l.length - n;
  say(context, '${n == 1 ? 'Added' : '${many(n)} added'} to "${p.name}"${dup > 0 ? ', $dup already there' : ''}${p.keep ? ' and saving to this phone' : ''}', undo: () {
    p.songs = before;
    Mu.save(['lists']);
    Mu.onKeep();
  });
}

/// Straight into the playlist used last, or asks when there isn't one.
void quickAdd(BuildContext context, List<Song> l) {
  final p = Mu.list(Mu.lastList);
  p == null ? addSheet(context, l) : addTo(context, p, l);
}

Future<T?> sheet<T>(BuildContext context, List<Widget> Function(BuildContext) kids) => showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.82),
          child: Padding(padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom), child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 14), children: kids(c))),
        ),
      ),
    );

Widget _item(BuildContext c, IconData icon, String name, VoidCallback go, {String sub = '', Color color = C.text, Widget? lead}) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      minLeadingWidth: 30,
      leading: lead ?? Icon(icon, color: color == C.text ? C.muted : color, size: 25),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.w600)),
      subtitle: sub.isEmpty ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
      onTap: () {
        Navigator.of(c).pop();
        go();
      },
    );

Future<void> addSheet(BuildContext context, List<Song> l) {
  final last = Mu.lastList;
  final lists = [...Mu.lists]..sort((a, b) => (b.id == last ? 1 : 0) - (a.id == last ? 1 : 0));
  return sheet(context, (c) => [
        sheetHead(l.length == 1 ? 'Add "${l.first.title}" to' : 'Add ${many(l.length)} to'),
        _item(c, Icons.add_circle, 'New playlist', () => newList(context, l), color: C.accent, sub: 'Name it and start with ${l.length == 1 ? 'this song' : 'these songs'}'),
        for (final p in lists)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: ListArt(p, size: 48, radius: 9),
            title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontWeight: FontWeight.w600)),
            subtitle: Text('${many(p.songs.length)}${p.keep ? '  \u00b7  kept on this phone' : ''}', style: dim),
            trailing: l.every((s) => Mu.has(p, s)) ? const Icon(Icons.check_circle, color: C.accent) : null,
            onTap: () {
              Navigator.of(c).pop();
              addTo(context, p, l);
            },
          ),
      ]);
}

Future<String?> askName(BuildContext context, String title, {String text = '', String button = 'Create'}) {
  final t = TextEditingController(text: text);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(controller: t, autofocus: true, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(hintText: 'Playlist name'), onSubmitted: (v) => Navigator.pop(c, v)),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), TextButton(onPressed: () => Navigator.pop(c, t.text), child: Text(button))],
    ),
  );
}

Future<void> newList(BuildContext context, List<Song> l, {String name = ''}) async {
  final n = await askName(context, 'New playlist', text: name);
  if (n == null || !context.mounted) return;
  final p = Mu.create(n, l);
  say(context, l.isEmpty ? '"${p.name}" created' : '"${p.name}" created with ${many(p.songs.length)}', act: 'Keep on phone', undo: () => Mu.keepList(p, true));
}

/// Takes a song out of a playlist, whichever number it has in there.
void removeFrom(BuildContext context, Playlist p, Song s) {
  final before = List<String>.from(p.songs);
  Mu.drop(p, [for (final id in p.songs) if (id == s.id || (Mu.songs[id]?.same(s) ?? false)) id]);
  say(context, 'Removed from "${p.name}"', undo: () {
    p.songs = before;
    Mu.save(['lists']);
    Mu.onKeep();
  });
}

// ---------- new songs that go with a playlist ----------

/// The small star on a song that was picked for the playlist.
const newMark = Icon(Icons.auto_awesome, size: 15, color: C.amber);

/// Makes a new song one of the playlist's own.
void keepFresh(BuildContext context, Playlist p, Song s) {
  final before = List<String>.from(p.songs);
  HapticFeedback.lightImpact();
  if (!Fresh.keep(p, s)) {
    say(context, 'Already in "${p.name}"');
    return;
  }
  say(context, 'Added to "${p.name}"${p.keep ? ' and saving to this phone' : ''}', undo: () {
    p.songs = before;
    Mu.save(['lists']);
    Mu.onKeep();
  });
}

/// Not this one.
void dropFresh(BuildContext context, Playlist p, Song s) {
  Fresh.no(p.id, s);
  say(context, '"${s.title}" won\u2019t be picked for this playlist again', undo: () => Fresh.yes(p.id, s));
}

/// What else you can do with a new song.
void freshMenu(BuildContext context, Playlist p, Song s) => sheet(context, (c) => [
      sheetHead(s.title),
      _item(c, Icons.add_circle_outline, 'Add to "${p.name}"', () => keepFresh(context, p, s)),
      _item(c, Icons.playlist_add, 'Add to another playlist', () => addSheet(context, [s])),
      _item(c, Icons.close, 'Not for me', () => dropFresh(context, p, s), sub: 'It isn\u2019t picked for this playlist again'),
      _item(c, Icons.person_off_outlined, 'Nothing by ${leadArtist(s.artist)}', () {
        Fresh.noArtist(p.id, s);
        say(context, 'No more ${leadArtist(s.artist)} for this playlist', undo: () => Fresh.yes(p.id, s));
      }),
      _item(c, Icons.person_outline, 'Go to ${leadArtist(s.artist)}', () => openArtist(context, s)),
    ]);

/// A new song between yours: gold, with a button to keep it and one to send it away.
class FreshRow extends StatelessWidget {
  final Playlist list;
  final Song song;
  final VoidCallback onTap;
  const FreshRow(this.list, this.song, {super.key, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final playing = Tunes.now.value?.id == song.id, why = Fresh.why(list.id, song), st = Mu.step(song).$1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Material(
        color: C.amber.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: () {
            HapticFeedback.mediumImpact();
            freshMenu(context, list, song);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 7, 0, 7),
            child: Row(children: [
              Stack(alignment: Alignment.center, children: [
                Art(song.art, size: 52),
                if (playing) Container(width: 52, height: 52, decoration: BoxDecoration(color: const Color(0xA6000000), borderRadius: BorderRadius.circular(9)), child: const Icon(Icons.graphic_eq, color: C.amber)),
              ]),
              const SizedBox(width: 13),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: playing ? C.amber : C.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                  Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
                  const SizedBox(height: 3),
                  Row(children: [
                    newMark,
                    const SizedBox(width: 5),
                    Flexible(child: Text([if (st != Stage.ready && st != Stage.saved && st != Stage.none) stageLook(st, Mu.step(song).$2).$2, why.isEmpty ? 'New' : 'New, goes with $why'].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.amber, fontSize: 12.5, fontWeight: FontWeight.w600))),
                  ]),
                ]),
              ),
              IconButton(tooltip: 'Add to ${list.name}', icon: const Icon(Icons.add_circle, color: C.amber, size: 28), onPressed: () => keepFresh(context, list, song)),
              SizedBox(width: 42, child: IconButton(padding: EdgeInsets.zero, tooltip: 'Not for me', icon: const Icon(Icons.close, color: C.muted, size: 21), onPressed: () => dropFresh(context, list, song))),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Turns "Enhance" on or off for a playlist.
void toggleFresh(BuildContext context, Playlist p) {
  final on = !Fresh.on(p.id);
  if (on && p.songs.length < 3) {
    say(context, 'Add at least 3 songs first, so there\u2019s something to go by');
    return;
  }
  Fresh.turn(p, on);
  say(context, on ? 'New songs show up in gold between yours. Tap + to keep one.' : 'Only your own songs play now');
}

/// Under the buttons of a playlist while "Enhance" is on: how it's doing, and the way to the songs.
class FreshLine extends StatelessWidget {
  final Playlist list;
  const FreshLine(this.list, {super.key});
  @override
  Widget build(BuildContext context) {
    if (!Fresh.on(list.id)) return const SizedBox.shrink();
    final n = Fresh.pool(list.id).length, ready = Fresh.ready(list.id).length, bad = Fresh.trouble(list.id), busy = Fresh.busy(list.id);
    final words = Mu.offline
        ? 'Enhance needs a connection'
        : n == 0
            ? (busy ? 'Finding songs like these\u2026' : (bad.isNotEmpty ? bad : 'Finds new songs when you play this playlist'))
            : ready == 0
                ? '${many(n, 'new song')} picked, getting the first ones ready'
                : '${many(n, 'new song')} picked, $ready ready. One after every ${Fresh.everyOf(list.id)} of yours, in gold below.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 11, 20, 0),
      child: Material(
        color: C.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: n == 0 ? null : () => openMusic(context, FreshPage(list)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              busy && ready == 0 ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: C.amber)) : newMark,
              const SizedBox(width: 11),
              Expanded(child: Text(words, style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.3))),
              if (n > 0) const Icon(Icons.chevron_right, color: C.muted, size: 20),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Puts a music file of yours in a song's place.
Future<void> ownFile(BuildContext context, Song s) async {
  try {
    final f = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'Music', extensions: ['mp3', 'm4a', 'flac', 'aac', 'wav'], mimeTypes: ['audio/*'], uniformTypeIdentifiers: ['public.audio']),
    ]);
    if (f == null) return;
    final other = await Keeper.takeOwn(s, f.name, f.openRead());
    if (!context.mounted) return;
    if (other != null) {
      if (!await confirm(context, 'Is this the right song?', 'You picked "${s.title}" by ${s.artist}, but this file says it\u2019s $other.', yes: 'Use it anyway')) return;
      await Keeper.takeOwn(s, f.name, f.openRead(), sure: true);
    }
    if (context.mounted) say(context, '"${s.title}" is on this phone now');
  } catch (e) {
    if (context.mounted) say(context, '$e'.replaceFirst('Exception: ', ''));
  }
}

/// Songs that weren't found: look again, and how that's going.
class MissingLine extends StatelessWidget {
  final String id;
  final List<Song> songs;
  const MissingLine(this.id, this.songs, {super.key});
  @override
  Widget build(BuildContext context) {
    final h = Finder.hunts[id], gone = [for (final s in songs) if (Mu.step(s).$1 == Stage.missing) s];
    final busy = h != null && !h.over;
    if (Mu.offline || (!busy && gone.isEmpty && (h == null || h.found == 0))) return const SizedBox.shrink();
    final words = busy
        ? 'Looking again: ${h.done} of ${h.of}, ${h.found} found'
        : h == null
            ? '${many(gone.length)} not found'
            : h.cut
                ? 'It stopped early. Is your PC on?'
                : h.found == 0
                    ? 'None of the ${many(h.of)} turned up'
                    : 'Found ${h.found} of ${h.of}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        decoration: BoxDecoration(color: const Color(0xB31C232E), borderRadius: BorderRadius.circular(14)),
        child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            busy ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(gone.isEmpty ? Icons.check_circle : Icons.search_off, size: 18, color: gone.isEmpty ? C.accent : C.muted),
            const SizedBox(width: 10),
            Flexible(child: Text(words, style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.3))),
            if (!busy && gone.isNotEmpty && id != 'all') TextButton(onPressed: () => openMusic(context, const SmartPage(3)), child: const Text('See why')),
          ]),
          if (!busy && gone.isNotEmpty) PillButton('Retry missing songs', icon: Icons.refresh, height: 40, onTap: () => unawaited(Finder.hunt(id, gone))),
        ]),
      ),
    );
  }
}

/// Bands from YouTube that nobody could be sure of: you pick.
class NamesLine extends StatelessWidget {
  final List<Song> songs;
  const NamesLine(this.songs, {super.key});
  @override
  Widget build(BuildContext context) {
    final l = Names.unsure(songs);
    if (l.isEmpty) return const SizedBox.shrink();
    final n = {for (final s in l) s.artist}.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      child: Material(
        color: const Color(0xB31C232E),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => nameSheet(context, l.first),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              const Icon(Icons.help_outline, size: 18, color: C.amber),
              const SizedBox(width: 10),
              Expanded(child: Text(n == 1 ? 'Check the band name of "${l.first.title}"' : 'Check the band name: $n to go', style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.3))),
              const Icon(Icons.chevron_right, color: C.muted, size: 20),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Who is this really? The ones that have a song by that name, or your own words.
void nameSheet(BuildContext context, Song s) {
  final typed = TextEditingController();
  void pick(BuildContext c, String name) {
    if (name.trim().isEmpty) return;
    Navigator.pop(c);
    Names.apply(s.artist, name.trim());
    say(context, 'Now by ${name.trim()}');
  }

  sheet(context, (c) => [
        sheetHead('Who sings "${s.title}"?'),
        Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('YouTube says "${s.artist}". The right name helps to find the song.', style: dim)),
        for (final n in Names.choices(s.artist) ?? const <String>[]) ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 20), leading: const Icon(Icons.person_outline, color: C.accent), title: Text(n), onTap: () => pick(c, n)),
        Padding(
          padding: EdgeInsets.fromLTRB(20, 6, 20, 6 + MediaQuery.viewInsetsOf(c).bottom),
          child: TextField(controller: typed, autocorrect: false, textInputAction: TextInputAction.done, onSubmitted: (t) => pick(c, t), decoration: const InputDecoration(hintText: 'Type another name')),
        ),
        ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: const Icon(Icons.check, color: C.muted),
            title: Text('"${s.artist}" is right'),
            onTap: () {
              Navigator.pop(c);
              Names.keepAsIs(s.artist);
            }),
      ]);
}

// ---------- long-press menus ----------

void songMenu(BuildContext context, Song s, {Playlist? inList, VoidCallback? onSelect}) {
  final st = Mu.step(s).$1, kept = Mu.singles.contains(s.id), byList = !kept && Mu.wanted().contains(s.id);
  sheet(context, (c) => [
        sheetHead(''),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: Row(children: [
            Art(s.art, size: 58),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w700)),
                Text([s.artist, if (s.album.isNotEmpty) s.album].join('  \u00b7  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: dim),
                Padding(padding: const EdgeInsets.only(top: 5), child: StageBadge(s)),
              ]),
            ),
          ]),
        ),
        const Divider(),
        _item(c, Icons.playlist_play, 'Play next', () {
          Tunes.playNext([s]);
          say(context, '"${s.title}" plays next');
        }),
        _item(c, Icons.queue_music, 'Add to the end of Up next', () {
          Tunes.playLast([s]);
          say(context, 'Added to Up next');
        }),
        _item(c, Icons.playlist_add, 'Add to a playlist', () => addSheet(context, [s])),
        if (inList != null)
          _item(c, Icons.playlist_remove, 'Remove from this playlist', () => removeFrom(context, inList, s), color: C.red)
        else
          for (final p in Mu.holding(s).take(3)) _item(c, Icons.playlist_remove, 'Remove from "${p.name}"', () => removeFrom(context, p, s), color: C.red),
        if (Finder.coming(s) && (st == Stage.queued || st == Stage.getting))
          _item(c, Icons.cancel_outlined, 'Take out of the line', () {
            Finder.takeOut(s);
            say(context, '"${s.title}" isn\u2019t being fetched any more');
          }, sub: Mu.holding(s).isEmpty ? '' : 'It stays in your playlist'),
        if (byList)
          _item(c, Icons.check_circle, 'Kept on this phone', () => say(context, 'It\u2019s saved as part of a playlist, or because you play it a lot'), sub: 'As part of a playlist')
        else
          _item(c, kept ? Icons.remove_circle_outline : Icons.arrow_circle_down, kept ? 'Remove from this phone' : 'Save to this phone', () {
            Mu.keepSong(s, !kept);
            say(context, kept ? 'Removed from this phone' : 'Saving "${s.title}" to this phone', undo: kept ? () => Mu.keepSong(s, true) : null);
          }, sub: kept ? '' : 'Plays with no signal'),
        if (s.artistId.isNotEmpty || s.artist.isNotEmpty) _item(c, Icons.person_outline, 'Go to ${leadArtist(s.artist)}', () => openArtist(context, s)),
        if (s.albumId.isNotEmpty) _item(c, Icons.album_outlined, 'Go to the album', () => openMusic(context, AlbumPage(Album(s.albumId, s.album, s.artist, art: s.art, artistId: s.artistId)))),
        if (st == Stage.getting && !Finder.onPc(s))
          _item(c, Icons.find_replace, 'Try another copy', () {
            say(context, 'Looking for another copy');
            Finder.another(s);
          }, sub: 'When this one takes too long'),
        if (st == Stage.queued) _item(c, Icons.vertical_align_top, 'Move to the top of the line', () {
          Finder.toTop(s);
          say(context, '"${s.title}" is next in line');
        }),
        if (Mu.own.contains(s.id))
          _item(c, Icons.delete_outline, 'Remove your own file', () {
            Keeper.dropOwn(s);
            say(context, 'Your file for "${s.title}" is removed');
          })
        else if (st != Stage.saved)
          _item(c, Icons.upload_file, 'Use your own file', () => ownFile(context, s), sub: 'A song you have or bought: MP3, M4A or FLAC'),
        if (st == Stage.missing || st == Stage.slow) _item(c, Icons.swap_horiz, 'Use another version', () => versionSheet(context, s), sub: 'Live, acoustic, or from another album'),
        if (s.id.startsWith('k') && Names.choices(s.artist) != null) _item(c, Icons.help_outline, 'Check the band name', () => nameSheet(context, s), sub: 'YouTube says "${s.artist}"'),
        if (st == Stage.missing) _item(c, Icons.refresh, 'Look for it again', () => unawaited(Finder.hunt(s.id, [s])))
        else if (st == Stage.ready || st == Stage.saved)
          _item(c, Icons.find_replace, 'Wrong song? Find another copy', () {
            say(context, 'Looking for another copy');
            Tunes.wrongCopy(s);
          }),
        if (onSelect != null) _item(c, Icons.checklist, 'Select several', onSelect),
      ]);
}

void listMenu(BuildContext context, Playlist p, {VoidCallback? onSelect, VoidCallback? onGone}) {
  final l = Mu.of(p), twice = Mu.doubles(p).length, gone = [for (final s in l) if (Mu.step(s).$1 == Stage.missing) s];
  sheet(context, (c) => [
        sheetHead(''),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: Row(children: [
            ListArt(p, size: 58),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w700)),
                Text(many(l.length), style: dim),
              ]),
            ),
          ]),
        ),
        const Divider(),
        if (l.isNotEmpty) ...[
          _item(c, Icons.play_arrow, 'Play', () => Tunes.play(l, name: p.name, id: p.id, mix: false)),
          _item(c, Icons.shuffle, 'Shuffle', () => Tunes.play(l, name: p.name, id: p.id, mix: true)),
          _item(c, Icons.queue_music, 'Add to Up next', () {
            Tunes.playLast(l);
            say(context, '${many(l.length)} added to Up next');
          }),
        ],
        _item(c, p.keep ? Icons.remove_circle_outline : Icons.arrow_circle_down, p.keep ? 'Stop keeping on this phone' : 'Save to this phone', () => toggleKeep(context, p), sub: p.keep ? 'It streams instead' : 'Plays with no signal, and new songs are saved too'),
        _item(c, Icons.search, 'Add songs', () {
          Mu.lastList = p.id;
          musicTab.value = 1;
          musicNav.currentState?.popUntil((r) => r.isFirst);
        }),
        if (onSelect != null && l.isNotEmpty) _item(c, Icons.checklist, 'Select songs', onSelect),
        if (l.length > 1) _item(c, Icons.swap_vert, 'Change the order', () => openMusic(context, OrderPage(p))),
        if (twice > 0)
          _item(c, Icons.filter_1, 'Remove ${many(twice, 'duplicate')}', () {
            final before = List<String>.from(p.songs), out = Mu.doubles(p).toSet();
            p.songs = [for (var i = 0; i < before.length; i++) if (!out.contains(i)) before[i]];
            Mu.save(['lists']);
            say(context, '${many(twice, 'duplicate')} removed', undo: () {
              p.songs = before;
              Mu.save(['lists']);
            });
          }),
        if (gone.isNotEmpty)
          _item(c, Icons.playlist_remove, 'Remove ${many(gone.length, 'song')} not found', () {
            final before = List<String>.from(p.songs);
            Mu.drop(p, [for (final s in gone) s.id]);
            say(context, '${many(gone.length)} removed', undo: () {
              p.songs = before;
              Mu.save(['lists']);
              Mu.onKeep();
            });
          }),
        _item(c, Icons.merge, 'Combine with other playlists', () => openMusic(context, CombinePage(first: p.id))),
        if (l.isNotEmpty) _item(c, Icons.playlist_add, 'Add all to another playlist', () => addSheet(context, l)),
        _item(c, Icons.edit_outlined, 'Rename', () async {
          final n = await askName(context, 'Rename playlist', text: p.name, button: 'Save');
          if (n != null) Mu.rename(p, n);
        }),
        _item(c, Icons.delete_outline, 'Delete playlist', () async {
          if (p.songs.length > 5 && !await confirm(context, 'Delete "${p.name}"?', 'The playlist goes, and so do its songs on this phone unless another playlist keeps them.')) return;
          final at = Mu.lists.indexWhere((x) => x.id == p.id);
          Mu.delete(p);
          onGone?.call();
          final back = musicContext ?? context;
          if (!back.mounted) return;
          say(back, '"${p.name}" deleted', undo: () {
            Mu.lists.insert(at.clamp(0, Mu.lists.length).toInt(), p);
            Mu.save(['lists']);
            Mu.onKeep();
          });
        }, color: C.red),
      ]);
}

/// Other recordings of a song that can't be found: the one you pick takes its place in your playlists.
Future<void> versionSheet(BuildContext context, Song s) async {
  say(context, 'Looking for other versions\u2026');
  List<Song> l;
  try {
    final want = mWords(plainName(s.title)).join(' ');
    l = [
      for (final x in await MusicWeb.songs('${leadArtist(s.artist)} ${plainName(s.title)}', limit: 40))
        if (mWords(x.title).join(' ').contains(want) && !(x.same(s) && x.album == s.album)) x,
    ];
  } catch (_) {
    l = const [];
  }
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
  if (l.isEmpty) {
    say(context, 'No other version of "${s.title}" turned up');
    return;
  }
  Finder.lookNoMore();
  Finder.lookAll(l.take(10));
  await sheet<void>(context, (c) => [
        sheetHead('Another version of "${s.title}"'),
        for (final x in l.take(20))
          ListenableBuilder(
            listenable: Mu.changed,
            builder: (_, __) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: Art(x.art, size: 48),
              title: Text(x.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Row(children: [
                Flexible(child: Text('${x.artist}  \u00b7  ${x.album}', maxLines: 1, overflow: TextOverflow.ellipsis, style: dim)),
                const SizedBox(width: 8),
                Flexible(child: StageBadge(x)),
              ]),
              onTap: () {
                Navigator.of(c).pop();
                Mu.swap(s, x);
                say(context, '"${x.title}" takes its place');
              },
            ),
          ),
      ]);
}

/// Options for a playlist that isn't yours yet.
void webMenu(BuildContext context, WebList w) => sheet(context, (c) => [
      sheetHead(w.name),
      _item(c, Icons.play_arrow, 'Play', () => withList(context, w, (n, l) => Tunes.play(l, name: n, mix: false))),
      _item(c, Icons.shuffle, 'Shuffle', () => withList(context, w, (n, l) => Tunes.play(l, name: n, mix: true))),
      _item(c, Icons.library_add_outlined, 'Add to your library', () => saveWeb(context, w, false), sub: 'Your own copy, to change as you like'),
      _item(c, Icons.arrow_circle_down, 'Save to this phone', () => saveWeb(context, w, true), sub: 'Adds it to your library and keeps it offline'),
      _item(c, Icons.playlist_add, 'Add all to a playlist', () => withList(context, w, (n, l) => addSheet(context, l))),
    ]);

Future<void> withList(BuildContext context, WebList w, void Function(String name, List<Song> l) f) async {
  say(context, 'Opening "${w.name}"\u2026');
  try {
    final (name, _, _, l, _) = await MusicWeb.open(w.link);
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    f(name.isEmpty ? w.name : name, l);
  } catch (e) {
    if (context.mounted) say(context, "Couldn't open it: ${'$e'.replaceFirst('Exception: ', '')}");
  }
}

Playlist? ownCopy(String link) => link.isEmpty ? null : Mu.lists.where((p) => p.link == link).firstOrNull;

Future<void> saveWeb(BuildContext context, WebList w, bool keep) async {
  final had = ownCopy(w.link);
  if (had != null) {
    if (keep != had.keep) {
      toggleKeep(context, had);
    } else {
      say(context, 'Already in your library');
    }
    return;
  }
  await withList(context, w, (name, l) async {
    if (keep && !await askSize(context, l)) return;
    if (!context.mounted) return;
    final p = Mu.create(w.name, l, by: w.by, art: w.art, link: w.link, keep: keep);
    say(context, keep ? 'Saving "${p.name}" to this phone' : '"${p.name}" is in your library', act: keep ? 'Undo' : 'Keep on phone', undo: () => keep ? Mu.delete(p) : Mu.keepList(p, true));
  });
}

/// The round save button for a playlist that isn't yours: saving it makes it yours.
Widget webKeep(BuildContext context, WebList w) {
  final own = ownCopy(w.link);
  return own != null ? keepButton(context, own) : SaveButton(on: false, what: w.name, onTap: () => saveWeb(context, w, true));
}
