import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:komnivo/core/komnivo_theme.dart';
import 'package:komnivo/features/store/store_screen.dart';

Future<void> _pumpStore(
  WidgetTester tester, {
  required bool preview,
  StoreRowsLoader? loadListings,
  StoreRowsLoader? loadCartItems,
}) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    MaterialApp(
      theme: KomnivoTheme.dark.copyWith(platform: TargetPlatform.android),
      home: Scaffold(
        body: StoreScreen(
          preview: preview,
          loadListings: loadListings,
          loadCartItems: loadCartItems,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, dynamic> _liveListing() => {
      'id': 'live-listing-001',
      'category_key': 'assets',
      'title': 'Verified live asset',
      'role': 'Real Supabase seller listing',
      'description': 'A real marketplace listing fetched from the live data source.',
      'price_amount': 125,
      'pricing_model': 'fixed',
      'game': 'Broadcast design',
      'region': 'India',
      'seller_id': 'seller-001',
      'seller': {'display_name': 'Verified seller'},
    };

void main() {
  testWidgets('Preview mode is the only mode that shows sample listings',
      (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var liveRequests = 0;

    await _pumpStore(
      tester,
      preview: true,
      loadListings: () async {
        liveRequests++;
        return [];
      },
      loadCartItems: () async => [],
    );

    expect(liveRequests, 0);
    expect(find.text('Broadcast Overlay Pack'), findsOneWidget);
    expect(find.text('SAMPLE UI'), findsOneWidget);
  });

  testWidgets('Live Store renders only returned Supabase listings',
      (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _pumpStore(
      tester,
      preview: false,
      loadListings: () async => [_liveListing()],
      loadCartItems: () async => [],
    );

    expect(find.text('Verified live asset'), findsOneWidget);
    expect(find.text('Broadcast Overlay Pack'), findsNothing);
    expect(find.text('RAVEN'), findsNothing);
    expect(find.text('SAMPLE UI'), findsNothing);
  });

  testWidgets('Live Store with zero listings shows a genuine empty state',
      (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _pumpStore(
      tester,
      preview: false,
      loadListings: () async => [],
      loadCartItems: () async => [],
    );

    expect(find.text('No live listings yet'), findsOneWidget);
    expect(find.text('Explore categories'), findsOneWidget);
    expect(find.text('Create first listing'), findsOneWidget);
    expect(find.text('Broadcast Overlay Pack'), findsNothing);
    expect(find.byKey(const Key('store-live-empty-state')), findsOneWidget);
  });

  testWidgets('Live Store errors show a retry state and recover with real data',
      (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var attempts = 0;

    await _pumpStore(
      tester,
      preview: false,
      loadListings: () async {
        attempts++;
        if (attempts == 1) throw StateError('temporary network failure');
        return [_liveListing()];
      },
      loadCartItems: () async => [],
    );

    expect(find.text('Store is temporarily unavailable'), findsOneWidget);
    expect(find.byKey(const Key('store-retry')), findsOneWidget);
    expect(find.text('Broadcast Overlay Pack'), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('store-retry')));
    await tester.tap(find.byKey(const Key('store-retry')));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('Verified live asset'), findsOneWidget);
    expect(find.text('Store is temporarily unavailable'), findsNothing);
    expect(find.text('Broadcast Overlay Pack'), findsNothing);
  });
}
