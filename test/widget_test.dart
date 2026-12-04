import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:komnivo/core/komnivo_theme.dart';
import 'package:komnivo/core/ui.dart';
import 'package:komnivo/features/shell/app_shell.dart';
import 'package:komnivo/features/organizer/organizer_screen.dart';
import 'package:komnivo/features/organizer/event_operations_screen.dart';
import 'package:komnivo/features/ai/tournament_form_card.dart';
import 'package:komnivo/features/ai/ai_assistant_screen.dart';

Future<void> _pumpKOMNIVO(
    WidgetTester tester, {
    Future<bool>? organizerAccessOverride,
  }) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    MaterialApp(
      theme: KomnivoTheme.dark.copyWith(platform: TargetPlatform.android),
      navigatorObservers: [AppShellBackObserver()],
      home: AppShell(
        preview: true,
        organizerAccessOverride: organizerAccessOverride,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _resetTestView(WidgetTester tester) {
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}

void main() {
  test('KOMNIVO theme uses a dark visual system', () {
    expect(KomnivoTheme.dark.brightness, Brightness.dark);
    expect(KomnivoTheme.background, isNotNull);
  });

  testWidgets('Real registration review section is fully hidden without permission',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: Scaffold(
          body: RegistrationReviewSection(
            canReview: false,
            pending: [
              {
                'id': 'registration-secret-id',
                'status': 'pending',
                'captain_user_id': 'private-captain-id',
                'teams': {'name': 'Secret Team Application'},
              },
            ],
            busy: false,
            onReview: (_, __) async {},
          ),
        ),
      ),
    );

    expect(find.text('Registration review'), findsNothing);
    expect(find.text('Secret Team Application'), findsNothing);
    expect(find.text('No registrations awaiting review'), findsNothing);
  });

  testWidgets('Real registration review section renders only when authorised',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: Scaffold(
          body: RegistrationReviewSection(
            canReview: true,
            pending: [
              {
                'id': 'registration-visible-id',
                'status': 'pending',
                'captain_user_id': 'captain-user-12345678',
                'teams': {'name': 'Authorised Team Application'},
              },
            ],
            busy: false,
            onReview: (_, __) async {},
          ),
        ),
      ),
    );

    expect(find.text('Registration review'), findsOneWidget);
    expect(find.text('Authorised Team Application'), findsOneWidget);
    expect(find.text('No registrations awaiting review'), findsNothing);
  });

  test('Tournament form serializes the selected time as India Standard Time', () {
    expect(
      formatKOMNIVOIstTimestamp(
        DateTime(2026, 11, 19),
        const TimeOfDay(hour: 9, minute: 0),
      ),
      '2026-11-19T09:00:00+05:30',
    );
    expect(
      formatKOMNIVOIstTimestamp(
        DateTime(2026, 11, 18),
        const TimeOfDay(hour: 11, minute: 0),
      ),
      '2026-11-18T11:00:00+05:30',
    );
  });

  test('Tournament form validates stage count and optional stage names', () {
    expect(validateTournamentStageCount('1'), isNull);
    expect(validateTournamentStageCount('16'), isNull);
    expect(validateTournamentStageCount('0'), isNotNull);
    expect(validateTournamentStageCount('17'), isNotNull);
    expect(validateTournamentStageCount('abc'), isNotNull);

    expect(parseTournamentStageNames('', 3), isEmpty);
    expect(parseTournamentStageNames('Qualifier\nSemi Final\nFinal', 3),
      ['Qualifier', 'Semi Final', 'Final']);
    expect(() => parseTournamentStageNames('Qualifier\nFinal', 3),
      throwsFormatException);
    expect(() => parseTournamentStageNames('Qualifier\nqualifier', 2),
      throwsFormatException);
    expect(() => parseTournamentStageNames('${'x' * 61}', 1),
      throwsFormatException);
  });

  testWidgets('Organizer AI quick actions are visible and open their actions',
      (tester) async {
    var tournamentTapped = false;
    var draftsTapped = false;
    var paidScrimTapped = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: Scaffold(
          body: OrganizerChatActions(
            tournamentEnabled: true,
            paidScrimEnabled: true,
            draftsEnabled: true,
            onCreateTournament: () => tournamentTapped = true,
            onViewDrafts: () => draftsTapped = true,
            onCreatePaidScrim: () => paidScrimTapped = true,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('organizer-chat-actions-panel')), findsOneWidget);
    expect(find.text('Create Tournament'), findsOneWidget);
    expect(find.text('View Drafts'), findsOneWidget);
    expect(find.text('Create Paid Scrim'), findsOneWidget);

    await tester.tap(find.byKey(const Key('organizer-create-tournament')));
    await tester.tap(find.byKey(const Key('organizer-view-tournament-drafts')));
    await tester.tap(find.byKey(const Key('organizer-create-paid-scrim')));

    expect(tournamentTapped, isTrue);
    expect(draftsTapped, isTrue);
    expect(paidScrimTapped, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Five core destinations use the approved order and Community home',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    final navigationBar = find.byType(NavigationBar);
    expect(navigationBar, findsOneWidget);
    final destinations = find.descendant(
      of: navigationBar,
      matching: find.byType(NavigationDestination),
    );
    final labels = tester
        .widgetList<NavigationDestination>(destinations)
        .map((destination) => destination.label)
        .toList();

    expect(labels, ['Community', 'Compete', 'Store', 'Team', 'DM']);
    expect(tester.widget<NavigationBar>(navigationBar).selectedIndex, 0);
  });

  testWidgets('Organizer Desk is a role-aware floating action, not a sixth tab',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(
      tester,
      organizerAccessOverride: Future<bool>.value(true),
    );

    expect(find.byKey(const Key('organizer-desk-action')), findsOneWidget);
    expect(find.text('Organizer Desk'), findsOneWidget);

    final navigationBar = find.byType(NavigationBar);
    final labels = tester
        .widgetList<NavigationDestination>(
          find.descendant(
            of: navigationBar,
            matching: find.byType(NavigationDestination),
          ),
        )
        .map((destination) => destination.label)
        .toList();
    expect(labels, ['Community', 'Compete', 'Store', 'Team', 'DM']);
    final shellScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(
      shellScaffold.floatingActionButtonLocation,
      FloatingActionButtonLocation.endFloat,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Organizer Desk'),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const Key('organizer-desk-action')));
    await tester.pumpAndSettle();
    expect(find.text('Organizer Desk'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Organizer Desk action stays hidden without resolved access',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(
      tester,
      organizerAccessOverride: Future<bool>.value(false),
    );

    expect(find.byKey(const Key('organizer-desk-action')), findsNothing);
    expect(find.text('Organizer Desk'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Organizer workspace fits a narrow 320px mobile screen',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: const OrganizerScreen(preview: true),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Organizer Desk'), findsOneWidget);
    final subtitle = tester.widget<Text>(
      find.text('Your events, tournament operations and review queues'),
    );
    expect(subtitle.style?.fontSize, 12.5);
    expect(subtitle.style?.decoration, TextDecoration.none);
    expect(find.text('Overview'), findsOneWidget);
    expect(find.text('Active events'), findsOneWidget);
    expect(find.text('Pending approvals'), findsOneWidget);
    expect(find.text('Upcoming matches'), findsOneWidget);
    expect(find.text('My Tournaments'), findsOneWidget);
    expect(find.text('Workspace Modules'), findsOneWidget);
    await tester.ensureVisible(find.text('Workspace Modules'));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byType(ListView).first,
      const Offset(0, -360),
    );
    await tester.pumpAndSettle();
    expect(find.text('Registration'), findsOneWidget);
    expect(find.text('Match Operations'), findsOneWidget);
    expect(find.text('Results & Evidence'), findsOneWidget);
    expect(find.text('Staff Management'), findsOneWidget);
    expect(find.text('Organizer AI'), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(find.byType(ListView).first, const Offset(0, -520));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Section headers move action controls below the title on mobile',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(14),
            child: SectionTitle(
              'Match operations',
              subtitle: 'Select scheduled matches to group them under one generated Lobby ID',
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(onPressed: () {}, child: const Text('Publish roadmap')),
                  OutlinedButton(onPressed: () {}, child: const Text('Direct-entry teams')),
                  OutlinedButton(onPressed: () {}, child: const Text('Create lobby')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleY = tester.getTopLeft(find.text('Match operations')).dy;
    final actionY = tester.getTopLeft(find.text('Publish roadmap')).dy;
    expect(actionY, greaterThan(titleY));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Event operation cards stack review actions on narrow screens',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: KomnivoTheme.dark,
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              OrganizerOperationCard(
                title: 'A very long tournament registration title that should wrap cleanly',
                subtitle: 'Pending · Captain ID 12345678 · Team and roster details must remain readable on a small phone screen',
                badge: 'PENDING REVIEW',
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Reject registration',
                      onPressed: () {},
                      icon: const Icon(Icons.close),
                    ),
                    IconButton(
                      tooltip: 'Approve registration',
                      onPressed: () {},
                      icon: const Icon(Icons.check_circle),
                    ),
                  ],
                ),
                footer: 'Additional review information remains readable below the card content.',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('PENDING REVIEW'), findsOneWidget);
    expect(find.byTooltip('Approve registration'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android Back from a main tab returns to Community', (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('Store'));
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 2);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android Back from a detail route returns directly to Community',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    final shellContext = tester.element(find.byType(AppShell));
    Navigator.of(shellContext).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('Player details'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Player details'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Player details'), findsNothing);
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android Back on Community asks before closing the app',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Exit KOMNIVO?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Exit KOMNIVO?'), findsNothing);
  });

  testWidgets('Store landing shows New in Store and full category names',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('Store'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Store landing should fit a 430px mobile viewport.');

    expect(find.text('New in Store'), findsOneWidget);
    for (final category in [
      'Assets',
      'Artists',
      'Players',
      'Coaches',
      'Orgs',
      'Management Team',
    ]) {
      expect(find.text(category), findsOneWidget);
    }
    expect(find.byTooltip('Add to Store'), findsOneWidget);
  });

  testWidgets('Selecting a Store category hides the sidebar and opens listings',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('Store'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Store landing should render before category navigation.');

    await tester.tap(find.text('Players').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Player listings should fit the full-width Store detail view.');

    expect(find.byTooltip('Back to Store categories'), findsOneWidget);
    expect(find.text('Assets'), findsNothing);
    expect(find.text('Players'), findsOneWidget);
    expect(find.text('RAVEN'), findsOneWidget);
    expect(find.text('KAI'), findsOneWidget);
  });

  testWidgets('Compete is a promotion hub and saves a local promotion draft',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('Compete'));
    await tester.pumpAndSettle();

    expect(find.text('PROMOTION HUB'), findsOneWidget);
    expect(find.text('No open events'), findsNothing);
    expect(find.text('What do you want to promote?'), findsOneWidget);

    await tester.tap(find.text('Create promotion'));
    await tester.pumpAndSettle();
    expect(find.text('Create a promotion'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('promotion-title-field')),
      'Friday Night Scrims',
    );
    await tester.tap(find.text('Save draft'));
    await tester.pumpAndSettle();

    expect(find.text('Friday Night Scrims'), findsOneWidget);
    expect(find.text('Draft'), findsOneWidget);
    expect(find.text('No open events'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DM destination shows private user conversations without community voice rooms',
      (tester) async {
    addTearDown(() => _resetTestView(tester));
    await _pumpKOMNIVO(tester);

    await tester.tap(find.text('DM'));
    await tester.pumpAndSettle();

    expect(find.text('Messages'), findsOneWidget);
    expect(find.text('Nova'), findsOneWidget);
    expect(find.text('Rank Push Trio'), findsOneWidget);
    expect(find.text('Night Owls Gaming'), findsNothing);
    expect(find.text('Voice room'), findsNothing);
    expect(find.text('Join voice room'), findsNothing);
    expect(tester.takeException(), isNull);
  });

}
