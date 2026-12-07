# Setup do Firebase e teste no aparelho

## 1. Criar o projeto Firebase

1. Abra https://console.firebase.google.com e crie um projeto (ex.: `comboio-viagem`).
2. **Authentication** → *Sign-in Method* → habilite **Anonymous**.
3. **Realtime Database** → *Create Database* → escolha **`us-central1` (Iowa)** — é a região mais próxima do Brasil disponível para Realtime Database (a lista oficial só tem Iowa, Bélgica e Singapura) — e comece em **modo teste** enquanto desenvolve. A região não pode ser mudada depois.
4. Em *Project settings → Your apps*, adicione um app Android com o pacote **`com.comboio.comboio`**.

## 2. Gerar a configuração

Na raiz do projeto (`D:\PROJETOS\comboio`), com o FlutterFire CLI instalado:

```powershell
dart pub global activate flutterfire_cli
flutterfire configure
```

Selecione o projeto Firebase e o app Android. Isso:

- substitui `lib/firebase_options.dart` pelo arquivo real;
- gera/baixa `google-services.json` em `android/app/`.

Depois disso o app para de entrar em modo demo automaticamente.

> Se quiser continuar testando o modo demo: `flutter run --dart-define=DEMO=true`.

## 3. Regras de segurança

Para o primeiro teste entre amigos, em *Realtime Database → Rules*:

```json
{
  "rules": {
    "codes": {
      "$code": { ".read": true, ".write": true }
    },
    "trips": {
      "$tripId": {
        ".read": "auth != null",
        ".write": "auth != null",
        "code": { ".write": "!data.exists()" },
        "ownerId": { ".write": "!data.exists()" },
        "createdAt": { ".write": "!data.exists()" },
        "members": {
          "$uid": {
            ".write": "auth != null && auth.uid == $uid"
          }
        },
        "destinationArrivals": {
          "$uid": {
            ".write": "auth != null && auth.uid == $uid"
          }
        },
        "stops": {
          "$stopId": {
            "arrivals": {
              "$uid": {
                ".write": "auth != null && auth.uid == $uid"
              }
            }
          }
        }
      }
    }
  }
}
```

Publicar regras com `.read: true` em `codes` é aceitável porque o código é justamente o segredo da viagem (agora são 6 dígitos). Não use regras abertas em produção.

> Se você já publicou as regras antigas, atualize com o bloco acima para incluir as chegadas ao destino e às paradas.

## 4. Build e instalação do APK

```powershell
flutter clean
flutter pub get
flutter build apk --release
```

O APK fica em `build\app\outputs\flutter-apk\app-release.apk`.

Para gerar um APK **demo** separado (sem Firebase):

```powershell
flutter build apk --release --dart-define=DEMO=true
```

## 5. Instalar no S23U pela rede

No celular: *Configurações → Opções do desenvolvedor → Depuração via Wi-Fi* (ou ligue o USB e rode `adb tcpip 5555`, depois desconecte o cabo).

Descubra o IP na rede (ex.: `192.168.1.50`) e no PC:

```powershell
$adb = 'C:\Users\danrl\AppData\Local\Android\Sdk\platform-tools\adb.exe'
& $adb connect 192.168.1.50:5555
& $adb devices
& $adb install -r build\app\outputs\flutter-apk\app-release.apk
```

Para development com hot reload:

```powershell
flutter run -d <id-do-aparelho> --dart-define=DEMO=true
```

## 6. Permissões no S23U (One UI)

Depois de abrir o app e entrar/criar a viagem, aceitar:

1. **Localização** → "Permitir ao usar o app" e depois "Permitir sempre".
2. **Notificações** → permitir (a notificação persistente é obrigatória para o GPS em background).
3. **Bateria** → *Configurações → Aplicativos → Comboio → Bateria → Otimização de bateria → Não otimizar*.
4. Com a tela desligada, confirme que os outros carros continuam atualizando no mapa.

## 7. Testar internet intermitente

- Modo demo já simula quedas de sinal (aprox. 3 s a cada 17 s).
- Com Firebase real: ligue o modo avião por 1–2 min, dirija/como GPS, desligue o modo avião e confirme que as posições são reenviadas e os outros carros voltam a aparecer.
- Comando útil: `& $adb shell svc data disable` / `& $adb shell svc data enable` (cuidado para não perder a conexão adb).

## 8. Assinar o APK final

Hoje o release usa a chave de debug. Para distribuir de verdade:

```powershell
keytool -genkey -v -keystore C:\Users\danrl\comboio-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias comboio
```

Crie `android/key.properties` com `storePassword`, `keyPassword`, `storeFile` e `keyAlias`, e configure `signingConfigs` em `android/app/build.gradle.kts`. Não commite esse arquivo nem a keystore.
