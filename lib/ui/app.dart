import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'join_screen.dart';
import 'map_screen.dart';

class ComboioApp extends ConsumerWidget {
  const ComboioApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Comboio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF2962FF),
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF2962FF),
        brightness: Brightness.dark,
      ),
      themeMode: themeMode,
      home: session.when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (error, _) => Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Não foi possível carregar a sessão: $error'),
            ),
          ),
        ),
        data: (value) => value == null ? const JoinScreen() : const MapScreen(),
      ),
    );
  }
}
