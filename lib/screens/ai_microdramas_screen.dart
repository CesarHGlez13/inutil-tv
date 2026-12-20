import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/ai_microdrama_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';

/// Sección aislada **Microdramas IA** (StardustTV y plataformas similares).
///
/// Catálogo masivo de series verticales/cortos generados o distribuidos por IA,
/// reproducidos 1080p in-app vía HLS público, sin mezclarlos con Cine,
/// Series tradicionales ni Anime.
class AiMicrodramasScreen extends StatefulWidget {
  const AiMicrodramasScreen({super.key});

  @override
  State<AiMicrodramasScreen> createState() => _AiMicrodramasScreenState();
}

class _AiMicrodramasScreenState extends State<AiMicrodramasScreen> {
  static const List<String> _categories = [
    'Todo',
    'Series IA',
    'Cortos IA',
    'Español',
    'Doblado',
    'Subtitulado',
    'Romance',
    'Acción',
  ];

  final _svc = AiMicrodramaService.instance;
  String _selectedCategory = 'Todo';

  @override
  void initState() {
    super.initState();
    _svc.initialize();
  }

  void _openItem(VodItem item) {
    final recs = _svc.items.where((x) => x.id != item.id).take(8).toList();
    VodDetailModal.show(
      context,
      item,
      recommendations: recs,
      onSelectSimilar: _openItem,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isTv = TvModeService.of(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    const mdAccent = Color(0xFF0EA5E9);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: headingColor),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: mdAccent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: mdAccent.withValues(alpha: 0.55),
                  width: 0.8,
                ),
              ),
              child: const Text(
                'IA · SERIES',
                style: TextStyle(
                  color: Color(0xFF7DD3FC),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Microdramas IA',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: appTabTitleStyle(context).copyWith(fontSize: 19),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Actualizar catálogo',
            icon: Icon(Icons.refresh_rounded, color: subColor, size: 21),
            onPressed: () => _svc.refreshFromRemoteIfStale(force: true),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _svc,
        builder: (context, _) {
          final items = _svc.filterByCategory(_selectedCategory);
          final width = MediaQuery.sizeOf(context).width;
          final cols = width > 1000 ? 4 : (width > 650 ? 3 : (isTv ? 3 : 2));

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                child: Text(
                  'Catálogo masivo de series IA · Reproducción directa 1080p sin anuncios',
                  style: TextStyle(color: subColor, fontSize: 12),
                ),
              ),
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final c = _categories[idx];
                    final active = c == _selectedCategory;
                    return TvFocusable(
                      autofocus: isTv && idx == 0,
                      onTap: () => setState(() => _selectedCategory = c),
                      borderRadius: BorderRadius.circular(18),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: active ? mdAccent : surface,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: active ? mdAccent : border,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          c,
                          style: TextStyle(
                            color: active ? Colors.white : subColor,
                            fontSize: 12,
                            fontWeight:
                                active ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Text(
                          'No hay títulos en "$_selectedCategory" por ahora.',
                          style: TextStyle(color: subColor, fontSize: 13.5),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 14,
                          childAspectRatio: 1.12,
                        ),
                        itemCount: items.length,
                        itemBuilder: (_, idx) =>
                            _buildMdCard(context, items[idx], mdAccent),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMdCard(BuildContext context, VodItem item, Color mdAccent) {
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);

    return TvFocusable(
      onTap: () => _openItem(item),
      borderRadius: BorderRadius.circular(14),
      focusScale: 1.03,
      child: Container(
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: border, width: 0.8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FastArtwork(
                    url: item.poster,
                    tier: ArtworkTier.thumbnail,
                    cacheWidth: 480,
                    fit: BoxFit.cover,
                  ),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: mdAccent.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        item.isSeries ? 'SERIE IA' : 'CORTO IA',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                  ),
                  if (item.duration.isNotEmpty)
                    Positioned(
                      bottom: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          item.duration,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: heading,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.genre,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: sub, fontSize: 10.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
