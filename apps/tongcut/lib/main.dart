import 'package:flutter/material.dart';

void main() => runApp(const TongCutApp());

/// TongCut shell (S1 scaffold; editor arrives in S4-S10 per docs/BLUEPRINT.md).
class TongCutApp extends StatelessWidget {
  const TongCutApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TongCut',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFE8E277), // Matte Lemon, Tong brand
          brightness: Brightness.dark,
        ),
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatelessWidget {
  const HomeShell({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TongCut')),
      body: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.movie_creation_outlined, size: 72),
            SizedBox(height: 16),
            Text('Offline premium video editor'),
            SizedBox(height: 8),
            Text('Android · iOS · Windows · macOS · Linux'),
          ],
        ),
      ),
    );
  }
}
