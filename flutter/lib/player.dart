import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'data.dart';
import 'sync.dart';
import 'ui.dart';

// One audiobook plays at a time; progress is saved every few seconds.
class Audio {
  static final player = AudioPlayer();
  static final current = ValueNotifier<Book?>(null);
  static List<Chapter> chapters = [];
  static Timer? _saver;
  static Timer? sleepTimer;
  static DateTime? sleepAt;

  static Future<void> init() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    _saver = Timer.periodic(const Duration(seconds: 5), (_) {
      save();
      if (player.playing) Stats.addListening(const Duration(seconds: 5));
    });
    player.playerStateStream.listen((s) {
      if (!s.playing) save();
    });
  }

  static void save() {
    final b = current.value;
    final i = player.currentIndex;
    if (b == null || i == null) return;
    Store.saveAudioProgress(b.id, i, player.position.inMilliseconds);
    final dur = player.duration;
    if (chapters.isNotEmpty && i >= chapters.length - 1 && dur != null && dur.inSeconds > 0 && dur - player.position < const Duration(seconds: 90)) {
      Stats.finish('a${b.id}');
    }
  }

  static Future<void> play(Book b, List<Chapter> chs, int index, int positionMs) async {
    save();
    current.value = b;
    chapters = chs;
    Store.addBook(b);
    Store.setChapterCount(b.id, chs.length);
    // Downloaded chapters play from the phone; the rest stream. Each one carries the book's name and cover
    // for the lock screen, notification, headphones and car controls.
    final local = Offline.files(b.id);
    final art = b.cover.startsWith('http') ? Uri.tryParse(b.cover) : null;
    final sources = <AudioSource>[];
    for (var i = 0; i < chs.length; i++) {
      final f = i < local.length && local[i].isNotEmpty ? File(Store.path(local[i])) : null;
      final uri = f != null && f.existsSync() ? Uri.file(f.path) : Uri.parse(chs[i].url);
      sources.add(AudioSource.uri(uri,
          tag: MediaItem(id: '${b.id}#$i', title: chs.length > 1 ? chs[i].title : b.title, album: b.title, artist: b.author, artUri: art)));
    }
    await player.setAudioSource(
      ConcatenatingAudioSource(children: sources),
      initialIndex: index.clamp(0, chs.length - 1).toInt(),
      initialPosition: Duration(milliseconds: positionMs),
    );
    await player.setSpeed(Store.speed);
    if (Store.sleepDefault > 0 && sleepAt == null) setSleep(Store.sleepDefault);
    player.play();
  }

  static void setSleep(int minutes) {
    sleepTimer?.cancel();
    sleepAt = null;
    if (minutes <= 0) return;
    sleepAt = DateTime.now().add(Duration(minutes: minutes));
    sleepTimer = Timer(Duration(minutes: minutes), () {
      player.pause();
      sleepAt = null;
    });
  }

  static void dispose() => _saver?.cancel();
}

// ---------- offline: an audiobook's chapters saved on the phone ----------

class Offline {
  /// Books being downloaded right now: book id -> (chapters done, chapters in all).
  static final progress = ValueNotifier<Map<String, (int, int)>>({});
  static final Set<String> _stop = {};

  static String _key(String id) => 'off_$id';
  static String _dir(String id) => 'audio/${id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';

  /// Saved file for each chapter (paths inside the app folder; '' where not saved).
  static List<String> files(String id) {
    final s = Store.p.getString(_key(id));
    return s == null ? const [] : (jsonDecode(s) as List).cast<String>();
  }

  static bool isComplete(String id) {
    final f = files(id);
    final total = Store.chapterCount(id);
    return f.isNotEmpty && f.every((x) => x.isNotEmpty) && (total == 0 || f.length >= total);
  }

  static bool busy(String id) => progress.value.containsKey(id);

  static String _ext(String url, String? type) {
    final m = RegExp(r'\.(mp3|m4b|m4a|aac|ogg|opus|flac|wav)(\?|$)', caseSensitive: false).firstMatch(Uri.parse(url).path);
    if (m != null) return m.group(1)!.toLowerCase();
    final t = (type ?? '').toLowerCase();
    if (t.contains('mp4') || t.contains('m4a') || t.contains('m4b')) return 'm4b';
    if (t.contains('ogg')) return 'ogg';
    if (t.contains('flac')) return 'flac';
    return 'mp3';
  }

  /// Saves every chapter to the phone, one after another. Already-saved chapters are skipped, so it can resume.
  static Future<void> download(Book b, List<Chapter> chs) async {
    if (busy(b.id) || chs.isEmpty) return;
    _stop.remove(b.id);
    Store.setChapterCount(b.id, chs.length);
    final saved = List<String>.from(files(b.id));
    while (saved.length < chs.length) {
      saved.add('');
    }
    void show(int done) => progress.value = {...progress.value, b.id: (done, chs.length)};
    var done = saved.where((x) => x.isNotEmpty).length;
    show(done);
    final dir = Directory(Store.path(_dir(b.id)));
    await dir.create(recursive: true);
    try {
      for (var i = 0; i < chs.length; i++) {
        if (_stop.contains(b.id)) break;
        if (saved[i].isNotEmpty && File(Store.path(saved[i])).existsSync()) continue;
        final r = await Net.client.send(http.Request('GET', Uri.parse(chs[i].url))..headers.addAll(Net.ua));
        if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode} on chapter ${i + 1}');
        final rel = '${_dir(b.id)}/${(i + 1).toString().padLeft(3, '0')}.${_ext(chs[i].url, r.headers['content-type'])}';
        final tmp = File('${Store.path(rel)}.part');
        await r.stream.pipe(tmp.openWrite());
        await tmp.rename(Store.path(rel));
        saved[i] = rel;
        Store.p.setString(_key(b.id), jsonEncode(saved));
        show(++done);
      }
    } finally {
      progress.value = {...progress.value}..remove(b.id);
      refreshApp();
    }
  }

  static void cancel(String id) => _stop.add(id);

  static Future<void> remove(String id) async {
    cancel(id);
    Store.p.remove(_key(id));
    final d = Directory(Store.path(_dir(id)));
    if (d.existsSync()) await d.delete(recursive: true);
    refreshApp();
  }
}

/// "Download for offline" / "Downloading 3 of 20" / "Saved on this phone · Remove" for one audiobook.
class OfflineButton extends StatelessWidget {
  final Book book;
  final List<Chapter> chapters;
  const OfflineButton(this.book, this.chapters, {super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Map<String, (int, int)>>(
        valueListenable: Offline.progress,
        builder: (context, prog, _) {
          final p = prog[book.id];
          if (p != null) {
            return PillButton('Downloading ${p.$1} of ${p.$2}…  (tap to stop)', onTap: () => Offline.cancel(book.id));
          }
          if (Offline.isComplete(book.id)) {
            return PillButton('Saved on this phone  ·  Remove', onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Remove the download?'),
                  content: const Text('The audiobook stays in your library and streams again. Your place is kept.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
                    TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
                  ],
                ),
              );
              if (ok == true) await Offline.remove(book.id);
            });
          }
          final some = Offline.files(book.id).any((x) => x.isNotEmpty);
          return PillButton(some ? 'Finish downloading for offline' : 'Download for offline', onTap: () {
            if (chapters.isEmpty) return;
            Offline.download(book, chapters).catchError((x) {
              if (context.mounted) toast(context, "Download stopped: ${x.toString().replaceFirst('Exception: ', '')}");
            });
          });
        },
      );
}

IconData skipBackIcon(int s) => switch (s) { 5 => Icons.replay_5, 10 => Icons.replay_10, 30 => Icons.replay_30, _ => Icons.replay };
IconData skipAheadIcon(int s) => switch (s) { 5 => Icons.forward_5, 10 => Icons.forward_10, 30 => Icons.forward_30, _ => Icons.forward };

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Book?>(
      valueListenable: Audio.current,
      builder: (context, b, _) {
        if (b == null) return const SizedBox.shrink();
        return Material(
          color: C.card,
          child: InkWell(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen())),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(children: [
                Expanded(child: Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white))),
                StreamBuilder<PlayerState>(
                  stream: Audio.player.playerStateStream,
                  builder: (_, s) {
                    final playing = s.data?.playing ?? false;
                    return IconButton(
                      icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: C.accent, size: 40),
                      onPressed: () => playing ? Audio.player.pause() : Audio.player.play(),
                    );
                  },
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  static const speeds = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  static const sleeps = [0, 15, 30, 45, 60];

  @override
  Widget build(BuildContext context) {
    final b = Audio.current.value;
    if (b == null) return const Scaffold(body: Center(child: Text('Nothing playing')));
    final p = Audio.player;
    return Scaffold(
      appBar: AppBar(title: const Text('Now playing')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Center(child: Cover(b.cover, width: 220, height: 220)),
        const SizedBox(height: 16),
        Text(b.title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
        Text(b.author, textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
        const SizedBox(height: 8),
        StreamBuilder<int?>(
          stream: p.currentIndexStream,
          builder: (_, s) {
            final i = s.data ?? 0;
            final t = i < Audio.chapters.length ? Audio.chapters[i].title : '';
            return Text('Chapter ${i + 1} of ${Audio.chapters.length}  ·  $t',
                textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(color: C.muted, fontSize: 13));
          },
        ),
        StreamBuilder<Duration>(
          stream: p.positionStream,
          builder: (_, s) {
            final pos = s.data ?? Duration.zero;
            final dur = p.duration ?? Duration.zero;
            final max = dur.inMilliseconds.toDouble();
            return Column(children: [
              Slider(
                value: pos.inMilliseconds.toDouble().clamp(0.0, max > 0 ? max : 1.0).toDouble(),
                max: max > 0 ? max : 1,
                onChanged: (v) => p.seek(Duration(milliseconds: v.round())),
              ),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text(fmtMs(pos.inMilliseconds), style: const TextStyle(color: C.muted)),
                Text(fmtMs(dur.inMilliseconds), style: const TextStyle(color: C.muted)),
              ]),
            ]);
          },
        ),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          IconButton(iconSize: 36, icon: const Icon(Icons.skip_previous, color: Colors.white), onPressed: () => p.seekToPrevious()),
          IconButton(
              iconSize: 36,
              icon: Icon(skipBackIcon(Store.skipSeconds), color: Colors.white),
              onPressed: () => p.seek(p.position - Duration(seconds: Store.skipSeconds))),
          StreamBuilder<PlayerState>(
            stream: p.playerStateStream,
            builder: (_, s) {
              final playing = s.data?.playing ?? false;
              return IconButton(
                iconSize: 64,
                icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: C.accent),
                onPressed: () => playing ? p.pause() : p.play(),
              );
            },
          ),
          IconButton(
              iconSize: 36,
              icon: Icon(skipAheadIcon(Store.skipSeconds), color: Colors.white),
              onPressed: () => p.seek(p.position + Duration(seconds: Store.skipSeconds))),
          IconButton(iconSize: 36, icon: const Icon(Icons.skip_next, color: Colors.white), onPressed: () => p.seekToNext()),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: PillButton('Speed ${Store.speed}x', onTap: () {
              final i = speeds.indexOf(Store.speed);
              Store.speed = speeds[(i + 1) % speeds.length];
              p.setSpeed(Store.speed);
              setState(() {});
            }),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: PillButton(Audio.sleepAt == null ? 'Sleep timer' : 'Sleep at ${TimeOfDay.fromDateTime(Audio.sleepAt!).format(context)}',
                onTap: () {
              final now = Audio.sleepAt == null ? 0 : Audio.sleepAt!.difference(DateTime.now()).inMinutes + 1;
              final next = sleeps.firstWhere((m) => m > now, orElse: () => 0);
              Audio.setSleep(next);
              setState(() {});
            }),
          ),
        ]),
        const SizedBox(height: 8),
        OfflineButton(b, Audio.chapters),
        if (Sync.bookFor(b) != null)
          TextButton.icon(
            icon: const Icon(Icons.menu_book),
            label: const Text('Sync my ebook to here'),
            onPressed: () => toast(context,
                Sync.toBook(b, Sync.bookFor(b)!, p.currentIndex ?? 0, p.position.inMilliseconds, p.duration?.inMilliseconds ?? 0)),
          ),
        const SizedBox(height: 16),
        const Text('Chapters', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
        StreamBuilder<int?>(
          stream: p.currentIndexStream,
          builder: (_, s) => Column(
            children: [
              for (var i = 0; i < Audio.chapters.length; i++)
                ListTile(
                  dense: true,
                  title: Text(Audio.chapters[i].title,
                      style: TextStyle(color: i == s.data ? C.accent : Colors.white, fontWeight: i == s.data ? FontWeight.bold : null)),
                  onTap: () => p.seek(Duration.zero, index: i),
                ),
            ],
          ),
        ),
      ]),
    );
  }
}
