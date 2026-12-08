// Persistent app-level sidebar.
//
// - The PLAYER/GM preview toggle is admin-gated, in the avatar menu (see
//   resolveIsGm in fuzion_chrome.dart).
// - Fuzion's own sub-tabs stay an in-page tab row: they live in
//   FuzionWorkspaceState, not a shared provider.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/auth_provider.dart';
import '../game_systems.dart';
import '../ui/chrome.dart';

class ShellScreen extends ConsumerWidget {
  final Widget child;
  const ShellScreen({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).value;
    final routerState = GoRouterState.of(context);
    final location = routerState.matchedLocation;
    // Full location incl. query — game-system nav items match on `?tab=`.
    final fullLocation = routerState.uri.toString();

    final isDashboard = location.startsWith('/dashboard');
    final isLibrary = location.startsWith('/library');
    final isCampaigns = location.startsWith('/campaigns');
    final isMaps = location.startsWith('/maps');
    final isTokens = location.startsWith('/tokens');

    // ?fullscreen=1: the page alone, no sidebar (e.g. a phone in a car).
    if (routerState.uri.queryParameters['fullscreen'] == '1') {
      return Scaffold(backgroundColor: kBg, body: SafeArea(child: child));
    }

    final moduleNav = [for (final m in gameSystemModules) ...m.navItems];
    final adminNav = [for (final m in gameSystemModules) ...m.adminNavItems];
    final phone = MediaQuery.sizeOf(context).width < kPhoneWidth;

    // On a phone the sidebar lives in a drawer; picking an item closes it.
    Widget sidebar(BuildContext ctx) {
      void go(String path) {
        if (phone) Scaffold.maybeOf(ctx)?.closeDrawer();
        context.go(path);
      }
      final logo = phone ? 120.0 : 190.0;
      return Container(
        width: phone ? 260 : 210,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: const BoxDecoration(color: kNav, border: Border(right: BorderSide(color: kBorderDim))),
        child: SafeArea(child: Column(children: [
          Expanded(child: SingleChildScrollView(child: Column(children: [
            Center(
              child: Container(
                width: logo, height: logo,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: kRodDark, width: 4),
                  boxShadow: const [
                    BoxShadow(color: kRodLight, spreadRadius: 3, blurRadius: 0),
                    BoxShadow(color: Color(0xFF241708), spreadRadius: 5, blurRadius: 0),
                    BoxShadow(color: Color(0x73000000), blurRadius: 12, spreadRadius: -2),
                  ],
                ),
                // Same emblem as the login screen, contained so the whole medallion shows.
                child: ClipOval(child: Padding(
                  padding: const EdgeInsets.all(6),
                  // 512px source shown at ~175px: FilterQuality.high avoids the grainy default
                  // downscale; cacheWidth decodes near display size.
                  child: Image.asset(
                    'assets/sanctum_logo.png',
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                    cacheWidth: 400,
                  ),
                )),
              ),
            ),
            const SizedBox(height: 12),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _SidebarNavItem('Dashboard', isDashboard, () => go('/dashboard')),
              _SidebarNavItem('Library', isLibrary, () => go('/library')),
              _SidebarNavItem('Campaigns', isCampaigns, () => go('/campaigns')),
              for (final item in moduleNav)
                _SidebarNavItem(item.label, item.isActive(fullLocation), () => go(item.path)),
              const SizedBox(height: 6),
              Container(height: 1, color: kBorderDim, margin: const EdgeInsets.symmetric(horizontal: 2)),
              const SizedBox(height: 6),
              _SidebarNavItem('Maps', isMaps, () => go('/maps')),
              _SidebarNavItem('Tokens', isTokens, () => go('/tokens')),
              if (user?.isAdmin == true) ...[
                const SizedBox(height: 6),
                Container(height: 1, color: kBorderDim, margin: const EdgeInsets.symmetric(horizontal: 2)),
                const SizedBox(height: 6),
                const Padding(
                  padding: EdgeInsets.only(left: 10, bottom: 2),
                  child: Text('ADMIN', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Color(0x59E6D7BE), letterSpacing: 0.5)),
                ),
                _SidebarNavItem('Users', location.startsWith('/admin/users'), () => go('/admin/users')),
                _SidebarNavItem('Tags', location.startsWith('/admin/tags'), () => go('/admin/tags')),
                for (final item in adminNav)
                  _SidebarNavItem(item.label, item.isActive(fullLocation), () => go(item.path)),
              ],
              const SizedBox(height: 10),
              Container(height: 1, color: kBorderDim, margin: const EdgeInsets.symmetric(horizontal: 2)),
              const SizedBox(height: 6),
              const Padding(
                padding: EdgeInsets.only(left: 10, bottom: 2),
                child: Text('COMING SOON', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Color(0x59E6D7BE), letterSpacing: 0.5)),
              ),
              const _ComingSoonItem('Community'),
              const _ComingSoonItem('Discord Bot'),
            ]),
          ]))),
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (user?.isAdmin == true) _AdminRolePreview(ref: ref),
            const SizedBox(height: 8),
            _UserTrailing(user: user, ref: ref),
            const SizedBox(height: 8),
            const _SourceFooter(),
            const _SupportFooter(),
          ]),
        ])),
      );
    }

    // Per-route key + opaque backdrop (canvaskit can briefly ghost the previous screen).
    final page = Container(key: ValueKey(location), color: kBg, child: child);

    if (phone) {
      return Scaffold(
        backgroundColor: kBg,
        drawer: Drawer(backgroundColor: kNav, width: 260, child: Builder(builder: sidebar)),
        appBar: AppBar(
          backgroundColor: kNav,
          foregroundColor: kT82,
          elevation: 0,
          scrolledUnderElevation: 0,
          toolbarHeight: 48,
          titleSpacing: 0,
          title: InkWell(
            onTap: () => context.go('/dashboard'),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Image.asset('assets/sanctum_logo.png', width: 30, height: 30, cacheWidth: 90),
              const SizedBox(width: 8),
              Text('Sanctum', style: serif(17, color: kT100)),
            ]),
          ),
          shape: const Border(bottom: BorderSide(color: kBorderDim)),
        ),
        body: SafeArea(top: false, child: page),
      );
    }

    return Scaffold(
      backgroundColor: kBg,
      body: Row(children: [
        Builder(builder: sidebar),
        const VerticalDivider(width: 1, color: kBorderDim),
        Expanded(child: page),
      ]),
    );
  }
}

/// sidebarNavStyle(active): 9/10 padding, radius 6, 12px 700/600.
class _SidebarNavItem extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _SidebarNavItem(this.label, this.active, this.onTap);
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: active ? const Color(0x668C2F2F) : Colors.transparent,
            border: Border.all(color: active ? kAccent : Colors.transparent),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(label, style: TextStyle(fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? Colors.white : kT68)),
        ),
      );
}

/// AGPL-3.0 asks that network users be able to get the source. The URL is a
/// compile-time define so a fork can point it at its own repo:
///   flutter build web --dart-define=SANCTUM_SOURCE_URL=https://…
class _SourceFooter extends StatelessWidget {
  const _SourceFooter();
  static const _url = String.fromEnvironment('SANCTUM_SOURCE_URL',
      defaultValue: 'https://github.com/dracov314/sanctum');
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => openExternal(_url),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Text('Sanctum · AGPL-3.0 · source',
              style: TextStyle(fontSize: 9, color: Color(0x59E6D7BE))),
        ),
      );
}

/// Same compile-time-define pattern as [_SourceFooter], so a fork can point
/// this at its own support page instead.
class _SupportFooter extends StatelessWidget {
  const _SupportFooter();
  static const _url = String.fromEnvironment('SANCTUM_SUPPORT_URL',
      defaultValue: 'https://ko-fi.com/untrustedhub');
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => openExternal(_url),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Text('☕ Support untrustedhub',
              style: TextStyle(fontSize: 9, color: Color(0x59E6D7BE))),
        ),
      );
}

class _ComingSoonItem extends StatelessWidget {
  final String label;
  const _ComingSoonItem(this.label);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0x59E6D7BE))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(3)),
            child: const Text('soon', style: TextStyle(fontSize: 8, color: Color(0x59E6D7BE))),
          ),
        ]),
      );
}

/// Admin-only preview toggle — see the file-level doc comment on why this
/// stays gated behind isAdmin instead of the raw markup's un-gated sidebar chip.
class _AdminRolePreview extends StatelessWidget {
  final WidgetRef ref;
  const _AdminRolePreview({required this.ref});
  @override
  Widget build(BuildContext context) {
    final current = ref.watch(fuzionAdminPreviewProvider);
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      RoleChip('PLAYER', current == 'player', () => ref.read(fuzionAdminPreviewProvider.notifier).state = current == 'player' ? null : 'player'),
      const SizedBox(width: 6),
      RoleChip('GM', current == 'gm', () => ref.read(fuzionAdminPreviewProvider.notifier).state = current == 'gm' ? null : 'gm'),
    ]);
  }
}

class _UserTrailing extends StatelessWidget {
  final AuthUser? user;
  final WidgetRef ref;
  const _UserTrailing({this.user, required this.ref});

  @override
  Widget build(BuildContext context) {
    if (user == null) return const SizedBox.shrink();
    return PopupMenuButton<void>(
      position: PopupMenuPosition.over,
      child: Row(children: [
        CircleAvatar(
          backgroundColor: kBorder,
          radius: 16,
          child: Text(user!.initials, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(user!.displayName ?? user!.username, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: kT82))),
      ]),
      itemBuilder: (_) => <PopupMenuEntry<void>>[
        PopupMenuItem<void>(
          enabled: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(user!.displayName ?? user!.username, style: const TextStyle(fontWeight: FontWeight.bold)),
            if (user!.email != null) Text(user!.email!, style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<void>(
          onTap: () => context.go('/account'),
          child: const Row(children: [Icon(Icons.settings_outlined, size: 18), SizedBox(width: 8), Text('Account settings')]),
        ),
        PopupMenuItem<void>(
          onTap: () => ref.read(authProvider.notifier).logout(),
          child: const Row(children: [Icon(Icons.logout, size: 18), SizedBox(width: 8), Text('Sign out')]),
        ),
      ],
    );
  }
}
