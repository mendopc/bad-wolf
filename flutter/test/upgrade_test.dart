import 'dart:io';

import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/pages.dart';
import 'package:bad_wolf/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// On its own in this file on purpose: the tidy-up it checks runs once per app start, so nothing may run before it.
void main() {
  testWidgets('the first book opened after an update, with what earlier versions left behind', (t) async {
    SharedPreferences.setMockInitialValues({
      // A flag with the same start as the series notes: 0.5.1 read it as text and crashed.
      'series_fix2': true,
      'series_fix3': true,
      'series_dune|frank herbert': 'Dune',
      'series_old|nobody': '',
      'sernone_old|nobody': 5,
      'spos_dune': 0,
    });
    Store.p = await SharedPreferences.getInstance();
    Store.docs = Directory.systemTemp.path;
    Stats.init();
    await t.pumpWidget(MaterialApp(theme: appTheme(), home: const EbookDetail(Ebook(5, 'Dune', 'Frank Herbert', '', 'apple:5'))));
    await t.pump(const Duration(milliseconds: 300));
    expect(t.takeException(), isNull);
    expect(find.text('Dune'), findsWidgets);
    expect(Store.p.getString('series_dune|frank herbert'), 'Dune');
    expect(Store.p.containsKey('series_old|nobody'), isFalse);
    expect(Store.p.containsKey('sernone_old|nobody'), isFalse);
    expect(Store.p.getBool('series_fix4'), isTrue);
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(seconds: 10));
    }
  });
}
