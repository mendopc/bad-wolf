import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'data.dart';
import 'mp4chapters.dart';
import 'sync.dart';
import 'ui.dart';

// One audiobook plays at a time; progress is saved every few seconds.
class Audio {
  static final player = AudioPlayer();
  static final current = ValueNotifier<Book?>(null);
  /// Why the last play attempt failed (shown on the player screen), or null.
  static final error = ValueNotifier<String?>(null);
  static List<Chapter> chapters = [];
  static Timer? _saver;
  static bool _wasPlaying = false;
  static DateTime? _pausedAt;
  static Timer? sleepTimer;
  static DateTime? sleepAt;

  static Future<void> init() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    // The 5-second saver only ticks while something is playing, so a reader with no audio wakes nothing.
    Stats.onAudioFinished = (id) {
      if (Store.autoClean) Offline.remove(id);
    };
    player.playerStateStream.listen((s) {
      // Pick up a little before where you stopped, the longer you were away.
      if (s.playing && !_wasPlaying && _pausedAt != null) {
        final away = DateTime.now().difference(_pausedAt!);
        final back = away < const Duration(seconds: 30) ? 0 : away < const Duration(minutes: 5) ? 3 : away < const Duration(hours: 1) ? 6 : 10;
        if (back > 0) {
          final to = player.position - Duration(seconds: back);
          player.seek(to < Duration.zero ? Duration.zero : to);
        }
      }
      if (!s.playing && _wasPlaying) _pausedAt = DateTime.now();
      _wasPlaying = s.playing;
      if (s.playing) {
        _saver ??= Timer.periodic(const Duration(seconds: 5), (_) {
          save();
          if (player.playing) Stats.addListening(const Duration(seconds: 5));
        });
      } else {
        save();
        _saver?.cancel();
        _saver = null;
      }
    });
    player.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace st) {
      error.value = _why(e);
      Problems.add('Playback', '${current.value?.title ?? ''}: $e');
    });
  }

  static String _why(Object e) {
    final t = e.toString();
    if (t.contains('403') || t.contains('401')) return "TorBox refused the audio link (HTTP 403). Check your TorBox key in Settings.";
    if (t.contains('404')) return 'TorBox has no audio at this link any more (HTTP 404). The download may have been removed from your TorBox.';
    if (t.contains('Source error') || t.contains('Unable to') || t.contains('Failed to') || t.contains('format') || t.contains('Format')) {
      return "This audio file couldn't be opened. It may be damaged or not audio.";
    }
    return "Couldn't play this audio: ${t.replaceFirst('Exception: ', '').split('\n').first}";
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
    error.value = null;
    _pausedAt = null;
    current.value = b;
    chapters = chs;
    Store.addBook(b);
    Store.setChapterCount(b.id, chs.length);
    // Downloaded chapters play from the phone; the rest stream. Each one carries the book's name and cover
    // for the lock screen, notification, headphones and car controls.
    Future<List<AudioSource>> build(bool useLocal) async {
      var local = const <String>[];
      if (useLocal) {
        final v = await Offline.verified(b.id);
        local = Offline.spread(v, chs);
        if (v.isNotEmpty && local.where((x) => x.isNotEmpty).length != v.where((x) => x.isNotEmpty).length) Offline.save(b.id, local);
      }
      final art = b.cover.startsWith('http') ? Uri.tryParse(b.cover) : null;
      final out = <AudioSource>[];
      for (var i = 0; i < chs.length; i++) {
        final f = i < local.length && local[i].isNotEmpty ? File(Store.path(local[i])) : null;
        final uri = f != null && f.existsSync() ? Uri.file(f.path) : Uri.parse(chs[i].url);
        final tag = MediaItem(id: '${b.id}#$i', title: chs.length > 1 ? chs[i].title : b.title, album: b.title, artist: b.author, artUri: art);
        final c = chs[i];
        if (c.startMs != null && c.endMs != null) {
          out.add(ClippingAudioSource(
              child: AudioSource.uri(uri),
              start: Duration(milliseconds: c.startMs!),
              end: Duration(milliseconds: c.endMs!),
              tag: tag));
        } else {
          out.add(AudioSource.uri(uri, tag: tag));
        }
      }
      return out;
    }

    Future<void> load(bool useLocal) async {
      await player.setAudioSource(
        ConcatenatingAudioSource(children: await build(useLocal)),
        initialIndex: index.clamp(0, chs.length - 1).toInt(),
        initialPosition: Duration(milliseconds: positionMs),
      );
    }

    try {
      await load(true);
    } catch (e) {
      // The saved copy may be damaged: stream it instead, and say so if that fails too.
      try {
        await load(false);
        await Offline.remove(b.id);
      } catch (e2) {
        error.value = _why(e2);
        Problems.add('Playback', '${b.title}: $e2');
        return;
      }
    }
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
  /// Bytes of the file being fetched right now: book id -> (received, expected; 0 when the server didn't say).
  static final bytes = ValueNotifier<Map<String, (int, int)>>({});
  static final Set<String> _stop = {};

  static String _key(String id) => 'off_$id';
  static String _dir(String id) => 'audio/${id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';

  /// Saved file for each chapter (paths inside the app folder; '' where not saved).
  static List<String> files(String id) {
    final s = Store.p.getString(_key(id));
    return s == null ? const [] : (jsonDecode(s) as List).cast<String>();
  }

  /// Pads the saved list to one entry per chapter, and lets chapters that are slices of one saved file share it
  /// (so a book saved as a single file keeps working when it later gets chapters).
  static List<String> spread(List<String> saved, List<Chapter> chs) {
    final out = List<String>.from(saved);
    while (out.length < chs.length) {
      out.add('');
    }
    for (var i = 0; i < chs.length; i++) {
      if (out[i].isEmpty || !File(Store.path(out[i])).existsSync()) continue;
      for (var j = 0; j < chs.length; j++) {
        if (j != i && out[j].isEmpty && chs[j].url == chs[i].url && chs[j].startMs != null) out[j] = out[i];
      }
    }
    return out;
  }

  static void save(String id, List<String> list) => Store.p.setString(_key(id), jsonEncode(list));

  static bool isComplete(String id) {
    final f = files(id);
    final total = Store.chapterCount(id);
    return f.isNotEmpty && f.every((x) => x.isNotEmpty) && (total == 0 || f.length >= total);
  }

  static bool busy(String id) => progress.value.containsKey(id);

  /// What kind of audio a file really is, by its first bytes: 'm4b', 'm4a', 'mp3', 'aac', 'ogg', 'flac', 'wav',
  /// '?' for binary it doesn't recognise, or null when it's empty, too small, or text (an error page, say).
  static String? sniff(File f) {
    RandomAccessFile? r;
    try {
      if (!f.existsSync()) return null;
      r = f.openSync();
      if (r.lengthSync() < 2048) return null;
      final h = r.readSync(12);
      if (h.length < 12) return null;
      String t(int a, int b) => String.fromCharCodes(h.sublist(a, b));
      if (t(4, 8) == 'ftyp') return t(8, 12).toUpperCase().startsWith('M4B') ? 'm4b' : 'm4a';
      if (t(0, 3) == 'ID3') return 'mp3';
      if (t(0, 4) == 'OggS') return 'ogg';
      if (t(0, 4) == 'fLaC') return 'flac';
      if (t(0, 4) == 'RIFF') return 'wav';
      if (h[0] == 0xFF && (h[1] & 0xE0) == 0xE0) return (h[1] & 0xF6) == 0xF0 ? 'aac' : 'mp3';
      // Text (an error page, a JSON message) is not audio. Any other binary is left alone, with its ending as it is.
      final text = h.every((x) => x == 9 || x == 10 || x == 13 || (x >= 32 && x < 127));
      return text || h[0] == 0x3C || h[0] == 0x7B ? null : '?';
    } catch (_) {
      return null;
    } finally {
      try {
        r?.closeSync();
      } catch (_) {}
    }
  }

  /// The saved files, checked: a file that isn't audio is forgotten, and one saved under the wrong ending
  /// (an .m4b saved as .mp3 plays as nothing on iPhone) is renamed to the right one.
  static Future<List<String>> verified(String id) async {
    final saved = List<String>.from(files(id));
    var changed = false;
    final fixed = <String, String>{};
    for (var i = 0; i < saved.length; i++) {
      final rel = saved[i];
      if (rel.isEmpty) continue;
      if (fixed.containsKey(rel)) {
        saved[i] = fixed[rel]!;
        continue;
      }
      final f = File(Store.path(rel));
      final kind = sniff(f);
      if (kind == null) {
        try {
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
        fixed[rel] = '';
        saved[i] = '';
        changed = true;
        continue;
      }
      final dot = rel.lastIndexOf('.');
      if (kind != '?' && (dot < 0 || rel.substring(dot + 1).toLowerCase() != kind)) {
        final nr = '${dot < 0 ? rel : rel.substring(0, dot)}.$kind';
        try {
          await f.rename(Store.path(nr));
          fixed[rel] = nr;
          saved[i] = nr;
          changed = true;
        } catch (_) {}
      } else {
        fixed[rel] = rel;
      }
    }
    if (changed) {
      Store.p.setString(_key(id), jsonEncode(saved));
      refreshApp();
    }
    return saved;
  }

  /// Saves every chapter to the phone, one after another. Already-saved chapters are skipped, so it can resume.
  /// Chapters that are slices of one long file share a single download.
  static Future<void> download(Book b, List<Chapter> chs) async {
    if (busy(b.id) || chs.isEmpty) return;
    _stop.remove(b.id);
    Store.setChapterCount(b.id, chs.length);
    final saved = spread(await verified(b.id), chs);
    void show(int done) => progress.value = {...progress.value, b.id: (done, chs.length)};
    var done = saved.where((x) => x.isNotEmpty).length;
    show(done);
    bytes.value = {...bytes.value, b.id: (0, 0)};
    final dir = Directory(Store.path(_dir(b.id)));
    await dir.create(recursive: true);
    try {
      for (var i = 0; i < chs.length; i++) {
        if (_stop.contains(b.id)) break;
        if (saved[i].isNotEmpty && File(Store.path(saved[i])).existsSync()) continue;
        final r = await Net.client.send(http.Request('GET', Uri.parse(chs[i].url))..headers.addAll(Net.ua));
        if (r.statusCode >= 400) {
          await r.stream.drain<void>();
          throw Exception(r.statusCode == 403 || r.statusCode == 401
              ? 'TorBox refused the link (HTTP ${r.statusCode}). Check your TorBox key.'
              : 'HTTP ${r.statusCode} on chapter ${i + 1}');
        }
        final total = r.contentLength ?? 0;
        final tmp = File('${Store.path(_dir(b.id))}/${(i + 1).toString().padLeft(3, '0')}.part');
        final sink = tmp.openWrite();
        var got = 0;
        var last = DateTime.now();
        try {
          await for (final c in r.stream) {
            if (_stop.contains(b.id)) break;
            sink.add(c);
            got += c.length;
            final now = DateTime.now();
            if (now.difference(last).inMilliseconds > 250) {
              last = now;
              bytes.value = {...bytes.value, b.id: (got, total)};
            }
          }
        } finally {
          await sink.close();
        }
        if (_stop.contains(b.id)) {
          try {
            tmp.deleteSync();
          } catch (_) {}
          break;
        }
        final kind = sniff(tmp);
        if (kind == null) {
          final size = tmp.existsSync() ? tmp.lengthSync() : 0;
          try {
            tmp.deleteSync();
          } catch (_) {}
          throw Exception(size < 2048
              ? 'TorBox sent an empty file for chapter ${i + 1}. Try again in a minute.'
              : 'TorBox sent something that is not audio for chapter ${i + 1}.');
        }
        final rel = '${_dir(b.id)}/${(i + 1).toString().padLeft(3, '0')}.${kind == '?' ? 'mp3' : kind}';
        await tmp.rename(Store.path(rel));
        // Every chapter that is a slice of this same file points at it.
        for (var j = i; j < chs.length; j++) {
          if (chs[j].url == chs[i].url && (j == i || chs[j].startMs != null)) {
            if (saved[j].isEmpty) done++;
            saved[j] = rel;
          }
        }
        Store.p.setString(_key(b.id), jsonEncode(saved));
        show(done);
      }
    } catch (x) {
      Problems.add('Download', '${b.title}: $x');
      rethrow;
    } finally {
      progress.value = {...progress.value}..remove(b.id);
      bytes.value = {...bytes.value}..remove(b.id);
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
            return ValueListenableBuilder<Map<String, (int, int)>>(
              valueListenable: Offline.bytes,
              builder: (context, by, _) {
                final bt = by[book.id];
                final got = bt?.$1 ?? 0;
                final tot = bt?.$2 ?? 0;
                final cur = tot > 0 ? got / tot : 0.0;
                final frac = (((p.$2 > 0 ? p.$1 : 0) + cur) / (p.$2 > 0 ? p.$2 : 1)).clamp(0.0, 1.0);
                String mb(int n) => n >= 1073741824 ? '${(n / 1073741824).toStringAsFixed(2)} GB' : '${(n / 1048576).toStringAsFixed(0)} MB';
                final detail = tot > 0 ? '  ·  ${mb(got)} of ${mb(tot)}' : (got > 0 ? '  ·  ${mb(got)}' : '');
                return Column(children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(value: got == 0 && p.$1 == 0 ? null : frac, minHeight: 8, color: C.accent, backgroundColor: C.card),
                  ),
                  const SizedBox(height: 6),
                  PillButton('Downloading ${(frac * 100).round()}%$detail  (tap to stop)', onTap: () => Offline.cancel(book.id)),
                ]);
              },
            );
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
  bool _checking = false;

  void _addBookmark() {
    final b = Audio.current.value;
    if (b == null) return;
    final ch = Audio.player.currentIndex ?? 0;
    final ms = Audio.player.position.inMilliseconds;
    final l = Store.audioBookmarks(b.id)..add((ch, ms));
    l.sort((a, c) => a.$1 != c.$1 ? a.$1.compareTo(c.$1) : a.$2.compareTo(c.$2));
    Store.setAudioBookmarks(b.id, l.take(200).toList());
    toast(context, 'Bookmark saved at ${fmtMs(ms)}');
    setState(() {});
  }

  String _diag(Book b) {
    final p = b.id.split(':');
    return b.id.startsWith('tbx:') && p.length > 2 ? '${p[1]}:${p[2]}' : '';
  }

  /// Looks inside the audio file again for chapters and, if it finds some, carries on from the same spot.
  Future<void> _recheck(Book b) async {
    final d = _diag(b);
    if (d.isEmpty || _checking) return;
    setState(() => _checking = true);
    try {
      final pos = Audio.player.position.inMilliseconds;
      final was = Audio.player.playing;
      Mp4Chapters.forget(d);
      final chs = await Sync.chaptersOf(b);
      if (chs.length > 1) {
        var idx = chs.indexWhere((c) => c.startMs != null && c.endMs != null && pos >= c.startMs! && pos < c.endMs!);
        if (idx < 0) idx = 0;
        final within = chs[idx].startMs != null ? (pos - chs[idx].startMs!).clamp(0, 1 << 40).toInt() : 0;
        await Audio.play(b, chs, idx, within);
        if (!was) await Audio.player.pause();
        if (mounted) toast(context, 'Found ${chs.length} chapters');
      } else if (mounted) {
        toast(context, 'Still no chapters found in this file.');
      }
    } catch (x) {
      if (mounted) toast(context, "Couldn't check: ${x.toString().replaceFirst('Exception: ', '')}");
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final b = Audio.current.value;
    if (b == null) return const Scaffold(body: Center(child: Text('Nothing playing')));
    final p = Audio.player;
    return Scaffold(
      appBar: AppBar(title: const Text('Now playing')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Center(child: Cover(b.cover, width: 220, height: 220, audio: true)),
        const SizedBox(height: 16),
        Text(b.title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
        Text(b.author, textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
        const SizedBox(height: 8),
        ValueListenableBuilder<String?>(
          valueListenable: Audio.error,
          builder: (_, e, __) => e == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(e, textAlign: TextAlign.center, style: const TextStyle(color: C.red, fontSize: 13)),
                ),
        ),
        StreamBuilder<int?>(
          stream: p.currentIndexStream,
          builder: (_, s) {
            final i = s.data ?? 0;
            final t = i < Audio.chapters.length ? Audio.chapters[i].title : '';
            return Text('Chapter ${i + 1} of ${Audio.chapters.length}  ·  $t',
                textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(color: C.muted, fontSize: 13));
          },
        ),
        Builder(builder: (_) {
          final d = _diag(b);
          if (d.isEmpty || Audio.chapters.length > 1) return const SizedBox.shrink();
          final note = Mp4Chapters.note(d);
          return Column(children: [
            if (note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(note, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 11)),
              ),
            TextButton.icon(
              onPressed: _checking ? null : () => _recheck(b),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(_checking ? 'Checking…' : 'Recheck chapters'),
            ),
          ]);
        }),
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
        TextButton.icon(
          icon: const Icon(Icons.bookmark_add_outlined),
          label: const Text('Add bookmark'),
          onPressed: _addBookmark,
        ),
        if (Sync.bookFor(b) != null)
          TextButton.icon(
            icon: const Icon(Icons.menu_book),
            label: const Text('Read from here'),
            onPressed: () => Sync.read(context, b, Sync.bookFor(b)!, p.currentIndex ?? 0, p.position.inMilliseconds, p.duration?.inMilliseconds ?? 0),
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
        Builder(builder: (_) {
          final bm = Store.audioBookmarks(b.id);
          if (bm.isEmpty) return const SizedBox.shrink();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 16),
            const Text('Bookmarks', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            for (var i = 0; i < bm.length; i++)
              ListTile(
                dense: true,
                leading: const Icon(Icons.bookmark, color: C.accent, size: 20),
                title: Text(bm[i].$1 < Audio.chapters.length ? Audio.chapters[bm[i].$1].title : 'Chapter ${bm[i].$1 + 1}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white)),
                subtitle: Text(fmtMs(bm[i].$2), style: const TextStyle(color: C.muted)),
                onTap: () => p.seek(Duration(milliseconds: bm[i].$2), index: bm[i].$1),
                trailing: IconButton(
                  icon: const Icon(Icons.close, size: 18, color: C.muted),
                  onPressed: () {
                    final l = Store.audioBookmarks(b.id)..removeAt(i);
                    Store.setAudioBookmarks(b.id, l);
                    setState(() {});
                  },
                ),
              ),
          ]);
        }),
      ]),
    );
  }
}
