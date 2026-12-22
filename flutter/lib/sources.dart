import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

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
  const RankedSource(this.src, this.speed, this.score, {this.ownedId});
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
  final seen = <String>{};
  for (final s in list) {
    // The same torrent from two indexers: keep the first (they're identical once in TorBox).
    if (s.infoHash.isNotEmpty && !seen.add(s.infoHash)) continue;
    final pen = _formatPenalty(s);
    if (s.usenet) {
      // Usenet doesn't depend on seeders and is usually quick: above any torrent TorBox still has to fetch,
      // below copies that are already in (or cached by) TorBox, which are ready right away.
      good.add(RankedSource(s, Speed.usenet, 90 - pen));
    } else if (!s.toTorBox) {
      good.add(RankedSource(s, Speed.instant, 100 - pen));
    } else if (owned.containsKey(s.infoHash)) {
      good.add(RankedSource(s, Speed.owned, 120 - pen, ownedId: owned[s.infoHash]));
    } else if (cached.contains(s.infoHash)) {
      good.add(RankedSource(s, Speed.instant, 100 - pen));
    } else {
      final seeds = s.seeders;
      final score = s.score ?? ((math.log(math.min(seeds ?? 0, 30) + 1) / math.ln2) * 10 - pen);
      final speed = seeds == null ? Speed.ok : seeds >= 15 ? Speed.fast : seeds >= minSeeders ? Speed.ok : Speed.slow;
      (speed == Speed.slow ? slow : good).add(RankedSource(s, speed, score));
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
  int pending;
  List<RankedSource> good = const [], slow = const [];

  /// True on an audiobook's page: copies that give no other clue are taken to be audiobooks.
  final bool audio;

  SourceFeed(List<Stream<List<AddonSource>>> jobs, {this.audio = false}) : pending = jobs.length {
    final key = Store.apiKey;
    if (key.isNotEmpty) {
      TorBox.ownedReady(key).timeout(const Duration(seconds: 15)).then((o) {
        _owned = o;
        _rerank();
      }).catchError((_) {});
    }
    for (final j in jobs) {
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
        _all.addAll(l);
        _rerank();
        _checkCached(l);
      }, onError: (_) => finish(), onDone: finish, cancelOnError: true);
      // An addon gets a minute in all; whatever it sent by then stays.
      limit = Timer(const Duration(seconds: 60), () {
        sub.cancel();
        finish();
      });
    }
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

/// A section of source cards, quickest first. Hidden when no addon offers sources, or none came back.
Widget addonSourcesSection(BuildContext context, SourceFeed? feed,
    {required String title, required String author, required String cover, DateTime? notOutUntil, bool audioOnly = false}) {
  if (feed == null) return const SizedBox.shrink();
  return _SourcesSection(feed, title, author, cover, notOutUntil, audioOnly);
}

class _SourcesSection extends StatefulWidget {
  final SourceFeed feed;
  final String title, author, cover;
  final DateTime? notOutUntil;
  /// Only audiobook copies whose name matches the title (for "Find the audiobook" on an ebook's page).
  final bool audioOnly;
  const _SourcesSection(this.feed, this.title, this.author, this.cover, this.notOutUntil, [this.audioOnly = false]);
  @override
  State<_SourcesSection> createState() => _SourcesSectionState();
}

class _SourcesSectionState extends State<_SourcesSection> {
  bool showSlow = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.feed,
        builder: (context, _) {
          final f = widget.feed;
          // Same search as a book's own page; here only the audiobook copies are kept (series packs too).
          bool keep(RankedSource r) => !widget.audioOnly || _kindOf(r.src, false).$1;
          final good = f.good.where(keep).toList();
          final slow = f.slow.where(keep).toList();
          final hidden = f.good.length + f.slow.length - good.length - slow.length;
          final hiddenNote = widget.audioOnly && hidden > 0
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('$hidden ebook cop${hidden == 1 ? 'y' : 'ies'} hidden.', style: const TextStyle(color: C.muted, fontSize: 13)),
                )
              : const SizedBox.shrink();
          final waiting = f.pending > 0;
          if (good.isEmpty && slow.isEmpty && waiting) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Row(children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 10),
                Expanded(child: Text('Asking your addons…', style: TextStyle(color: C.muted))),
              ]),
            );
          }
          if (good.isEmpty && slow.isEmpty) {
            final soon = widget.notOutUntil;
            return Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [
                  Icon(Icons.extension, color: Colors.white, size: 20),
                  SizedBox(width: 8),
                  Text('From your addons', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 8),
                Text(
                    soon != null
                        ? "This book isn't out until ${AppleBooks.niceDate(soon)}, so there are no copies yet. Check back after it's released."
                        : "Your addons didn't find this book. Your indexers don't have a copy right now.",
                    style: const TextStyle(color: C.muted)),
                hiddenNote,
              ]),
            );
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Padding(
              padding: EdgeInsets.only(top: 14, bottom: 8),
              child: Row(children: [
                Icon(Icons.extension, color: Colors.white, size: 20),
                SizedBox(width: 8),
                Text('From your addons', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              ]),
            ),
            hiddenNote,
            if (good.isEmpty && !waiting)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text('Only slow copies were found (few seeders). They may take a long time or never finish.', style: TextStyle(color: C.muted)),
              ),
            for (var i = 0; i < good.length; i++) _sourceCard(context, good[i], widget.title, widget.author, widget.cover, best: i == 0, audioPage: f.audio),
            if (slow.isNotEmpty)
              TextButton(
                onPressed: () => setState(() => showSlow = !showSlow),
                child: Text(showSlow ? 'Hide slow copies' : 'Show ${slow.length} slow cop${slow.length == 1 ? 'y' : 'ies'} (under $minSeeders seeders)',
                    style: const TextStyle(color: C.muted)),
              ),
            if (showSlow) for (final r in slow) _sourceCard(context, r, widget.title, widget.author, widget.cover, audioPage: f.audio),
            if (waiting)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('Still asking ${f.pending} addon${f.pending == 1 ? '' : 's'}, more copies may show up…',
                        style: const TextStyle(color: C.muted, fontSize: 13)),
                  ),
                ]),
              ),
          ]);
        },
      );
}

(String, Color) _badge(RankedSource r) => switch (r.speed) {
      Speed.owned => ('In your TorBox', C.accent),
      Speed.instant => (r.src.toTorBox ? '⚡ Ready now' : '⚡ Direct', C.accent),
      Speed.usenet => ('Usenet', Colors.white),
      Speed.fast => ('Fast · ${r.src.seeders} seeders', Colors.white),
      Speed.ok => (r.src.seeders == null ? 'Torrent' : 'OK · ${r.src.seeders} seeders', Colors.white),
      Speed.slow => ('Slow · ${r.src.seeders ?? 0} seeder${r.src.seeders == 1 ? '' : 's'}', C.red),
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

Widget _packBadge() => Container(
      margin: const EdgeInsets.only(bottom: 3, left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: const Color(0xFFE8A33D), borderRadius: BorderRadius.circular(8)),
      child: const Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.library_books, size: 12, color: Colors.black),
        SizedBox(width: 4),
        Text('SERIES PACK', style: TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.bold)),
      ]),
    );

/// Two pills: what it is (Audiobook / Ebook) and which file type, in its own colour so EPUB, PDF, Kindle, comics and
/// audio are told apart at a glance. A copy that names no format says so instead of guessing.
Widget _formatTag(bool audio, String fmt, AddonSource s) {
  final shown = fmt.replaceAll(RegExp(r'\s*·?\s*Pack\s*$'), '').replaceAll(RegExp(r'^Pack$'), '').trim();
  final text = '${s.detail} ${s.name}'.toLowerCase();
  // Kindle files go by several extensions: show the one the name gives.
  final kindleExt = RegExp(r'\b(azw3|azw|mobi|kfx|prc)\b').firstMatch(text)?.group(1)?.toUpperCase();
  final label = shown == 'Kindle' ? (kindleExt != null ? 'Kindle · $kindleExt' : 'Kindle') : shown;
  final (Color bg, String hint) = switch (shown) {
    'EPUB' => (const Color(0xFF1F6B45), 'Opens in the reader'),
    'PDF' => (const Color(0xFF8A3B2E), 'Fixed pages'),
    'Kindle' => (const Color(0xFF8A6A1F), 'Converted on the phone'),
    'Comic' => (const Color(0xFF7A3A78), 'Comic archive'),
    'M4B' || 'MP3' || 'Audio' => (const Color(0xFF4A3478), ''),
    'Web' => (const Color(0xFF2F5F7A), 'Read online'),
    _ => (const Color(0xFF444B5A), ''),
  };
  Widget pill(Color c, Widget child) => Container(
        margin: const EdgeInsets.only(bottom: 3, right: 6),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(8)),
        child: child,
      );
  const w = TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold);
  return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
    pill(
      audio ? const Color(0xFF3B2A5C) : const Color(0xFF1E3A5F),
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(audio ? Icons.headphones : Icons.menu_book, size: 12, color: Colors.white),
        const SizedBox(width: 4),
        Text(audio ? 'Audiobook' : 'Ebook', style: w),
      ]),
    ),
    pill(bg, Text(label.isEmpty ? 'Format not stated' : label.toUpperCase(), style: w)),
    if (hint.isNotEmpty && !audio)
      Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(hint, style: const TextStyle(color: C.muted, fontSize: 11))),
  ]);
}

Widget _sourceCard(BuildContext context, RankedSource r, String title, String author, String cover, {bool best = false, bool audioPage = false}) {
  final s = r.src;
  final (label, color) = _badge(r);
  final kind = _kindOf(s, audioPage);
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: best ? const Color(0xFF12352B) : C.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: best ? C.accent : C.stroke)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => showSourceSheet(context, r, title, author, cover, audioPage),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
                  ),
                  if (best) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: C.accent, borderRadius: BorderRadius.circular(8)),
                      child: const Text('Quickest', style: TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ]),
                const SizedBox(height: 3),
                Padding(padding: const EdgeInsets.only(top: 4), child: Row(children: [Flexible(child: _formatTag(kind.$1, kind.$2, s)), if (kind.$2.contains('Pack')) _packBadge()])),
                Text(s.detail.isNotEmpty ? s.detail : s.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13)),
                Text(_note(r), style: const TextStyle(color: C.muted, fontSize: 12)),
              ]),
            ),
            s.toTorBox || s.usenet
                ? IconButton(
                    tooltip: kind.$2.contains('Pack') ? 'Choose books' : 'Download now',
                    icon: Icon(Icons.cloud_download_outlined, color: best ? C.accent : C.muted),
                    // One book: straight to the download. A series pack opens the details box first, so you pick the books.
                    onPressed: () => kind.$2.contains('Pack')
                        ? showSourceSheet(context, r, title, author, cover, audioPage)
                        : useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId),
                  )
                : Icon(Icons.chevron_right, color: best ? C.accent : C.muted),
          ]),
        ),
      ),
    ),
  );
}

/// The box that opens when a copy is tapped: the full name and every detail, so you can tell if it's the right file
/// before anything downloads.
Future<void> showSourceSheet(BuildContext context, RankedSource r, String title, String author, String cover, bool audioPage) {
  final s = r.src;
  final kind = _kindOf(s, audioPage);
  final isPack = kind.$2.contains('Pack');
  final (label, color) = _badge(r);
  final fmt = kind.$2.replaceAll(RegExp(r'\s*·?\s*Pack\s*$'), '').replaceAll(RegExp(r'^Pack$'), '');
  final where = s.usenet ? 'Usenet' : (s.toTorBox ? 'Torrent' : s.kind == 'html' ? 'Web page' : 'Direct file');

  Widget row(String k, String v) => v.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 92, child: Text(k, style: const TextStyle(color: C.muted, fontSize: 13))),
            Expanded(child: Text(v, style: const TextStyle(color: Colors.white, fontSize: 13))),
          ]),
        );

  final full = s.name.trim();
  final detail = s.detail.trim();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: C.card,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
    builder: (c) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (c, scroll) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(18, 14, 18, 24), children: [
        Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: C.stroke, borderRadius: BorderRadius.circular(2)))),
        const SizedBox(height: 14),
        Row(children: [
          Flexible(child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 15))),
          const SizedBox(width: 10),
          Flexible(child: _formatTag(kind.$1, kind.$2, s)),
          if (isPack) _packBadge(),
        ]),
        const SizedBox(height: 10),
        const Text('File name', style: TextStyle(color: C.muted, fontSize: 12)),
        const SizedBox(height: 2),
        SelectableText(full.isNotEmpty ? full : detail, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold, height: 1.3)),
        if (detail.isNotEmpty && detail != full) ...[
          const SizedBox(height: 10),
          const Text('Details', style: TextStyle(color: C.muted, fontSize: 12)),
          const SizedBox(height: 2),
          SelectableText(detail, style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.35)),
        ],
        const SizedBox(height: 10),
        const Divider(color: C.stroke),
        row('Type', kind.$1 ? 'Audiobook' : 'Ebook'),
        row('Format', fmt.isNotEmpty ? fmt : (s.format.isNotEmpty ? s.format.toUpperCase() : '')),
        row('Size', (s.size ?? 0) > 0 ? sizeLabel(s.size!) : ''),
        row(s.usenet ? 'Grabs' : 'Seeders', s.seeders == null ? '' : '${s.seeders}'),
        row('Comes from', where),
        row('Addon', s.addon.name),
        row('Looking for', author.isEmpty ? title : '$title  ·  $author'),
        const SizedBox(height: 10),
        Text(_note(r), style: const TextStyle(color: C.muted, fontSize: 13)),
        if (isPack)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                "This is a series pack. As soon as TorBox has its files, you'll get a list of the books inside and pick which ones to keep.",
                style: TextStyle(color: Color(0xFFE8A33D), fontSize: 13, height: 1.35)),
          ),
        const SizedBox(height: 16),
        PillButton(isPack ? 'Choose books' : 'Download', primary: true, onTap: () {
          Navigator.pop(c);
          useSource(context, s, title: title, author: author, cover: cover, ownedId: r.ownedId);
        }),
        const SizedBox(height: 6),
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel', style: TextStyle(color: C.muted))),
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
  if (key.isEmpty) return toast(context, 'Save your TorBox key in Settings first');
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
    if (context.mounted) toast(context, 'Sent. It will show under Downloading now on Home.');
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
  if (key.isEmpty) return toast(context, 'Save your TorBox key in Settings first');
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
    if (context.mounted) toast(context, 'Sent. It will show under Downloading now on Home.');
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
          const Text('Most books are ready in seconds. If not, you can leave this; it keeps going in TorBox and shows on Home.',
              style: TextStyle(color: C.muted, fontSize: 12)),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              timer?.cancel();
              toast(context, 'Still downloading in TorBox. It will show under Downloading now on Home.');
              Navigator.of(context).pop();
            },
            child: const Text('Leave it in TorBox'),
          ),
        ],
      );
}
