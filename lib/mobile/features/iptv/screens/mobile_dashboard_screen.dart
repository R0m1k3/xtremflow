import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/api/authed_http.dart';
import '../../../../core/models/playlist_config.dart';
import '../../../../core/navigation/search_requests.dart';
import '../../../../core/widgets/lazy_indexed_stack.dart';
import '../../../widgets/mobile_scaffold.dart';
import '../../../theme/mobile_theme.dart';
import '../../../../features/iptv/widgets/recordings_tab.dart';
import '../widgets/mobile_live_tv_tab.dart';
import '../widgets/mobile_movies_tab.dart';
import '../widgets/mobile_series_tab.dart';
import '../widgets/mobile_settings_tab.dart';

class MobileDashboardScreen extends ConsumerStatefulWidget {
  final PlaylistConfig playlist;

  const MobileDashboardScreen({super.key, required this.playlist});

  @override
  ConsumerState<MobileDashboardScreen> createState() =>
      _MobileDashboardScreenState();
}

class _MobileDashboardScreenState extends ConsumerState<MobileDashboardScreen> {
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    activeTab.value = _currentIndex;
  }

  @override
  Widget build(BuildContext context) {
    // Toutes les requêtes /api/* de ce tableau de bord visent cette IPTV.
    AuthedHttp.usePlaylist(widget.playlist.id, json: widget.playlist.toJson());
    return Theme(
      data: MobileTheme.darkTheme,
      child: MobileScaffold(
        currentIndex: _currentIndex,
        onIndexChanged: (index) {
          setState(() {
            _currentIndex = index;
          });
          activeTab.value = index;
        },
        // Un onglet n'est construit qu'à sa première ouverture, puis gardé en
        // vie (position de scroll, catalogues chargés). Même approche que le
        // dashboard desktop.
        child: LazyIndexedStack(
          index: _currentIndex,
          builders: [
            (_) => MobileLiveTVTab(playlist: widget.playlist),
            (_) => MobileMoviesTab(playlist: widget.playlist),
            (_) => MobileSeriesTab(playlist: widget.playlist),
            (_) => RecordingsTab(playlist: widget.playlist),
            (_) => const MobileSettingsTab(),
          ],
        ),
      ),
    );
  }
}
