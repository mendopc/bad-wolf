import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'data.dart';
import 'library.dart';
import 'packs.dart';
import 'ui.dart';
import 'catalog.dart';

// ---------- covers, kept on the phone ----------
//
// A cover is downloaded once and then read from the phone. A site that is slow or down gets one more try, then Apple
// Books is asked for the same book, and that picture is kept in its place.

class CoverFiles {
  static final _known = <String, File>{}, _busy = <String, Future<File?>>{};
  static final _missed = <String, DateTime>{};
  static final _line = <(Completer<void>, String)>[];
  static int _running = 0;

  /// Which book a cover belongs to, so another site can be asked for it.
  static final _book = <String, (String, String)>{};
  static void belongs(String src, String title, String author) {
    if (src.startsWith('http') && title.isNotEmpty && _book.length < 5000) _book[src] = (title, author);
  }

  static String get _dir => '${Store.cache}/covers';

  static String _name(String s) {
    var a = 0x811c9dc5, b = 0x1000193;
    for (final c in s.codeUnits) {
      a = ((a ^ c) * 0x01000193) & 0xffffffff;
      b = ((b + c) * 0x5bd1e995 + (b >> 13)) & 0xffffffff;
    }
    return '${a.toRadixString(16)}${b.toRadixString(16)}_${s.length}';
  }

  /// The saved picture, if there is one.
  static File? have(String src) {
    final k = _known[src];
    if (k != null) return k;
    try {
      final f = File('$_dir/${_name(src)}');
      if (f.existsSync()) return _known[src] = f;
    } catch (_) {}
    return null;
  }

  static bool isPicture(List<int> b) {
    if (b.length < 400) return false; // sites send a tiny blank one for "no cover"
    bool at(int i, List<int> x) => [for (var k = 0; k < x.length; k++) b[i + k] == x[k]].every((v) => v);
    return at(0, const [0xFF, 0xD8, 0xFF]) || at(0, const [0x89, 0x50, 0x4E, 0x47]) || at(0, const [0x47, 0x49, 0x46]) || at(8, const [0x57, 0x45, 0x42, 0x50]);
  }

  /// Gets a cover, from the phone when it's there. Null when nobody has it; asked for again after a few minutes.
  static Future<File?> get(String src) {
    final f = have(src);
    if (f != null) return Future.value(f);
    final m = _missed[src];
    if (m != null && DateTime.now().difference(m).inMinutes < 5) return Future.value(null);
    return _busy[src] ??= _get(src).whenComplete(() {
          _busy.remove(src); // no arrow here: handing back the removed future would make it wait for itself
        });
  }

  static Future<void> _turn(String src) {
    if (_running < 6) {
      _running++;
      return Future.value();
    }
    final c = Completer<void>();
    _line.add((c, src));
    return c.future;
  }

  // The newest request goes first: that's what is on the screen now.
  static void _next() => _line.isEmpty ? _running-- : _line.removeLast().$1.complete();

  static final _bad = <String, (int, DateTime)>{}; // per site: failures in a row, and when
  static bool _down(String host) {
    final x = _bad[host];
    return x != null && x.$1 >= 3 && DateTime.now().difference(x.$2).inMinutes < 5;
  }

  static Future<List<int>?> _load(String url) async {
    final host = Uri.tryParse(url)?.host ?? '';
    try {
      final r = await Net.client.get(Uri.parse(url), headers: Net.ua).timeout(const Duration(seconds: 7));
      _bad.remove(host);
      return r.statusCode == 200 && isPicture(r.bodyBytes) ? r.bodyBytes : null;
    } catch (_) {
      _bad[host] = ((_bad[host]?.$1 ?? 0) + 1, DateTime.now());
      return null;
    }
  }

  static Future<File?> _get(String src) async {
    await _turn(src);
    try {
      final host = Uri.tryParse(src)?.host ?? '';
      List<int>? b;
      if (!_down(host)) {
        b = await _load(src);
        if (b == null && _bad.containsKey(host) && !_down(host)) b = await _load(src); // it failed, rather than said no
      }
      if (b == null) {
        final who = _book[src];
        if (who != null) {
          final other = await _apple(who.$1, who.$2);
          if (other.isNotEmpty && other != src) b = await _load(other);
        }
      }
      if (b == null) {
        _missed[src] = DateTime.now();
        return null;
      }
      final f = File('$_dir/${_name(src)}');
      await f.parent.create(recursive: true);
      final part = File('${f.path}.part');
      await part.writeAsBytes(b);
      await part.rename(f.path);
      return _known[src] = f;
    } catch (_) {
      _missed[src] = DateTime.now();
      return null;
    } finally {
      _next();
    }
  }

  // One question at a time: Apple turns away anyone who asks too fast.
  static Future<void> _ask = Future.value();
  static Future<String> _apple(String title, String author) {
    final c = Completer<String>();
    _ask = _ask.then((_) async => c.complete(await editionCover(title, author))).catchError((_) {
      if (!c.isCompleted) c.complete('');
    });
    return c.future;
  }

  /// Throws every saved cover away; they load again when they're seen.
  static Future<void> clear() async {
    _known.clear();
    _missed.clear();
    try {
      final d = Directory(_dir);
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  /// Keeps the newest thousand or so.
  static Future<void> trim() async {
    try {
      final d = Directory(_dir);
      if (!await d.exists()) return;
      final all = await d.list().where((x) => x is File).cast<File>().toList();
      if (all.length < 1200) return;
      final when = {for (final x in all) x.path: await x.lastModified()};
      all.sort((a, b) => when[a.path]!.compareTo(when[b.path]!));
      for (final x in all.take(all.length - 900)) {
        await x.delete();
      }
    } catch (_) {}
  }
}

/// The cover you already have for a book, else [other].
String ownCover(String title, String author, String other) {
  if (_mineAt != appChanged.value || _mine == null) {
    _mineAt = appChanged.value;
    final m = <String, List<Work>>{};
    for (final w in shelfWorks(0)) {
      if (w.cover.isNotEmpty) (m[titleKey(w.title)] ??= []).add(w);
    }
    _mine = m;
  }
  return (_mine![titleKey(title)] ?? const <Work>[]).where((w) => sameWriter(w.author, author)).firstOrNull?.cover ?? other;
}

int _mineAt = -1;
Map<String, List<Work>>? _mine;

// ---------- answers from the book sites, kept for a while ----------

class Kept {
  static File _file(String key) => File('${Store.cache}/kept/${CoverFiles._name(key)}.json');

  /// What was saved under [key] and whether it's still fresh; null when there is nothing.
  static (Object, bool)? read(String key, {int days = 14}) {
    try {
      final f = _file(key);
      if (!f.existsSync()) return null;
      final j = jsonDecode(f.readAsStringSync()) as Map;
      if (j['k'] != key) return null;
      return (j['v'] as Object, DateTime.now().millisecondsSinceEpoch - (j['at'] as int) < days * 24 * 3600 * 1000);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String key, Object v) async {
    try {
      final f = _file(key);
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode({'k': key, 'at': DateTime.now().millisecondsSinceEpoch, 'v': v}));
    } catch (_) {}
  }
}
