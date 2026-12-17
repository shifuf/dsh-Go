part of 'agent_backends_api.dart';

class AgentUpdateInfo {
  const AgentUpdateInfo({this.current, required this.latest, required this.available});

  factory AgentUpdateInfo.fromJson(Object? json) {
    final map = asMapOrEmpty(json);
    final latest = asString(map['latest']);
    if (latest == null || latest.isEmpty) throw const FormatException('agent update: missing latest version');
    return AgentUpdateInfo(current: asString(map['current']), latest: latest, available: map['available'] == true);
  }

  final String? current;
  final String latest;
  final bool available;
}
