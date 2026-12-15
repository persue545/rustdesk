import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:flutter_hbb/mobile/widgets/session_privacy_panel.dart';
import 'package:flutter_hbb/mobile/widgets/privacy_wallpaper.dart';

class RecordingWall extends PrivacyWallpaper {
  RecordingWall() : super(null, () => true);
  final choices = <String>[];
  @override
  Future<void> choose(String style) async { choices.add(style); busy.value = false; }
}

void main() {
  test('correlates host replies and removes stale protection highlight', () async {
    final host = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 41689);
    final wall = PrivacyWallpaper('127.0.0.1', () => true);
    final native = 'overlay'.obs;
    final packet = Completer<Datagram>();
    final renewed = Completer<Datagram>();
    host.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = host.receive();
      if (d == null) return;
      if (!packet.isCompleted) packet.complete(d);
      if (ascii.decode(d.data).startsWith('wall:2:guard ') && !renewed.isCompleted) renewed.complete(d);
    });
    try {
      wall.switchFromNative('train', native, () {});
      final request = await packet.future.timeout(const Duration(seconds: 3));
      final token = ascii.decode(request.data).split(' ').last;
      void reply(String response) => host.send(ascii.encode('$response $token'), request.address, request.port);
      Future<void> expectState(PrivacyIndicator state) async {
        for (int n = 0; n < 100 && wall.indicator.value != state; n++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(wall.indicator.value, state);
      }
      reply('shown:0:2');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(wall.indicator.value, PrivacyIndicator.pending);
      reply('shown:1:2');
      await expectState(PrivacyIndicator.protected);
      reply('retry:1');
      await expectState(PrivacyIndicator.unknown);
      reply('shown:1:2');
      await expectState(PrivacyIndicator.protected);
      await expectLater(wall.indicator.stream.firstWhere((s) => s == PrivacyIndicator.unknown)
          .timeout(const Duration(seconds: 15)), completes);
      await renewed.future.timeout(const Duration(seconds: 4));
      reply('shown:1:2');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(wall.indicator.value, PrivacyIndicator.unknown);
      reply('shown:2:2');
      await expectState(PrivacyIndicator.protected);
    } finally {
      wall.dispose();
      host.close();
    }
  });

  testWidgets('picker survives rotation and every preset can be tapped', (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    final chosen = <String>[];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AlertDialog(scrollable: true,
      content: SizedBox(width: 500, child: WallpaperGallery(selectedStyle: 'black',
        pendingStyle: null, onSelect: chosen.add))))));
    for (final size in [const Size(360, 800), const Size(840, 360)]) {
      await t.binding.setSurfaceSize(size); await t.pumpAndSettle();
      chosen.clear();
      for (final name in wallNames.values) {
        final tile = find.text(name);
        await t.ensureVisible(tile); await t.pumpAndSettle(); await t.tap(tile);
      }
      expect(chosen, wallNames.keys.toList());
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('wallpaper dialog lays out and selects the last preset in a short landscape viewport', (t) async {
    await t.binding.setSurfaceSize(const Size(840, 360));
    addTearDown(() => t.binding.setSurfaceSize(null));
    String? tapped;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AlertDialog(scrollable: true,
      title: const Text('本地屏幕壁纸'),
      content: SizedBox(width: 500, child: WallpaperGallery(selectedStyle: 'black',
          pendingStyle: null, onSelect: (s) => tapped = s))))));
    final last = find.text(wallNames['cogito']!);
    await t.ensureVisible(last); await t.pumpAndSettle();
    await t.tap(last); expect(tapped, 'cogito');
    expect(t.takeException(), isNull);
  });

  testWidgets('toolbar names pending, confirmed, restoring and unconfirmed states', (t) async {
    for (final entry in {
      PrivacyIndicator.pending: '确认中', PrivacyIndicator.protected: '已保护',
      PrivacyIndicator.restoring: '恢复中', PrivacyIndicator.unknown: '未确认',
    }.entries) {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PrivacyToolbarButton(
        status: entry.key, onBlack: () {}, onGallery: () {}))));
      expect(find.text('选壁纸 · ${entry.value}'), findsOneWidget);
    }
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PrivacyToolbarButton(
      status: PrivacyIndicator.idle, onBlack: () {}, onGallery: () {}))));
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    expect(find.text('已保护'), findsNothing);
  });

  testWidgets('gallery dismissal preserves protection; only explicit restore sends off', (t) async {
    final wall = RecordingWall();
    var dismissed = 0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: WallpaperGalleryActions(
      wall: wall, onDone: () => dismissed++))));
    final restore = find.ancestor(of: find.text('恢复本地显示'), matching: find.byWidgetPredicate((w) => w is TextButton));
    expect(t.widget<TextButton>(restore).onPressed, isNull);
    wall.selected.value = 'tide'; await t.pump();
    await t.tap(find.text('完成')); expect(dismissed, 1); expect(wall.choices, isEmpty);
    wall.busy.value = true; await t.pump();
    expect(t.widget<TextButton>(restore).onPressed, isNull);
    wall.busy.value = false; await t.pump();
    await t.tap(restore); expect(wall.choices, ['off']);
    expect(dismissed, 1);
    wall.selected.value = 'off'; await t.pump();
    expect(t.widget<TextButton>(restore).onPressed, isNull);
    wall.dispose();
  });

  testWidgets('toolbar long press opens gallery without applying black on release', (t) async {
    final actions = <String>[];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PrivacyToolbarButton(
      onBlack: () => actions.add('black'), onGallery: () => actions.add('gallery'),
      status: PrivacyIndicator.idle))));
    final button = find.byTooltip('立即遮黑');
    await t.tap(find.text('选壁纸')); expect(actions, ['gallery']); actions.clear();
    await t.longPress(button);
    expect(actions, ['gallery']);
    await t.tap(button);
    expect(actions, ['gallery', 'black']);
  });

  testWidgets('recovery is available for a native mode inherited from an older client', (t) async {
    final wall = RecordingWall();
    final native = virtualPrivacy.obs;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: WallpaperGalleryActions(
      wall: wall, nativeState: native, releaseNative: () => native.value = '', onDone: () {}))));
    await t.tap(find.text('恢复本地显示'));
    expect(native.value, isEmpty);
    expect(wall.choices, isEmpty);
    wall.dispose();
  });
}
