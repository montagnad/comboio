# Comboio — plano técnico (estado atual)

## Objetivo

App Android (Flutter) para um comboio de ~3 carros indo à praia:

- Ver a posição de cada carro no mapa em tempo real.
- Criar paradas "ao vivo" (banheiro, comida, combustível, outro) e ver quem já chegou.
- Detectar quem ficou pra trás ou quem parou no meio do caminho.
- Funcionar com internet intermitente (cache local + fila de escrita + reconexão automática).
- Distribuir via APK instalado direto nos celulares.

## Stack (implementado)

| Camada | Escolha | Motivo |
|---|---|---|
| App | Flutter 3.44 / Dart 3.12 | Um código, APK simples, plugins maduros de mapa/GPS |
| Backend | Firebase Realtime Database | Sync em tempo real, cache offline nativo, `onDisconnect` pra presença, tier gratuito |
| Auth | Firebase Anonymous | UID estável sem login; entra no grupo por código de 6 dígitos |
| Mapa | `flutter_map` 8 + OpenStreetMap | Sem chave de API, funciona bem com cache de tiles |
| GPS | `geolocator` 14 com `ForegroundNotificationConfig` | O próprio geolocator sobe o foreground service com notificação persistente (Android 10+) |
| Estado | `flutter_riverpod` 3 | Simples de testar, integra bem com os streams do RTDB |
| Preferências | `shared_preferences` | Sessão local (tripId, uid, nome, cor) e sessão do modo demo |
| Bateria | `battery_plus` | Mostra a bateria de cada carro na lista |

Removidos durante a implementação: `flutter_foreground_task` e `flutter_local_notifications` (o geolocator já faz o foreground service) e `connectivity_plus` (o sinal que importa é `.info/connected` do próprio RTDB).

### Por que Realtime Database e não Firestore

O RTDB tem `onDisconnect()`, que marca o membro como desconectado **no servidor** quando a conexão cai — essencial com internet intermitente. Ele também persiste escritas localmente e as reenvia quando a conexão volta, sem código extra.

## Modelo de dados (RTDB)

```
codes/{codigo6} -> tripId            # lookup para entrar na viagem

trips/{tripId}
  code (6 digitos), name, destinationLat, destinationLng, destinationLabel
  destinationRadius (100/200/500 m), destinationArrivals/{uid}: timestamp
  ownerId, createdAt, ended, activeStopId

  members/{uid}
    name, color, lat, lng, heading, speedKmh, battery
    lastSeen (ServerValue.timestamp), connected (onDisconnect -> false)

  stops/{stopId}
    lat, lng, label, type, radius, createdBy, createdAt
    arrivals/{uid}: timestamp

  messages/{msgId}
    uid, name, text, createdAt

  tracks/{uid}/{pushId}
    lat, lng, ts   # 1 ponto a cada 30 s em movimento
```

## Estratégia offline-first

1. `setPersistenceEnabled(true)` + cache de 20 MB no bootstrap.
2. Escritas de localização são enfileiradas automaticamente pelo SDK quando offline.
3. UI mostra `lastSeen` com rótulo honesto ("agora", "há X min", "sem sinal"). Nunca finge dado fresco.
4. Status efetivo = `connected && lastSeen recente ? (velocidade < 2 ? parado : andando) : sem sinal`.
5. `codes/{code}` e o cache local garantem que o grupo seja reencontrado após reiniciar o app sem rede.
6. Tiles do mapa: `BuiltInMapCachingProvider` do flutter_map configurado em `initMapTileCache()` com diretório persistente (`getApplicationSupportDirectory`), até 450 MB e validade de 180 dias — tiles já vistos são servidos do disco sem depender da rede. O botão de download no cabeçalho do mapa baixa os tiles da rota restante nos zooms 8–15, com margem de ~1 km para cada lado (tema atual; claro baixa `voyager`, escuro baixa `dark_nolabels` + `dark_only_labels`). Offline, o mapa limita o zoom nativo a 15 para ampliar os tiles baixados em vez de ficar em branco. O download em lote usa o CARTO (com `CARTO_KEY`); sem chave, o botão explica que o OSM público não permite baixar tiles em lote.

## Localização em background (Android)

Permissões no manifest: `ACCESS_FINE_LOCATION`, `ACCESS_BACKGROUND_LOCATION`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_LOCATION`, `POST_NOTIFICATIONS`, `WAKE_LOCK`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, `INTERNET`.

O `geolocator` usa `AndroidSettings(foregroundNotificationConfig: ...)`, então a notificação "Comboio em execução" aparece e a amostragem continua com a tela desligada. No S23U (One UI / Android 14+), o usuário precisa autorizar "Permitir o tempo todo", notificações e desativar a otimização de bateria — o app abre a tela de ajustes para isso.

Amostra o GPS a cada 1 s com filtro de posição (descarta amostras com precisão ruim, rejeita saltos impossíveis, congela parado para matar o jitter e suaviza andando). O envio é adaptativo: a cada 1 s acima de 30 km/h, 2 s entre 10 e 30 km/h, 5 s abaixo de 10 km/h e 60 s parado (heartbeat); transições parou/andou são enviadas na hora. A bateria é lida no máximo a cada 45 s.

## Alertas e lógica de viagem

- **Líder:** membro conectado com menor distância até `destination`.
- **Gap:** distância em linha reta entre cada membro e o líder, exibida no marcador e na lista.
- **Parado:** `speed < 2 km/h` com destaque laranja na lista de carros.
- **Chegada em parada:** geofence com raio configurável (80/150/300/500 m) ao redor da parada escreve em `arrivals/{uid}` automaticamente.
- **Chegada ao destino:** geofence de 100/200/500 m (definido na criação) escreve em `destinationArrivals/{uid}`; aparece um selo "Você chegou ao destino!" e o status "🏁 chegou" na lista de carros.
- **Fim da viagem:** dono encerra o trip; marca `ended` e todos param de transmitir.

## Telas

1. **Entrar** — criar viagem (nome, destino **pesquisado** por endereço/POI, ajustável no mapa, raio de chegada e cor) ou entrar por código **numérico de 6 dígitos**.
2. **Mapa** — marcadores dos carros (cor, nome, rumo, gap), marcadores de parada por tipo, círculos de geofence (destino + paradas), linha até o destino, banner de conexão, FABs de nova parada/centralizar/lista, card da parada ativa com "Cheguei".
3. **Ajustes** — nome, cor, ligar/desligar transmissão, permissões, sair/encerrar viagem.

### Busca de lugares

`services/place_search.dart`: Photon/OSM primeiro (POIs como postos e paradouros), Nominatim como fallback (endereços estruturados, ex.: o endereço exato do Airbnb). Sem chave de API, com debounce de 450 ms e viés geográfico pela posição atual. O resultado sugere automaticamente o tipo da parada (combustível/comida/banheiro).

### Rota rodoviária

`services/route_service.dart`: consulta o OSRM (dados OSM, sem chave) e desenha a polilinha real da posição atual até o destino, com pill de distância/tempo estimado. Cache de 5 minutos e recomputação quando o carro se afasta ~3 km. Sem rede, mantém a última rota; se nunca houve rota, cai para a linha reta.

### Navegação turn-by-turn

`RouteService` busca o OSRM com `steps=true` e guarda `RouteStep` (tipo, modificador, rua, local, distância, duração, saída de rotatória). A tela:
- mostra **restante da rota** ("Faltam 327 km • 4h35") calculado pela distância acumulada da polilinha;
- mostra a **próxima manobra** com ícone (esquerda/direita/rotatória/reta), distância e tempo até ela, instrução e a **rua atual**;
- usa ETA proporcional à velocidade média da rota; se faltar < 25 m mostra "Agora".

### Mensagens rápidas

Botão de fórum na lateral abre um bottom sheet com chips ("Vou parar", "Preciso de combustível", "Pode ir", "Estou parado", "Buraco na pista", "Chegando") e campo livre. As mensagens vão para `trips/{tripId}/messages` e as demais pessoas recebem um aviso no mapa (snackbar). O histórico fica no próprio sheet.

### Lista de carros

Mostra nome (com ícone de bateria ao lado), status, distância/gap até o líder, **velocidade em km/h**, há quanto tempo deu sinal e **ETA individual**: "🕒 chega 14:32 • faltam 1h20". O ETA usa o ponto mais próximo de cada carro na rota e a velocidade média do trajeto.

### Replay da viagem

O app grava um ponto de histórico a cada 30 s em movimento em `trips/{tripId}/tracks/{uid}`. O botão de relógio no topo abre uma tela com todas as trilhas coloridas, slider de tempo, play/pause e carros animados ao longo do percurso. Funciona também no modo demo.

### Alertas de "ficou pra trás"

Cada celular compara os membros com o líder a cada atualização:
- mais de **3 km atrás** por **2 min** → alerta;
- **parado** por **5 min** enquanto o líder anda → alerta.
O alerta vira snackbar com o app aberto ou notificação local (canal `comboio_alerts`) com o app em segundo plano, com cooldown de 10 min por membro.

### Câmera do mapa

- **Zoom automático** (padrão): usa `MapController.fitCamera(CameraFit.coordinates(...))` com **apenas os carros recentes** (ignora quem está sem sinal há mais de 10 min), `maxZoom: 16` e padding para os painéis. Reajusta a cada 8 s. Se o usuário girar/arrastar/dar zoom, `onMapEvent` desliga o modo.
- **Enquadrar carros + destino**: segundo botão na lateral, usa o mesmo fit incluindo o destino (útil para ver a rota toda). Cada botão acende quando seu modo está ativo.
- **Modo primeira pessoa**: botão na lateral que centraliza ~100 m à frente do carro, zoom 17 e rumo para cima. A câmera é animada (`AnimationController` de 2,2 s) em vez de pular. A rotação usa a **direção do segmento da rua onde o carro está** (não o heading cru do GPS nem a corda até um ponto distante), com filtro angular e fallback para o GPS quando não há rota. No `flutter_map`, `rotation` positiva gira o mapa no sentido horário, então usamos `-heading` para o rumo ficar para cima; a seta do marcador compensa essa rotação. Quando a precisão do GPS passa de 30 m (comum dentro de prédios), aparece um aviso "GPS ±X m".
- **Posição própria ao vivo**: o marcador e a câmera usam a última amostra do GPS (`TripTracker.livePosition`), não o valor gravado no Firebase (que pode estar até 10 s atrasado). A gravação no RTDB continua a cada 10 s/60 s.
- **Tiles**: o app usa CARTO Voyager **@2x** (chave gratuita, 5 mi req/mês), o que deixa o mapa nítido em telas de alta densidade. No modo primeira pessoa usa a variante **sem rótulos**, porque tiles raster giram os textos junto com o mapa; no modo normal mantém os nomes de rua.
- **Recorte da rota**: a polilinha é cortada no ponto mais próximo do carro e só os pontos à frente (±80° do rumo) são desenhados, evitando o "rabicho" atrás do veículo.
- **Precisão do GPS**: círculo translúcido com o raio de precisão (`position.accuracy`) ao redor do carro próprio.
- **Ancoragem**: o marcador é um `Stack` com `alignment: Alignment.center`, então o centro do ícone do carro fica exatamente na coordenada; nome/bateria acima e distância abaixo.

Inspiração no [Konvoyage](https://www.konvoyage.com/): posição própria em tempo real, velocidade/heading, navegação turn-by-turn com o rumo para cima, mensagens rápidas, ETA por carro, replay e código de 6 caracteres. Voz foi descartada de propósito: o grupo vai usar Waze/Maps em paralelo.

## Modo demonstração

Sem Firebase configurado (ou com `--dart-define=DEMO=true`), o app roda com 3 carros simulados que **percorrem a rota real** buscada no OSRM (líder à frente, outro parado), com geofence disparando chegadas automáticas ao passar perto de paradas e ao chegar ao destino. Inclui queda de sinal intermitente. Serve para testar UI e fluxo no aparelho antes de criar o projeto Firebase.

Com `--dart-define=SHOWCASE=true`, o app abre direto numa viagem de divulgação: três carros na metade do trajeto Guaporé → Capão da Canoa, com os nomes Danrlei, Sadi e Marga, sem GPS real e sem o selo DEMO. É o modo usado para gerar o print em `docs/print-comboio.png`.

## Build / teste

- `flutter analyze` → sem issues.
- `flutter test` → testes de modelo e sessão.
- `flutter build apk --release` → `build/app/outputs/flutter-apk/app-release.apk` (52,9 MB, assinado com a chave debug por enquanto).
- `compileSdk = 37` e `kotlin.incremental=false` em `android/gradle.properties` (necessário nesta máquina: pub cache em `C:` e projeto em `D:`).

## Próximos passos (fase 2)

- Rota desenhada com direções reais e ETA por carro.
- Notificações push quando alguém chegar / ficar pra trás.
- Histórico de tracks e exportação.
- Assinatura de release com keystore própria.
