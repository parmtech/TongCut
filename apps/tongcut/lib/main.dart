import 'package:material_ui/material_ui.dart';

import 'design/theme.dart';
import 'screens/home_screen.dart';

void main() => runApp(const TongCutApp());

/// TongCut app shell (S4 design system + home/editor shell).
/// Feature slices S5+ build on this; see docs/BLUEPRINT.md.
class TongCutApp extends StatelessWidget {
  const TongCutApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TongCut',
      debugShowCheckedModeBanner: false,
      theme: tongCutTheme(),
      home: const HomeScreen(),
    );
  }
}
