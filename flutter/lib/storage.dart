import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'catalog.dart';
import 'covers.dart';
import 'data.dart';
import 'library.dart';
import 'music.dart';
import 'music_find.dart';
import 'player.dart';
import 'screens.dart';
import 'stats.dart';
import 'ui.dart';

// ---------- the phone's own free space ----------

class PhoneSpace {
  final int free, total;
  const PhoneSpace(this.free, this.total);

  /// Asked of the system directly (statvfs), so it needs no plugin. Null when it can't be told.
  static PhoneSpace? read() {
    if (ffi.sizeOf<ffi.IntPtr>() != 8) return null; // laid out differently on old 32-bit phones
    final apple = Platform.isIOS || Platform.isMacOS;
    if (!apple && !Platform.isAndroid && !Platform.isLinux) return null;
    ffi.Pointer<Utf8>? path;
    ffi.Pointer<ffi.Uint8>? buf;
    try {
      final lib = Platform.isAndroid ? ffi.DynamicLibrary.open('libc.so') : ffi.DynamicLibrary.process();
      final f = lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>), int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint8>)>('statvfs');
      path = Store.docs.toNativeUtf8();
      buf = calloc<ffi.Uint8>(512);
      if (f(path, buf) != 0) return null;
      final unit = (buf + 8).cast<ffi.Uint64>().value;
      // Block counts are 32 bits wide on Apple's systems, 64 on Android.
      final total = apple ? (buf + 16).cast<ffi.Uint32>().value : (buf + 16).cast<ffi.Uint64>().value;
      final free = apple ? (buf + 24).cast<ffi.Uint32>().value : (buf + 32).cast<ffi.Uint64>().value;
      final all = unit * total, left = unit * free;
      if (all < 1000000000 || left < 0 || left > all) return null;
      return PhoneSpace(left, all);
    } catch (_) {
      return null;
    } finally {
      if (path != null) calloc.free(path);
      if (buf != null) calloc.free(buf);
    }
  }

  static const _spare = 300000000; // what a phone needs to keep working

  /// Why something of this size shouldn't be fetched, or null when it fits.
  static String? tooBig(int bytes, {PhoneSpace? now}) {
    if (bytes <= 0) return null;
    final s = now ?? read();
    if (s == null || bytes + _spare <= s.free) return null;
    return 'Not enough room on your phone: this needs ${sizeLabel(bytes)} and ${sizeLabel(s.free)} is free. You can clear some under Library & storage in the menu.';
  }
}

// ---------- what takes up room ----------

enum Kind { audio, music, comics, ebooks, cache, left }

const kindNames = {Kind.audio: 'Audiobooks', Kind.music: 'Music', Kind.comics: 'Comics and PDFs', Kind.ebooks: 'Ebooks', Kind.cache: 'Cache', Kind.left: 'Leftovers'};
const kindColors = {Kind.audio: C.purple, Kind.music: C.pink, Kind.comics: C.amber, Kind.ebooks: C.accent, Kind.cache: C.blue, Kind.left: C.red};

class Stored {
  final String id, title, sub, what, cover, series;
  final Kind kind;
  final int bytes, last;
  final bool finished;
  final String twin; // the same for two copies of one book
  final Future<void> Function() delete;
  const Stored(this.id, this.title, this.kind, this.bytes, this.delete, {this.sub = '', this.what = '', this.cover = '', this.series = '', this.last = 0, this.finished = false, this.twin = ''});
}

class StorageScan {
  static Future<int> _size(FileSystemEntity x) async {
    var n = 0;
    try {
      if (x is File) return await x.length();
      if (x is Directory && await x.exists()) {
        await for (final f in x.list(recursive: true, followLinks: false)) {
          if (f is File) {
            try {
              n += await f.length();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return n;
  }

  static Future<void> _drop(FileSystemEntity x) async {
    try {
      if (await x.exists()) await x.delete(recursive: true);
    } catch (_) {}
  }

  static String _ago(int ms) {
    if (ms == 0) return 'never opened';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms)).inDays;
    return d < 1 ? 'opened today' : (d == 1 ? 'opened yesterday' : (d < 60 ? 'opened $d days ago' : 'opened ${d ~/ 30} months ago'));
  }

  static final _folder = RegExp(r'imports/book\d+');

  static Future<List<Stored>> run() async {
    final out = <Stored>[];
    // Ebooks, each with its folder. Books split from one file share a folder: they're counted together.
    final byFolder = <String, List<Ebook>>{};
    for (final e in Store.ebooks()) {
      final f = _folder.firstMatch(e.url)?.group(0);
      if (e.isLocal && f != null) (byFolder[f] ??= []).add(e);
    }
    for (final x in byFolder.entries) {
      final e = x.value.first, n = await _size(Directory(Store.path(x.key)));
      if (n == 0) continue;
      final many = x.value.length > 1, last = x.value.fold<int>(0, (m, b) => math.max(m, Store.lastRead(b.id)));
      final done = x.value.every((b) => Stats.isFinished('e${b.id}') || Store.progress(b.id) >= 0.99);
      final pct = (Store.progress(e.id) * 100).round();
      final type = e.url.startsWith('pdf:') ? 'PDF' : (e.url.startsWith('cbz:') ? 'Comic' : 'Ebook');
      out.add(Stored(x.key, many ? '${e.title} and ${x.value.length - 1} more' : e.title, type == 'Ebook' ? Kind.ebooks : Kind.comics, n, () async {
        for (final b in x.value) {
          Store.removeEbook(b);
        }
      },
          sub: '$type  \u00b7  ${done ? 'finished' : (pct > 0 && !many ? '$pct% read' : _ago(last))}',
          what: '${many ? 'These ${x.value.length} books came in one file and go together. They leave' : 'The book leaves'} your Library and this phone. ${done ? 'It stays on your Books read shelf, with its stats.' : 'Your place in it goes too.'}',
          cover: e.cover, series: Store.ownSeries(e.id)?.$1 ?? Store.seriesOf(e.title, e.author) ?? '', last: last, finished: done, //
          twin: many ? '' : '${type == 'Ebook' ? 'e' : 'p'}|${titleKey(e.title)}|${e.author.toLowerCase()}|${Store.ownNumber(e.id) ?? ''}'));
    }
    // Saved audio.
    final lib = {for (final b in Store.library()) b.id: b};
    final audioDirs = <String>{};
    for (final k in Store.p.getKeys().where((k) => k.startsWith('off_')).toList()) {
      final id = k.substring(4), b = lib[id];
      var n = 0;
      for (final f in Offline.files(id).where((f) => f.isNotEmpty).toSet()) {
        audioDirs.add(f.split('/').take(2).join('/'));
        n += await _size(File(Store.path(f)));
      }
      if (n == 0) continue;
      if (b == null) {
        out.add(Stored(k, 'Audio of a removed book', Kind.left, n, () => Offline.remove(id), sub: 'Not in your Library any more', what: 'Nothing in the app plays this audio any more.'));
        continue;
      }
      final last = Store.lastPlayed(id), done = Stats.isFinished('a$id');
      out.add(Stored(k, b.title, Kind.audio, n, () => Offline.remove(id),
          sub: 'Audiobook  \u00b7  ${done ? 'finished' : _ago(last)}', what: 'Only the saved audio goes. The book, your place and your stats stay, and it streams again as long as it\u2019s in your TorBox.', //
          cover: b.cover, series: Store.audioSeries(b) ?? '', last: last, finished: done));
    }
    // Songs kept on the phone, and the ones saved a little ahead.
    Mu.load();
    var songs = 0;
    for (final f in Mu.files.values) {
      songs += await _size(File(Store.path(f)));
    }
    if (songs > 0) {
      out.add(Stored('music', 'Saved music', Kind.music, songs, () async {
        for (final p in Mu.lists) {
          p.keep = false;
        }
        Mu.singles.clear();
        Mu.save(['lists', 'keep']);
        Mu.onKeep();
      }, sub: '${Mu.files.length} ${Mu.files.length == 1 ? 'song' : 'songs'}', what: 'The songs leave this phone and stream instead. Your playlists stay. To remove just one playlist, open Music and tap its green check.'));
    }
    final near = Directory('${Store.cache}/music'), nearSize = await _size(near);
    if (nearSize > 0) out.add(Stored('music_ahead', 'Songs saved ahead', Kind.cache, nearSize, Keeper.clearAhead, sub: 'The next ones in line', what: 'They\u2019re fetched again while you listen.'));
    // Folders nothing points at any more. A folder someone just made may be a book on its way in, so new ones are left alone.
    final used = <String>{...byFolder.keys};
    for (final k in Store.p.getKeys()) {
      final v = Store.p.get(k);
      if (v is String && v.contains('imports/book')) used.addAll(_folder.allMatches(v).map((m) => m.group(0)!));
    }
    Future<void> strays(String dir, bool Function(String rel) known, String title) async {
      final d = Directory(Store.path(dir));
      final l = <Directory>[];
      try {
        if (!await d.exists()) return;
        await for (final x in d.list(followLinks: false)) {
          if (x is Directory && !known('$dir/${x.path.split('/').last}') && DateTime.now().difference((await x.stat()).modified).inHours >= 2) l.add(x);
        }
      } catch (_) {
        return;
      }
      var n = 0;
      for (final x in l) {
        n += await _size(x);
      }
      if (n == 0) return;
      out.add(Stored('stray_$dir', title, Kind.left, n, () async {
        for (final x in l) {
          await _drop(x);
        }
      }, sub: '${l.length} ${l.length == 1 ? 'folder' : 'folders'}', what: 'Nothing in your Library uses these files.'));
    }

    await strays('imports', used.contains, 'Files of deleted books');
    await strays('audio', (r) => audioDirs.contains(r) || Offline.progress.value.isNotEmpty, 'Unfinished audio downloads');
    // Copies of backups you shared.
    final backups = <File>[];
    try {
      await for (final x in Directory(Store.docs).list(followLinks: false)) {
        if (x is File && RegExp(r'^BadWolf-backup-.*\.json$').hasMatch(x.path.split('/').last)) backups.add(x);
      }
    } catch (_) {}
    var bn = 0;
    for (final f in backups) {
      bn += await _size(f);
    }
    if (bn > 0) {
      out.add(Stored('backups', 'Old backup copies', Kind.left, bn, () async {
        for (final f in backups) {
          await _drop(f);
        }
      }, sub: '${backups.length} ${backups.length == 1 ? 'file' : 'files'}', what: 'Made when you shared a backup. The ones you saved somewhere else aren\u2019t touched.'));
    }
    // The cache.
    Future<void> cache(String id, String title, Directory d, String sub, String what, Future<void> Function() clear) async {
      final n = await _size(d);
      if (n > 0) out.add(Stored(id, title, Kind.cache, n, clear, sub: sub, what: what));
    }

    final covers = Directory('${Store.cache}/covers'), kept = Directory('${Store.cache}/kept'), past = Directory(Store.path('past'));
    await cache('covers', 'Book covers', covers, 'From the book sites', 'They load again when you see them, so you need to be online for that.', CoverFiles.clear);
    await cache('past', 'Past searches', past, 'Copies found earlier', 'Searching for the same book starts fresh the next time.', () => _drop(past));
    await cache('kept', 'Series and book details', kept, 'Answers from the book sites', 'Looked up again when they\u2019re needed.', () => _drop(kept));
    // Everything else the phone lets the app throw away, except what the system or the web view keeps there itself.
    if (Store.cache != Store.docs) {
      final l = <FileSystemEntity>[];
      var n = 0;
      try {
        await for (final x in Directory(Store.cache).list(followLinks: false)) {
          final name = x.path.split('/').last;
          if (name == 'covers' || name == 'kept' || name == 'music' || RegExp(r'webview|webkit|chromium|^com\.apple|^Cache\.db|flutter_engine|oat_primary|code_cache|^\.', caseSensitive: false).hasMatch(name)) continue;
          if (DateTime.now().difference((await x.stat()).modified).inHours < 2) continue; // maybe in use
          l.add(x);
          n += await _size(x);
        }
      } catch (_) {}
      if (n > 0) {
        out.add(Stored('temp', 'Temporary files', Kind.cache, n, () async {
          for (final x in l) {
            await _drop(x);
          }
        }, sub: 'From opening and sharing files', what: 'Not needed any more.'));
      }
    }
    out.sort((a, b) => b.bytes.compareTo(a.bytes));
    return out;
  }

  /// The spare copies of books saved twice: all but the one you're furthest in or opened last.
  static List<Stored> twins(List<Stored> l) {
    final m = <String, List<Stored>>{};
    for (final x in l) {
      if (x.twin.isNotEmpty) (m[x.twin] ??= []).add(x);
    }
    return [
      for (final g in m.values)
        if (g.length > 1) ...(g..sort((a, b) => a.last != b.last ? b.last.compareTo(a.last) : b.bytes.compareTo(a.bytes))).skip(1),
    ];
  }

  static bool stale(Stored x) => x.last > 0 && !x.finished && DateTime.now().millisecondsSinceEpoch - x.last > const Duration(days: 90).inMilliseconds;
}

/// 7.4 -> "7%", 0.3 -> "<1%".
String share(int part, int all) {
  if (all <= 0 || part <= 0) return '0%';
  final p = part * 100 / all;
  return p < 1 ? '<1%' : '${p.round()}%';
}

/// Small things in KB, so they don't read "0 MB".
String roomLabel(int b) => b < 1000000 ? '${math.max(1, (b / 1000).round())} KB' : sizeLabel(b);

// ---------- the page ----------

class StorageSettings extends StatefulWidget {
  const StorageSettings({super.key});
  @override
  State<StorageSettings> createState() => _StorageSettingsState();
}

class _StorageSettingsState extends State<StorageSettings> {
  List<Stored>? _all;
  PhoneSpace? _phone;
  final _on = <String>{};
  Kind? _kind;
  String? _shown;
  int _sort = 0; // 0 biggest, 1 series, 2 opened longest ago
  bool _busy = false, _more = false;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    final l = await StorageScan.run();
    if (!mounted) return;
    setState(() {
      _all = l;
      _phone = PhoneSpace.read();
      final ids = {for (final x in l) x.id};
      _on.removeWhere((k) => !ids.contains(k));
      if (_kind != null && !l.any((x) => x.kind == _kind)) _kind = null;
    });
  }

  static int _sum(Iterable<Stored> l) => l.fold(0, (n, x) => n + x.bytes);

  Future<void> _delete(List<Stored> l) async {
    if (l.isEmpty || _busy) return;
    final books = l.where((x) => x.kind == Kind.ebooks || x.kind == Kind.comics).length, audio = l.where((x) => x.kind == Kind.audio).length;
    final msg = l.length == 1
        ? '${l.first.title}\n\n${l.first.what}'
        : [
            if (books > 0) '$books ${books == 1 ? 'book leaves' : 'books leave'} your Library and this phone.',
            if (audio > 0) 'The saved audio of $audio ${audio == 1 ? 'audiobook' : 'audiobooks'} goes; the books stay and stream from TorBox.',
            if (l.any((x) => x.kind == Kind.cache)) 'The cache fills up again as you use the app.',
            if (l.any((x) => x.kind == Kind.left)) 'Nothing uses the leftovers any more.',
          ].join('\n\n');
    if (!await confirm(context, 'Free ${roomLabel(_sum(l))}?', msg)) return;
    setState(() => _busy = true);
    for (final x in l) {
      try {
        await x.delete();
      } catch (e) {
        Problems.add('Storage', '${x.title}: $e');
      }
    }
    final had = _sum(l);
    _on.clear();
    _shown = null;
    refreshApp();
    await _scan();
    if (!mounted) return;
    setState(() => _busy = false);
    final left = _sum((_all ?? const []).where((x) => l.any((y) => y.id == x.id)));
    toast(context, 'Freed ${roomLabel(math.max(0, had - left))}');
  }

  void _pick(Kind k) {
    HapticFeedback.selectionClick();
    setState(() {
      _kind = _kind == k ? null : k;
      _shown = null;
      _more = false;
    });
  }

  Widget _ring(List<Stored> all, int total) {
    final on = all.where((x) => _on.contains(x.id));
    final parts = [for (final k in Kind.values) (k, _sum(all.where((x) => x.kind == k)))];
    final big = _on.isNotEmpty ? total - _sum(on) : (_kind == null ? total : _sum(all.where((x) => x.kind == _kind)));
    return Center(
      child: SizedBox(
        width: 212,
        height: 212,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            final v = d.localPosition - const Offset(106, 106);
            if (v.distance < 62) return setState(() => _kind = null);
            final k = _RingPaint.at(parts, total, v.direction);
            if (k != null) _pick(k);
          },
          child: Stack(alignment: Alignment.center, children: [
            CustomPaint(size: const Size(212, 212), painter: _RingPaint(parts, total, _kind)),
            Column(mainAxisSize: MainAxisSize.min, children: [
              Text(roomLabel(big), style: const TextStyle(color: C.text, fontSize: 29, fontWeight: FontWeight.w800, letterSpacing: -0.9)),
              SizedBox(width: 118, child: Text(_on.isNotEmpty ? 'left after deleting' : (_kind == null ? 'used by Bad Wolf' : kindNames[_kind]!), textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 12.5))),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _kindRow(Kind k, int n, int total) {
    final on = _kind == k;
    return Semantics(
      button: true,
      selected: on,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _pick(k),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(color: on ? kindColors[k]!.withValues(alpha: 0.14) : Colors.transparent, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Container(width: 11, height: 11, decoration: BoxDecoration(color: kindColors[k], shape: BoxShape.circle)),
            const SizedBox(width: 11),
            Expanded(child: Text(kindNames[k]!, style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w600))),
            Text(roomLabel(n), style: const TextStyle(color: C.muted, fontSize: 14)),
            SizedBox(width: 50, child: Text(share(n, total), textAlign: TextAlign.right, style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w700))),
          ]),
        ),
      ),
    );
  }

  Widget _phoneBar(int mine, PhoneSpace p) {
    final other = math.max(0, p.total - p.free - mine);
    Widget part(int n, Color c) => Expanded(flex: math.max(1, n * 1000 ~/ p.total), child: ColoredBox(color: c));
    return Panel(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: Text('Your phone', style: TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700))),
          Text('${sizeLabel(p.free)} free of ${sizeLabel(p.total)}', style: const TextStyle(color: C.muted, fontSize: 13)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(height: 11, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [part(mine, C.accent), const SizedBox(width: 2), part(other, const Color(0xFF4A5567)), const SizedBox(width: 2), part(p.free, const Color(0xFF1F2733))])),
        ),
        const SizedBox(height: 8),
        Text('Bad Wolf ${share(mine, p.total)}, everything else ${share(other, p.total)}, free ${share(p.free, p.total)}', style: const TextStyle(color: C.muted, fontSize: 13)),
      ]),
    );
  }

  Widget _tips(List<Stored> all) {
    final tips = [
      (Icons.check_circle_outline, 'Finished audiobooks', all.where((x) => x.kind == Kind.audio && x.finished).toList()),
      (Icons.bedtime_outlined, 'Not opened in 3 months', all.where(StorageScan.stale).toList()),
      (Icons.copy_all, 'Saved twice', StorageScan.twins(all)),
      (Icons.cached, 'Clear cache', all.where((x) => x.kind == Kind.cache).toList()),
      (Icons.delete_sweep_outlined, 'Leftovers', all.where((x) => x.kind == Kind.left).toList()),
    ].where((t) => t.$3.isNotEmpty).toList();
    if (tips.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title('Free up space', 'Tap to tick, then look them over below.'),
      LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 10) / 2;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final (icon, name, l) in tips)
            () {
              final on = l.every((x) => _on.contains(x.id));
              return Pressable(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    for (final x in l) {
                      on ? _on.remove(x.id) : _on.add(x.id);
                    }
                  });
                },
                child: Container(
                  width: w,
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(color: on ? C.accentDim : C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: on ? C.accent : C.stroke)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [Icon(icon, size: 20, color: on ? C.accent : C.muted), const Spacer(), if (on) const Icon(Icons.check, size: 18, color: C.accent)]),
                    const SizedBox(height: 8),
                    Text(name, style: const TextStyle(color: C.text, fontSize: 14.5, height: 1.2, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text('${on ? 'Ticked' : 'Frees'} ${roomLabel(_sum(l))}', style: const TextStyle(color: C.muted, fontSize: 13)),
                  ]),
                ),
              );
            }(),
        ]);
      }),
    ]);
  }

  Widget _title(String t, [String sub = '']) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 26, 4, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t, style: const TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.2)),
          if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: Text(sub, style: const TextStyle(color: C.muted, fontSize: 13.5))),
        ]),
      );

  Widget _item(Stored x, int total) {
    final on = _on.contains(x.id), open = _shown == x.id;
    final icon = switch (x.kind) { Kind.audio => Icons.headphones, Kind.cache => Icons.cached, Kind.left => Icons.delete_outline, _ => Icons.menu_book };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Checkbox(value: on, activeColor: C.accent, checkColor: Colors.black, side: const BorderSide(color: C.muted, width: 1.6), onChanged: (_) => setState(() => on ? _on.remove(x.id) : _on.add(x.id))),
        Expanded(
          child: InkWell(
            onTap: () => setState(() => _shown = open ? null : x.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(children: [
                x.kind == Kind.cache || x.kind == Kind.left ? iconTile(icon, kindColors[x.kind]!, size: 40) : Cover(x.cover, width: 40, height: 58, radius: 7, audio: x.kind == Kind.audio),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(x.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, height: 1.25, fontWeight: FontWeight.w600)),
                    if (x.sub.isNotEmpty) Text(x.sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  ]),
                ),
                const SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(roomLabel(x.bytes), style: TextStyle(color: kindColors[x.kind], fontSize: 14, fontWeight: FontWeight.w700)),
                  Text(share(x.bytes, total), style: const TextStyle(color: C.muted, fontSize: 12.5)),
                ]),
                const SizedBox(width: 4),
              ]),
            ),
          ),
        ),
      ]),
      if (open)
        Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 4, 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (x.series.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(x.series, style: const TextStyle(color: C.text, fontSize: 13.5, fontWeight: FontWeight.w600))),
            Text(x.what, style: const TextStyle(color: C.muted, fontSize: 13.5, height: 1.4)),
            const SizedBox(height: 12),
            PillButton('${switch (x.kind) { Kind.audio => 'Delete the audio', Kind.cache => 'Clear', _ => 'Delete' }}  \u00b7  ${roomLabel(x.bytes)}', icon: Icons.delete_outline, height: 44, onTap: () => _delete([x])),
          ]),
        ),
    ]);
  }

  /// The list, in the order picked; by series it gets each series' total and a box to tick all of it.
  List<Widget> _list(List<Stored> all, int total) {
    final l = all.where((x) => _kind == null || x.kind == _kind).toList();
    if (_sort == 2) l.sort((a, b) => a.last.compareTo(b.last));
    if (_sort != 1) {
      final show = _more ? l : l.take(40).toList();
      return [
        for (final x in show) _item(x, total),
        if (show.length < l.length) TextButton(onPressed: () => setState(() => _more = true), child: Text('Show ${l.length - show.length} more')),
      ];
    }
    final m = <String, List<Stored>>{};
    for (final x in l) {
      (m[x.series.isEmpty ? '' : seriesKey(x.series)] ??= []).add(x);
    }
    final g = m.entries.toList()..sort((a, b) => a.key.isEmpty != b.key.isEmpty ? (a.key.isEmpty ? 1 : -1) : _sum(b.value).compareTo(_sum(a.value)));
    return [
      for (final e in g) ...[
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(children: [
            Checkbox(
                value: e.value.every((x) => _on.contains(x.id)) ? true : (e.value.any((x) => _on.contains(x.id)) ? null : false),
                tristate: true,
                activeColor: C.accent,
                checkColor: Colors.black,
                side: const BorderSide(color: C.muted, width: 1.6),
                onChanged: (_) => setState(() {
                      final all = e.value.every((x) => _on.contains(x.id));
                      for (final x in e.value) {
                        all ? _on.remove(x.id) : _on.add(x.id);
                      }
                    })),
            Expanded(child: Text(e.key.isEmpty ? 'Not in a series' : e.value.first.series, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w800))),
            Text('${roomLabel(_sum(e.value))}  \u00b7  ${share(_sum(e.value), total)}', style: const TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(width: 6),
          ]),
        ),
        for (final x in e.value) _item(x, total),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final all = _all, total = all == null ? 0 : _sum(all), phone = _phone;
    final picked = all == null ? const <Stored>[] : all.where((x) => _on.contains(x.id)).toList();
    final bottom = MediaQuery.paddingOf(context).bottom;
    return glow(Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(backgroundColor: Colors.transparent),
      bottomNavigationBar: picked.isEmpty
          ? null
          : Container(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottom),
              decoration: const BoxDecoration(color: Color(0xF510141B), border: Border(top: BorderSide(color: C.stroke))),
              child: Row(children: [
                IconBox(Icons.close, tip: 'Untick all', onTap: () => setState(_on.clear)),
                const SizedBox(width: 10),
                Expanded(child: PillButton(_busy ? 'Deleting\u2026' : 'Free ${roomLabel(_sum(picked))}  \u00b7  ${picked.length} ${picked.length == 1 ? 'item' : 'items'}', primary: true, onTap: () => _delete(picked))),
              ]),
            ),
      body: ListView(padding: EdgeInsets.fromLTRB(16, 0, 16, 40 + bottom), children: [
        Row(children: [
          iconTile(Icons.folder_outlined, C.blue, size: 42),
          const SizedBox(width: 13),
          const Expanded(child: Text('Library & storage', style: TextStyle(color: C.text, fontSize: 30, height: 1.15, fontWeight: FontWeight.w800, letterSpacing: -0.8))),
        ]),
        const SizedBox(height: 18),
        if (all == null)
          const Padding(padding: EdgeInsets.symmetric(vertical: 60), child: Column(children: [CircularProgressIndicator(), SizedBox(height: 14), Text('Measuring\u2026', style: TextStyle(color: C.muted))]))
        else if (all.isEmpty)
          const EmptyNote(Icons.folder_outlined, 'Nothing here yet', 'Books and audio you save on this phone show up here with their size.')
        else ...[
          _ring(all, total),
          const SizedBox(height: 14),
          Panel(
            margin: EdgeInsets.zero,
            padding: const EdgeInsets.all(6),
            child: Column(children: [
              for (final k in Kind.values)
                if (_sum(all.where((x) => x.kind == k)) case final n when n > 0) _kindRow(k, n, total),
            ]),
          ),
          if (phone != null) _phoneBar(total, phone),
          _tips(all),
          _title(_kind == null ? 'Everything' : kindNames[_kind]!, 'Tap one to see more about it.'),
          Segments(const ['Biggest', 'Series', 'Oldest'], _sort, (i) => setState(() => _sort = i)),
          const SizedBox(height: 6),
          Material(type: MaterialType.transparency, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _list(all, total))),
        ],
        _title('Reading history', 'Forgets where you are in every book. Your books, bookmarks, stats and Books read shelf stay.'),
        PillButton('Clear reading history', onTap: () async {
          if (await confirm(context, 'Clear reading history?', "Every book goes back to the start and Continue reading empties. You can't undo this.")) {
            Store.clearHistory();
            refreshApp();
            if (context.mounted) toast(context, 'Reading history cleared');
          }
        }),
      ]),
    ));
  }
}

class _RingPaint extends CustomPainter {
  final List<(Kind, int)> parts;
  final int total;
  final Kind? on;
  const _RingPaint(this.parts, this.total, this.on);

  /// Where each part starts and how far it goes. A tiny part still gets enough to see and tap.
  static List<(Kind, double, double)> arcs(List<(Kind, int)> parts, int total) {
    final l = parts.where((p) => p.$2 > 0).toList();
    if (l.isEmpty || total <= 0) return const [];
    const least = 0.1;
    final raw = [for (final p in l) math.max(least, p.$2 / total * 2 * math.pi)], k = 2 * math.pi / raw.fold<double>(0, (a, b) => a + b);
    var at = -math.pi / 2;
    return [
      for (final (i, p) in l.indexed)
        () {
          final x = (p.$1, at, raw[i] * k);
          at += raw[i] * k;
          return x;
        }(),
    ];
  }

  static Kind? at(List<(Kind, int)> parts, int total, double angle) {
    var a = angle;
    if (a < -math.pi / 2) a += 2 * math.pi;
    for (final (k, from, size) in arcs(parts, total)) {
      if (a >= from && a < from + size) return k;
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final l = arcs(parts, total);
    for (final (k, from, size) in l) {
      final me = on == k, gap = l.length > 1 ? 0.035 : 0.0;
      canvas.drawArc(
          Rect.fromCircle(center: c, radius: 88),
          from + gap / 2,
          math.max(0.02, size - gap),
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = me ? 27 : 20
            ..color = kindColors[k]!.withValues(alpha: on == null || me ? 1 : 0.28));
    }
  }

  @override
  bool shouldRepaint(_RingPaint old) => old.on != on || old.total != total || old.parts != parts;
}

// ---------- after finishing an audiobook ----------

/// Asks once per audiobook whether its saved audio can go, unless that happens by itself (Audio settings).
Future<void> offerCleanAudio(BuildContext context, String id) async {
  final b = Store.library().where((x) => x.id == id).firstOrNull;
  if (b == null || Store.autoClean || (Store.p.getBool('asked_clean_$id') ?? false)) return;
  var n = 0;
  for (final f in Offline.files(id).where((f) => f.isNotEmpty).toSet()) {
    final x = File(Store.path(f));
    if (x.existsSync()) n += x.lengthSync();
  }
  if (n == 0 || !context.mounted) return;
  Store.p.setBool('asked_clean_$id', true);
  if (await confirm(context, 'Delete its saved audio?', 'You finished ${b.title}. That would free ${sizeLabel(n)}.\n\nThe book stays in your Library and on your Books read shelf, with its stats.')) {
    await Offline.remove(id);
    if (context.mounted) toast(context, 'Freed ${sizeLabel(n)}');
  }
}
