import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart' hide Step;
import 'package:http/http.dart' as http;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'catalog.dart';
import 'data.dart';
import 'library.dart';
import 'packs.dart';
import 'screens.dart';
import 'sources.dart';
import 'ui.dart';

// ---------- getting a whole series, one book at a time ----------
//
// Pick the books, let it look for the best copy of each, check what it found, then get them all. Nothing downloads
// before the picks have been seen. It keeps going while you use the rest of the app, and remembers where it was.

enum Got { have, waiting, searching, found, none, getting, later, added, failed }

/// One book of the series, as an ebook or as an audiobook.
class WantedBook {
  final String title, author, cover;
  final double? number;
  final bool audio;
  bool on;
  Got state;
  String note = ''; // why it failed, or what it's doing
  double progress = 0;
  List<Copy> copies = [];
  int tried = 0; // which of the copies is being used

  WantedBook(this.title, this.author, this.cover, this.number, this.audio, {this.on = true, this.state = Got.waiting});

  Copy? get copy => tried < copies.length ? copies[tried] : null;
  String get label => number == null ? '' : '#${number == number!.roundToDouble() ? number!.round() : number}';

  Map<String, dynamic> toJson() =>
      {'t': title, 'a': author, 'c': cover, 'n': number, 'au': audio, 'on': on, 's': state.name, 'no': note, 'co': [for (final c in copies.take(4)) c.toJson()], 'tr': tried};
  static WantedBook fromJson(Map j) => WantedBook('${j['t']}', '${j['a']}', '${j['c']}', (j['n'] as num?)?.toDouble(), j['au'] == true,
      on: j['on'] == true, state: Got.values.firstWhere((s) => s.name == j['s'], orElse: () => Got.waiting))
    ..note = '${j['no'] ?? ''}'
    ..copies = [for (final c in (j['co'] ?? []) as List) Copy.fromJson(c as Map)]
    ..tried = (j['tr'] ?? 0) as int;
}

enum Step { choose, searching, review, getting, done }

class _Stopped implements Exception {}

class _Later implements Exception {}

class _Skipped implements Exception {}

class SeriesGet extends ChangeNotifier {
  final String series;
  final List<WantedBook> books;
  Step step = Step.choose;
  bool paused = false;
  String problem = '';
  bool _running = false, _gone = false;

  SeriesGet(this.series, this.books);

  /// The one that's going on, if any. Shown as a small bar above the tabs.
  static final current = ValueNotifier<SeriesGet?>(null);

  /// [books] in reading order, each with whether you have it as an ebook and as an audiobook. Short stories and books
  /// without a number start unticked when the rest are numbered.
  factory SeriesGet.of(String series, List<({Ebook book, double? number, int year, bool ebook, bool audio})> books) {
    final numbered = books.where((b) => b.number != null).length * 2 > books.length;
    final now = DateTime.now().year;
    return SeriesGet(series, [
      for (final b in books)
        if (!isBoxSet(b.book.title) && !(b.year > now && b.year < 9999))
          for (final audio in const [false, true])
            WantedBook(b.book.title, b.book.author, b.book.cover, b.number, audio,
                on: !numbered || (b.number != null && b.number == b.number!.roundToDouble() && b.number! > 0), state: (audio ? b.audio : b.ebook) ? Got.have : Got.waiting),
    ]);
  }

  List<WantedBook> get wanted => [for (final b in books) if (b.on && b.state != Got.have) b];
  bool get active => step == Step.searching || step == Step.getting;
  int get finished => wanted.where((b) => step == Step.searching ? const {Got.found, Got.none}.contains(b.state) : const {Got.added, Got.none, Got.failed, Got.later}.contains(b.state)).length;
  WantedBook? get now => wanted.where((b) => b.state == Got.searching || b.state == Got.getting).firstOrNull;

  /// How far along the whole thing is, 0 to 1.
  double get along => wanted.isEmpty ? 0 : ((finished + (step == Step.getting ? (now?.progress ?? 0) : 0)) / wanted.length).clamp(0, 1).toDouble();

  void _changed() {
    if (_gone) return;
    _save();
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  // ---- remembered on the phone, so closing the app doesn't lose it ----

  static const _key = 'whole_series';
  void _save() {
    if (current.value != this) return;
    Store.p.setString(_key, jsonEncode({'s': series, 'step': step.name, 'b': [for (final b in books) b.toJson()], 'sent': {for (final e in _sent.entries) e.key: [e.value.$1, e.value.$2]}}));
  }

  static void restore() {
    try {
      final j = jsonDecode(Store.p.getString(_key) ?? 'null');
      if (j is! Map || current.value != null) return;
      final g = SeriesGet('${j['s']}', [for (final b in j['b'] as List) WantedBook.fromJson(b as Map)])..step = Step.values.byName('${j['step']}');
      for (final e in ((j['sent'] ?? const {}) as Map).entries) {
        g._sent['${e.key}'] = ('${(e.value as List)[0]}', (e.value as List)[1] as int);
      }
      if (g.step == Step.done || g.step == Step.choose) return close();
      for (final b in g.books) {
        if (b.state == Got.searching) b.state = Got.waiting;
        if (b.state == Got.getting) b.state = Got.found;
      }
      g.paused = g.active;
      current.value = g;
    } catch (_) {
      Store.p.remove(_key);
    }
  }

  static void close() {
    final g = current.value;
    current.value = null;
    Store.p.remove(_key);
    if (g != null) {
      g.paused = true;
      g._changed();
    }
  }

  void stop() {
    paused = true;
    _changed();
  }

  void resume() {
    paused = false;
    problem = '';
    unawaited(step == Step.getting ? get() : search());
  }

  Future<void> _awake(bool on) async {
    try {
      on ? await WakelockPlus.enable() : await WakelockPlus.disable();
    } catch (_) {}
  }

  // ---- looking ----

  Future<void> search() async {
    if (_running) return;
    _running = true;
    current.value = this;
    step = Step.searching;
    paused = false;
    problem = '';
    unawaited(_awake(true));
    _changed();
    for (final b in wanted) {
      if (paused) break;
      if (b.state != Got.waiting) continue; // a pack found for an earlier book may hold it already
      b.state = Got.searching;
      _changed();
      final ok = await _look(b);
      if (paused) {
        if (b.state == Got.searching) b.state = Got.waiting;
        break;
      }
      if (!ok) {
        b.state = Got.waiting;
        paused = true;
        problem = "Your addon didn't answer. Check that your PC is on and this phone is on the same Wi-Fi, then tap Continue.";
        break;
      }
      if (b.copies.isEmpty) {
        b.state = Got.none;
        b.note = _onlyBad.remove(b) ? 'The only copy found is broken: TorBox couldn\u2019t finish it' : 'No ${b.audio ? 'audiobook' : 'ebook'} found that is clearly this book';
      } else {
        b.state = Got.found;
      }
      _changed();
    }
    _running = false;
    if (!paused) step = wanted.any((b) => b.state == Got.found) ? Step.review : Step.done;
    unawaited(_awake(false));
    _changed();
  }

  /// False when no addon could be reached.
  Future<bool> _look(WantedBook b) async {
    final e = Ebook(b.title.hashCode, b.title, b.author, b.cover, 'whole:${b.title}');
    final health = SourceHealth();
    final feed = feedFor(e, b.audio, health);
    final began = DateTime.now();
    var quiet = 0;
    try {
      while (!paused) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final c = copiesOf(feed, title: b.title, author: b.author, series: series, audio: b.audio);
        final secs = DateTime.now().difference(began).inSeconds;
        // A copy that's ready now is as good as it gets. Otherwise give the slower places a fair chance.
        if (c.isNotEmpty && c.first.ready && secs >= 5) break;
        if (c.isNotEmpty && secs >= (b.audio ? 45 : 25)) break;
        if (feed.pending == 0 && ++quiet >= 6) break; // TorBox may still be saying which ones it has
        if (secs >= (b.audio ? 105 : 70)) break;
      }
      if (paused) return true;
      if (feed.unreachable) return false;
      if (copiesOf(feed, title: b.title, author: b.author, series: series, audio: b.audio).isEmpty && copiesOf(feed, title: b.title, author: b.author, series: series, audio: b.audio, broken: true).isNotEmpty) _onlyBad.add(b);
      b.copies = copiesOf(feed, title: b.title, author: b.author, series: series, audio: b.audio);
      // One pack can hold several of the books: no need to look for those again.
      for (final o in wanted) {
        if (o == b || o.audio != b.audio || o.state != Got.waiting) continue;
        final packs = copiesOf(feed, title: o.title, author: o.author, series: series, audio: o.audio).where((c) => c.inside && c.ready).toList();
        if (packs.isEmpty) continue;
        o.copies = packs;
        o.state = Got.found;
      }
      return true;
    } finally {
      feed.stop();
    }
  }

  /// Replaced in tests.
  @visibleForTesting
  static SourceFeed Function(Ebook, bool, SourceHealth) feedFor = (e, audio, health) =>
      SourceFeed(Addons.sourceJobs(audio ? 'audiobook' : 'ebook', (a) => sourceIdFor(a, e), e.title, e.author, health: health), audio: audio, health: health);

  // ---- getting ----

  final _onlyBad = <WantedBook>{};
  bool _skip = false, _quick = false;

  /// Leaves the book it's working on and goes to the next one.
  void skip() => _skip = true;

  final _sent = <String, (String, int)>{}; // a pack is sent to TorBox once, however many of its books are wanted

  Future<void> get() async {
    if (_running) return;
    _running = true;
    current.value = this;
    step = Step.getting;
    paused = false;
    problem = '';
    unawaited(_awake(true));
    _changed();
    // First everything that comes quickly. What TorBox needs longer for gets its full time after the others.
    final line = wanted.where((b) => b.state == Got.found).toList(), slow = <WantedBook>{}, drops = <WantedBook, int>{};
    for (var k = 0; k < line.length; k++) {
      final b = line[k];
      if (paused) break;
      if (b.state != Got.found) continue;
      _quick = !slow.contains(b) && line.length - k > 1;
      _skip = false;
      b.state = Got.getting;
      b.progress = 0;
      while (true) {
        b.note = b.tried == 0 ? 'Sending to TorBox' : 'That copy failed, trying copy ${b.tried + 1} of ${b.copies.length}';
        _changed();
        try {
          await fetch(this, b);
          b.state = Got.added;
          b.note = b.tried == 0 ? '' : 'Added, from another copy because the first failed';
        } on _Stopped {
          b.state = Got.found;
          b.note = '';
        } on _Skipped {
          b.state = Got.failed;
          b.note = 'You skipped it';
        } on _Later {
          if (_quick) {
            slow.add(b);
            line.add(b);
            b.state = Got.found;
            b.note = 'TorBox needs longer, so the others go first';
          } else if (b.tried + 1 < b.copies.length) {
            b.tried++; // it isn't moving: try the next best copy
            continue;
          } else {
            b.state = Got.later;
            b.note = 'Still downloading in your TorBox';
          }
        } catch (x) {
          if (x is TorBoxFailed && b.copy != null) {
            final s = b.copy!.r.src;
            BadCopies.add(s);
            _sent.remove(s.infoHash.isNotEmpty ? s.infoHash : s.url);
          }
          // The connection dropped: the same copy again, it's no fault of its own.
          if ((x is http.ClientException || x is SocketException || x is TimeoutException) && !paused && (drops[b] = (drops[b] ?? 0) + 1) <= 2) {
            b.note = 'The connection dropped, trying again';
            _changed();
            await Future<void>.delayed(const Duration(seconds: 4));
            continue;
          }
          Problems.add('Series', "Couldn't get ${b.title}: $x");
          b.note = plainWhy(x);
          b.tried++;
          if (b.copy != null && !paused) continue; // the next best copy
          b.state = Got.failed;
        }
        break;
      }
      refreshApp();
      _changed();
    }
    _running = false;
    if (!paused) step = Step.done;
    unawaited(_awake(false));
    _changed();
  }

  /// Replaced in tests.
  @visibleForTesting
  static Future<void> Function(SeriesGet, WantedBook) fetch = (g, b) => g._fetch(b);

  Future<void> _fetch(WantedBook b) async {
    final c = b.copy!, s = c.r.src, key = Store.apiKey;
    final n = b.number;
    final whole = n != null && n == n.roundToDouble() ? n.round() : null;
    final pick = Pick(b.title, b.author, b.cover, series: series, number: whole);
    if (s.kind == 'epub') return _addEbook(b, pick, await importAny(await Net.bytes(s.url), '${b.title}.epub'));
    if (key.isEmpty) throw Exception('add your TorBox key first, from the menu');
    final id = s.infoHash.isNotEmpty ? s.infoHash : s.url;
    final sent = _sent[id] ??= c.r.ownedId != null ? ('torrents', c.r.ownedId!) : await sendCopy(s, b.title);
    // A single book is named now, so it's right even if you open it from Downloads later.
    if (!c.inside) Pick.note(pick, sent.$1, sent.$2);
    final files = await _wait(b, sent.$1, sent.$2);
    b.note = 'Adding it to your library';
    b.progress = 0.95;
    _changed();
    if (b.audio) return _addAudio(b, pick, sent.$1, sent.$2, files, c.inside);
    final file = bookFileFor(files, pick, inside: c.inside);
    if (file == null) {
      throw Exception(files.any((f) => RegExp(r'\.(zip|rar|7z)$', caseSensitive: false).hasMatch(f.name)) ? "it's inside a .zip or .rar, which Bad Wolf can't unpack" : "the download doesn't clearly hold this book");
    }
    await _addEbook(b, pick, await fetchBook(key, sent.$1, sent.$2, file));
  }

  Future<List<TbFile>> _wait(WantedBook b, String kind, int id) async {
    final began = DateTime.now();
    var moved = began;
    var last = -1.0;
    var misses = 0;
    while (true) {
      if (paused) throw _Stopped();
      if (_skip) throw _Skipped();
      try {
        final t = await TorBox.torrent(Store.apiKey, id, kind: kind);
        misses = 0;
        if (t.$1 && t.$4.isNotEmpty) return t.$4;
        if (t.$2 != last) {
          last = t.$2;
          moved = DateTime.now();
        }
        b.progress = t.$2 * 0.9;
        final secs = DateTime.now().difference(began).inSeconds;
        final time = '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
        final again = b.tried == 0 ? '' : 'Copy ${b.tried + 1} of ${b.copies.length}: ';
        b.note = again + (t.$2 >= 0.995 ? 'TorBox is finishing it up, $time' : (t.$2 > 0 ? 'TorBox is downloading it, ${(t.$2 * 100).round()}%' : 'Waiting for TorBox, $time'));
        _changed();
      } on TorBoxFailed {
        rethrow;
      } catch (_) {
        if (++misses > 8) rethrow; // it can take a moment to show up
      }
      final now = DateTime.now();
      if (_quick && now.difference(began).inSeconds >= 45) throw _Later();
      if (now.difference(moved).inMinutes >= 3 || now.difference(began).inMinutes >= 15) throw _Later();
      await Future<void>.delayed(const Duration(seconds: 3));
    }
  }

  Future<void> _addEbook(WantedBook b, Pick pick, Ebook got) async {
    if (wrongBook(got.title, got.author, pick)) {
      Store.removeEbook(got);
      throw Exception('the file turned out to be \u201c${got.title}\u201d');
    }
    final e = pick.use(got);
    Store.setOwnSeries(e.id, series, null, exact: b.number);
    Store.addEbook(e);
    unawaited(Covers.fill(e).then((c) {
      if (c) refreshApp();
    }).catchError((_) {}));
  }

  Future<void> _addAudio(WantedBook b, Pick pick, String kind, int id, List<TbFile> files, bool inside) async {
    final groups = TorBox.groupAudio(files.where((f) => isAudio(f.name)).toList());
    if (groups.isEmpty) throw Exception('there is no audio in the download');
    var bookId = 'tbx:$kind:$id';
    if (inside || groups.length > 1) {
      final mine = [for (var i = 0; i < groups.length; i++) if (fitOf(b.title, b.author, groups[i].name, series: series) == CopyFit.exact) i];
      // Many short files in one folder per disc still are one book when the download itself is.
      if (mine.length != 1 && inside) throw Exception("the pack doesn't clearly hold this book");
      if (mine.length == 1) bookId = '$bookId:f${mine.first}';
    }
    Store.nameBook(bookId, b.title, b.author);
    if (b.cover.isNotEmpty) Store.p.setString('acover_$bookId', b.cover);
    Store.addBook(Book(bookId, b.title, b.author));
    Store.setOwnAudioSeries(bookId, series, pick.number);
  }

  // ---- what came of it ----

  /// Puts the ones that didn't work back in line.
  void retry() {
    for (final b in wanted) {
      if (const {Got.none, Got.failed, Got.later}.contains(b.state)) {
        final again = b.state == Got.later;
        b.state = again ? Got.found : Got.waiting;
        if (!again) {
          b.copies = [];
          b.tried = 0;
        }
        b.note = '';
      }
    }
    unawaited(wanted.any((b) => b.state == Got.waiting) ? search() : get());
  }

  /// For ebooks and for audiobooks: how many of the series you now have, and which are missing.
  List<({bool audio, int have, int total, List<WantedBook> missing})> get outcome => [
        for (final a in const [false, true])
          if (books.any((b) => b.audio == a && b.on && b.state != Got.have))
            () {
              // Ones left out on purpose (short stories) don't count as missing.
              final l = books.where((b) => b.audio == a && (b.on || b.state == Got.have)).toList();
              final missing = l.where((b) => b.state != Got.have && b.state != Got.added).toList();
              return (audio: a, have: l.length - missing.length, total: l.length, missing: missing);
            }(),
      ];
}

// ---------- the screen ----------

void openSeriesGet(BuildContext context, SeriesGet g) {
  final on = SeriesGet.current.value;
  if (on != null && on != g && on.step != Step.done) {
    if (seriesKey(on.series) != seriesKey(g.series)) toast(context, 'First finish or cancel ${on.series}');
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => WholeSeriesPage(on)));
    return;
  }
  if (on != null && on != g) SeriesGet.close();
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => WholeSeriesPage(g)));
}

class WholeSeriesPage extends StatefulWidget {
  final SeriesGet g;
  const WholeSeriesPage(this.g, {super.key});
  @override
  State<WholeSeriesPage> createState() => _WholeSeriesPageState();
}

class _WholeSeriesPageState extends State<WholeSeriesPage> {
  SeriesGet get g => widget.g;

  // Start with the kind you already have of this series.
  late int kind = () {
    final e = g.books.any((b) => !b.audio && b.state == Got.have), a = g.books.any((b) => b.audio && b.state == Got.have);
    return e == a ? 0 : (e ? 1 : 2);
  }();
  late final _ticked = {for (final b in g.books) if (b.on) '${b.title}|${b.number}'};

  bool _kindOn(bool audio) => kind == 0 || (kind == 2) == audio;
  void _apply() {
    for (final b in g.books) {
      b.on = _kindOn(b.audio) && _ticked.contains('${b.title}|${b.number}');
    }
  }

  @override
  void initState() {
    super.initState();
    if (g.step == Step.choose) _apply();
  }

  Widget _title() => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
        child: Text(g.series, style: const TextStyle(color: C.text, fontSize: 28, height: 1.15, fontWeight: FontWeight.w800, letterSpacing: -0.7)),
      );

  Widget _say(String t, {Color color = C.muted}) => Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 14), child: Text(t, style: TextStyle(color: color, fontSize: 14.5, height: 1.4)));

  Widget _button(String t, VoidCallback f, {bool primary = false, IconData? icon}) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: PillButton(t, primary: primary, icon: icon, onTap: f));

  // ---- 1: which books ----

  List<Widget> _choose() {
    final byBook = <String, List<WantedBook>>{};
    for (final b in g.books) {
      (byBook['${b.title}|${b.number}'] ??= []).add(b);
    }
    final missing = [for (final e in byBook.entries) if (e.value.any((b) => _kindOn(b.audio) && b.state != Got.have)) e];
    final n = g.wanted.length;
    final done = byBook.length - missing.length;
    return [
      _title(),
      _say('It looks for the best copy of each book you don\u2019t have, shows you what it found, and gets them when you say so.'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Segments(const ['Both', 'Ebooks', 'Audiobooks'], kind, (i) => setState(() {
              kind = i;
              _apply();
            }), icons: const [Icons.auto_stories, Icons.menu_book, Icons.headphones]),
      ),
      const SizedBox(height: 10),
      if (missing.isEmpty)
        EmptyNote(Icons.check_circle_outline, 'You have them all', 'Nothing is missing from this series${kind == 0 ? '' : (kind == 1 ? ' as ebooks' : ' as audiobooks')}.')
      else ...[
        for (final e in missing)
          CheckboxListTile(
            value: _ticked.contains(e.key),
            activeColor: C.accent,
            checkColor: Colors.black,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            onChanged: (v) => setState(() {
              v == true ? _ticked.add(e.key) : _ticked.remove(e.key);
              _apply();
            }),
            secondary: Cover(e.value.first.cover, width: 42, height: 62, radius: 7),
            title: Text('${e.value.first.label}  ${e.value.first.title}'.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w600)),
            subtitle: Text(
                [for (final b in e.value) if (_kindOn(b.audio)) b.state == Got.have ? 'you have the ${b.audio ? 'audiobook' : 'ebook'}' : 'needs the ${b.audio ? 'audiobook' : 'ebook'}'].join('  \u00b7  '),
                style: const TextStyle(color: C.muted, fontSize: 13)),
          ),
        if (done > 0) _say('You already have $done, so ${done == 1 ? "it's" : "they're"} not listed.'),
        const SizedBox(height: 8),
        _button(n == 0 ? 'Tick at least one book' : 'Find ${n == 1 ? 'it' : 'these $n'}', () {
          if (n > 0) g.search();
        }, primary: n > 0, icon: Icons.search),
        _say('Your PC has to be on. Each book gets its own search, so a long series can take several minutes.'),
      ],
    ];
  }

  // ---- 2 and 4: how it's going ----

  List<Widget> _going() {
    final looking = g.step == Step.searching, now = g.now;
    final at = (g.finished + 1).clamp(1, g.wanted.length);
    return [
      _title(),
      Container(
        margin: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: g.paused ? C.stroke : const Color(0x5534D399)),
          gradient: const LinearGradient(colors: [Color(0xFF12291F), Color(0xFF10141B), Color(0xFF131A2A)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(g.paused ? 'PAUSED' : (looking ? 'STEP 1 OF 2: FINDING COPIES' : 'STEP 2 OF 2: GETTING THEM'),
                  style: TextStyle(color: g.paused ? C.amber : C.accent, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
            ),
            Text('$at of ${g.wanted.length}', style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 12),
          bar(g.along, C.accent, height: 9),
          const SizedBox(height: 14),
          if (now != null)
            Row(children: [
              Cover(now.cover, width: 50, height: 74, radius: 8, audio: now.audio),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(looking ? 'Now looking for' : 'Now getting', style: const TextStyle(color: C.muted, fontSize: 13)),
                  Text('${now.label}  ${now.title}'.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, height: 1.2, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 3),
                  Text(looking ? (now.audio ? 'Audiobook' : 'Ebook') : [now.audio ? 'Audiobook' : 'Ebook', if (now.note.isNotEmpty) now.note].join('  \u00b7  '), style: const TextStyle(color: C.muted, fontSize: 13, height: 1.3)),
                ]),
              ),
              if (!g.paused) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
            ])
          else
            Text(g.paused ? 'It stopped where it was. Nothing is lost.' : 'Getting ready\u2026', style: const TextStyle(color: C.muted, fontSize: 14)),
        ]),
      ),
      if (g.problem.isNotEmpty) _say(g.problem, color: C.amber),
      if (g.paused)
        _button('Continue', g.resume, primary: true, icon: Icons.play_arrow)
      else
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(children: [
            Expanded(child: PillButton('Pause', icon: Icons.pause, onTap: g.stop)),
            if (!looking) ...[const SizedBox(width: 10), Expanded(child: PillButton('Skip this one', icon: Icons.skip_next, onTap: g.skip))],
          ]),
        ),
      _say(g.paused ? '' : 'You can leave this page and use the app. Keep Bad Wolf open: iPhones pause apps in the background, and it goes on when you come back.'),
      for (final b in g.wanted) _row(b),
      _cancel(),
    ];
  }

  // ---- 3: what it found ----

  List<Widget> _review() {
    final found = g.wanted.where((b) => b.state == Got.found).toList(), none = g.wanted.where((b) => b.state == Got.none).toList();
    return [
      _title(),
      _say('Found ${found.length} of ${g.wanted.length}. Have a look, then get them all. Untick any that look wrong.'),
      for (final b in found)
        CheckboxListTile(
          value: !_off.contains(b),
          activeColor: C.accent,
          checkColor: Colors.black,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          onChanged: (_) => setState(() => _off.contains(b) ? _off.remove(b) : _off.add(b)),
          secondary: Cover(b.cover, width: 42, height: 62, radius: 7, audio: b.audio),
          title: Text('${b.label}  ${b.title}'.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: _off.contains(b) ? C.muted : C.text, fontSize: 15, fontWeight: FontWeight.w600)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(b.copy!.why, style: const TextStyle(color: C.accent, fontSize: 13, height: 1.35, fontWeight: FontWeight.w600)),
            Text(b.copy!.r.src.release, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
          ]),
        ),
      const SizedBox(height: 10),
      _button('Get all ${found.length - _off.length}', () {
        if (found.length == _off.length) return;
        for (final b in _off) {
          b.on = false;
        }
        _off.clear();
        g.get();
      }, primary: true, icon: Icons.download),
      if (none.isNotEmpty) ...[
        sectionTitle('Not found (${none.length})'),
        for (final b in none) _row(b),
      ],
      _cancel(),
    ];
  }

  final _off = <WantedBook>{};

  // ---- 5: did it work ----

  List<Widget> _done() {
    final out = g.outcome;
    final ok = out.every((o) => o.missing.isEmpty);
    final added = g.wanted.where((b) => b.state == Got.added).length;
    return [
      const SizedBox(height: 8),
      Center(
        child: Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(color: (ok ? C.accent : C.amber).withValues(alpha: 0.16), shape: BoxShape.circle),
          child: Icon(ok ? Icons.check_rounded : Icons.rule, size: 42, color: ok ? C.accent : C.amber),
        ),
      ),
      const SizedBox(height: 14),
      Text(ok ? 'It worked: nothing is missing' : (added > 0 ? 'Some books are still missing' : 'No books were added'), textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 23, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
      Padding(padding: const EdgeInsets.fromLTRB(20, 5, 20, 8), child: Text('${g.series}  \u00b7  $added added', textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 14.5))),
      for (final o in out)
        Panel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(o.audio ? Icons.headphones : Icons.menu_book, size: 20, color: o.audio ? C.purple : C.accent),
              const SizedBox(width: 10),
              Expanded(child: Text(o.audio ? 'Audiobooks' : 'Ebooks', style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w800))),
              Text('${o.have} of ${o.total}', style: TextStyle(color: o.missing.isEmpty ? C.accent : C.amber, fontSize: 15, fontWeight: FontWeight.w800)),
            ]),
            const SizedBox(height: 11),
            bar(o.total == 0 ? 0 : o.have / o.total, o.missing.isEmpty ? C.accent : C.amber, height: 7),
            const SizedBox(height: 11),
            if (o.missing.isEmpty)
              const Text('Complete', style: TextStyle(color: C.accent, fontSize: 14, fontWeight: FontWeight.w700))
            else ...[
              const Text('Still missing', style: TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
              for (final b in o.missing)
                Padding(
                  padding: const EdgeInsets.only(top: 9),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${b.label}  ${b.title}'.trim(), style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w600)),
                    Text(b.note.isEmpty ? 'Not tried yet' : b.note, style: const TextStyle(color: C.muted, fontSize: 13, height: 1.35)),
                  ]),
                ),
            ],
          ]),
        ),
      const SizedBox(height: 16),
      if (!ok) _button('Try the missing ones again', g.retry, primary: true, icon: Icons.refresh),
      _button('Done', () {
        SeriesGet.close();
        Navigator.of(context).maybePop();
      }, primary: ok),
    ];
  }

  Widget _cancel() => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextButton(
          onPressed: () async {
            if (!await confirm(context, 'Cancel this?', 'Books already added stay in your library.')) return;
            SeriesGet.close();
            if (mounted) Navigator.of(context).maybePop();
          },
          child: const Text('Cancel', style: TextStyle(color: C.red)),
        ),
      );

  Widget _row(WantedBook b) {
    final (icon, color, text) = switch (b.state) {
      Got.have || Got.added => (Icons.check_circle, C.accent, b.note.isEmpty ? 'Added' : b.note),
      Got.waiting => (Icons.schedule, C.muted, 'Waiting'),
      Got.searching => (Icons.search, C.blue, 'Looking for it'),
      Got.found => (Icons.task_alt, C.accent, g.step == Step.getting ? (b.note.isEmpty ? 'Next up' : b.note) : 'Found: ${b.copy?.why ?? ''}'),
      Got.none => (Icons.search_off, C.amber, b.note),
      Got.getting => (Icons.downloading, C.blue, b.note),
      Got.later => (Icons.cloud_download_outlined, C.amber, b.note),
      Got.failed => (Icons.error_outline, C.red, b.note),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      child: Row(children: [
        Cover(b.cover, width: 36, height: 54, radius: 6, audio: b.audio),
        const SizedBox(width: 13),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${b.label}  ${b.title}'.trim(), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(color: color == C.accent ? C.accent : C.muted, fontSize: 12.5, height: 1.3)),
          ]),
        ),
        const SizedBox(width: 10),
        Icon(icon, size: 21, color: color),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => glow(Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: ListenableBuilder(
          listenable: g,
          builder: (context, _) => ListView(
              key: ValueKey(g.step), // each step starts at its top
              padding: const EdgeInsets.only(bottom: 40),
              children: switch (g.step) { Step.choose => _choose(), Step.searching || Step.getting => _going(), Step.review => _review(), Step.done => _done() }),
        ),
      ));
}

/// Above the tabs while a series is being looked for or fetched: how far it is, and a way back to its page.
class SeriesGetBar extends StatelessWidget {
  const SeriesGetBar({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SeriesGet?>(
        valueListenable: SeriesGet.current,
        builder: (context, g, _) => g == null
            ? const SizedBox(width: double.infinity)
            : ListenableBuilder(
                listenable: g,
                builder: (context, _) {
                  final now = g.now;
                  final line = switch (g.step) {
                    Step.review => 'Copies found. Tap to check them.',
                    Step.done => g.outcome.every((o) => o.missing.isEmpty) ? 'Finished: nothing is missing' : 'Finished: some are missing',
                    _ when g.paused => 'Paused. Tap to continue.',
                    Step.searching => 'Looking for ${now?.title ?? '\u2026'}',
                    _ => 'Getting ${now?.title ?? '\u2026'}',
                  };
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: const Color(0xF21A202A),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: C.stroke)),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WholeSeriesPage(g))),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 10, 12, 9),
                            child: Row(children: [
                              Icon(g.paused ? Icons.pause_circle_outline : (g.active ? Icons.downloading : Icons.checklist), color: g.paused ? C.amber : C.accent, size: 24),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(g.series, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w700)),
                                  Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                                ]),
                              ),
                              const SizedBox(width: 10),
                              if (g.active) Text('${(g.finished + 1).clamp(1, g.wanted.length)} of ${g.wanted.length}', style: const TextStyle(color: C.text, fontSize: 13, fontWeight: FontWeight.w700)),
                              const Icon(Icons.chevron_right, color: C.muted),
                            ]),
                          ),
                          if (g.active) LinearProgressIndicator(minHeight: 3, value: g.along, backgroundColor: Colors.transparent),
                        ]),
                      ),
                    ),
                  );
                },
              ),
      );
}
