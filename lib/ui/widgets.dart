import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';

class LangSwitch extends StatelessWidget {
  const LangSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return SegmentedButton<String>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(value: 'ar', label: Text('ع')),
        ButtonSegment(value: 'fr', label: Text('FR')),
        ButtonSegment(value: 'en', label: Text('EN')),
      ],
      selected: {app.lang},
      onSelectionChanged: (s) => app.setLang(s.first),
    );
  }
}
