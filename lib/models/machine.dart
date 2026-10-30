class Machine {
  final String id;
  String name;
  String ip;
  int port;
  DateTime? lastConnected;

  Machine({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    this.lastConnected,
  });

  Machine copy() => Machine(
        id: id,
        name: name,
        ip: ip,
        port: port,
        lastConnected: lastConnected,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'ip': ip,
        'port': port,
        'lastConnected': lastConnected?.toIso8601String(),
      };

  factory Machine.fromJson(Map<String, dynamic> json) => Machine(
        id: json['id'] as String,
        name: json['name'] as String,
        ip: json['ip'] as String,
        port: json['port'] as int,
        lastConnected: json['lastConnected'] != null
            ? DateTime.parse(json['lastConnected'] as String)
            : null,
      );
}
