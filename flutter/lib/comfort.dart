import 'dart:async';
import 'dart:math' as math;

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/material.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'data.dart';
import 'ui.dart';

// How pages look at night, and what the app does to make the battery last.

/// Name, page colour, text colour. New ones go at the end: the number is what's remembered.
const readerThemes = [
  ('Dark', '#121212', '#E6E6E6'),
  ('Sepia', '#F4ECD8', '#3B2F2F'),
  ('Light', '#FFFFFF', '#111111'),
  ('Black', '#000000', '#CFCFCF'),
  ('Amber', '#000000', '#F0A445'),
  ('Red', '#000000', '#D9534A'),
  ('Gray', '#2A2C30', '#C6C9CE'),
  ('Paper', '#FFF7E8', '#4A3F35'),
];

List<int> _rgb(String hex) => [for (var i = 1; i < 7; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
String _hexOf(List<num> c) => '#${[for (final x in c) x.round().clamp(0, 255).toRadixString(16).padLeft(2, '0')].join()}'.toUpperCase();
Color hexColor(String h) => Color(int.parse('FF${h.substring(1)}', radix: 16));

/// How much of red, green and blue is left at this warmth (0 to 1): blue goes first.
List<double> warmTint(double w) => [1, 1 - 0.36 * w, 1 - 0.86 * w];

class Comfort {
  /// Bumped when anything about the page's colours, dimming or battery use changes.
  static final changed = ValueNotifier<int>(0);
  static void touch() => changed.value++;

  /// Whether the clock is inside the night hours (which may run past midnight).
  static bool inHours(int now, int from, int to) => from == to ? false : (from < to ? now >= from && now < to : now >= from || now < to);
  static bool get night {
    if (!Store.nightOn) return false;
    final n = DateTime.now();
    return inHours(n.hour * 60 + n.minute, Store.nightFrom, Store.nightTo);
  }

  static double get warmth => night ? math.max(Store.warmth, Store.nightWarmth) : Store.warmth;
  static double get dim => night ? math.max(Store.extraDim, Store.nightDim) : Store.extraDim;

  /// The page theme: yours, or Red while the battery saver has switched itself on (until you pick another).
  static int get theme => Power.auto && !_picked ? 5 : Store.theme % readerThemes.length;
  static bool _picked = false;
  static void pick(int i) {
    Store.theme = i;
    _picked = true;
    touch();
  }

  static bool get dark => Store.isDarkTheme(theme);

  static String get page => _hexOf(_tinted(_rgb(readerThemes[theme].$2)));
  static String get ink {
    final bg = _rgb(readerThemes[theme].$2), fg = _rgb(readerThemes[theme].$3);
    final k = Store.softText || (Power.saving && theme == 5) ? 0.3 : 0.0; // part of the way from the text to the page
    return _hexOf(_tinted([for (var i = 0; i < 3; i++) fg[i] + (bg[i] - fg[i]) * k]));
  }

  static List<double> _tinted(List<num> c) {
    final t = warmTint(warmth);
    return [for (var i = 0; i < 3; i++) c[i] * t[i]];
  }

  /// The filter over a PDF's or comic's pages; null when they're shown as they are.
  static ColorFilter? filter({required bool pages}) {
    final t = warmTint(warmth), soft = Store.softText && dark ? 0.76 : 1.0;
    final k = [for (final x in t) x * soft];
    final invert = pages && dark;
    if (!invert && warmth == 0 && soft == 1) return null;
    if (!invert) return ColorFilter.matrix([t[0], 0, 0, 0, 0, 0, t[1], 0, 0, 0, 0, 0, t[2], 0, 0, 0, 0, 0, 1, 0]);
    if (theme == 4 || theme == 5) {
      // Amber and Red: one colour on black, as bright as the page was dark.
      final c = _rgb(readerThemes[theme].$3);
      return ColorFilter.matrix([
        for (var i = 0; i < 3; i++) ...[for (final l in const [0.3, 0.59, 0.11]) -l * c[i] / 255 * k[i], 0, c[i] * k[i]],
        0, 0, 0, 1, 0, //
      ]);
    }
    return ColorFilter.matrix([-k[0], 0, 0, 0, 255 * k[0], 0, -k[1], 0, 0, 255 * k[1], 0, 0, -k[2], 0, 255 * k[2], 0, 0, 0, 1, 0]);
  }
}

// ---------- battery ----------

class Power {
  /// The battery saver has switched itself on: the battery is low, or the phone is in Low Power Mode.
  static bool auto = false;
  static bool _declined = false; // you turned it off while the battery was low: it stays off until that's over
  static int level = -1; // unknown
  static bool get saving => Store.batterySaver || auto;

  /// Fewer effects: asked for, or because the battery saver is on.
  static bool get lite => Store.liteApp || saving;

  static bool shouldSave({required int level, required bool lowPower, required bool charging, required int below}) => lowPower || (!charging && level >= 0 && level <= below);

  static void start() {
    try {
      Battery().onBatteryStateChanged.listen((_) => check(), onError: (_) {});
    } catch (_) {}
    AppLifecycleListener(onResume: check);
    Timer.periodic(const Duration(minutes: 2), (_) => check());
    check();
  }

  static Future<void> check() async {
    var save = false;
    if (Store.autoSaver) {
      try {
        final b = Battery();
        level = await b.batteryLevel;
        final s = await b.batteryState;
        var low = false;
        try {
          low = await b.isInBatterySaveMode;
        } catch (_) {}
        save = shouldSave(level: level, lowPower: low, charging: s == BatteryState.charging || s == BatteryState.full, below: Store.autoSaverAt);
      } catch (_) {
        save = auto; // no answer: leave it as it is
      }
    }
    if (!save) _declined = false;
    if (_declined) save = false;
    if (save == auto) return;
    auto = save;
    Comfort._picked = false;
    Comfort.touch();
  }
}

/// The battery saver: dim red letters on a black page and a darker screen. Turned off, the colours and the brightness go back
/// to what they were. A book's font, size, spacing and margins are never touched. [reading]: a book is open right now.
void setBatterySaver(bool v, {bool reading = false}) {
  const low = 0.18;
  if (v) {
    if (!Store.batterySaver) {
      Store.p.setInt('bs_prev_theme', Store.theme);
      Store.p.setDouble('bs_prev_bright', Store.brightness);
    }
    Store.theme = 5;
    Store.batterySaver = true;
    if (Store.brightness < 0 || Store.brightness > low) {
      Store.brightness = low;
      unawaited(_lower(low, reading));
    }
  } else {
    if (Store.p.getInt('bs_prev_theme') case final t?) Store.theme = t;
    if (Store.p.getDouble('bs_prev_bright') case final b?) Store.brightness = b;
    Store.p.remove('bs_prev_theme');
    Store.p.remove('bs_prev_bright');
    Store.batterySaver = false;
    if (Power.auto) {
      Power.auto = false;
      Power._declined = true;
    }
    if (reading) applyBrightness(Store.brightness);
  }
  Comfort.touch();
}

/// Never brighter than the screen was already.
Future<void> _lower(double to, bool reading) async {
  try {
    final now = await ScreenBrightness().current;
    if (!Store.batterySaver || Store.brightness != to) return; // changed in the meantime
    if (now < to) Store.brightness = now;
  } catch (_) {}
  if (reading && Store.batterySaver) applyBrightness(Store.brightness);
}

// ---------- the screen while reading ----------

void applyBrightness(double v) {
  try {
    if (v < 0) {
      ScreenBrightness().resetScreenBrightness();
    } else {
      ScreenBrightness().setScreenBrightness(v);
    }
  } catch (_) {}
}

bool _awakeOn = false;
Timer? _idleT, _dimT;

/// The screen has been turned down because nothing was touched for a while.
final idleDim = ValueNotifier<bool>(false);

/// How long the screen stays on without a touch. The battery saver never lets it be more than two minutes.
int get sleepMinutes => Power.saving ? math.min(2, Store.sleepMin) : Store.sleepMin;

/// Seconds without a touch before the screen turns itself down. Always on with the battery saver.
int get dimSeconds => !Power.saving ? Store.dimAfter : (Store.dimAfter > 0 ? math.min(75, Store.dimAfter) : 75);

/// Keeps the screen on while a book is open, and lets it sleep again after a few minutes with no page turn.
/// Call it again on every page turn or tap to restart that wait.
void stayAwake(bool on) {
  _idleT?.cancel();
  _dimT?.cancel();
  _idleT = _dimT = null;
  if (idleDim.value) {
    idleDim.value = false;
    applyBrightness(on ? Store.brightness : -1);
  }
  try {
    if (on && Store.keepAwake) {
      if (!_awakeOn) {
        WakelockPlus.enable();
        _awakeOn = true;
      }
      _idleT = Timer(Duration(minutes: sleepMinutes), () {
        try {
          WakelockPlus.disable();
        } catch (_) {}
        _awakeOn = false;
      });
    } else {
      WakelockPlus.disable();
      _awakeOn = false;
    }
  } catch (_) {}
  if (on && dimSeconds > 0) _dimT = Timer(Duration(seconds: dimSeconds), _dim);
}

Future<void> _dim() async {
  try {
    final s = ScreenBrightness();
    final now = await s.current;
    if (_dimT == null) return; // touched, or closed, in the meantime
    idleDim.value = true;
    await s.setScreenBrightness((now * 0.3).clamp(0.01, 1.0).toDouble());
  } catch (_) {}
}

/// Goes over a reader: the extra dimming, and a first tap that only wakes a dimmed screen.
class ComfortLayer extends StatefulWidget {
  final Widget child;
  final bool menu; // while the menu is open it stays bright enough to use
  const ComfortLayer({super.key, required this.child, required this.menu});
  @override
  State<ComfortLayer> createState() => _ComfortLayerState();
}

class _ComfortLayerState extends State<ComfortLayer> {
  late final Timer _clock;
  bool _night = Comfort.night;

  @override
  void initState() {
    super.initState();
    // The night hours start and end while you read.
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (Comfort.night == _night) return;
      _night = Comfort.night;
      Comfort.touch();
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Comfort.changed, idleDim]),
        child: widget.child,
        builder: (context, child) {
          final d = widget.menu ? math.min(0.45, Comfort.dim) : Comfort.dim;
          return Stack(fit: StackFit.expand, children: [
            Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => stayAwake(true), child: child),
            if (d > 0) IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, d))),
            if (idleDim.value) Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) => stayAwake(true), child: const SizedBox.expand()),
          ]);
        },
      );
}

// ---------- the controls ----------

String clock(BuildContext context, int minutes) => TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60).format(context);

/// Warmth, extra dimming, softer text and the night hours. On the Display page, and in the reader's menu.
class NightControls extends StatefulWidget {
  const NightControls({super.key});
  @override
  State<NightControls> createState() => _NightControlsState();
}

class _NightControlsState extends State<NightControls> {
  void _set(VoidCallback f) => setState(() {
        f();
        Comfort.touch();
      });

  Widget _slide(String name, IconData icon, double v, double max, ValueChanged<double> f, {Color? color}) => Row(children: [
        Icon(icon, size: 20, color: v > 0 ? (color ?? C.accent) : C.muted),
        const SizedBox(width: 12),
        SizedBox(width: 82, child: Text(name, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600))),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(activeTrackColor: color),
            child: Slider(value: v.clamp(0, max).toDouble(), max: max, onChanged: (x) => _set(() => f(x < max * 0.03 ? 0 : x))),
          ),
        ),
        SizedBox(width: 38, child: Text(v == 0 ? 'Off' : '${(v / max * 100).round()}%', textAlign: TextAlign.right, style: const TextStyle(color: C.muted, fontSize: 13))),
      ]);

  Widget _switch(String t, String sub, bool v, ValueChanged<bool> f) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(t, style: const TextStyle(color: C.text, fontSize: 15, fontWeight: FontWeight.w600)),
        subtitle: Text(sub, style: const TextStyle(color: C.muted, fontSize: 13, height: 1.35)),
        value: v,
        onChanged: (x) => _set(() => f(x)),
      );

  Future<void> _time(int now, ValueChanged<int> f) async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: now ~/ 60, minute: now % 60));
    if (t != null && mounted) _set(() => f(t.hour * 60 + t.minute));
  }

  @override
  Widget build(BuildContext context) {
    const amber = Color(0xFFF0A445);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _slide('Warmth', Icons.local_fire_department_outlined, Store.warmth, 1, (v) => Store.warmth = v, color: amber),
      _slide('Extra dim', Icons.brightness_low, Store.extraDim, 0.8, (v) => Store.extraDim = v),
      _switch('Softer text', 'Less contrast, so light letters don\u2019t glare on a dark page.', Store.softText, (v) => Store.softText = v),
      _switch('Night schedule', Store.nightOn ? (Comfort.night ? 'On right now' : 'Starts at ${clock(context, Store.nightFrom)}') : 'Warmer and dimmer by itself at the hours you set.', Store.nightOn,
          (v) => Store.nightOn = v),
      if (Store.nightOn) ...[
        Row(children: [
          Expanded(child: PillButton('From ${clock(context, Store.nightFrom)}', height: 44, onTap: () => _time(Store.nightFrom, (m) => Store.nightFrom = m))),
          const SizedBox(width: 10),
          Expanded(child: PillButton('To ${clock(context, Store.nightTo)}', height: 44, onTap: () => _time(Store.nightTo, (m) => Store.nightTo = m))),
        ]),
        const SizedBox(height: 8),
        _slide('Warmth', Icons.nightlight_round, Store.nightWarmth, 1, (v) => Store.nightWarmth = v, color: amber),
        _slide('Extra dim', Icons.nightlight_round, Store.nightDim, 0.8, (v) => Store.nightDim = v),
      ],
    ]);
  }
}

/// The night settings, from the reader's menu: the page behind shows every change right away.
Future<void> showNightSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      barrierColor: Colors.transparent,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.62),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              sheetHead('Night'),
              const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 16), child: NightControls()),
            ]),
          ),
        ),
      ),
    );
