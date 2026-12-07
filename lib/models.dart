import 'dart:convert';

import 'package:latlong2/latlong.dart';

enum MemberStatus { moving, stopped, offline }

extension MemberStatusX on MemberStatus {
  String get label => switch (this) {
    MemberStatus.moving => 'Andando',
    MemberStatus.stopped => 'Parado',
    MemberStatus.offline => 'Sem sinal',
  };
}

enum StopType { restroom, food, fuel, custom }

extension StopTypeX on StopType {
  String get label => switch (this) {
    StopType.restroom => 'Banheiro',
    StopType.food => 'Comida',
    StopType.fuel => 'Combustível',
    StopType.custom => 'Outro',
  };

  String get emoji => switch (this) {
    StopType.restroom => '🚻',
    StopType.food => '🍽️',
    StopType.fuel => '⛽',
    StopType.custom => '📍',
  };

  static StopType fromString(String? value) => StopType.values.firstWhere(
    (e) => e.name == value,
    orElse: () => StopType.custom,
  );
}

class Member {
  final String uid;
  final String name;
  final int color;
  final LatLng? position;
  final double heading;
  final double speedKmh;
  final int? battery;
  final int lastSeen;
  final bool connected;

  const Member({
    required this.uid,
    required this.name,
    required this.color,
    required this.position,
    required this.heading,
    required this.speedKmh,
    required this.battery,
    required this.lastSeen,
    required this.connected,
  });

  MemberStatus status({
    DateTime? now,
    Duration offlineAfter = const Duration(minutes: 2),
  }) {
    final reference = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (!connected || reference - lastSeen > offlineAfter.inMilliseconds) {
      return MemberStatus.offline;
    }
    return speedKmh < 2 ? MemberStatus.stopped : MemberStatus.moving;
  }

  Member copyWith({
    String? name,
    int? color,
    LatLng? position,
    double? heading,
    double? speedKmh,
    int? battery,
    int? lastSeen,
    bool? connected,
  }) {
    return Member(
      uid: uid,
      name: name ?? this.name,
      color: color ?? this.color,
      position: position ?? this.position,
      heading: heading ?? this.heading,
      speedKmh: speedKmh ?? this.speedKmh,
      battery: battery ?? this.battery,
      lastSeen: lastSeen ?? this.lastSeen,
      connected: connected ?? this.connected,
    );
  }
}

class StopPoint {
  final String id;
  final LatLng position;
  final String label;
  final StopType type;
  final String createdBy;
  final int createdAt;
  final Map<String, int> arrivals;

  /// Raio do geofence em metros.
  final int radius;

  const StopPoint({
    required this.id,
    required this.position,
    required this.label,
    required this.type,
    required this.createdBy,
    required this.createdAt,
    required this.arrivals,
    this.radius = 80,
  });

  StopPoint copyWith({Map<String, int>? arrivals, int? radius}) => StopPoint(
    id: id,
    position: position,
    label: label,
    type: type,
    createdBy: createdBy,
    createdAt: createdAt,
    arrivals: arrivals ?? this.arrivals,
    radius: radius ?? this.radius,
  );
}

class TripSnapshot {
  final String id;
  final String code;
  final String name;
  final LatLng? destination;
  final String destinationLabel;
  final String? activeStopId;
  final List<Member> members;
  final List<StopPoint> stops;
  final bool ended;

  /// Raio do geofence do destino final (ex.: a casa/capão do Airbnb).
  final int destinationRadius;
  final Map<String, int> destinationArrivals;

  /// Últimas mensagens rápidas do grupo, em ordem cronológica.
  final List<MemberMessage> messages;

  const TripSnapshot({
    required this.id,
    required this.code,
    required this.name,
    required this.destination,
    required this.destinationLabel,
    required this.activeStopId,
    required this.members,
    required this.stops,
    required this.ended,
    this.destinationRadius = 200,
    this.destinationArrivals = const {},
    this.messages = const [],
  });

  static const empty = TripSnapshot(
    id: '',
    code: '',
    name: '',
    destination: null,
    destinationLabel: '',
    activeStopId: null,
    members: [],
    stops: [],
    ended: false,
  );
}

class TrackPoint {
  final LatLng position;
  final int timestamp;

  const TrackPoint({required this.position, required this.timestamp});
}

class MemberMessage {
  final String id;
  final String uid;
  final String name;
  final String text;
  final int createdAt;

  const MemberMessage({
    required this.id,
    required this.uid,
    required this.name,
    required this.text,
    required this.createdAt,
  });
}

class Session {
  final String tripId;
  final String uid;
  final String name;
  final int color;
  final bool isOwner;

  const Session({
    required this.tripId,
    required this.uid,
    required this.name,
    required this.color,
    required this.isOwner,
  });

  Map<String, dynamic> toJson() => {
    'tripId': tripId,
    'uid': uid,
    'name': name,
    'color': color,
    'isOwner': isOwner,
  };

  factory Session.fromJson(Map<String, dynamic> json) => Session(
    tripId: json['tripId'] as String,
    uid: json['uid'] as String,
    name: json['name'] as String,
    color: json['color'] as int,
    isOwner: json['isOwner'] as bool? ?? false,
  );

  String toStorage() => jsonEncode(toJson());

  static Session? fromStorage(String value) {
    try {
      return Session.fromJson(jsonDecode(value) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}
