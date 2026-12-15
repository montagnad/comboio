# Comboio 🚗🏖️

App Android para acompanhar em tempo real todos os carros de um comboio indo à praia — com paradas criadas "ao vivo", navegação turn-by-turn, mensagens rápidas, replay da viagem e alertas de quem ficou para trás. Funciona com internet intermitente usando o cache offline do Firebase.

<p align="center">
  <img src="assets/icon.png" width="140" alt="Ícone do Comboio">
</p>

<p align="center">
  <img src="docs/print-comboio.png" width="300" alt="Tela normal">
  <img src="docs/print-comboio-primeira-pessoa.png" width="300" alt="Modo primeira pessoa">
</p>

## Instalar

Baixe o APK mais recente em **[Releases](https://github.com/montagnad/comboio/releases/latest)** e instale no Android (é preciso permitir instalação de fontes desconhecidas).

## Funcionalidades

- **Viagem por código numérico de 6 dígitos** — crie a viagem e compartilhe o código.
- **Mapa em tempo real** com posição, rumo, velocidade, bateria, distância até o líder e ETA individual.
- **Rota rodoviária real** via OSRM, com estimativa de km/tempo e restante regressivo.
- **Navegação turn-by-turn**: próxima curva com seta, rua, distância e ETA.
- **Modo primeira pessoa** (rumo para cima, zoom de rua, rota à frente).
- **Dark mode** com tiles escuros, pensado para viagens de madrugada.
- **Paradas ao vivo** pesquisáveis por endereço/POI (Photon/Nominatim) com geofence configurável.
- **Chegada ao destino** com raio configurável (ex.: endereço do Airbnb).
- **Mensagens rápidas** ("Vou parar", "Preciso de combustível", "Pode ir"...).
- **Alerta de ficou para trás/parado** com notificação local.
- **Replay da viagem** com trilhas coloridas e linha do tempo.
- **Offline-first** com persistência do Realtime Database e presença via `onDisconnect`.
- **Mapa offline da rota**: cache persistente de tiles e download do trajeto até o destino pelo botão de download no cabeçalho do mapa (requer `CARTO_KEY`).
- **Modo demo/showcase** para testar sem Firebase.

## Stack

| Camada | Escolha |
|---|---|
| App | Flutter 3.44 / Dart 3.12 |
| Estado | Riverpod 3 |
| Backend | Firebase Realtime Database + Auth anônima |
| Mapas | `flutter_map` + CARTO/OSM (@2x) |
| Rota | OSRM (OpenStreetMap) |
| Busca | Photon + Nominatim |
| GPS | `geolocator` com foreground service |
| Notificações | `flutter_local_notifications` |

## Desenvolvimento

```powershell
flutter pub get
flutter analyze
flutter test

# modo demo, sem Firebase
flutter run --dart-define=DEMO=true

# build com mapa @2x (chave gratuita em https://carto.com/basemaps/)
flutter build apk --release --dart-define=CARTO_KEY=sua_chave

# ou guardando a chave em config/dart_defines.json (ignorado pelo git)
flutter build apk --release --dart-define-from-file=config/dart_defines.json

# APK de divulgação com o cenário de 3 carros
flutter build apk --release --dart-define=SHOWCASE=true --dart-define=CARTO_KEY=sua_chave
```

Sem `CARTO_KEY`, o app cai automaticamente para os tiles do OpenStreetMap.

### Firebase

1. Crie um projeto no [Firebase Console](https://console.firebase.google.com).
2. Ative **Authentication → Anonymous**.
3. Crie um **Realtime Database** (região `us-central1`) e publique as regras de [`docs/SETUP.md`](docs/SETUP.md).
4. Rode `flutterfire configure` para gerar `lib/firebase_options.dart` e `android/app/google-services.json`.

> O repositório inclui a configuração do projeto de referência. Para um fork, crie seu próprio projeto Firebase e substitua os arquivos — as chaves de cliente do Firebase não são segredos, mas o banco é protegido pelas regras.

## Estrutura

```
lib/
  main.dart              bootstrap (Firebase/demo, persistência, ProviderScope)
  models.dart            Member, StopPoint, TripSnapshot, TrackPoint, MemberMessage
  repository.dart        TripRepository + Firebase + Demo/showcase
  providers.dart         providers Riverpod, tema e TripTracker (GPS → RTDB)
  services/
    place_search.dart    Photon/Nominatim
    route_service.dart   OSRM + manobras
    alert_service.dart   notificações locais
  ui/                    Entrar, Mapa, Replay, Ajustes e componentes
```

Documentação: [`docs/PLANO.md`](docs/PLANO.md) (arquitetura) e [`docs/SETUP.md`](docs/SETUP.md) (Firebase, permissões e teste no aparelho).

## Licença

MIT — use como ponto de partida para o seu próprio comboio. Veja [`LICENSE`](LICENSE).
