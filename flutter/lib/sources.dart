import 'dart:async';

import 'package:flutter/material.dart';

import 'data.dart';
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
  if (e.url.startsWith('ia:') || e.url.startsWith('ol:')) return e.url;
  return 'pg:${e.id}';
}

String _sourceNote(AddonSource s) => switch (s.kind) {
      'magnet' || 'torrent' => 'Sends to your TorBox, then downloads to this phone',
      'epub' => 'Downloads to this phone',
      'html' => 'Read online',
      'audio' => 'Streams ${s.chapters.length} chapter${s.chapters.length == 1 ? '' : 's'}',
      _ => s.kind,
    };

/// A section of source cards. Hidden when no addon offers sources, or none came back.
Widget addonSourcesSection(BuildContext context, Future<List<AddonSource>>? future, {required String title, required String author, required String cover}) {
  if (future == null) return const SizedBox.shrink();
  return FutureBuilder<List<AddonSource>>(
    future: future,
    builder: (context, s) {
      final list = s.data ?? const <AddonSource>[];
      if (s.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Row(children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 10),
            Expanded(child: Text('Asking your addons…', style: TextStyle(color: C.muted))),
          ]),
        );
      }
      if (list.isEmpty) return const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Padding(
          padding: EdgeInsets.only(top: 14, bottom: 8),
          child: Row(children: [
            Icon(Icons.extension, color: Colors.white, size: 20),
            SizedBox(width: 8),
            Text('From your addons', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
          ]),
        ),
        for (final src in list) _sourceCard(context, src, title, author, cover),
      ]);
    },
  );
}

Widget _sourceCard(BuildContext context, AddonSource s, String title, String author, String cover) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: C.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: C.stroke)),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => useSource(context, s, title: title, author: author, cover: cover),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  if (s.detail.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(s.detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13)),
                  ],
                  Text(_sourceNote(s), style: const TextStyle(color: C.muted, fontSize: 12)),
                ]),
              ),
              Icon(s.toTorBox ? Icons.cloud_download_outlined : Icons.chevron_right, color: C.muted),
            ]),
          ),
        ),
      ),
    );

int _stableId(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return 1700000000 + h % 300000000;
}

Future<void> useSource(BuildContext context, AddonSource s, {required String title, required String author, required String cover}) async {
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
      return _viaTorBox(context, s, title);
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
  if (id == null) {
    toast(context, 'Sent. It will show under Downloading now on Home.');
    return;
  }
  final files = await showDialog<List<TbFile>>(context: context, barrierDismissible: false, builder: (_) => _TorBoxWait(id!));
  if (files == null || !context.mounted) return; // still downloading; it stays in TorBox
  await _openFromTorBox(context, id, files);
}

bool _isBook(String name) => RegExp(r'\.(epub|pdf|cbz|txt|html?)$', caseSensitive: false).hasMatch(name);

int _bookRank(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.epub')) return 0;
  if (n.endsWith('.pdf')) return 1;
  if (n.endsWith('.cbz')) return 2;
  return 3;
}

Future<void> _openFromTorBox(BuildContext context, int id, List<TbFile> files) async {
  final key = Store.apiKey;
  final books = files.where((f) => _isBook(f.name)).toList()..sort((a, b) => _bookRank(a.name).compareTo(_bookRank(b.name)));
  final audio = files.where((f) => isAudio(f.name)).toList();

  if (books.isEmpty && audio.isNotEmpty) {
    final name = files.first.downloadName;
    openItem(context, Item.a(Book('tbx:torrents:$id', name, 'In your TorBox')));
    return;
  }
  if (books.isEmpty) {
    final kindle = files.any((f) => RegExp(r'\.(mobi|azw3?|kfx)$', caseSensitive: false).hasMatch(f.name));
    toast(context, kindle ? 'TorBox has it, but only as a Kindle file. Pick an EPUB or PDF source instead.' : 'TorBox has it, but there is no EPUB or PDF inside.');
    return;
  }

  var pick = books.first;
  // A pack with several books: let the reader choose (best formats first).
  if (books.length > 1 && _bookRank(books[0].name) == _bookRank(books[1].name)) {
    final chosen = await showModalBottomSheet<TbFile>(
      context: context,
      backgroundColor: C.panel,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(padding: EdgeInsets.all(16), child: Text('Which book?', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold))),
          for (final f in books.take(40))
            ListTile(title: Text(f.name, style: const TextStyle(color: Colors.white)), onTap: () => Navigator.of(c).pop(f)),
        ]),
      ),
    );
    if (chosen == null) return;
    pick = chosen;
  }
  if (!context.mounted) return;
  await addAndOpen(context, () async => Importer.importBytes(await Net.bytes(TorBox.fileUrl(key, 'torrents', id, pick.fileId)), pick.name),
      'Downloading from TorBox…');
}

/// Watches one torrent in TorBox. Closes with its files when it's ready, or with null if the reader stops waiting.
class _TorBoxWait extends StatefulWidget {
  final int id;
  const _TorBoxWait(this.id);
  @override
  State<_TorBoxWait> createState() => _TorBoxWaitState();
}

class _TorBoxWaitState extends State<_TorBoxWait> {
  Timer? timer;
  double progress = 0;
  String name = '';
  String? error;
  int checks = 0;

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
      final t = await TorBox.torrent(Store.apiKey, widget.id);
      if (!mounted) return;
      checks++;
      if (t.$1 && t.$4.isNotEmpty) {
        timer?.cancel();
        Navigator.of(context).pop(t.$4);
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
