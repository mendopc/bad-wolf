import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'catalog.dart';
import 'data.dart';
import 'packs.dart';
import 'importer.dart';
import 'player.dart';
import 'reader.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- sources from addons (ADDONS.md: sources/{type}/{id}.json) ----------
//
// Shown on a book's page. Nothing runs until the reader taps one:
//   epub          downloads to this device
//   html          reads online
//   audio         plays the addon's chapters
//   magnet/torrent sends it to TorBox, waits for TorBox, then downloads the book to this device

/// The id an addon expects for a book: its own id for its own items, otherwise the built-in kind.
String sourceIdFor(Addon a, Ebook e) {
  if (e.url.startsWith('addon:')) {
    final rest = e.url.substring(6);
    final i = rest.indexOf(':');
    if (i > 0 && rest.substring(0, i) == a.id) return rest.substring(i + 1);
    return e.url;
  }
  if (e.url.startsWith('ia:') || e.url.startsWith('ol:') || e.url.startsWith('apple:')) return e.url;
  return 'pg:${e.id}';
}

String _sourceNote(AddonSource s) => switch (s.kind) {
      'magnet' || 'torrent' => 'Sends to your TorBox, then downloads to this phone',
      'nzb' => 'Sends to your TorBox Usenet, then downloads to this phone',
      'epub' => 'Downloads to this phone',
      'html' => 'Read online',
      'audio' => 'Streams ${s.chapters.length} chapter${s.chapters.length == 1 ? '' : 's'}',
      _ => s.kind,
    };

// ---------- ranking: most likely to be on the phone soonest, first ----------

enum Speed { instant, owned, usenet, fast, ok, slow }

class RankedSource {
  final AddonSource src;
  final Speed speed;
  final double score;
  final int? ownedId; // already finished in the user's TorBox
  final List<String> from; // every place that listed this copy
  const RankedSource(this.src, this.speed, this.score, {this.ownedId, this.from = const []});
}

/// Below this many seeders a torrent that TorBox doesn't already have is usually slow or never finishes.
const minSeeders = 3;

double _formatPenalty(AddonSource s) {
  final f = s.format.isNotEmpty ? s.format : _guessFormat('${s.detail} ${s.name}');
  if (RegExp(r'\[pack\]|\b\d+\s*(books|epubs|novels)\b', caseSensitive: false).hasMatch('${s.detail} ${s.name}')) return 12.0;
  if (f == 'Kindle') return 10.0; // opens fine (converted to EPUB on the phone), but EPUB and PDF come first
  if ((s.size ?? 0) > 150e6 && f != 'M4B' && f != 'MP3') return 20.0; // packs
  return switch (f) { 'EPUB' || 'M4B' => 0.0, 'PDF' || 'MP3' => 6.0, 'Comic' => 18.0, _ => 12.0 };
}

String _guessFormat(String t) {
  final n = t.toLowerCase();
  if (RegExp(r'\bepubs?\b').hasMatch(n)) return 'EPUB';
  if (RegExp(r'\bpdfs?\b').hasMatch(n)) return 'PDF';
  if (RegExp(r'\b(azw3?|mobi|kfx)\b').hasMatch(n)) return 'Kindle';
  if (RegExp(r'\b(cbz|cbr)\b').hasMatch(n)) return 'Comic';
  if (RegExp(r'\bm4b\b').hasMatch(n)) return 'M4B';
  if (RegExp(r'\bmp3\b').hasMatch(n)) return 'MP3';
  if (RegExp(r'\b(flac|m4a|aac|ogg|opus)\b').hasMatch(n)) return 'Audio';
  return '';
}

/// Sorts sources by how soon they'll be readable: already in your TorBox, then cached in TorBox,
/// then direct files, then torrents by seeders and format. Slow torrents go in the second list.
(List<RankedSource>, List<RankedSource>) rankWith(List<AddonSource> list, Set<String> cached, Map<String, int> owned) {
  final good = <RankedSource>[], slow = <RankedSource>[];
  final places = <String, List<String>>{};
  for (final s in list) {
    // The same torrent from two indexers: keep the first (they're identical once in TorBox) and list both places.
    final k = s.infoHash.isNotEmpty ? s.infoHash : '${s.release}|${s.size}|${s.indexer}';
    final had = places[k];
    if (had != null) {
      if (!had.contains(s.indexer)) had.add(s.indexer);
      continue;
    }
    final from = places[k] = [s.indexer];
    final pen = _formatPenalty(s);
    if (s.usenet) {
      // Usenet doesn't depend on seeders and is usually quick: above any torrent TorBox still has to fetch,
      // below copies that are already in (or cached by) TorBox, which are ready right away.
      good.add(RankedSource(s, Speed.usenet, 90 - pen, from: from));
    } else if (!s.toTorBox) {
      good.add(RankedSource(s, Speed.instant, 100 - pen, from: from));
    } else if (owned.containsKey(s.infoHash)) {
      good.add(RankedSource(s, Speed.owned, 120 - pen, ownedId: owned[s.infoHash], from: from));
    } else if (cached.contains(s.infoHash)) {
      good.add(RankedSource(s, Speed.instant, 100 - pen, from: from));
    } else {
      final seeds = s.seeders;
      final score = s.score ?? ((math.log(math.min(seeds ?? 0, 30) + 1) / math.ln2) * 10 - pen);
      final speed = seeds == null ? Speed.ok : seeds >= 15 ? Speed.fast : seeds >= minSeeders ? Speed.ok : Speed.slow;
      (speed == Speed.slow ? slow : good).add(RankedSource(s, speed, score, from: from));
    }
  }
  int by(RankedSource a, RankedSource b) => b.score.compareTo(a.score);
  good.sort(by);
  slow.sort(by);
  return (good, slow);
}

/// Copies from every addon, filled in as each addon answers instead of waiting for the slowest one.
/// Each time copies arrive they're re-sorted; TorBox's "already have it" check runs for just the new ones.
class SourceFeed extends ChangeNotifier {
  final _all = <AddonSource>[];
  final _cached = <String>{};
  final _checked = <String>{};
  var _owned = <String, int>{};
  int pending = 0;
  int _asked = 0, _errors = 0;

  /// No addon answered at all (the PC it runs on is off, or the phone is on another network).
  bool get unreachable => pending == 0 && _asked > 0 && _errors == _asked && _all.isEmpty;
  List<Stream<List<AddonSource>>> Function()? _again;

  /// Asks every addon once more.
  void retry() {
    final a = _again;
    if (a == null || pending > 0) return;
    _asked = _errors = 0;
    a().forEach(_listen);
    notifyListeners();
  }

  List<RankedSource> good = const [], slow = const [];

  /// True on an audiobook's page: copies that give no other clue are taken to be audiobooks.
  final bool audio;

  /// How the indexers are doing, when the addon says so.
  final SourceHealth health;

  /// The extra audiobook search, run once when it's first wanted.
  List<Stream<List<AddonSource>>> Function()? _more;

  SourceFeed(List<Stream<List<AddonSource>>> jobs, {this.audio = false, SourceHealth? health, List<Stream<List<AddonSource>>> Function()? audioJobs})
      : health = health ?? SourceHealth(),
        _more = audioJobs {
    final key = Store.apiKey;
    if (key.isNotEmpty) {
      TorBox.ownedReady(key).timeout(const Duration(seconds: 15)).then((o) {
        _owned = o;
        _rerank();
      }).catchError((_) {});
    }
    jobs.forEach(_listen);
  }

  /// Every copy of one book: the ebook search, and the audiobook search too ([audioToo] now, otherwise when it's asked for).
  factory SourceFeed.book(Ebook e, {bool audioToo = false}) {
    final health = SourceHealth();
    List<Stream<List<AddonSource>>> jobs(String type) => Addons.sourceJobs(type, (a) => sourceIdFor(a, e), e.title, e.author, health: health);
    return SourceFeed([...jobs('ebook'), if (audioToo) ...jobs('audiobook')], health: health, audioJobs: audioToo ? null : () => jobs('audiobook'))
      .._again = () => [...jobs('ebook'), ...jobs('audiobook')];
  }

  // Results of the last few books opened from Search, so closing and reopening one doesn't search again.
  static final _recent = <String, SourceFeed>{};
  static SourceFeed cachedFor(String key, Ebook e, {bool audioToo = false}) {
    var f = _recent.remove(key);
    // One that came back with nothing is worth asking again (the PC may have been off).
    if (f == null || (f.pending == 0 && f._all.isEmpty)) f = SourceFeed.book(e, audioToo: audioToo);
    _recent[key] = f;
    if (_recent.length > 12) _recent.remove(_recent.keys.first);
    if (audioToo) f.askAudio();
    return f;
  }

  void askAudio() {
    final m = _more;
    _more = null;
    if (m == null) return;
    m().forEach(_listen);
    // Asked while a page is being drawn: tell it afterwards.
    scheduleMicrotask(notifyListeners);
  }

  void _listen(Stream<List<AddonSource>> j) {
    pending++;
    _asked++;
    var done = false;
    late final StreamSubscription<List<AddonSource>> sub;
    Timer? limit;
    void finish() {
      if (done) return;
      done = true;
      limit?.cancel();
      pending--;
      notifyListeners();
    }

    sub = j.listen((l) {
      if (l.isEmpty) return notifyListeners(); // only news about the indexers
      _all.addAll(l);
      _rerank();
      _checkCached(l);
    }, onError: (_) {
      _errors++;
      finish();
    }, onDone: finish, cancelOnError: true);
    // Slow indexers get most of two minutes; whatever was sent by then stays.
    limit = Timer(const Duration(seconds: 110), () {
      sub.cancel();
      finish();
    });
  }

  void _checkCached(List<AddonSource> l) {
    final key = Store.apiKey;
    final hashes = l.where((s) => s.toTorBox && s.infoHash.isNotEmpty && _checked.add(s.infoHash)).map((s) => s.infoHash).toSet();
    if (key.isEmpty || hashes.isEmpty) return;
    TorBox.cached(key, hashes).timeout(const Duration(seconds: 15)).then((c) {
      if (c.isEmpty) return;
      _cached.addAll(c);
      _rerank();
    }).catchError((_) {});
  }

  void _rerank() {
    final r = rankWith(_all, _cached, _owned);
    good = r.$1;
    slow = r.$2;
    notifyListeners();
  }
}

/// Every copy found for a book. Hidden when no addon offers sources.
Widget addonSourcesSection(BuildContext context, SourceFeed? feed,
    {required String title, required String author, required String cover, DateTime? notOutUntil, bool audioOnly = false, bool startAudio = false, int pages = 0}) {
  if (feed == null) return const SizedBox.shrink();
  return CopiesPanel(feed, title: title, author: author, cover: cover, notOutUntil: notOutUntil, audioOnly: audioOnly, startAudio: startAudio, pages: pages);
}

/// The copies of one book: ebooks and audiobooks apart, filters that narrow the list, and the quickest copies first.
class CopiesPanel extends StatefulWidget {
  final SourceFeed feed;
  final String title, author, cover;
  final DateTime? notOutUntil;

  /// Only audiobook copies ("Find the audiobook").
  final bool audioOnly;
  final bool startAudio;
  final int pages; // of the printed book, 0 when unknown
  const CopiesPanel(this.feed,
      {super.key, required this.title, required this.author, required this.cover, this.notOutUntil, this.audioOnly = false, this.startAudio = false, this.pages = 0});
  @override
  State<CopiesPanel> createState() => _CopiesPanelState();
}

class _CopiesPanelState extends State<CopiesPanel> {
  static const _step = 8;
  late bool audio = widget.audioOnly || widget.startAudio || widget.feed.audio;
  int via = 0; // 0 all, 1 torrents, 2 usenet
  String source = '', format = '';
  bool ready = false, showPlaces = false;
  int show = _step;

  @override
  void initState() {
    super.initState();
    if (audio) widget.feed.askAudio();
  }

  void _set(VoidCallback f) => setState(() {
        f();
        show = _step;
      });

  bool _isReady(RankedSource r) => r.speed == Speed.owned || r.speed == Speed.instant;
  static String _fmt(AddonSource s, bool audioPage) => _plainFormat(_kindOf(s, audioPage).$2);

  bool _passes(RankedSource r, {bool bySource = true, bool byFormat = true}) {
    final s = r.src;
    if (via == 1 && !s.toTorBox) return false;
    if (via == 2 && !s.usenet) return false;
    if (ready && !_isReady(r)) return false;
    if (bySource && source.isNotEmpty && !r.from.contains(source)) return false;
    if (byFormat && format.isNotEmpty && _fmt(s, widget.feed.audio) != (format == '?' ? '' : format)) return false;
    return true;
  }

  Widget _menu(String name, String value, List<(String, String)> options, ValueChanged<String> onPick) {
    final on = options.isNotEmpty && value != options.first.$1;
    final label = options.where((o) => o.$1 == value).firstOrNull?.$2 ?? value;
    return PopupMenuButton<String>(
      tooltip: name,
      onSelected: onPick,
      itemBuilder: (_) => [
        for (final o in options)
          PopupMenuItem(
            value: o.$1,
            child: Row(children: [
              Expanded(child: Text(o.$2, style: TextStyle(color: o.$1 == value ? C.accent : C.text, fontWeight: o.$1 == value ? FontWeight.w700 : FontWeight.w400))),
              if (o.$1 == value) const Icon(Icons.check, size: 18, color: C.accent),
            ]),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(color: on ? C.accentDim : C.bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: on ? C.accent : C.stroke)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$name  ', style: const TextStyle(color: C.muted, fontSize: 13)),
          ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? C.accent : C.text, fontSize: 13, fontWeight: FontWeight.w600))),
          const Icon(Icons.unfold_more, size: 16, color: C.muted),
        ]),
      ),
    );
  }

  Widget _places(SourceHealth h) {
    Widget line(String what, List<String> names, Color c) => names.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(margin: const EdgeInsets.only(top: 5, right: 8), width: 7, height: 7, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
              Expanded(child: Text('$what: ${names.map((n) => n.replaceFirst(RegExp(r'^(Prowlarr|Jackett)( \u00b7)? '), '')).join(', ')}', style: const TextStyle(color: C.muted, fontSize: 12.5, height: 1.4))),
            ]),
          );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => showPlaces = !showPlaces),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            AnimatedRotation(turns: showPlaces ? 0.25 : 0, duration: const Duration(milliseconds: 160), child: const Icon(Icons.chevron_right, size: 18, color: C.muted)),
            const SizedBox(width: 2),
            Expanded(
              child: Text(
                  ['Search sources (${h.total})', if (h.waiting.isNotEmpty) '${h.waiting.length} still looking', if (h.unavailable > 0) '${h.unavailable} unavailable'].join('  ·  '),
                  style: const TextStyle(color: C.muted, fontSize: 13)),
            ),
          ]),
        ),
      ),
      if (showPlaces)
        Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            line('Answered', h.answered, C.accent),
            line('Still looking', h.waiting, C.blue),
            line('Too slow', h.slow, C.amber),
            line('Not working', h.failed, C.red),
          ]),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.feed,
        builder: (context, _) {
          final f = widget.feed;
          final all = [...f.good, ...f.slow];
          final audios = all.where((r) => _kindOf(r.src, f.audio).$1).toList();
          final texts = all.where((r) => !_kindOf(r.src, f.audio).$1).toList();
          final mine = audio ? audios : texts;
          final other = audio ? texts : audios;
          final list = mine.where(_passes).toList();
          final waiting = f.pending > 0;
          final filtered = via != 0 || ready || source.isNotEmpty || format.isNotEmpty;

          final sources = <String, int>{}, formats = <String, int>{};
          for (final r in mine) {
            if (_passes(r, bySource: false)) {
              for (final n in r.from) {
                sources[n] = (sources[n] ?? 0) + 1;
              }
            }
            if (_passes(r, byFormat: false)) {
              final k = _fmt(r.src, f.audio);
              formats[k.isEmpty ? '?' : k] = (formats[k.isEmpty ? '?' : k] ?? 0) + 1;
            }
          }
          final byCount = sources.keys.toList()..sort((a, b) => sources[b]!.compareTo(sources[a]!));
          final head = <Widget>[
            if (!widget.audioOnly) ...[
              Segments(
                ['Ebook  ${texts.length}', 'Audiobook  ${audios.length}'],
                audio ? 1 : 0,
                (i) {
                  if (i == 1) f.askAudio();
                  _set(() {
                    audio = i == 1;
                    source = format = '';
                  });
                },
                icons: const [Icons.menu_book, Icons.headphones],
              ),
              const SizedBox(height: 12),
            ],
            if (mine.isNotEmpty || filtered)
              Wrap(spacing: 8, runSpacing: 8, children: [
                pickChip('Cached on TorBox', ready, () => _set(() => ready = !ready), icon: Icons.bolt),
                if (mine.any((r) => r.src.usenet) || via != 0)
                  _menu('Show', '$via', const [('0', 'All'), ('1', 'Torrents'), ('2', 'Usenet')], (v) => _set(() => via = int.parse(v))),
                if (formats.length > 1 || format.isNotEmpty)
                  _menu('Format', format, [('', 'All'), for (final k in formats.keys) (k, '${k == '?' ? 'Not stated' : k}  (${formats[k]})')], (v) => _set(() => format = v)),
                if (sources.length > 1 || source.isNotEmpty)
                  _menu('Source', source, [('', 'Any'), for (final k in byCount) (k, '$k  (${sources[k]})')], (v) => _set(() => source = v)),
              ]),
            if (f.health.total > 0) Padding(padding: const EdgeInsets.only(top: 6), child: _places(f.health)),
          ];

          final Widget body;
          if (list.isEmpty && waiting && !(filtered && mine.isNotEmpty)) {
            body = Column(children: [for (var i = 0; i < 3; i++) const _CopySkeleton()]);
          } else if (list.isEmpty) {
            final soon = widget.notOutUntil;
            final kind = audio ? 'audiobook' : 'ebook';
            body = Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                    filtered && mine.isNotEmpty
                        ? 'No copies match these filters.'
                        : soon != null
                            ? "This book isn't out until ${AppleBooks.niceDate(soon)}, so there are no copies yet."
                            : f.unreachable
                                ? "Couldn't reach your addon. Check that your PC is on, the addon is running, and this phone is on the same Wi-Fi."
                                : 'No $kind copies found. Your sources don\'t have one right now.',
                    style: const TextStyle(color: C.muted, height: 1.4)),
                if (filtered && mine.isNotEmpty)
                  TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero),
                      onPressed: () => _set(() {
                            via = 0;
                            ready = false;
                            source = format = '';
                          }),
                      child: const Text('Clear filters'))
                else if (f.unreachable && f._again != null)
                  Padding(padding: const EdgeInsets.only(top: 12), child: PillButton('Try again', icon: Icons.refresh, onTap: f.retry))
                else if (other.isNotEmpty && !widget.audioOnly)
                  TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero),
                      onPressed: () => _set(() {
                            audio = !audio;
                            if (audio) f.askAudio();
                          }),
                      child: Text('See ${other.length} ${audio ? 'ebook' : 'audiobook'} ${other.length == 1 ? 'copy' : 'copies'}')),
              ]),
            );
          } else {
            body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var i = 0; i < list.length && i < show; i++)
                CopyCard(list[i], key: ValueKey('${list[i].src.url}|${list[i].src.infoHash}'), title: widget.title, author: widget.author, cover: widget.cover, best: i == 0 && !filtered && list[i].speed != Speed.slow, audioPage: f.audio, pages: widget.pages),
              if (list.length > show)
                Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: PillButton('Show more (${list.length - show} remaining)', onTap: () => setState(() => show += 12))),
              if (waiting)
                const Padding(
                  padding: EdgeInsets.only(top: 12, bottom: 4),
                  child: Row(children: [
                    SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    SizedBox(width: 10),
                    Expanded(child: Text('Still looking. More copies may show up.', style: TextStyle(color: C.muted, fontSize: 13))),
                  ]),
                ),
            ]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...head, const SizedBox(height: 4), body]);
        },
      );
}

class _CopySkeleton extends StatelessWidget {
  const _CopySkeleton();
  @override
  Widget build(BuildContext context) {
    Widget line(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(6)));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        line(230, 14),
        const SizedBox(height: 10),
        Row(children: [line(76, 22), const SizedBox(width: 6), line(56, 22), const SizedBox(width: 6), line(64, 22)]),
      ]),
    );
  }
}

/// How soon a copy will be readable, in a word.
(String, Color, Color, IconData) _speedLabel(RankedSource r) => switch (r.speed) {
      Speed.owned || Speed.instant => ('Ready now', C.accent, Colors.black, Icons.bolt),
      Speed.usenet || Speed.fast => ('Quick', const Color(0xFF1D4A3A), const Color(0xFF7FE3BC), Icons.speed),
      Speed.ok => ('Medium', const Color(0xFF453512), C.amber, Icons.speed),
      Speed.slow => ('Slow', const Color(0xFF4A2226), C.red, Icons.hourglass_bottom),
    };

String _note(RankedSource r) => switch (r.speed) {
      Speed.owned => 'Already finished in your TorBox, downloads to this phone now',
      Speed.instant => r.src.toTorBox ? 'TorBox already has it, so it downloads to this phone right away' : _sourceNote(r.src),
      Speed.slow => 'TorBox may take a long time to get this, or never finish',
      Speed.usenet => 'Sends to your TorBox Usenet, then downloads to this phone',
      _ => _sourceNote(r.src),
    };

/// Audiobook or ebook, plus the file type when it can be told (e.g. M4B, EPUB, Pack).
/// Every copy gets one: with no clue in its name, its size decides, then what kind of book page this is.
(bool, String) _kindOf(AddonSource s, bool audioPage) {
  final text = '${s.detail} ${s.name}';
  final f = (s.format.isNotEmpty ? s.format : _guessFormat(text)).toUpperCase();
  final explicit = RegExp(r'\b(pack|box\s*set)\b|\b\d+\s*-\s*\d+\b|\bbooks?\s*\d+\s*(-|to)\s*\d+', caseSensitive: false).hasMatch(text);
  final tiny = !explicit && (s.size ?? 0) > 0 && (s.size ?? 0) < 1200000 && s.kind != 'audio'; // vague words ("collection") on a file too small to hold several books
  final pack = !tiny && RegExp(r'\b(pack|collection|complete|series|trilogy|saga|omnibus|box\s*set|books?\s*\d+\s*(-|to|–)\s*\d+|\d+\s*(books|epubs|novels|tomos))\b', caseSensitive: false).hasMatch(text);
  String label(String fmt) => [if (fmt.isNotEmpty) fmt, if (pack) 'Pack'].join('  ·  ');
  if (s.kind == 'audio' || f == 'M4B' || f == 'MP3' || f == 'AUDIO' ||
      RegExp(r'\b(audiobooks?|unabridged|narrated|read by)\b', caseSensitive: false).hasMatch(text)) {
    return (true, label(f == 'M4B' || f == 'MP3' ? f : ''));
  }
  if (s.kind == 'epub' || s.kind == 'html' || const {'EPUB', 'PDF', 'KINDLE', 'COMIC'}.contains(f) ||
      RegExp(r'\b(ebooks?|e-books?|novel)\b', caseSensitive: false).hasMatch(text)) {
    final fmt = f == 'KINDLE' ? 'Kindle' : f == 'COMIC' ? 'Comic' : (s.kind == 'html' && f.isEmpty ? 'Web' : f);
    return (false, label(fmt));
  }
  // No clue in the name: book files are small, audiobooks are big.
  final size = s.size;
  if (size != null && size > 0) return (size > 120e6, label(''));
  return (audioPage, label(''));
}

String _plainFormat(String kind) => kind.replaceAll(RegExp(r'\s*·?\s*Pack\s*$'), '').replaceAll(RegExp(r'^Pack$'), '').trim();

String copySize(int? bytes) => bytes == null || bytes <= 0
    ? ''
    : bytes >= 1000000000
        ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
        : bytes >= 1000000
            ? '${(bytes / 1e6).toStringAsFixed(bytes >= 10000000 ? 0 : 1)} MB'
            : '${math.max(1, (bytes / 1e3).round())} KB';

/// The labels of a copy: how quick it is, whether TorBox has it, its format, how it comes, and where it was found.
Widget _tags(RankedSource r, bool audioPage) {
  final s = r.src;
  final (isAudio, kind) = _kindOf(s, audioPage);
  final fmt = _plainFormat(kind);
  final (speed, bg, fg, icon) = _speedLabel(r);
  final text = '${s.detail} ${s.name}'.toLowerCase();
  // Kindle files go by several extensions: show the one the name gives.
  final ext = RegExp(r'\b(azw3|azw|mobi|kfx|prc)\b').firstMatch(text)?.group(1)?.toUpperCase();
  final color = switch (fmt) {
    'EPUB' => const Color(0xFF1F6B45),
    'PDF' => const Color(0xFF8A3B2E),
    'Kindle' => const Color(0xFF7A5C16),
    'Comic' => const Color(0xFF7A3A78),
    'M4B' || 'MP3' => const Color(0xFF4A3478),
    'Web' => const Color(0xFF2F5F7A),
    _ => C.card,
  };
  final narrator = isAudio ? narratorOf(s.release) : '';
  final length = isAudio ? abridgedOf(s.release) : '';
  return Wrap(spacing: 6, runSpacing: 6, children: [
    tag(speed, bg: bg, fg: fg, icon: icon),
    if (r.speed == Speed.owned) tag('In your TorBox', bg: C.accentDim, fg: C.accent, icon: Icons.cloud_done_outlined),
    if (r.speed == Speed.instant && s.toTorBox) tag('Cached on TorBox', bg: C.accentDim, fg: C.accent, icon: Icons.cloud_done_outlined),
    tag(fmt.isEmpty ? 'Format not stated' : (fmt == 'Kindle' && ext != null ? 'Kindle · $ext' : fmt), bg: color, fg: fmt.isEmpty ? C.muted : Colors.white),
    if (kind.contains('Pack')) tag('Series pack', bg: const Color(0xFFE8A33D), fg: Colors.black, icon: Icons.library_books),
    tag(s.usenet ? 'Usenet' : (s.toTorBox ? 'Torrent' : 'Direct'), fg: C.muted),
    for (final n in r.from.take(3)) tag(n, fg: C.blue, icon: Icons.travel_explore),
    if (length.isNotEmpty) tag(length, fg: length == 'Abridged' ? C.amber : C.muted),
    if (narrator.isNotEmpty) tag(narrator, fg: C.purple, icon: Icons.mic_none),
  ]);
}

/// A link to this copy that's safe to share: a magnet, never a link that holds the addon's secret address.
String copyLink(AddonSource s) => s.infoHash.isNotEmpty ? 'magnet:?xt=urn:btih:${s.infoHash}&dn=${Uri.encodeComponent(s.release)}' : (s.url.startsWith('magnet:') ? s.url : '');

class CopyCard extends StatelessWidget {
  final RankedSource r;
  final String title, author, cover;
  final bool best, audioPage;
  final int pages;
  const CopyCard(this.r, {super.key, required this.title, required this.author, required this.cover, this.best = false, this.audioPage = false, this.pages = 0});

  @override
  Widget build(BuildContext context) {
    final s = r.src;
    final pack = _kindOf(s, audioPage).$2.contains('Pack');
    final link = copyLink(s);
    final facts = [
      copySize(s.size),
      if (s.seeders != null) '${s.seeders} ${s.usenet ? 'grabs' : s.seeders == 1 ? 'seeder' : 'seeders'}',
    ].where((x) => x.isNotEmpty).join('  ·  ');
    void open() => showSourceSheet(context, r, title, author, cover, audioPage, pages: pages);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: best ? C.accentDim : C.bg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: best ? const Color(0xFF2A7D5E) : C.stroke)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 12, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.release, style: const TextStyle(color: C.text, fontSize: 14.5, height: 1.35, fontWeight: FontWeight.w600)),
              const SizedBox(height: 9),
              _tags(r, audioPage),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: Text(facts, style: const TextStyle(color: C.muted, fontSize: 13))),
                if (link.isNotEmpty)
                  IconButton(
                    tooltip: 'Copy link',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy, size: 18, color: C.muted),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: link));
                      if (context.mounted) toast(context, 'Link copied');
                    },
                  ),
                const SizedBox(width: 4),
                SizedBox(
                  height: 38,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: best ? C.accent : C.card,
                      foregroundColor: best ? Colors.black : C.accent,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                    ),
                    icon: Icon(s.kind == 'audio' ? Icons.play_arrow : s.kind == 'html' ? Icons.menu_book : (pack ? Icons.checklist : Icons.download), size: 18),
                    label: Text(s.kind == 'audio' ? 'Play' : s.kind == 'html' ? 'Read' : (pack ? 'Choose' : 'Get')),
                    // One book: straight to the download. A series pack opens the details box first, so you pick the books.
                    onPressed: pack ? open : () => useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The box that opens when a copy is tapped: the full name and every detail, so you can tell if it's the right file
/// before anything downloads.
Future<void> showSourceSheet(BuildContext context, RankedSource r, String title, String author, String cover, bool audioPage, {int pages = 0}) {
  final s = r.src;
  final kind = _kindOf(s, audioPage);
  final isPack = kind.$2.contains('Pack');
  final fmt = _plainFormat(kind.$2);

  Widget row(String k, String v) => v.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 104, child: Text(k, style: const TextStyle(color: C.muted, fontSize: 14))),
            Expanded(child: Text(v, style: const TextStyle(color: C.text, fontSize: 14))),
          ]),
        );

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (c) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (c, scroll) => ListView(controller: scroll, padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.of(c).padding.bottom), children: [
        sheetHead(''),
        const SizedBox(height: 18),
        SelectableText(s.release, style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 12),
        _tags(r, audioPage),
        const SizedBox(height: 14),
        Text(_note(r), style: const TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
        if (isPack)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                "This is a series pack. As soon as TorBox has its files, you'll get a list of the books inside and pick which ones to keep.",
                style: TextStyle(color: C.amber, fontSize: 14, height: 1.4)),
          ),
        const SizedBox(height: 16),
        PillButton(isPack ? 'Choose books' : (s.kind == 'audio' ? 'Play' : s.kind == 'html' ? 'Read' : 'Get this copy'), primary: true, onTap: () {
          Navigator.pop(c);
          useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId);
        }),
        const SizedBox(height: 14),
        const Divider(),
        row('Looking for', author.isEmpty ? title : '$title by $author'),
        row('Type', kind.$1 ? 'Audiobook' : 'Ebook'),
        row('Format', fmt.isNotEmpty ? fmt : 'Not stated'),
        row('Size', copySize(s.size)),
        row(s.usenet ? 'Grabs' : 'Seeders', s.seeders == null ? '' : '${s.seeders}'),
        row('Pages', pages > 0 && !kind.$1 && !isPack ? 'About $pages in the printed book' : ''),
        row('Found on', r.from.join(', ')),
        row('Addon', s.addon.name),
        if (s.detail.isNotEmpty) row('Details', s.detail),
      ]),
    ),
  );
}

int _stableId(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return 1700000000 + h % 300000000;
}

Future<void> useSource(BuildContext context, AddonSource s, {required String title, required String author, required String cover, int? ownedId}) async {
  switch (s.kind) {
    case 'epub':
      return addAndOpen(context, () async => Importer.importBytes(await Net.bytes(s.url), '$title.epub'), 'Downloading…');
    case 'html':
      return openReader(context, Ebook(_stableId('html:${s.url}'), title, author, cover, s.url));
    case 'audio':
      if (s.chapters.isEmpty) return toast(context, 'That source has no chapters');
      final b = Book('addon:${s.addon.id}:${_stableId(s.url + s.chapters.first.url)}', title, author);
      await Audio.play(b, s.chapters, 0, 0);
      if (context.mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
      return;
    case 'magnet':
    case 'torrent':
      if (ownedId != null) return _fromOwned(context, ownedId);
      return _viaTorBox(context, s, title);
    case 'nzb':
      return _viaTorBoxUsenet(context, s, title);
    default:
      toast(context, "Bad Wolf doesn't know how to open a '${s.kind}' source");
  }
}

// ---------- magnet / torrent: TorBox, then this phone ----------

Future<void> _viaTorBox(BuildContext context, AddonSource s, String title) async {
  final key = Store.apiKey;
  if (key.isEmpty) return toast(context, 'Add your TorBox key first: open the menu, then TorBox');
  toast(context, 'Sending to TorBox…');
  int? id;
  try {
    id = s.kind == 'magnet' ? await TorBox.addMagnet(key, s.url) : await TorBox.addTorrentFile(key, await Net.bytes(s.url), title);
  } catch (x) {
    if (context.mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
    return;
  }
  refreshApp();
  if (!context.mounted) return;
  id ??= await _findSent('torrents', title);
  if (id == null) {
    if (context.mounted) toast(context, 'Sent. You can watch it in Downloads.');
    return;
  }
  if (!context.mounted) return;
  final files = await showDialog<List<TbFile>>(context: context, barrierDismissible: false, builder: (_) => _TorBoxWait(id!));
  if (files == null || !context.mounted) return; // still downloading; it stays in TorBox
  await _openFromTorBox(context, id, files);
}

// ---------- nzb: TorBox's Usenet downloader, then this phone ----------
// The addon fetches the NZB on the user's computer (so their indexer key never leaves it); TorBox does the downloading.

Future<void> _viaTorBoxUsenet(BuildContext context, AddonSource s, String title) async {
  final key = Store.apiKey;
  if (key.isEmpty) return toast(context, 'Add your TorBox key first: open the menu, then TorBox');
  toast(context, 'Sending to TorBox Usenet…');
  int? id;
  try {
    final r = await Net.client.get(Uri.parse(s.url), headers: Net.ua).timeout(const Duration(seconds: 45));
    if (r.statusCode >= 400) {
      // The addon says why (indexer limit reached, wrong key...), so pass that on.
      var why = 'HTTP ${r.statusCode}';
      try {
        why = (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['error']?.toString() ?? why;
      } catch (_) {}
      throw Exception("Couldn't get the NZB from your indexer: $why");
    }
    final nzb = r.bodyBytes;
    id = await TorBox.addNzbFile(key, nzb, title);
  } catch (x) {
    final why = x.toString().replaceFirst('Exception: ', '');
    if (context.mounted) {
      toast(context, RegExp(r'plan|pro|upgrade|permission', caseSensitive: false).hasMatch(why)
          ? 'TorBox: Usenet needs a TorBox plan that includes it ($why)'
          : 'TorBox Usenet: $why');
    }
    return;
  }
  refreshApp();
  if (!context.mounted) return;
  id ??= await _findSent('usenet', title);
  if (id == null) {
    if (context.mounted) toast(context, 'Sent. You can watch it in Downloads.');
    return;
  }
  if (!context.mounted) return;
  final files = await showDialog<List<TbFile>>(context: context, barrierDismissible: false, builder: (_) => _TorBoxWait(id!, kind: 'usenet'));
  if (files == null || !context.mounted) return; // still downloading; it stays in TorBox
  await _openFromTorBox(context, id, files, kind: 'usenet');
}

/// TorBox sometimes accepts a download without saying its id (it was queued, or already there). Find it in the list:
/// the newest one of that kind added in the last 15 minutes whose name shares the book's words.
Future<int?> _findSent(String kind, String title) async {
  final want = Meta.words(title).where((w) => w.length > 2).toSet();
  if (want.isEmpty) return null;
  for (var i = 0; i < 4; i++) {
    try {
      for (final d in await TorBox.downloads(Store.apiKey, refresh: true)) {
        if (d.kind != kind) continue;
        final at = DateTime.tryParse(d.created);
        if (at != null && DateTime.now().difference(at).inMinutes > 15) continue;
        final have = Meta.words(d.name).toSet();
        if (want.where(have.contains).length >= (want.length * 0.6).ceil()) return d.id;
      }
    } catch (_) {}
    await Future.delayed(const Duration(seconds: 3));
  }
  return null;
}

// Already finished in the user's TorBox: skip adding it again and go straight to the files.
Future<void> _fromOwned(BuildContext context, int id) async {
  try {
    final t = await TorBox.torrent(Store.apiKey, id);
    if (!context.mounted) return;
    await _openFromTorBox(context, id, t.$4);
  } catch (x) {
    if (context.mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
  }
}

bool _isBook(String name) => RegExp(r'\.(epub|pdf|cbz|mobi|azw3?|prc|txt|html?)$', caseSensitive: false).hasMatch(name);

int _bookRank(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.epub')) return 0;
  if (n.endsWith('.pdf')) return 1;
  if (RegExp(r'\.(azw3|mobi|azw|prc)$').hasMatch(n)) return 2;
  if (n.endsWith('.cbz')) return 3;
  return 4;
}

Future<void> _openFromTorBox(BuildContext context, int id, List<TbFile> files, {String kind = 'torrents'}) async {
  final key = Store.apiKey;
  final books = files.where((f) => _isBook(f.name)).toList()..sort((a, b) => _bookRank(a.name).compareTo(_bookRank(b.name)));
  final audio = files.where((f) => isAudio(f.name)).toList();

  if (books.isEmpty && audio.isNotEmpty) {
    final name = files.first.downloadName;
    // A download with several audiobooks in it: show them, let the user pick, and add each as its own audiobook.
    final groups = TorBox.groupAudio(audio);
    if (groups.length >= 2) {
      final have = {for (final b in Store.library()) b.id};
      final items = [
        for (var i = 0; i < groups.length; i++)
          PackBook(TbFile(kind, id, name, i, groups[i].name), groups[i].name, have.contains('tbx:$kind:$id:f$i')),
      ];
      final chosen = await pickPackBooks(context, items, name, audio: true);
      if (chosen == null || chosen.isEmpty || !context.mounted) return;
      for (final c in chosen) {
        Store.addBook(Book('tbx:$kind:$id:f${c.fileId}', c.name, 'In your TorBox'));
      }
      refreshApp();
      () async {
        for (final c in chosen) {
          await fillAudiobook(Book('tbx:$kind:$id:f${c.fileId}', c.name, 'In your TorBox'));
        }
        refreshApp();
      }();
      toast(context, 'Added ${chosen.length} audiobooks to your library');
      openItem(context, Item.a(Book('tbx:$kind:$id:f${chosen.first.fileId}', chosen.first.name, 'In your TorBox')));
      return;
    }
    openItem(context, Item.a(Book('tbx:$kind:$id', name, 'In your TorBox')));
    return;
  }
  if (books.isEmpty) {
    final archive = files.any((f) => RegExp(r'\.(zip|rar|7z|tar|gz)$', caseSensitive: false).hasMatch(f.name));
    if (archive) {
      toast(context, "The books are inside a .zip or .rar archive, which Bad Wolf can't unpack yet. Pick another source.");
      return;
    }
    final kfx = files.any((f) => RegExp(r'\.kfx$', caseSensitive: false).hasMatch(f.name));
    toast(context, kfx ? "TorBox has it, but only as a Kindle KFX file, which Bad Wolf can't open. Pick another source." : 'TorBox has it, but there is no book file inside.');
    return;
  }

  // Anything that holds more than one book (separate files, versions, or whole-series files): one picker, split properly.
  if (isPackDownload(books, files.first.downloadName)) {
    await addSmartPack(context, kind, id, books, files.first.downloadName);
    return;
  }
  final pick = splitPack(books).isNotEmpty ? splitPack(books).first.file : books.first;
  if (!context.mounted) return;
  await addAndOpen(context, () async => Importer.importBytes(await Net.bytes(TorBox.fileUrl(key, kind, id, pick.fileId)), pick.name),
      'Downloading from TorBox…');
}

/// Watches one torrent in TorBox. Closes with its files when it's ready, or with null if the reader stops waiting.
class _TorBoxWait extends StatefulWidget {
  final int id;
  final String kind; // 'torrents' or 'usenet'
  const _TorBoxWait(this.id, {this.kind = 'torrents'});
  @override
  State<_TorBoxWait> createState() => _TorBoxWaitState();
}

class _TorBoxWaitState extends State<_TorBoxWait> {
  Timer? timer;
  double progress = 0;
  String name = '';
  String? error;
  int checks = 0;
  int emptyChecks = 0;

  @override
  void initState() {
    super.initState();
    _check();
    timer = Timer.periodic(const Duration(seconds: 4), (_) => _check());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  bool _busy = false;

  Future<void> _check() async {
    if (_busy) return;
    _busy = true;
    try {
      final t = await TorBox.torrent(Store.apiKey, widget.id, kind: widget.kind);
      if (!mounted) return;
      checks++;
      if (t.$1 && t.$4.isNotEmpty) {
        timer?.cancel();
        Navigator.of(context).pop(t.$4);
        return;
      }
      // Finished but TorBox lists no files (it can take a moment): after a few looks, say so instead of waiting forever.
      if (t.$1 && ++emptyChecks >= 4) {
        timer?.cancel();
        Navigator.of(context).pop(<TbFile>[]);
        return;
      }
      setState(() {
        progress = t.$2;
        name = t.$3;
        error = null;
      });
    } catch (x) {
      // TorBox can take a moment to list a torrent it just accepted.
      if (mounted && ++checks > 3) setState(() => error = x.toString().replaceFirst('Exception: ', ''));
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: C.panel,
        title: const Text('Getting it from TorBox', style: TextStyle(color: Colors.white)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (name.isNotEmpty) Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted)),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: progress > 0 ? progress.clamp(0.0, 1.0).toDouble() : null),
          const SizedBox(height: 8),
          Text(progress > 0 ? '${(progress * 100).round()}%' : 'Waiting for TorBox…', style: const TextStyle(color: Colors.white)),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.red))),
          const SizedBox(height: 8),
          const Text('Most books are ready in seconds. If not, you can leave this; it keeps going in TorBox and shows in Downloads.',
              style: TextStyle(color: C.muted, fontSize: 12)),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              timer?.cancel();
              toast(context, 'Still downloading in TorBox. You can watch it in Downloads.');
              Navigator.of(context).pop();
            },
            child: const Text('Leave it in TorBox'),
          ),
        ],
      );
}
