import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';

/// Ligne d'état d'une liste : vide, ou en échec avec « Réessayer ».
///
/// Même texte discret que « Aucune chaîne » du Direct. Sans elle, une grille
/// vide et une grille en panne se ressemblaient : un écran noir.
class CatalogueNotice extends StatelessWidget {
  const CatalogueNotice({super.key, required this.message, this.onRetry});

  final String message;

  /// Présent seulement après un échec.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTheme.body(fontSize: 15, color: AppColors.textMuted),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 12),
            TextButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ],
      ),
    );
  }
}
