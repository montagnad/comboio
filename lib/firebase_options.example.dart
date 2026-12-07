import 'package:firebase_core/firebase_core.dart';

/// Exemplo de configuração do Firebase.
///
/// Rode `flutterfire configure` na raiz do projeto para gerar o
/// `lib/firebase_options.dart` real. Sem esse arquivo o app inicia em modo
/// demonstração.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform => const FirebaseOptions(
        apiKey: 'SUA_API_KEY',
        appId: 'SEU_APP_ID',
        messagingSenderId: 'SEU_SENDER_ID',
        projectId: 'SEU_PROJECT_ID',
        databaseURL: 'https://SEU_PROJETO-default-rtdb.firebaseio.com',
        storageBucket: 'SEU_PROJETO.firebasestorage.app',
      );
}
