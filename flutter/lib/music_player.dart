import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'covers.dart';
import 'data.dart';
import 'music.dart';
import 'music_check.dart';
import 'music_find.dart';
import 'music_fresh.dart';
import 'music_gain.dart';
import 'player.dart';
import 'sync.dart';

// ---------- playing songs ----------
//
// Shares the one player with audiobooks, so the lock screen, headphones and car buttons work the same for both, and only
// one of them plays at a time. The line can be any length; only the song playing and the next two are handed to the
// player, so a song that isn't ready yet is stepped over and comes back later.

class Tunes {
  static AudioPlayer get player => Audio.player;

  /// The song playing or paused, or null when there's none.
  static final now = ValueNotifier<Song?>(null);

  /// Is the player playing music (rather than a book)?
  static final on = ValueNotifier<bool>(false);
  static final line = ValueNotifier<int>(0); // bumped when what's next changes

  static List<Song> _songs = [];
  static List<int> _order = []; // the order they play in
  static int _at = 0; // where we are in that order
  static String from = '', fromId = '';
  static bool shuffle = false;
  static int repeat = 0; // 0 off, 1 the whole line, 2 this song
  static bool stopAfter = false; // sleep timer: at the end of this song

  static ConcatenatingAudioSource? _src;
  static List<int> _loaded = []; // which places in the order the player holds
  static final _skipped = <int>{}; // stepped over because they weren't ready
  static final _late = <String>{}; // songs that weren't ready at their turn: they play once they're in
  static int _run = 0; // goes up with every new line, so late answers for an old one are dropped
  static int _lay = 0; // goes up whenever what comes next changes
  static int _filling = -1; // the one being filled now
  static bool _again = false;
  static Timer? _saver;
  static int _startMs = 0;
  static final starting = ValueNotifier<bool>(false); // looking for the song you tapped
  static final note = ValueNotifier<String?>(null); // why nothing plays

  static void init() {
    Mu.load();
    Mu.queueIds = () => _songs.map((s) => s.id).followedBy(Fresh.ids());
    Finder.restore();
    Keeper.start();
    Keeper.ready.add((s) {
      if (!on.value) return;
      if (s.id == _wish) {
        _wish = null;
        _bring(s);
        return;
      }
      final k = _late.remove(s.id) ? _order.indexWhere((i) => _songs[i].id == s.id) : -1;
      if (k >= 0 && k < _at) {
        _bring(s, tapped: false);
        return;
      }
      // One that was stepped over can come next now.
      for (final i in _skipped.toList()) {
        if (i < _order.length && _songs[_order[i]].id == s.id && i > _at) _skipped.remove(i);
      }
      if (shuffle) _mixIn(s);
      _fill();
    });
    Keeper.playing = (id) => on.value && now.value?.id == id;
    Audio.takeOver = leave;
    Store.beforeBackup = Mu.flush;
    Store.afterRestore = () {
      Mu.load(again: true);
      Fresh.reload();
      Keeper.sync();
    };
    _restore();
    player.currentIndexStream.listen((i) {
      if (!on.value || i == null || i >= _loaded.length) return;
      final at = _loaded[i];
      if (at < 0) return;
      if (at == _at && now.value?.id == _songs[_order[at]].id) return;
      _passed();
      _count();
      if (stopAfter) {
        stopAfter = false;
        player.pause();
      }
      _at = at;
      now.value = _songs[_order[_at]];
      _began = Mu.now;
      if (_wish == null) note.value = null;
      line.value++;
      _save();
      _fill();
    });
    player.playerStateStream.listen((s) {
      if (!on.value) return;
      if (s.playing) {
        _saver ??= Timer.periodic(const Duration(seconds: 5), (_) => _save());
      } else {
        _saver?.cancel();
        _saver = null;
        _save();
      }
      if (s.processingState == ProcessingState.completed && !starting.value) _ended();
    });
    player.durationStream.listen(_measure);
    player.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace st) {
      if (on.value) _failed();
    });
    _watchCar();
    now.addListener(_loud);
    soundChanged();
  }

  // ---- how loud ----

  static double _set = -1;
  static Timer? _fader;

  /// Sets the volume for the song playing: evened out, and faded near its ends when you want that.
  static void _loud() {
    final s = now.value;
    if (!on.value || s == null) return;
    var v = Mu.even ? Loudness.volume(s.id) : 1.0;
    final d = player.duration?.inMilliseconds ?? 0, at = player.position.inMilliseconds;
    if (Mu.fade && d > 20000) v *= math.min((at + 150) / 900, (d - at) / 2500).clamp(0.0, 1.0);
    if ((v - _set).abs() < 0.004) return;
    _set = v;
    player.setVolume(v);
  }

  static void soundChanged() {
    _fader?.cancel();
    _fader = Mu.fade ? Timer.periodic(const Duration(milliseconds: 90), (_) {
      if (player.playing) _loud();
    }) : null;
    _loud();
  }

  /// Looks into a stream to see whether it's the song at all. One that isn't is replaced, also while it plays.
  static Future<void> _lookInto(Song s, Uri u) async {
    final c = Mu.copies[s.id];
    if (c == null || u.isScheme('file') || Finder.settled(c)) return;
    final f = await SongCheck.web(u, c.size);
    if (f == null || Mu.copies[s.id]?.id != c.id) return;
    final v = SongCheck.judge(s, f, c.name);
    if (v == Verdict.wrong) {
      Problems.add('Music', '${s.artist} - ${s.title}: a copy was another song ($f), replacing it');
      Finder.broken(s, wrong: true);
      if (!on.value) return;
      if (now.value?.id == s.id) {
        _run++;
        await _begin(picked: true);
      } else if (_loaded.any((i) => i > _at && i < _order.length && _songs[_order[i]].id == s.id)) {
        await _relay();
      }
      return;
    }
    if (v == Verdict.close) {
      final other = await Finder.better(s, c);
      // For the next time it plays: this time it goes on.
      if (other != null) return;
    }
    Finder.settle(c);
  }

  static void _measureLoud(Song s, Uri u) {
    unawaited(_lookInto(s, u).catchError((_) {}));
    if (!Mu.even || Loudness.knows(s.id)) return;
    Loudness.learn(s.id, u).then((_) {
      if (now.value?.id == s.id) _loud();
    });
  }

  // ---- the line ----

  static List<Song> get next {
    final l = <Song>[];
    for (var i = _at + 1; i < _order.length; i++) {
      l.add(_songs[_order[i]]);
    }
    if (repeat == 1) {
      for (var i = 0; i < _at && i < _order.length; i++) {
        l.add(_songs[_order[i]]);
      }
    }
    return l;
  }

  static int get count => _songs.length;

  // ---- new songs among your own ("Enhance") ----

  static final _new = <String>{}; // songs in this line that aren't from the playlist
  static int _from = 0; // where this line started

  /// Is it one that was picked for the playlist, and not (yet) one of its own?
  static bool isNew(Song s) {
    if (!_new.contains(s.id)) return false;
    final p = Mu.list(fromId);
    return p != null && !Mu.has(p, s);
  }

  /// Puts new songs that are ready between the ones coming up.
  static void _sprinkle() {
    if (!Fresh.on(fromId) || repeat == 2 || Mu.offline) return;
    final p = Mu.list(fromId);
    if (p == null) return;
    final here = {for (final s in _songs) s.id}, keys = {for (final s in _songs) s.key};
    final can = [for (final s in Fresh.ready(fromId)) if (!here.contains(s.id) && !keys.contains(s.key)) s];
    if (can.length < 3) unawaited(Fresh.prepare(p));
    if (can.isEmpty) return;
    final held = _loaded.fold(_at, math.max) + 1;
    var since = 0;
    for (var i = held - 1; i >= _from && i >= 0; i--) {
      if (i >= _order.length || _skipped.contains(i)) continue;
      if (_new.contains(_songs[_order[i]].id)) break;
      since++;
    }
    final next = [
      for (var i = held; i < _order.length; i++) _new.contains(_songs[_order[i]].id) ? 2 : (_playable(_songs[_order[i]]) ? 0 : 1),
    ];
    var moved = 0;
    for (final x in Fresh.spots(next, since, 2, Fresh.everyOf(fromId))) {
      if (can.isEmpty) break;
      final s = Mu.learn(can.removeAt(0)), k = held + x + moved++;
      _songs.add(s);
      _order.insert(k, _songs.length - 1);
      _new.add(s.id);
      final later = [for (final i in _skipped) if (i >= k) i];
      _skipped
        ..removeAll(later)
        ..addAll([for (final i in later) i + 1]);
    }
    if (moved > 0) line.value++;
  }

  /// The switch was turned, or more of them are ready.
  static void freshChanged(String list) {
    if (list != fromId || _songs.isEmpty) return;
    if (Fresh.on(list)) {
      if (on.value) unawaited(_fill());
      return;
    }
    var gone = false;
    for (var i = _order.length - 1; i > _at; i--) {
      if (!isNew(_songs[_order[i]])) continue;
      _order.removeAt(i);
      gone = true;
    }
    if (gone) _relay();
  }

  /// A new song became one of the playlist's own.
  static void kept(Song s) {
    if (_new.remove(s.id)) {
      line.value++;
      _save();
    }
  }

  /// A new song nobody wants: out of what comes up.
  static void away(String list, Song s) {
    if (list != fromId || !_new.contains(s.id)) return;
    final k = _order.lastIndexWhere((i) => _songs[i].id == s.id);
    if (k <= _at) return;
    _order.removeAt(k);
    _relay();
  }

  /// The song of the playlist itself that a new one in the line comes after.
  static String? before(String list, Song s) {
    if (list != fromId || shuffle) return null;
    for (var i = _order.indexWhere((i) => _songs[i].id == s.id) - 1; i >= 0; i--) {
      if (!_new.contains(_songs[_order[i]].id)) return _songs[_order[i]].id;
    }
    return null;
  }

  /// A new song you went past before its half: not that one again.
  static void _passed() {
    final s = now.value;
    if (s == null || !isNew(s) || _began == 0) return;
    if (Mu.now - _began < math.min(s.ms > 0 ? s.ms ~/ 2 : 90000, 120000)) Fresh.no(fromId, s);
  }

  static Future<void> play(List<Song> l, {Song? first, String name = '', String id = '', bool? mix, Set<String> fresh = const {}}) async {
    if (l.isEmpty) return;
    _count();
    _run++;
    if (mix != null) shuffle = mix;
    _songs = [for (final s in l) Mu.learn(s)];
    from = name;
    fromId = id;
    _skipped.clear();
    _late.clear();
    _new
      ..clear()
      ..addAll(fresh);
    final start = first == null ? -1 : _songs.indexWhere((s) => s.id == first.id || s.key == first.key);
    _order = [for (var i = 0; i < _songs.length; i++) i];
    if (shuffle) {
      // What's ready goes first when nothing was picked, so the music starts at once.
      if (start >= 0) {
        _order
          ..remove(start)
          ..insert(0, start);
      }
      _shuffleFrom(start >= 0 ? 1 : 0);
      _at = 0;
    } else {
      _at = math.max(0, start);
      if (start < 0) {
        // Starts at once with the first one that's ready; the ones before it come right after, in their order.
        final i = _songs.indexWhere(_playable);
        if (i > 0) {
          _order
            ..remove(i)
            ..insert(0, i);
        }
      }
    }
    _from = _at;
    Mu.save(['songs']);
    await _begin(picked: first != null);
  }

  /// Shuffled, with what's ready first: the music never waits for a song that still has to come in.
  static void _shuffleFrom(int at) {
    final rest = _order.sublist(at)..shuffle(math.Random());
    _order = [..._order.take(at), ...rest.where((i) => _playable(_songs[i])), ...rest.where((i) => !_playable(_songs[i]))];
  }

  /// A song that came in while shuffling takes a place among the ones that are ready.
  static void _mixIn(Song s) {
    final k = _order.indexWhere((i) => _songs[i].id == s.id);
    final held = _loaded.fold(_at, math.max) + 1;
    if (k <= held) return;
    var end = held;
    while (end < k && _playable(_songs[_order[end]])) {
      end++;
    }
    final x = _order.removeAt(k);
    _order.insert(held + math.Random().nextInt(end - held + 1), x);
    _skipped.removeWhere((i) => i >= held);
  }

  static bool playable(Song s) => _playable(s);
  static bool _playable(Song s) => Mu.path(s) != null || Keeper.aheadFile(s) != null || (!Mu.offline && Mu.step(s).$1 == Stage.ready);

  static int _began = 0;
  static void _count() {
    final s = now.value;
    if (s != null && on.value && _began > 0 && (Mu.now - _began > 30000 || player.position.inSeconds > 30)) Mu.played(s, math.min(Mu.now - _began, s.ms > 0 ? s.ms : 600000));
    _began = 0;
  }

  /// Where a song plays from: the phone when it's there, else TorBox. Null when it isn't ready.
  static Future<AudioSource?> _source(Song s, {bool wait = false, bool tapped = false}) async {
    Uri? uri;
    final f = Mu.path(s);
    if (f != null && File(f).existsSync()) {
      uri = Uri.file(f);
    } else {
      if (f != null) {
        Mu.files.remove(Mu.had(s) ?? s.id);
        Mu.save(['files']);
      }
      final near = Keeper.aheadFile(s);
      if (near != null) uri = Uri.file(near.path);
    }
    if (uri == null) {
      if (Mu.offline) return null;
      final c = Mu.copies[s.id] ?? Mu.copies[Mu.had(s) ?? ''] ?? (wait ? await Finder.get(s, fast: true, tapped: tapped, rank: 1) : null);
      if (c == null) return null;
      uri = Uri.parse(Finder.url(c));
    }
    _measureLoud(s, uri);
    final art = s.art.isEmpty ? null : s.cover(600);
    final here = art == null ? null : CoverFiles.have(art);
    return AudioSource.uri(uri, tag: MediaItem(id: 'song:${s.id}', title: s.title, artist: s.artist, album: s.album, duration: s.ms > 0 ? Duration(milliseconds: s.ms) : null, artUri: here != null ? Uri.file(here.path) : (art == null ? null : Uri.tryParse(art))));
  }

  /// Starts the song at [_at]; when it can't be had, the first one after it that can.
  static Future<void> _begin({bool picked = false, bool go = true, int ms = 0}) async {
    final run = _run;
    _lay++;
    if (Audio.current.value != null) {
      Audio.save();
      Audio.current.value = null;
      Audio.chapters = [];
    }
    if (on.value) await player.pause();
    if (!on.value) {
      on.value = true;
      unawaited(AudioSession.instance.then((s) => s.configure(const AudioSessionConfiguration.music())));
      unawaited(player.setSpeed(1));
    }
    note.value = null;
    _wish = null;
    starting.value = true;
    line.value++;
    try {
      final tapped = _at;
      for (var i = _at; i < _order.length; i++) {
        final s = _songs[_order[i]];
        now.value = s;
        AudioSource? src;
        try {
          src = await _source(s, wait: true, tapped: picked && i == tapped);
        } on NoSignal {
          src = null;
        } catch (e) {
          Problems.add('Music', '${s.artist} - ${s.title}: $e');
        }
        if (run != _run) return;
        if (src == null) {
          _skipped.add(i);
          continue;
        }
        // iPhones only stream MP3 and M4A well: anything else is brought over first.
        final kind = (Mu.copies[s.id]?.name ?? '').split('.').last.toLowerCase();
        if (Platform.isIOS && src is UriAudioSource && src.uri.scheme.startsWith('http') && kind != 'mp3' && kind != 'm4a' && _phoned.add(s.id)) {
          if (await Keeper.fetchNow(s)) src = await _source(s) ?? src;
          if (run != _run) return;
        }
        _at = i;
        _loaded = [i];
        _src = ConcatenatingAudioSource(children: [src]);
        _startMs = ms;
        try {
          await player.setLoopMode(repeat == 2 ? LoopMode.one : LoopMode.off);
          await player.setAudioSource(_src!, initialIndex: 0, initialPosition: Duration(milliseconds: ms));
        } catch (e) {
          if (run != _run) return;
          final c = Mu.copies[s.id];
          Problems.add('Music', '${s.artist} - ${s.title}: this ${(c?.name ?? '').split('.').last.toUpperCase()}${c != null && c.size > 0 ? ' of ${(c.size / 1e6).round()} MB' : ''} from ${c?.kind ?? 'the phone'} wouldn\u2019t open, trying another way ($e)');
          // It may only be the stream the phone can't open: get the file here and try that first.
          if (src is UriAudioSource && src.uri.scheme.startsWith('http') && _phoned.add(s.id)) {
            final got = await Keeper.fetchNow(s);
            if (run != _run) return;
            if (got) {
              i--;
              continue;
            }
          }
          Mu.files.containsKey(s.id) ? _dropFile(s) : Finder.broken(s);
          if (!_retried.add(s.id)) {
            _skipped.add(i);
          } else {
            i--; // once more, with another copy
          }
          continue;
        }
        if (run != _run) return;
        now.value = s;
        _loud();
        _began = Mu.now;
        if (picked && i != tapped) {
          final t = _songs[_order[tapped]];
          final gone = Mu.step(t).$1 == Stage.missing;
          note.value = gone ? 'No copy of "${t.title}" was found' : 'Fetching "${t.title}", it plays next';
          if (!gone) _wish = t.id;
        }
        starting.value = false;
        if (go) unawaited(player.play());
        _save();
        _fill();
        return;
      }
      // Nothing could be played.
      final t = _songs[_order[tapped]];
      now.value = t;
      final st = Mu.step(t).$1;
      note.value = Mu.offline
          ? 'Offline mode is on, and this isn\u2019t saved on your phone.'
          : st == Stage.missing
              ? 'No copy of "${t.title}" was found.'
              : st == Stage.getting || st == Stage.queued
                  ? '"${t.title}" is being fetched. It plays as soon as it\u2019s ready.'
                  : Finder.trouble.isNotEmpty
                      ? Finder.trouble
                      : 'This couldn\u2019t be played right now.';
      _waiting = go && (st == Stage.getting || st == Stage.queued) ? t.id : null;
    } finally {
      if (run == _run) starting.value = false;
    }
  }

  static String? _waiting; // starts by itself once it's ready
  static String? _wish; // the song you tapped, while another plays because it wasn't ready

  /// The song you tapped has come in: it plays next.
  static void _bring(Song s, {bool tapped = true}) {
    final k = _order.indexWhere((i) => _songs[i].id == s.id);
    if (k < 0 || k == _at) return;
    final x = _order.removeAt(k);
    if (k < _at) {
      _order.insert(_at, x);
      _rebase(_at - 1);
    } else {
      _order.insert(_at + 1, x);
    }
    if (tapped) note.value = '"${s.title}" is ready and plays next';
    _relay();
  }
  static final _retried = <String>{};
  static final _phoned = <String>{}; // tried from the phone after the stream wouldn't open

  static void _dropFile(Song s) {
    Mu.own.remove(s.id);
    Mu.setApart(s.id);
    final f = Mu.files.remove(s.id);
    if (f != null) {
      try {
        File(Store.path(f)).deleteSync();
      } catch (_) {}
    }
    Mu.save(['files']);
    Keeper.sync();
  }

  /// Hands the player the next songs that are ready, two ahead, and gets the ones after them going.
  static Future<void> _fill() async {
    if (_filling == _lay) {
      _again = true;
      return;
    }
    if (!on.value) return;
    if (_waiting != null && Mu.copies.containsKey(_waiting)) {
      _waiting = null;
      unawaited(_begin());
      return;
    }
    if (_src == null || _loaded.isEmpty) return;
    final lay = _lay;
    _filling = lay;
    try {
      _sprinkle();
      for (var tries = _order.length + 4; tries > 0 && repeat != 2 && _loaded.length - 1 - (player.currentIndex ?? 0) < 2; tries--) {
        final i = _after(_loaded.last);
        if (i == null) break;
        final s = _songs[_order[i]];
        // One song at a time, in order: asking for a whole playlist at once only makes every answer late.
        AudioSource? src;
        final st = Mu.step(s).$1;
        if (st != Stage.missing && !Finder.waits.containsKey(s.id)) {
          try {
            src = await _source(s, wait: true).timeout(const Duration(seconds: 30));
          } catch (_) {}
        }
        if (lay != _lay) return;
        if (src == null) {
          _skipped.add(i);
          _late.add(s.id);
          continue;
        }
        final wasDone = player.processingState == ProcessingState.completed;
        _loaded.add(i);
        await _src!.add(src);
        if (wasDone && on.value) {
          await player.seek(Duration.zero, index: _loaded.length - 1);
          unawaited(player.play());
        }
      }
      Keeper.ahead(next);
    } catch (e) {
      Problems.add('Music', 'Up next: $e');
    } finally {
      if (_filling == lay) _filling = -1;
      if (lay == _lay && _again) {
        _again = false;
        unawaited(_fill());
      }
    }
  }

  /// The place that plays after place [i], stepping over songs that aren't ready.
  static int? _after(int i) {
    for (var k = i + 1; k < _order.length; k++) {
      if (!_skipped.contains(k) && !_loaded.contains(k)) return k;
    }
    if (repeat == 1 && _order.isNotEmpty) {
      _skipped.clear();
      for (var k = 0; k < _order.length; k++) {
        if (!_loaded.skip(math.max(0, _loaded.length - 3)).contains(k)) return k;
      }
    }
    return null;
  }

  static void _ended() {
    _count();
    if (stopAfter) {
      stopAfter = false;
      return;
    }
    final had = _loaded.length;
    _fill().then((_) {
      // The end of the line: stay on the last song, ready to start over.
      if (_loaded.length == had && on.value) {
        player.pause();
        final waits = [for (final i in _skipped) if (i > _at && i < _order.length) _songs[_order[i]]].where((s) => Mu.step(s).$1 == Stage.getting).length;
        if (waits > 0) note.value = waits == 1 ? 'The next song is still being fetched. It plays as soon as it\u2019s ready.' : 'The next $waits songs are still being fetched. They play as soon as they\u2019re ready.';
      }
    });
  }

  /// Forgets what comes after the song playing, when the line has changed.
  static Future<void> _relay() async {
    line.value++;
    _save();
    final cur = player.currentIndex ?? 0;
    _lay++;
    if (_src == null || !on.value) return;
    if (_loaded.length > cur + 1) {
      try {
        await _src!.removeRange(cur + 1, _loaded.length);
      } catch (_) {}
      _loaded = _loaded.take(cur + 1).toList();
    }
    _skipped.removeWhere((i) => i > _at);
    await _fill();
  }

  // After the line is reordered the places before the current song may have moved: the player only holds this one then.
  static void _rebase(int at) {
    _at = at;
    final cur = player.currentIndex ?? 0;
    _loaded = [for (var i = 0; i < _loaded.length; i++) i == cur ? at : -1 - i];
    _skipped.clear();
  }

  static void setShuffle(bool v) {
    shuffle = v;
    if (_songs.isEmpty) return;
    final cur = _order[_at];
    // Unshuffled, a new song that's playing stays behind the one of yours it came after.
    final mine = _order.take(_at).where((i) => !_new.contains(_songs[i].id)).lastOrNull;
    _order = [for (var i = 0; i < _songs.length; i++) if (i == cur || !_new.contains(_songs[i].id)) i];
    if (_new.contains(_songs[cur].id)) {
      _order.remove(cur);
      _order.insert(mine == null ? 0 : _order.indexOf(mine) + 1, cur);
    }
    _from = 0;
    if (v) {
      _order
        ..remove(cur)
        ..insert(0, cur);
      _shuffleFrom(1);
      _rebase(0);
    } else {
      _rebase(_order.indexOf(cur));
      _from = _at;
    }
    _relay();
  }

  static void setRepeat(int v) {
    repeat = v;
    player.setLoopMode(v == 2 ? LoopMode.one : LoopMode.off);
    _relay();
  }

  static void playNext(List<Song> l) {
    if (_songs.isEmpty || now.value == null) {
      play(l, name: 'Up next');
      return;
    }
    final base = _songs.length;
    _songs.addAll(l.map(Mu.learn));
    _order.insertAll(_at + 1, [for (var i = 0; i < l.length; i++) base + i]);
    _relay();
  }

  static void playLast(List<Song> l) {
    if (_songs.isEmpty || now.value == null) {
      play(l, name: 'Up next');
      return;
    }
    final base = _songs.length;
    _songs.addAll(l.map(Mu.learn));
    _order.addAll([for (var i = 0; i < l.length; i++) base + i]);
    _relay();
  }

  /// Moves or removes songs in "Up next" (places count from the song after this one).
  static void moveNext(int a, int b) {
    if (_at + 1 + a >= _order.length) return;
    final x = _order.removeAt(_at + 1 + a);
    _order.insert(math.min(_at + 1 + b, _order.length), x);
    _relay();
  }

  static void dropNext(int i) {
    if (_at + 1 + i < _order.length) {
      final s = _songs[_order.removeAt(_at + 1 + i)];
      if (isNew(s)) Fresh.no(fromId, s);
    }
    _relay();
  }

  static Future<void> jump(int i) async {
    final k = (_at + 1 + i) % _order.length;
    _count();
    _run++;
    _at = k;
    _skipped.clear();
    await _begin(picked: true);
  }

  static Future<void> skip() async {
    final cur = player.currentIndex ?? 0;
    if (_loaded.length > cur + 1) {
      await player.seekToNext();
      if (!player.playing) unawaited(player.play());
      return;
    }
    final n = _after(_at);
    if (n == null && _at + 1 >= _order.length) return;
    _passed();
    _count();
    _run++;
    _at = n ?? _at + 1;
    await _begin();
  }

  static Future<void> back() async {
    if (player.position.inSeconds > 3 || _at == 0) {
      await player.seek(Duration.zero);
      return;
    }
    _count();
    _run++;
    var k = _at - 1;
    while (k > 0 && !_playable(_songs[_order[k]])) {
      k--;
    }
    _at = k;
    _skipped.clear();
    await _begin();
  }

  static Future<void> toggle() async {
    if (now.value == null) return;
    if (!on.value || _src == null || player.audioSource != _src) {
      _run++;
      await _begin(ms: _startMs);
      return;
    }
    if (player.playing) {
      await player.pause();
    } else {
      if (player.processingState == ProcessingState.completed) await player.seek(Duration.zero);
      unawaited(player.play());
    }
  }

  static Future<void> resume() async {
    if (!player.playing || !on.value) await toggle();
  }

  /// A book is about to play: music keeps its place.
  static void leave() {
    if (!on.value) return;
    _count();
    _save();
    _startMs = player.position.inMilliseconds;
    on.value = false;
    _set = 1;
    player.setVolume(1);
    _src = null;
    _loaded = [];
    _run++;
    _lay++;
    player.setLoopMode(LoopMode.off);
    AudioSession.instance.then((s) => s.configure(const AudioSessionConfiguration.speech()));
  }

  static void close() {
    player.pause();
    leave();
    now.value = null;
    _songs = [];
    _order = [];
    _save();
    line.value++;
  }

  // A stream broke off: another copy, once, then the next song.
  static int _lastFail = 0;
  static void _failed() {
    if (starting.value || Mu.now - _lastFail < 1500) return;
    _lastFail = Mu.now;
    final s = now.value;
    if (s == null) return;
    final at = player.position.inMilliseconds;
    if (!Mu.files.containsKey(s.id) && Keeper.aheadFile(s) == null && _phoned.add(s.id)) {
      final run = ++_run;
      starting.value = true;
      Keeper.fetchNow(s).then((_) {
        if (run == _run) _begin(ms: at);
      });
      return;
    }
    if (Mu.files.containsKey(s.id)) {
      _dropFile(s);
    } else if (_retried.contains(s.id)) {
      Finder.broken(s);
    }
    _run++;
    if (_retried.add(s.id)) {
      _begin(ms: at);
    } else {
      _skipped.add(_at);
      if (_at + 1 < _order.length) {
        _at++;
        _begin();
      }
    }
  }

  // The file turns out to be another recording (a live version, or a whole album in one file): find a better one, once.
  static final _measured = <String>{};
  static void _measure(Duration? d) {
    final s = now.value;
    if (!on.value || d == null || s == null || starting.value) return;
    // Some files don't say how long they are, and play fine all the same.
    if (d.inMilliseconds < 1000) {
      _unsaid(s);
      return;
    }
    if (s.ms == 0) return;
    if (_loaded.isEmpty || (player.currentIndex ?? 0) >= _loaded.length || _loaded[player.currentIndex ?? 0] != _at) return;
    final off = (d.inMilliseconds - s.ms).abs();
    if (off < 45000 || off < s.ms * 0.22 || Mu.files.containsKey(s.id) || !_measured.add(s.id)) return;
    Problems.add('Music', '${s.artist} - ${s.title}: a copy of ${fmtMs(d.inMilliseconds)} instead of ${fmtMs(s.ms)}, looking for another');
    Finder.broken(s, wrong: true);
    _run++;
    _begin();
  }

  static final _odd = <String>{};

  /// A copy that says it's 0:00 long: it stays, unless no sound comes out of it.
  static void _unsaid(Song s) {
    if (!_odd.add(s.id)) return;
    Timer(const Duration(seconds: 12), () {
      _odd.remove(s.id);
      if (!on.value || now.value?.id != s.id || starting.value || (player.duration?.inMilliseconds ?? 0) >= 1000) return;
      final kind = (Mu.path(s) ?? Mu.copies[Mu.had(s) ?? s.id]?.name ?? '').split('.').last.toUpperCase();
      final stands = player.playing && player.processingState == ProcessingState.ready && player.position.inMilliseconds < 500;
      Problems.add('Music', '${s.artist} - ${s.title}: this $kind doesn\u2019t say how long it is, ${stands ? 'and doesn\u2019t play' : 'but it plays'}');
      if (stands) _failed();
    });
  }

  /// Finds another copy of the song because this one is wrong.
  static Future<void> wrongCopy(Song s) async {
    if (Mu.files.containsKey(s.id)) _dropFile(s);
    Finder.broken(s, wrong: true);
    if (now.value?.id == s.id && on.value) {
      _run++;
      await _begin();
    } else {
      await Finder.get(s);
    }
  }

  // ---- where you left off ----

  static void _save() {
    if (_songs.isEmpty) {
      Store.p.remove('mu_queue');
      return;
    }
    final ms = on.value && _src != null ? player.position.inMilliseconds : _startMs;
    Store.p.setString('mu_queue', jsonEncode({'s': [for (final s in _songs.take(1500)) s.toJson()], 'o': _order, 'at': _at, 'ms': ms, 'f': from, 'fi': fromId, 'sh': shuffle, 'r': repeat, 'n': _new.toList()}));
    if (on.value) Store.p.setString('mu_last_kind', 'music');
  }

  static void _restore() {
    try {
      final j = jsonDecode(Store.p.getString('mu_queue') ?? '') as Map;
      _songs = [for (final x in j['s'] as List) Mu.learn(Song.fromJson(x as Map))];
      _order = [for (final x in j['o'] as List) (x as num).toInt()].where((i) => i < _songs.length).toList();
      _at = (j['at'] as num).toInt().clamp(0, math.max(0, _order.length - 1)).toInt();
      _startMs = (j['ms'] as num).toInt();
      from = '${j['f']}';
      fromId = '${j['fi']}';
      _new
        ..clear()
        ..addAll([for (final x in (j['n'] ?? const []) as List) '$x']);
      _from = _at;
      shuffle = j['sh'] == true;
      repeat = (j['r'] as num?)?.toInt() ?? 0;
      if (_order.isNotEmpty) now.value = _songs[_order[_at]];
    } catch (_) {
      _songs = [];
      _order = [];
    }
  }

  /// How far in, before anything is loaded.
  static int get startMs => _startMs;

  // ---- in the car ----

  /// Picks up the last thing that played: a song or the audiobook, as chosen in the music settings.
  static Future<bool> pickUp() async {
    if (player.playing) return true;
    final book = Store.library().where((b) => Store.lastPlayed(b.id) > 0).toList()..sort((a, b) => Store.lastPlayed(b.id).compareTo(Store.lastPlayed(a.id)));
    final music = now.value != null && (Mu.carWhat == 1 || (Mu.carWhat == 0 && (Store.p.getString('mu_last_kind') ?? 'music') == 'music') || book.isEmpty);
    if (music) {
      await resume();
      return true;
    }
    return book.isNotEmpty && await playBook(book.first);
  }

  static Future<bool> playBook(Book b) async {
    if (Audio.current.value?.id == b.id) {
      unawaited(player.play());
      return true;
    }
    try {
      final chs = await Sync.chaptersOf(b);
      final p = Store.audioProgress(b.id);
      await Audio.play(b, chs, p?.chapter ?? 0, p?.positionMs ?? 0);
      return true;
    } catch (e) {
      Problems.add('Playback', '${b.title}: $e');
      return false;
    }
  }

  static Book? lastBook() {
    final l = Store.library().where((b) => Store.lastPlayed(b.id) > 0).toList()..sort((a, b) => Store.lastPlayed(b.id).compareTo(Store.lastPlayed(a.id)));
    return l.firstOrNull;
  }

  static int _askedAt = 0;
  static void _watchCar() {
    // The "Resume" action in Shortcuts leaves a note here; the app picks it up as soon as it runs.
    Timer.periodic(const Duration(seconds: 2), (_) {
      try {
        final f = File(Store.path('resume.flag'));
        if (!f.existsSync()) return;
        f.deleteSync();
        pickUp();
      } catch (_) {}
    });
    AudioSession.instance.then((s) {
      s.devicesChangedEventStream.listen((e) {
        if (!Mu.autoCar || player.playing) return;
        final car = e.devicesAdded.any((d) => d.isOutput && (d.type == AudioDeviceType.bluetoothA2dp || d.type == AudioDeviceType.carAudio));
        if (!car || Mu.now - _askedAt < 20000) return;
        _askedAt = Mu.now;
        Timer(const Duration(milliseconds: 1200), pickUp);
      });
    }).catchError((_) {});
  }
}
