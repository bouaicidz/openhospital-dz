import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../state/app_state.dart';
import 'widgets.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _u = TextEditingController();
  final _p = TextEditingController();
  bool _error = false;
  int _lockMinutes = 0;
  bool _busy = false;
  bool _show = false;

  @override
  void initState() {
    super.initState();
    Db.getSetting('last_user').then((v) {
      if (mounted && v.isNotEmpty && _u.text.isEmpty) setState(() => _u.text = v);
    });
  }

  @override
  void dispose() {
    _u.dispose();
    _p.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = false;
    });
    final res = await context.read<AppState>().login(_u.text, _p.text);
    if (res.status != LoginStatus.ok && mounted) {
      setState(() {
        _busy = false;
        _error = true;
        _lockMinutes = res.status == LoginStatus.locked ? res.minutes : 0;
      });
    }
  }

  Widget _hero(Color seed) {
    Widget feat(IconData i, String k) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 18, color: Colors.white),
            const SizedBox(width: 8),
            Text(context.tr(k), style: const TextStyle(color: Colors.white)),
          ]),
        );
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [seed, Color.lerp(seed, Colors.black, 0.5)!],
        ),
      ),
      padding: const EdgeInsets.all(48),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.local_hospital, size: 72, color: Colors.white),
          const SizedBox(height: 20),
          Text(context.tr('app_title'),
              style: Theme.of(context)
                  .textTheme
                  .headlineMedium
                  ?.copyWith(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Text(context.tr('login_subtitle'),
              style: const TextStyle(color: Colors.white70, fontSize: 16)),
          const SizedBox(height: 28),
          Wrap(spacing: 10, runSpacing: 10, children: [
            feat(Icons.people_alt, 'patients'),
            feat(Icons.event_available, 'appointments'),
            feat(Icons.medical_services, 'opd'),
            feat(Icons.biotech, 'lab_requests'),
            feat(Icons.medication, 'pharmacy'),
            feat(Icons.receipt_long, 'billing'),
            feat(Icons.picture_as_pdf, 'export_pdf'),
          ]),
        ],
      ),
    );
  }

  Widget _form() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('login'),
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 24),
              TextField(
                controller: _u,
                autofocus: true,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                    labelText: context.tr('username'),
                    prefixIcon: const Icon(Icons.person_outline),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14))),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _p,
                obscureText: !_show,
                onSubmitted: (_) => _go(),
                decoration: InputDecoration(
                  labelText: context.tr('password'),
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              if (_error)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                      _lockMinutes > 0
                          ? context.tr('account_locked').replaceAll('{m}', '$_lockMinutes')
                          : context.tr('bad_login'),
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 22),
              SizedBox(
                height: 48,
                child: FilledButton(
                  onPressed: _busy ? null : _go,
                  child: Text(context.tr('login')),
                ),
              ),
              const SizedBox(height: 22),
              const Center(child: LangSwitch()),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final seed = accentColors[context.watch<AppState>().accent];
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, cons) {
          if (cons.maxWidth < 900) return _form();
          return Row(children: [
            Expanded(flex: 5, child: _hero(seed)),
            Expanded(flex: 4, child: _form()),
          ]);
        },
      ),
    );
  }
}
