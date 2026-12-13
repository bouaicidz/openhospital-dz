import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/entity.dart';
import '../state/app_state.dart';
import 'alerts_button.dart';
import 'dashboard_screen.dart';
import 'dialogs.dart';
import 'calendar_screen.dart';
import 'cash_screen.dart';
import 'dispense_screen.dart';
import 'entity_screen.dart';
import 'force_password.dart';
import 'queue_screen.dart';
import 'report_screen.dart';
import 'search_dialog.dart';
import 'settings_screen.dart';

class _Item {
  final String titleKey;
  final IconData icon;
  final List<String>? roles; // null = everyone; admin is always allowed
  final Widget Function() build;
  const _Item(this.titleKey, this.icon, this.roles, this.build);
}

class _Group {
  final String? captionKey;
  final List<_Item> items;
  const _Group(this.captionKey, this.items);
}

_Item _e(IconData icon, Entity e) =>
    _Item(e.titleKey, icon, e.roles, () => EntityScreen(entity: e));

final List<_Group> _groups = [
  _Group(null, [
    _Item('dashboard', Icons.dashboard_rounded, null, () => const DashboardScreen()),
  ]),
  _Group('grp_clinic', [
    _e(Icons.people_alt_rounded, Entities.patient),
    _Item('queue', Icons.groups_rounded, const ['receptionist', 'doctor', 'nurse'], () => const QueueScreen()),
    _e(Icons.event_available_rounded, Entities.appointment),
    _Item('calendar', Icons.calendar_month_rounded, Entities.appointment.roles, () => const CalendarScreen()),
    _e(Icons.medical_services_rounded, Entities.opd),
    _e(Icons.bed_rounded, Entities.admission),
    _e(Icons.monitor_heart_rounded, Entities.vital),
  ]),
  _Group('grp_care', [
    _e(Icons.biotech_rounded, Entities.lab),
    _e(Icons.list_alt_rounded, Entities.exam),
    _e(Icons.domain_rounded, Entities.ward),
  ]),
  _Group('pharmacy', [
    _e(Icons.medication_rounded, Entities.medical),
    _e(Icons.inventory_2_rounded, Entities.batch),
    _e(Icons.swap_vert_rounded, Entities.movement),
    _Item('dispense', Icons.local_pharmacy_rounded, const ['pharmacist'], () => const DispenseScreen()),
  ]),
  _Group('grp_admin', [
    _e(Icons.receipt_long_rounded, Entities.bill),
    _Item('cash', Icons.point_of_sale_rounded, const ['receptionist'], () => const CashScreen()),
    _e(Icons.admin_panel_settings_rounded, Entities.user),
    _e(Icons.history_rounded, Entities.audit),
    _Item('reports', Icons.assessment_rounded, const ['doctor'], () => const ReportScreen()),
    _Item('settings', Icons.settings_rounded, const [], () => const SettingsScreen()),
  ]),
];

class _Vis {
  final String? caption;
  final List<_Item> items;
  final int start;
  _Vis(this.caption, this.items, this.start);
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  bool _collapsed = false;

  Widget _navItem(IconData icon, String label, bool selected, bool compact, VoidCallback onTap) {
    final fg = Colors.white.withValues(alpha: selected ? 1 : 0.85);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Material(
        color: selected ? Colors.white.withValues(alpha: 0.2) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: compact
                ? Tooltip(message: label, child: Center(child: Icon(icon, color: fg)))
                : Row(children: [
                    const SizedBox(width: 14),
                    Icon(icon, color: fg, size: 22),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: fg,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                    ),
                  ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final u = app.user!;
    if (u['must_change'] == 1) return const ForcePasswordScreen();
    final seed = accentColors[app.accent];
    final narrow = MediaQuery.sizeOf(context).width < 950;
    final compact = _collapsed || narrow;

    // Items the current role may see, in menu order.
    final vis = <_Vis>[];
    final flat = <_Item>[];
    for (final g in _groups) {
      final items = g.items.where((i) => i.roles == null || app.can(i.roles!)).toList();
      if (items.isEmpty) continue;
      vis.add(_Vis(g.captionKey, items, flat.length));
      flat.addAll(items);
    }
    final idx = app.navIndex.clamp(0, flat.length - 1);
    final current = flat[idx];
    final fullName = '${u['full_name']}';
    final initial = fullName.isEmpty ? '?' : fullName[0].toUpperCase();

    final nav = <Widget>[];
    for (final g in vis) {
      if (g.caption != null) {
        nav.add(compact
            ? const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                child: Divider(color: Colors.white24, height: 1),
              )
            : Padding(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 4),
                child: Text(context.tr(g.caption!),
                    style: const TextStyle(
                        color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w700)),
              ));
      }
      for (var i = 0; i < g.items.length; i++) {
        final flatIndex = g.start + i;
        nav.add(_navItem(g.items[i].icon, context.tr(g.items[i].titleKey), flatIndex == idx,
            compact, () => app.setNav(flatIndex)));
      }
    }

    final sidebar = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: compact ? 76 : 258,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [seed, Color.lerp(seed, Colors.black, 0.5)!],
        ),
      ),
      child: Column(children: [
        const SizedBox(height: 22),
        const Icon(Icons.local_hospital, size: 38, color: Colors.white),
        if (!compact) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(context.tr('app_title'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15)),
          ),
        ],
        const SizedBox(height: 12),
        Expanded(child: ListView(padding: const EdgeInsets.only(bottom: 8), children: nav)),
        const Divider(color: Colors.white24, height: 1),
        _navItem(Icons.logout_rounded, context.tr('logout'), false, compact, app.logout),
        if (!narrow)
          _navItem(
            compact ? Icons.keyboard_double_arrow_right : Icons.keyboard_double_arrow_left,
            context.tr('collapse'),
            false,
            compact,
            () => setState(() => _collapsed = !_collapsed),
          ),
        const SizedBox(height: 8),
      ]),
    );

    final topBar = Container(
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(children: [
        Expanded(
          child: Text(context.tr(current.titleKey),
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w700)),
        ),
        InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () => showPatientSearch(context),
          child: Container(
            width: narrow ? 44 : 290,
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              mainAxisAlignment: narrow ? MainAxisAlignment.center : MainAxisAlignment.start,
              children: [
                Icon(Icons.search, size: 20, color: cs.outline),
                if (!narrow) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(context.tr('quick_search'),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: cs.outline)),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        AlertsButton(key: ValueKey('alerts$idx')),
        IconButton(
          tooltip: context.tr('theme_mode'),
          onPressed: () => app.setThemeMode(
              Theme.of(context).brightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark),
          icon: Icon(Theme.of(context).brightness == Brightness.dark
              ? Icons.light_mode_outlined
              : Icons.dark_mode_outlined),
        ),
        PopupMenuButton<String>(
          tooltip: context.tr('language'),
          icon: const Icon(Icons.translate),
          onSelected: app.setLang,
          itemBuilder: (_) => [
            for (final l in const [
              ['ar', 'العربية'],
              ['fr', 'Français'],
              ['en', 'English'],
            ])
              CheckedPopupMenuItem<String>(
                value: l[0],
                checked: app.lang == l[0],
                child: Text(l[1]),
              ),
          ],
        ),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          tooltip: fullName,
          onSelected: (v) {
            if (v == 'pwd') {
              showChangePassword(context);
            } else if (v == 'out') {
              app.logout();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              enabled: false,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(fullName, style: const TextStyle(fontWeight: FontWeight.bold)),
                Text(context.opt('${u['role']}')),
              ]),
            ),
            const PopupMenuDivider(),
            PopupMenuItem<String>(
              value: 'pwd',
              child: Row(children: [
                const Icon(Icons.lock_reset, size: 20),
                const SizedBox(width: 10),
                Text(context.tr('change_password')),
              ]),
            ),
            PopupMenuItem<String>(
              value: 'out',
              child: Row(children: [
                const Icon(Icons.logout, size: 20),
                const SizedBox(width: 10),
                Text(context.tr('logout')),
              ]),
            ),
          ],
          child: CircleAvatar(
            radius: 19,
            backgroundColor: seed,
            child: Text(initial, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ),
      ]),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            showPatientSearch(context),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(children: [
            sidebar,
            Expanded(
              child: Column(children: [
                topBar,
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: KeyedSubtree(
                      key: ValueKey(current.titleKey),
                      child: current.build(),
                    ),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
