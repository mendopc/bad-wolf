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
import 'storage.dart';
import 'ui.dart';

// One audiobook plays at a time; progress is saved every few seconds.
class Audio {
  static final player = AudioPlayer();
  static final current = ValueNotifier<Book?>(null);
  /// Why the last play attempt failed (shown on the player screen), or null.
  static final error = ValueNotifier<String?>(null);
  static List<Chapter> chapters = [];
  static Timer? _saver;

  /// Told that a book is about to play, so music can step aside.
  static void Function() takeOver = () {};
  static bool _wasPlaying = false;
  static DateTime? _pausedAt;
  static Timer? sleepTimer;
  static DateTime? sleepAt;

  static Future<void> init() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    // The 5-second saver only ticks while something is playing, so a reader with no audio wakes nothing.
    Stats.onAudioFinished = (id) {
      Store.autoClean ? Offline.remove(id) : _justDone = id;
    };
    player.playerStateStream.listen((s) {
      // Pick up a little before where you stopped, the longer you were away.
      if (s.playing && !_wasPlaying && _pausedAt != null && current.value != null) {
        final away = DateTime.now().difference(_pausedAt!);
        final back = away < const Duration(seconds: 30) ? 0 : away < const Duration(minutes: 5) ? 3 : away < const Duration(hours: 1) ? 6 : 10;
        if (back > 0) {
          final to = player.position - Duration(seconds: back);
          player.seek(to < Duration.zero ? Duration.zero : to);
        }
      }
      // Once the last minute is over too, the app can ask about its saved audio.
      if (_justDone != null && (!s.playing || s.processingState == ProcessingState.completed)) {
        finishedBook.value = _justDone;
        _justDone = null;
      }
      if (!s.playing && _wasPlaying) _pausedAt = DateTime.now();
      _wasPlaying = s.playing;
      if (s.playing) {
        _saver ??= Timer.periodic(const Duration(seconds: 5), (_) {
          save();
          if (player.playing) Stats.addListening(const Duration(seconds: 5), current.value?.id);
        });
      } else {
        save();
        _saver?.cancel();
        _saver = null;
      }
    });
    player.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace st) {
      if (current.value == null) return; // music looks after itself
      error.value = _why(e);
      Problems.add('Playback', '${current.value?.title ?? ''}: $e');
    });
  }

  static String _why(Object e) {
    final t = e.toString();
    if (t.contains('403') || t.contains('401')) return "TorBox refused the audio link (HTTP 403). Check your TorBox key in the menu, under TorBox.";
    if (t.contains('404')) return 'TorBox has no audio at this link any more (HTTP 404). The download may have been removed from your TorBox.';
    if (t.contains('Source error') || t.contains('Unable to') || t.contains('Failed to') || t.contains('format') || t.contains('Format')) {
      return "This audio file couldn't be opened. It may be damaged or not audio.";
    }
    return "Couldn't play this audio: ${t.replaceFirst('Exception: ', '').split('\n').first}";
  }

  /// An audiobook that was just finished, once it has stopped playing.
  static final finishedBook = ValueNotifier<String?>(null);
  static String? _justDone;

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
    takeOver();
    Store.p.setString('mu_last_kind', 'book');
    error.value = null;
    _pausedAt = null;
    b = Store.named(b);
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
  static final _drops = <String, int>{};
  static Future<void> download(Book b, List<Chapter> chs) async {
    if (busy(b.id) || chs.isEmpty) return;
    var again = false;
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
        Future<http.StreamedResponse> ask() => Net.client.send(http.Request('GET', Uri.parse(chs[i].url))..headers.addAll(Net.ua));
        var r = await ask();
        // TorBox now and then says no to one chapter and yes a moment later.
        for (var t = 1; t <= 3 && r.statusCode >= 400 && r.statusCode != 401 && r.statusCode != 403 && !_stop.contains(b.id); t++) {
          await r.stream.drain<void>();
          await Future<void>.delayed(Duration(seconds: 2 * t));
          r = await ask();
        }
        final full = PhoneSpace.tooBig(r.contentLength ?? 0);
        if (full != null && r.statusCode < 400) {
          unawaited(r.stream.listen((_) {}).cancel());
          throw Exception(full);
        }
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
      // The connection dropped: it goes on where it was, up to three times.
      if ((x is http.ClientException || x is SocketException || x is TimeoutException) && !_stop.contains(b.id) && (_drops[b.id] = (_drops[b.id] ?? 0) + 1) <= 3) {
        again = true;
      } else {
        _drops.remove(b.id);
        Problems.add('Download', '${b.title}: $x');
        rethrow;
      }
    } finally {
      progress.value = {...progress.value}..remove(b.id);
      bytes.value = {...bytes.value}..remove(b.id);
      refreshApp();
    }
    if (again) {
      await Future<void>.delayed(const Duration(seconds: 4));
      if (!_stop.contains(b.id)) return download(b, chs);
    } else {
      _drops.remove(b.id);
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
            return PillButton('Saved on this phone  ·  Remove', icon: Icons.check_circle_outline, onTap: () async {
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
          return PillButton(some ? 'Finish downloading for offline' : 'Download for offline', icon: Icons.download, onTap: () {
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
  Widget build(BuildContext context) => ValueListenableBuilder<Book?>(
        valueListenable: Audio.current,
        builder: (context, b, _) => AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: b == null ? const SizedBox(width: double.infinity) : _bar(context, Store.named(b)),
        ),
      );

  Widget _bar(BuildContext context, Book b) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: const Color(0xF21A202A),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: C.stroke)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const PlayerScreen())),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 7),
                child: Row(children: [
                  Cover(b.cover, width: 42, height: 42, radius: 9),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                      StreamBuilder<int?>(
                        stream: Audio.player.currentIndexStream,
                        builder: (_, s) {
                          final i = s.data ?? 0;
                          return Text(i < Audio.chapters.length ? Audio.chapters[i].title : b.author,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5));
                        },
                      ),
                    ]),
                  ),
                  IconButton(
                      tooltip: 'Back ${Store.skipSeconds} seconds',
                      icon: Icon(skipBackIcon(Store.skipSeconds), color: C.muted, size: 24),
                      onPressed: () => Audio.player.seek(Audio.player.position - Duration(seconds: Store.skipSeconds))),
                  StreamBuilder<PlayerState>(
                    stream: Audio.player.playerStateStream,
                    builder: (_, s) {
                      final playing = s.data?.playing ?? false;
                      return IconButton(
                        tooltip: playing ? 'Pause' : 'Play',
                        icon: Icon(playing ? Icons.pause : Icons.play_arrow, color: C.accent, size: 32),
                        onPressed: () => playing ? Audio.player.pause() : Audio.player.play(),
                      );
                    },
                  ),
                ]),
              ),
              StreamBuilder<Duration>(
                stream: Audio.player.positionStream,
                builder: (_, s) {
                  final d = Audio.player.duration?.inMilliseconds ?? 0;
                  return LinearProgressIndicator(minHeight: 2, value: d > 0 ? ((s.data?.inMilliseconds ?? 0) / d).clamp(0.0, 1.0).toDouble() : 0, backgroundColor: Colors.transparent);
                },
              ),
            ]),
          ),
        ),
      );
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
  double? _drag; // where the slider is while it's being moved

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

  void _chapters(Book b) {
    final p = Audio.player;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.75,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          sheetHead('Chapters'),
          Expanded(
            child: ListView.builder(
              controller: ScrollController(initialScrollOffset: (((p.currentIndex ?? 0) - 2) * 52.0).clamp(0, double.infinity).toDouble()),
              itemExtent: 52,
              itemCount: Audio.chapters.length,
              itemBuilder: (_, i) {
                final on = i == p.currentIndex;
                return ListTile(
                  minLeadingWidth: 28,
                  leading: on ? const Icon(Icons.equalizer, color: C.accent, size: 20) : Text('${i + 1}', style: const TextStyle(color: C.muted)),
                  title: Text(Audio.chapters[i].title,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.text, fontSize: 15, fontWeight: on ? FontWeight.w700 : FontWeight.w400)),
                  onTap: () {
                    p.seek(Duration.zero, index: i);
                    Navigator.pop(ctx);
                  },
                );
              },
            ),
          ),
        ]),
      ),
    );
  }

  void _bookmarks(Book b) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, redraw) {
        final bm = Store.audioBookmarks(b.id);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              sheetHead('Bookmarks'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: PillButton('Bookmark this spot', icon: Icons.bookmark_add_outlined, primary: true, onTap: () {
                  Navigator.pop(ctx);
                  _addBookmark();
                }),
              ),
              if (bm.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 20), child: Text('No bookmarks in this book yet.', style: TextStyle(color: C.muted))),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (var i = 0; i < bm.length; i++)
                    ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
                      leading: const Icon(Icons.bookmark, color: C.accent, size: 20),
                      title: Text(bm[i].$1 < Audio.chapters.length ? Audio.chapters[bm[i].$1].title : 'Chapter ${bm[i].$1 + 1}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15)),
                      subtitle: Text(fmtMs(bm[i].$2), style: const TextStyle(color: C.muted)),
                      onTap: () {
                        Audio.player.seek(Duration(milliseconds: bm[i].$2), index: bm[i].$1);
                        Navigator.pop(ctx);
                      },
                      trailing: IconButton(
                        tooltip: 'Remove bookmark',
                        icon: const Icon(Icons.close, size: 18, color: C.muted),
                        onPressed: () {
                          Store.setAudioBookmarks(b.id, Store.audioBookmarks(b.id)..removeAt(i));
                          redraw(() {});
                          setState(() {});
                        },
                      ),
                    ),
                ]),
              ),
            ]),
          ),
        );
      }),
    );
  }

  Future<void> _pick(String title, List<(String, bool, VoidCallback)> options) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            sheetHead(title),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Wrap(spacing: 10, runSpacing: 10, children: [
                for (final o in options)
                  pickChip(o.$1, o.$2, () {
                    Navigator.pop(ctx);
                    o.$3();
                    setState(() {});
                  }),
              ]),
            ),
          ]),
        ),
      );

  Widget _action(IconData icon, String label, VoidCallback onTap, {bool on = false}) => Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Icon(icon, size: 24, color: on ? C.accent : C.text),
              const SizedBox(height: 5),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.muted, fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final playing = Audio.current.value;
    final b = playing == null ? null : Store.named(playing);
    if (b == null) return Scaffold(appBar: AppBar(), body: const EmptyNote(Icons.headphones_outlined, 'Nothing playing', 'Start an audiobook and its controls show up here.'));
    final p = Audio.player;
    final size = MediaQuery.sizeOf(context);
    final art = (size.height * 0.34).clamp(180, size.width - 88).toDouble();
    final ebook = Sync.bookFor(b);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: overPicture,
        leading: IconButton(tooltip: 'Close', icon: const Icon(Icons.keyboard_arrow_down, size: 32), onPressed: () => Navigator.of(context).maybePop()),
        title: const Text('Now playing'),
        actions: [IconButton(tooltip: 'Listening mode', icon: const Icon(Icons.dark_mode_outlined), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ListeningScreen())))],
      ),
      body: Stack(children: [
        Backdrop(b.cover, height: size.height * 0.75),
        ListView(padding: EdgeInsets.fromLTRB(24, MediaQuery.paddingOf(context).top + kToolbarHeight + 8, 24, 32), children: [
          Center(
            child: DecoratedBox(
              decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(22)), boxShadow: [BoxShadow(color: Color(0xAA000000), blurRadius: 40, offset: Offset(0, 20))]),
              child: Cover(b.cover, width: art, height: art, radius: 22),
            ),
          ),
          const SizedBox(height: 26),
          Text(b.title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 22, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
          if (b.author.isNotEmpty && b.author != 'In your TorBox')
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(b.author, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 15))),
          const SizedBox(height: 14),
          StreamBuilder<int?>(
            stream: p.currentIndexStream,
            builder: (_, s) {
              final i = s.data ?? 0;
              final t = i < Audio.chapters.length ? Audio.chapters[i].title : '';
              return Center(
                child: Pressable(
                  onTap: Audio.chapters.length > 1 ? () => _chapters(b) : null,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(color: const Color(0x991B212B), borderRadius: BorderRadius.circular(12)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text(t.isEmpty ? 'Chapter ${i + 1}' : t, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600))),
                      if (Audio.chapters.length > 1) Text('   ${i + 1} of ${Audio.chapters.length}', style: const TextStyle(color: C.muted, fontSize: 13)),
                    ]),
                  ),
                ),
              );
            },
          ),
          ValueListenableBuilder<String?>(
            valueListenable: Audio.error,
            builder: (_, e, __) => e == null
                ? const SizedBox.shrink()
                : Padding(padding: const EdgeInsets.only(top: 12), child: Text(e, textAlign: TextAlign.center, style: const TextStyle(color: C.red, fontSize: 13.5))),
          ),
          Builder(builder: (_) {
            final d = _diag(b);
            if (d.isEmpty || Audio.chapters.length > 1) return const SizedBox.shrink();
            final note = Mp4Chapters.note(d);
            return Column(children: [
              if (note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(note, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 12))),
              TextButton.icon(
                onPressed: _checking ? null : () => _recheck(b),
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(_checking ? 'Checking…' : 'Recheck chapters'),
              ),
            ]);
          }),
          const SizedBox(height: 10),
          StreamBuilder<Duration>(
            stream: p.positionStream,
            builder: (_, s) {
              final pos = s.data ?? Duration.zero;
              final dur = p.duration ?? Duration.zero;
              final max = dur.inMilliseconds.toDouble();
              final at = (_drag ?? pos.inMilliseconds.toDouble()).clamp(0.0, max > 0 ? max : 1.0).toDouble();
              return Column(children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(trackHeight: 5, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7), overlayShape: const RoundSliderOverlayShape(overlayRadius: 16)),
                  child: Slider(
                    value: at,
                    max: max > 0 ? max : 1,
                    // Only jumps when you let go, so dragging is smooth.
                    onChanged: (v) => setState(() => _drag = v),
                    onChangeEnd: (v) {
                      p.seek(Duration(milliseconds: v.round()));
                      setState(() => _drag = null);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text(fmtMs(at.round()), style: const TextStyle(color: C.muted, fontSize: 12.5)),
                    Text('-${fmtMs((max - at).clamp(0, double.infinity).round())}', style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  ]),
                ),
              ]);
            },
          ),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(tooltip: 'Previous chapter', iconSize: 32, icon: const Icon(Icons.skip_previous, color: C.text), onPressed: () => p.seekToPrevious()),
            IconButton(
                tooltip: 'Back ${Store.skipSeconds} seconds',
                iconSize: 38,
                icon: Icon(skipBackIcon(Store.skipSeconds), color: C.text),
                onPressed: () => p.seek(p.position - Duration(seconds: Store.skipSeconds))),
            StreamBuilder<PlayerState>(
              stream: p.playerStateStream,
              builder: (_, s) {
                final playing = s.data?.playing ?? false;
                final wait = s.data?.processingState == ProcessingState.loading || s.data?.processingState == ProcessingState.buffering;
                return Semantics(
                  button: true,
                  label: playing ? 'Pause' : 'Play',
                  child: Pressable(
                    onTap: () => playing ? p.pause() : p.play(),
                    child: Container(
                      width: 74,
                      height: 74,
                      decoration: const BoxDecoration(gradient: C.go, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x5534D399), blurRadius: 28, offset: Offset(0, 8))]),
                      child: wait
                          ? const Padding(padding: EdgeInsets.all(23), child: CircularProgressIndicator(strokeWidth: 3, color: Colors.black))
                          : Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.black, size: 40),
                    ),
                  ),
                );
              },
            ),
            IconButton(
                tooltip: 'Ahead ${Store.skipSeconds} seconds',
                iconSize: 38,
                icon: Icon(skipAheadIcon(Store.skipSeconds), color: C.text),
                onPressed: () => p.seek(p.position + Duration(seconds: Store.skipSeconds))),
            IconButton(tooltip: 'Next chapter', iconSize: 32, icon: const Icon(Icons.skip_next, color: C.text), onPressed: () => p.seekToNext()),
          ]),
          const SizedBox(height: 18),
          Container(
            decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: Row(children: [
                _action(Icons.speed, '${Store.speed}x', () => _pick('Speed', [
                      for (final v in speeds)
                        ('${v}x', v == Store.speed, () {
                          Store.speed = v;
                          p.setSpeed(v);
                        }),
                    ]), on: Store.speed != 1.0),
                _action(Icons.bedtime_outlined, Audio.sleepAt == null ? 'Sleep' : TimeOfDay.fromDateTime(Audio.sleepAt!).format(context),
                    () => _pick('Stop playing after', [for (final m in sleeps) (m == 0 ? 'Off' : '$m min', m == 0 && Audio.sleepAt == null, () => Audio.setSleep(m))]), on: Audio.sleepAt != null),
                _action(Icons.bookmark_border, 'Bookmarks', () => _bookmarks(b)),
                if (Audio.chapters.length > 1) _action(Icons.format_list_bulleted, 'Chapters', () => _chapters(b)),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          if (ebook != null) ...[
            PillButton('Read from here', icon: Icons.menu_book, onTap: () => Sync.read(context, b, ebook, p.currentIndex ?? 0, p.position.inMilliseconds, p.duration?.inMilliseconds ?? 0)),
            const SizedBox(height: 10),
          ],
          OfflineButton(b, Audio.chapters),
        ]),
      ]),
    );
  }
}

/// Listening mode: an almost black screen with only the big controls, for the dark and for the battery.
class ListeningScreen extends StatelessWidget {
  const ListeningScreen({super.key});

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF8A8F98), faint = Color(0xFF4A4F57);
    final p = Audio.player;
    Widget big(IconData i, String tip, VoidCallback f, {double size = 64}) => IconButton(tooltip: tip, iconSize: size, padding: const EdgeInsets.all(18), icon: Icon(i, color: ink), onPressed: f);
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: ValueListenableBuilder<Book?>(
          valueListenable: Audio.current,
          builder: (context, playing, _) => Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Align(alignment: Alignment.centerLeft, child: IconButton(tooltip: 'Close', iconSize: 30, icon: const Icon(Icons.close, color: faint), onPressed: () => Navigator.of(context).maybePop())),
              const Spacer(),
              Text(playing == null ? 'Nothing playing' : Store.named(playing).title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: ink, fontSize: 19, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              StreamBuilder<Duration>(
                // Once a second is plenty here.
                stream: p.createPositionStream(steps: 1, minPeriod: const Duration(seconds: 1), maxPeriod: const Duration(seconds: 1)),
                builder: (_, s) {
                  final left = (p.duration ?? Duration.zero) - (s.data ?? p.position);
                  final n = (p.currentIndex ?? 0) + 1;
                  return Text(p.duration == null ? '' : '${Audio.chapters.length > 1 ? 'Chapter $n  ·  ' : ''}${fmtMs(left.isNegative ? 0 : left.inMilliseconds)} left', style: const TextStyle(color: faint, fontSize: 15));
                },
              ),
              const Spacer(),
              StreamBuilder<PlayerState>(
                stream: p.playerStateStream,
                builder: (_, s) {
                  final on = s.data?.playing ?? p.playing;
                  return big(on ? Icons.pause_circle_outline : Icons.play_circle_outline, on ? 'Pause' : 'Play', () => on ? p.pause() : p.play(), size: 132);
                },
              ),
              const SizedBox(height: 18),
              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                big(skipBackIcon(Store.skipSeconds), 'Back ${Store.skipSeconds} seconds', () => p.seek(p.position - Duration(seconds: Store.skipSeconds))),
                big(skipAheadIcon(Store.skipSeconds), 'Ahead ${Store.skipSeconds} seconds', () => p.seek(p.position + Duration(seconds: Store.skipSeconds))),
              ]),
              const Spacer(),
            ]),
          ),
        ),
      ),
    );
  }
}
