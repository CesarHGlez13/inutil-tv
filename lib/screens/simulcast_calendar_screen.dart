import 'package:flutter/material.dart';

import '../services/profile_service.dart';
import '../services/tmdb_enrichment_service.dart';
import '../services/tv_mode_service.dart';
import '../services/vod_catalog_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../services/artwork_cache_service.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';

/// Calendario semanal Simulcast (Lunes a Domingo) estilo Crunchyroll.
/// Muestra qué animes estrenan episodio cada día con hora local y estudio,
/// abriendo la ficha real del catálogo al tocar cualquier entrada.
class SimulcastCalendarScreen extends StatefulWidget {
  const SimulcastCalendarScreen({super.key});

  @override
  State<SimulcastCalendarScreen> createState() =>
      _SimulcastCalendarScreenState();
}

class _SimulcastCalendarScreenState extends State<SimulcastCalendarScreen> {
  static const List<({int weekday, String label})> _days = [
    (weekday: 1, label: 'Lun'),
    (weekday: 2, label: 'Mar'),
    (weekday: 3, label: 'Mié'),
    (weekday: 4, label: 'Jue'),
    (weekday: 5, label: 'Vie'),
    (weekday: 6, label: 'Sáb'),
    (weekday: 7, label: 'Dom'),
  ];

  int _selectedWeekday = DateTime.now().weekday;
  bool _loading = true;
  bool _resolvingEntry = false;
  List<SimulcastEntry> _entries = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await TmdbEnrichmentService.instance.fetchWeeklySimulcast();
    if (!mounted) return;
    setState(() {
      _entries = list;
      _loading = false;
    });
  }

  Future<void> _openEntry(SimulcastEntry entry) async {
    if (_resolvingEntry) return;
    setState(() => _resolvingEntry = true);
    try {
      final hits = await VodCatalogService().searchAnime(entry.title);
      if (!mounted) return;
      final item = hits.isNotEmpty ? hits.first : entry.toSearchableVodItem();
      VodDetailModal.show(context, item);
    } finally {
      if (mounted) setState(() => _resolvingEntry = false);
    }
  }

  String _formatHour(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final today = DateTime.now().weekday;

    final kids = ProfileService.instance.isKidsMode;
    final filtered = _entries
        .where((e) => e.weekday == _selectedWeekday)
        .where((e) =>
            !kids || !ProfileService.isExplicitAdult(e.toSearchableVodItem()))
        .toList()
      ..sort((a, b) => a.airingAt.compareTo(b.airingAt));

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: heading),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Calendario Simulcast',
          style: appTabTitleStyle(context).copyWith(fontSize: 19),
        ),
        actions: [
          if (_resolvingEntry)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _days.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final d = _days[idx];
                final selected = d.weekday == _selectedWeekday;
                final isToday = d.weekday == today;
                return TvFocusable(
                  autofocus: isTv && selected,
                  onTap: () => setState(() => _selectedWeekday = d.weekday),
                  borderRadius: BorderRadius.circular(18),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? accent : surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: selected ? accent : border,
                        width: 0.85,
                      ),
                    ),
                    child: Text(
                      isToday ? '${d.label} · Hoy' : d.label,
                      style: TextStyle(
                        color: selected ? onAccent : sub,
                        fontSize: 12.5,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? Center(child: CircularProgressIndicator(color: accent))
                : filtered.isEmpty
                    ? Center(
                        child: Text(
                          'Sin estrenos programados para este día.',
                          style: TextStyle(color: sub, fontSize: 13.5),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (_, idx) {
                          final e = filtered[idx];
                          return TvFocusable(
                            onTap: () => _openEntry(e),
                            borderRadius: BorderRadius.circular(14),
                            focusScale: 1.015,
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: surface,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: border, width: 0.8),
                              ),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(9),
                                    child: SizedBox(
                                      width: 54,
                                      height: 76,
                                      child: FastArtwork(
                                        url: e.coverUrl,
                                        tier: ArtworkTier.poster,
                                        cacheWidth: 160,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 7,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: accent.withValues(
                                                    alpha: 0.16),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                'Ep. ${e.episodeNumber}',
                                                style: TextStyle(
                                                  color: accent,
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              _formatHour(e.airingAt),
                                              style: TextStyle(
                                                color: sub,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          e.title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: heading,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        if (e.studio.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            e.studio,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: sub,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.play_circle_outline_rounded,
                                    color: accent,
                                    size: 26,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
