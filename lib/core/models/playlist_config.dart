import 'package:equatable/equatable.dart';

/// Configuration d'une playlist Xtream Codes
///
/// Stores credentials for connecting to an Xtream server
class PlaylistConfig extends Equatable {
  final String id;

  final String name;

  /// Xtream server URL (without trailing slash)
  final String dns;

  final String username;

  /// Mot de passe Xtream
  final String password;

  final DateTime createdAt;

  final bool isActive;

  const PlaylistConfig({
    required this.id,
    required this.name,
    required this.dns,
    required this.username,
    required this.password,
    required this.createdAt,
    this.isActive = true,
  });

  /// Creates a copy of this playlist with updated fields
  PlaylistConfig copyWith({
    String? id,
    String? name,
    String? dns,
    String? username,
    String? password,
    DateTime? createdAt,
    bool? isActive,
  }) {
    return PlaylistConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      dns: dns ?? this.dns,
      username: username ?? this.username,
      password: password ?? this.password,
      createdAt: createdAt ?? this.createdAt,
      isActive: isActive ?? this.isActive,
    );
  }

  /// Generate Xtream API base URL
  String get apiBaseUrl => '$dns/player_api.php';

  @override
  List<Object?> get props => [
        id,
        name,
        dns,
        username,
        password,
        createdAt,
        isActive,
      ];

  factory PlaylistConfig.fromJson(Map<String, dynamic> json) {
    return PlaylistConfig(
      id: json['id'] as String,
      name: json['name'] as String,
      dns: json['dns'] as String,
      username: json['username'] as String,
      password: json['password'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      isActive: json['isActive'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'dns': dns,
      'username': username,
      'password': password,
      'createdAt': createdAt.toIso8601String(),
      'isActive': isActive,
    };
  }
}
