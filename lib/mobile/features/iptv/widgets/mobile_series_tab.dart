import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/playlist_config.dart';
import '../../../../core/widgets/components/hero_carousel.dart';
import '../../../../features/iptv/models/xtream_models.dart';
import '../../../../features/iptv/providers/xtream_provider.dart';
import '../../../../features/iptv/providers/settings_provider.dart';
import '../screens/mobile_series_detail_screen.dart';
import '../../../../core/theme/app_theme.dart';
import 'mobile_live_tv_tab.dart' show MobileSearchField;
import 'mobile_movies_tab.dart' show MobilePosterTile;
import '../../../../features/iptv/widgets/catalogue_notice.dart';

class MobileSeriesTab extends ConsumerStatefulWidget {
  final PlaylistConfig playlist;
  const MobileSeriesTab({super.key, required this.playlist});

  @override
  ConsumerState<MobileSeriesTab> createState() => _MobileSeriesTabState();
}

class _MobileSeriesTabState extends ConsumerState<MobileSeriesTab> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final List<Series> _series = [];
  List<Series>? _searchResults;
  String _searchQuery = '';
  bool _isLoading = false;

  /// Dernier chargement en échec : affiché avec « Réessayer », et le
  /// défilement ne relance plus la requête en boucle.
  String? _loadError;
  bool _isSearching = false;
  bool _hasMore = true;
  int _currentOffset = 0;

  /// Incrémenté quand le filtre change : une page encore en route pour
  /// l'ancien filtre est ignorée.
  int _generation = 0;
  static const int _pageSize = 50;
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _loadMoreSeries();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (!_isLoading &&
        _hasMore &&
        _scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent * 0.8) {
      _loadMoreSeries();
    }
  }

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    setState(() {
      _searchQuery = query;
      if (query.isEmpty) {
        _searchResults = null;
        _isSearching = false;
      }
    });

    if (query.length >= 2) {
      _searchDebounce = Timer(const Duration(milliseconds: 500), () {
        _performSearch(query);
      });
    }
  }

  Future<void> _performSearch(String query) async {
    if (query.isEmpty) return;
    setState(() => _isSearching = true);

    try {
      final service = ref.read(xtreamServiceProvider(widget.playlist));
      final results = await service.searchSeries(
        query,
        keywords: ref.read(iptvSettingsProvider).seriesKeywords,
      );

      if (mounted && _searchQuery == query) {
        setState(() {
          _searchResults = results;
          _isSearching = false;
        });
      }
    } catch (e) {
      if (mounted && _searchQuery == query) {
        setState(() => _isSearching = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Recherche impossible. Vérifiez la connexion.'),
          ),
        );
      }
    }
  }

  /// Filtre de catégories modifié (ou arrivé après l'ouverture de
  /// l'onglet) : on repart de la première page du catalogue filtré.
  void _reloadCatalogue() {
    setState(() {
      _generation++;
      _series.clear();
      _currentOffset = 0;
      _hasMore = true;
      _isLoading = false;
      _loadError = null;
    });
    _loadMoreSeries();
  }

  Future<void> _loadMoreSeries() async {
    if (_isLoading || !_hasMore || !mounted || _loadError != null) return;

    setState(() => _isLoading = true);

    try {
      final generation = _generation;
      final service = ref.read(xtreamServiceProvider(widget.playlist));
      final newSeries = await service.getSeriesPaginated(
        offset: _currentOffset,
        limit: _pageSize,
        keywords: ref.read(iptvSettingsProvider).seriesKeywords,
      );
      if (generation != _generation) return;

      if (mounted) {
        setState(() {
          _series.addAll(newSeries);
          _currentOffset += _pageSize;
          _hasMore = newSeries.length == _pageSize;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = 'Impossible de charger les séries. Vérifiez la connexion.';
      });
    }
  }

  void _retryLoad() {
    setState(() => _loadError = null);
    _loadMoreSeries();
  }

  String? _formatRating(String? rating) {
    if (rating == null || rating.isEmpty) return null;
    final value = double.tryParse(rating);
    if (value != null) {
      return value.toStringAsFixed(1);
    }
    return rating;
  }

  String _getProxiedImageUrl(String? originalUrl, WidgetRef ref) {
    if (originalUrl == null || originalUrl.isEmpty) return '';
    if (originalUrl.startsWith('http')) {
      final service = ref.read(xtreamServiceProvider(widget.playlist));
      return '${service.backendBaseUrl}/api/xtream/$originalUrl';
    }
    return originalUrl;
  }

  void _openSeries(Series series) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            MobileSeriesDetailScreen(series: series, playlist: widget.playlist),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // On ne se reconstruit que si le filtre Séries change ; la valeur lue est la
    // plus récente.
    ref.watch(iptvSettingsProvider.select((s) => s.seriesCategoryFilter));
    final settings = ref.read(iptvSettingsProvider);
    ref.listen(iptvSettingsProvider.select((s) => s.seriesKeywords.join(',')), (
      previous,
      next,
    ) {
      if (previous != next) _reloadCatalogue();
    });

    List<Series> displaySeries;
    if (_searchQuery.isNotEmpty && _searchResults != null) {
      displaySeries = _searchResults!;
    } else {
      displaySeries = settings.seriesKeywords.isEmpty
          ? _series
          : _series
                .where((s) => settings.matchesSeriesFilter(s.categoryName))
                .toList();
    }

    final heroItems = displaySeries
        .take(3)
        .map(
          (s) => HeroItem(
            id: s.seriesId.toString(),
            title: s.name,
            imageUrl: _getProxiedImageUrl(s.cover, ref),
            subtitle: s.rating != null
                ? 'Note ${_formatRating(s.rating)}'
                : null,
            onMoreInfo: () => _openSeries(s),
          ),
        )
        .toList();

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        controller: _scrollController,
        slivers: [
          // Large title + search
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              child: Text(
                'Séries',
                style: AppTheme.display(
                  fontSize: 34,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: MobileSearchField(
                controller: _searchController,
                hint: 'Rechercher une série',
                showClear: _searchQuery.isNotEmpty,
                busy: _isSearching,
                onChanged: _onSearchChanged,
                onClear: () {
                  _searchController.clear();
                  _onSearchChanged('');
                },
              ),
            ),
          ),

          // Hero Section
          if (_searchQuery.isEmpty && heroItems.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: SizedBox(
                  height: 250,
                  child: HeroCarousel(
                    items: heroItems,
                    onTap: (item) {
                      try {
                        final series = _series.firstWhere(
                          (s) => s.seriesId.toString() == item.id,
                        );
                        _openSeries(series);
                      } catch (e) {
                        // Fallback
                      }
                    },
                  ),
                ),
              ),
            ),

          // Grid
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverLayoutBuilder(
              builder: (context, constraints) {
                return SliverGrid(
                  gridDelegate: MobilePosterTile.gridDelegate(
                    constraints.crossAxisExtent,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    if (index >= displaySeries.length) return null;
                    final series = displaySeries[index];
                    final rating = _formatRating(series.rating);
                    return MobilePosterTile(
                      title: series.name,
                      imageUrl: _getProxiedImageUrl(series.cover, ref),
                      meta: rating == null ? null : '$rating / 10',
                      placeholderIcon: Icons.layers_outlined,
                      onTap: () => _openSeries(series),
                    );
                  }, childCount: displaySeries.length),
                );
              },
            ),
          ),

          if (_loadError != null && _searchResults == null)
            SliverToBoxAdapter(
              child: CatalogueNotice(message: _loadError!, onRetry: _retryLoad),
            )
          else if (!_isLoading && !_isSearching && displaySeries.isEmpty)
            SliverToBoxAdapter(
              child: CatalogueNotice(
                message: _searchResults != null ? 'Aucune série ne correspond' : 'Aucune série : vérifiez le filtre des catégories dans Réglages.',
              ),
            ),

          if (_isLoading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
        ],
      ),
    );
  }
}
