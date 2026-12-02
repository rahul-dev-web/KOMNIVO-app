import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/komnivo_logo.dart';
import '../../core/komnivo_repository.dart';
import '../../core/komnivo_theme.dart';
import '../ai/ai_assistant_screen.dart';
import '../community/community_screen.dart';
import '../compete/compete_screen.dart';
import '../inbox/inbox_screen.dart';
import '../inbox/notifications_screen.dart';
import '../liveops/liveops_screen.dart';
import '../organizer/organizer_screen.dart';
import '../profile/profile_screen.dart';
import '../teams/teams_screen.dart';
import '../store/store_screen.dart';

/// Lets the root navigator send users back to the Community destination after
/// closing any pushed detail page on Android.
class AppShellBackNavigation {
  AppShellBackNavigation._();

  static VoidCallback? _returnToCommunity;

  static void register(VoidCallback callback) {
    _returnToCommunity = callback;
  }

  static void unregister(VoidCallback callback) {
    if (identical(_returnToCommunity, callback)) {
      _returnToCommunity = null;
    }
  }

  static void returnToCommunity() {
    _returnToCommunity?.call();
  }
}

/// A single Android back from a pushed page returns to the app's Community
/// home, even when detail pages have been pushed on top of other detail pages.
class AppShellBackObserver extends NavigatorObserver {
  bool _collapsingDetailRoutes = false;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);

    if (route is! PageRoute<dynamic> || _collapsingDetailRoutes) {
      return;
    }

    final activeNavigator = navigator;
    if (activeNavigator == null ||
        Theme.of(activeNavigator.context).platform != TargetPlatform.android) {
      return;
    }

    _collapsingDetailRoutes = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (activeNavigator.mounted) {
        activeNavigator.popUntil((candidate) => candidate.isFirst);
        AppShellBackNavigation.returnToCommunity();
      }
      _collapsingDetailRoutes = false;
    });
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.preview = false,
    @visibleForTesting this.organizerAccessOverride,
  });
  final bool preview;

  /// Test seam for exercising role-gated shell UI without a live Supabase session.
  @visibleForTesting
  final Future<bool>? organizerAccessOverride;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  // Community is the first destination shown at app launch; Home is intentionally removed.
  int _index = 0;
  bool _showLiveOps = false;
  bool _showProfile = false;
  bool _exitDialogShowing = false;
  late Future<bool> _organizerAccessFuture;

  late final VoidCallback _routeBackCallback = _returnToCommunity;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _organizerAccessFuture = _resolveOrganizerAccess();
    AppShellBackNavigation.register(_routeBackCallback);
  }

  Future<bool> _resolveOrganizerAccess() async {
    final override = widget.organizerAccessOverride;
    if (override != null) return override;
    if (widget.preview) return false;
    try {
      return await KomnivoRepository.instance.canAccessOrganizerDesk();
    } catch (_) {
      return false;
    }
  }

  void _refreshOrganizerAccess() {
    if (!mounted) return;
    setState(() => _organizerAccessFuture = _resolveOrganizerAccess());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshOrganizerAccess();
    }
  }

  Future<void> _openOrganizerDesk() async {
    // Re-resolve at the moment of navigation as role assignments can be revoked
    // while this shell remains mounted.
    final allowed = await _resolveOrganizerAccess();
    if (!mounted) return;
    setState(() {
      _organizerAccessFuture = Future<bool>.value(allowed);
    });
    if (!allowed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Organizer Desk access is no longer available for this account.'),
        ),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => OrganizerScreen(
          preview: widget.preview,
          onBack: () => Navigator.of(context).pop(),
        ),
      ),
    );
    _refreshOrganizerAccess();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppShellBackNavigation.unregister(_routeBackCallback);
    super.dispose();
  }

  void _returnToCommunity() {
    if (!mounted) return;
    setState(() {
      _index = 0;
      _showLiveOps = false;
      _showProfile = false;
    });
  }

  Future<void> _handleAndroidBack() async {
    if (!mounted || _exitDialogShowing) return;

    if (_index != 0 || _showLiveOps || _showProfile) {
      _returnToCommunity();
      return;
    }

    _exitDialogShowing = true;
    final shouldExit = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Exit KOMNIVO?'),
        content: const Text('Are you sure you want to close the app?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Exit'),
          ),
        ],
      ),
    );
    _exitDialogShowing = false;

    if (mounted && shouldExit == true) {
      await SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final compactToolbar = MediaQuery.sizeOf(context).width < 480;
    final isAndroid = !kIsWeb &&
        Theme.of(context).platform == TargetPlatform.android;
    final pages = <Widget>[
      CommunityScreen(preview: widget.preview),
      CompeteScreen(preview: widget.preview),
      StoreScreen(preview: widget.preview),
      TeamsScreen(preview: widget.preview),
      InboxScreen(preview: widget.preview),
    ];

    final Widget body = _showLiveOps
        ? LiveOpsScreen(
            preview: widget.preview,
            onBack: () => setState(() => _showLiveOps = false),
          )
        : _showProfile
            ? ProfileScreen(
                preview: widget.preview,
                onBack: () => setState(() => _showProfile = false),
              )
            : pages[_index];

    return PopScope<Object?>(
      canPop: !isAndroid,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isAndroid) {
          unawaited(_handleAndroidBack());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: compactToolbar ? 12 : 20,
          title: Row(children: [
            KomnivoLogo(size: compactToolbar ? 28 : 31, borderRadius: 9),
            const SizedBox(width: 10),
            Text(
              'KOMNIVO',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: compactToolbar ? 16 : 18,
                letterSpacing: compactToolbar ? .9 : 1.4,
              ),
            ),
          ]),
          actions: [
            if (compactToolbar)
              PopupMenuButton<String>(
                tooltip: 'More tools',
                onSelected: (value) {
                  if (value == 'ai') {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AiAssistantScreen(mode: 'player'),
                      ),
                    );
                  } else {
                    setState(() {
                      _showLiveOps = true;
                      _showProfile = false;
                    });
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'ai',
                    child: Text('Ask KOMNIVO AI'),
                  ),
                  PopupMenuItem<String>(
                    value: 'liveops',
                    child: Text('LiveOps Assistant'),
                  ),
                ],
              )
            else ...[
              IconButton(
                tooltip: 'Ask KOMNIVO AI',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AiAssistantScreen(mode: 'player'),
                  ),
                ),
                icon: const Icon(Icons.auto_awesome_outlined),
              ),
              IconButton(
                tooltip: 'LiveOps Assistant',
                onPressed: () => setState(() {
                  _showLiveOps = true;
                  _showProfile = false;
                }),
                icon: const Icon(Icons.radar_outlined),
              ),
            ],
            IconButton(
              tooltip: 'Notifications',
              onPressed: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const NotificationsScreen(),
                ),
              ),
              icon: const Icon(Icons.notifications_none_outlined),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IconButton(
                tooltip: 'Profile and account',
                onPressed: () => setState(() {
                  _showProfile = true;
                  _showLiveOps = false;
                }),
                icon: const CircleAvatar(
                  radius: 16,
                  child: Icon(Icons.person_outline, size: 18),
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(child: body),
        floatingActionButton: (!_showLiveOps && !_showProfile)
            ? FutureBuilder<bool>(
                future: _organizerAccessFuture,
                builder: (context, snapshot) {
                  if (snapshot.data != true) return const SizedBox.shrink();
                  return FloatingActionButton.extended(
                    key: const Key('organizer-desk-action'),
                    heroTag: 'komnivo-organizer-desk',
                    tooltip: 'Open Organizer Desk',
                    onPressed: _openOrganizerDesk,
                    icon: const Icon(Icons.dashboard_customize_rounded, size: 22),
                    label: const Text(
                      'Organizer Desk',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        letterSpacing: .2,
                      ),
                    ),
                    backgroundColor: KomnivoTheme.accent,
                    foregroundColor: Colors.white,
                    elevation: 8,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  );
                },
              )
            : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        bottomNavigationBar: (_showLiveOps || _showProfile)
            ? null
            : NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: (value) => setState(() => _index = value),
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.groups_outlined),
                    selectedIcon: Icon(Icons.groups),
                    label: 'Community',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.emoji_events_outlined),
                    selectedIcon: Icon(Icons.emoji_events),
                    label: 'Compete',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.storefront_outlined),
                    selectedIcon: Icon(Icons.storefront),
                    label: 'Store',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.shield_outlined),
                    selectedIcon: Icon(Icons.shield),
                    label: 'Team',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.chat_bubble_outline),
                    selectedIcon: Icon(Icons.chat_bubble),
                    label: 'DM',
                  ),
                ],
              ),
      ),
    );
  }
}
