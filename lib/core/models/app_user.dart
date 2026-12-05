import 'package:equatable/equatable.dart';

/// Utilisateur local de l'application
/// 
/// Identifiants (mot de passe haché) et droit d'administration.
class AppUser extends Equatable {
  final String id;

  final String username;

  /// Password hash in format "salt:hash"
  final String passwordHash;

  final bool isAdmin;

  /// List of playlist IDs assigned to this user
  final List<String> assignedPlaylistIds;

  final DateTime createdAt;

  const AppUser({
    required this.id,
    required this.username,
    required this.passwordHash,
    this.isAdmin = false,
    this.assignedPlaylistIds = const [],
    required this.createdAt,
  });

  /// Creates a copy of this user with updated fields
  AppUser copyWith({
    String? id,
    String? username,
    String? passwordHash,
    bool? isAdmin,
    List<String>? assignedPlaylistIds,
    DateTime? createdAt,
  }) {
    return AppUser(
      id: id ?? this.id,
      username: username ?? this.username,
      passwordHash: passwordHash ?? this.passwordHash,
      isAdmin: isAdmin ?? this.isAdmin,
      assignedPlaylistIds: assignedPlaylistIds ?? this.assignedPlaylistIds,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  List<Object?> get props => [
        id,
        username,
        passwordHash,
        isAdmin,
        assignedPlaylistIds,
        createdAt,
      ];
}
