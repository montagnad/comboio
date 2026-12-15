import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'providers.dart';
import 'repository.dart';
import 'services/alert_service.dart';
import 'services/tile_cache.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await initMapTileCache();
  final prefs = await SharedPreferences.getInstance();
  final options = DefaultFirebaseOptions.currentPlatform;
  final configured =
      !options.apiKey.contains('PLACEHOLDER') &&
      !options.projectId.contains('PLACEHOLDER');
  const forceDemo = bool.fromEnvironment('DEMO');
  const showcase = bool.fromEnvironment('SHOWCASE');
  final demo = forceDemo || showcase || !configured;

  if (!demo) {
    await Firebase.initializeApp(options: options);
    FirebaseDatabase.instance.setPersistenceEnabled(true);
    FirebaseDatabase.instance.setPersistenceCacheSizeBytes(20 * 1024 * 1024);
  }

  final repository = demo
      ? DemoTripRepository()
      : FirebaseTripRepository(prefs);
  if (repository is DemoTripRepository) {
    await repository.bind(prefs);
  }

  try {
    await AlertService.init();
  } catch (_) {
    // Notificações são opcionais; o app continua funcionando sem elas.
  }

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        repositoryProvider.overrideWithValue(repository),
        isDemoProvider.overrideWithValue(demo),
        isShowcaseProvider.overrideWithValue(showcase),
      ],
      child: const ComboioApp(),
    ),
  );
}
