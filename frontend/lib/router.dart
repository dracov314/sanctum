import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'providers/auth_provider.dart';
import 'game_systems.dart';
import 'providers/campaigns_provider.dart';
import 'session/session_dispatch.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/join_invite_screen.dart';
import 'screens/shell_screen.dart';
import 'screens/core/dashboard_screen.dart';
import 'screens/core/library_screen.dart';
import 'screens/core/campaigns_screen.dart';
import 'screens/core/campaign_detail_screen.dart';
import 'screens/core/account_screen.dart';
import 'screens/core/admin_users_screen.dart';
import 'screens/core/admin_tags_screen.dart';
import 'screens/library/book_reader_screen.dart';
import 'screens/assets/maps_screen.dart';
import 'screens/assets/tokens_screen.dart';

class _AuthRefreshListenable extends ChangeNotifier {
  _AuthRefreshListenable(Ref ref) {
    ref.listen(authProvider, (_, _) => notifyListeners());
  }
}

/// go_router page with no enter/exit animation. The default MaterialPage
/// cross-fade keeps both the old and new screen composited for a frame, which
/// the canvaskit web renderer can leave ghosted when navigating between
/// content-sparse screens. Instant swaps avoid that entirely.
Page<void> _noAnim(Widget child) => NoTransitionPage<void>(child: child);

/// The plain dashboard, unless a game-system module supplies a richer one.
Widget _dashboardHome() {
  for (final m in gameSystemModules) {
    final home = m.dashboardHome;
    if (home != null) return home();
  }
  return const DashboardScreen();
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _AuthRefreshListenable(ref);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/dashboard',
    refreshListenable: refresh,
    redirect: (context, state) {
      final authState = ref.read(authProvider);
      if (authState.isLoading) return null;
      final isLoggedIn = authState.value != null;
      final loc = state.matchedLocation;
      final isLoginPage = loc == '/login';
      final isPublic = isLoginPage || loc.startsWith('/join/');
      if (!isLoggedIn && !isPublic) return '/login';
      if (isLoggedIn && isLoginPage) return '/dashboard';
      if (isLoggedIn && !loc.startsWith('/join/')) {
        final pending = readPendingInvite();
        if (pending != null && pending.isNotEmpty) return '/join/$pending';
      }
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: '/join/:token',
        builder: (_, state) => JoinInviteScreen(token: state.pathParameters['token']!),
      ),
      ShellRoute(
        builder: (context, state, child) => ShellScreen(child: child),
        routes: [
          GoRoute(
            path: '/dashboard',
            pageBuilder: (_, _) => _noAnim(_dashboardHome()),
          ),
          GoRoute(
            path: '/library',
            pageBuilder: (_, _) => _noAnim(const LibraryScreen()),
            routes: [
              GoRoute(
                path: 'system/:systemId',
                pageBuilder: (_, state) => _noAnim(SystemLandingScreen(
                  systemId: state.pathParameters['systemId']!,
                )),
              ),
              GoRoute(
                path: ':bookId',
                pageBuilder: (_, state) => _noAnim(
                    BookReaderScreen(bookId: state.pathParameters['bookId']!)),
              ),
            ],
          ),
          GoRoute(
            path: '/campaigns',
            pageBuilder: (_, _) => _noAnim(const CampaignsScreen()),
            routes: [
              GoRoute(
                path: ':id',
                pageBuilder: (_, state) => _noAnim(CampaignDetailScreen(
                  campaignId: state.pathParameters['id']!,
                  tab: state.uri.queryParameters['tab'] ?? 'overview',
                )),
                routes: [
                  GoRoute(
                    path: 'session',
                    pageBuilder: (_, state) => _noAnim(_SessionRoomRoute(
                      campaignId: state.pathParameters['id']!,
                      params: state.uri.queryParameters,
                    )),
                  ),
                ],
              ),
            ],
          ),
          GoRoute(
            path: '/maps',
            pageBuilder: (_, _) => _noAnim(const MapsScreen(standalone: true)),
          ),
          GoRoute(
            path: '/tokens',
            pageBuilder: (_, _) => _noAnim(const TokensScreen(standalone: true)),
          ),
          GoRoute(
            path: '/account',
            pageBuilder: (_, _) => _noAnim(const AccountScreen()),
          ),
          GoRoute(
            path: '/admin/users',
            pageBuilder: (_, _) => _noAnim(const AdminUsersScreen()),
          ),
          GoRoute(
            path: '/admin/tags',
            pageBuilder: (_, _) => _noAnim(const AdminTagsScreen()),
          ),
          for (final m in gameSystemModules) ...m.routes,
        ],
      ),
    ],
  );
});

class _SessionRoomRoute extends ConsumerWidget {
  final String campaignId;
  final Map<String, String> params;
  const _SessionRoomRoute({required this.campaignId, this.params = const {}});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignDetailProvider(campaignId));
    return async.when(
      loading: () => const Scaffold(
          backgroundColor: Color(0xFF19130E),
          body: Center(child: CircularProgressIndicator(color: Color(0xFF8C2F2F)))),
      error: (e, _) => Scaffold(
          backgroundColor: const Color(0xFF19130E),
          body: Center(child: Text('$e', style: const TextStyle(color: Colors.white)))),
      data: (campaign) => sessionRoomFor(campaign, params),
    );
  }
}
