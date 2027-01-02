## 3.3.132

- **APK unificado liviano (~27 MB):** eliminada la división de APK (`tv`/`phone`) y movidos todos los emuladores, BIOS pesadas y drivers Mesa Turnip al servidor (`api.inutix.com/v1/arcade/emulators` con respaldo automático en `backup.inutix.com`), reduciendo hasta un **80%** el peso de la app.
- **Gestor de Emuladores bajo demanda:** el usuario elige qué emuladores descargar o eliminar cuando quiera (con verificación SHA-256 y descarga directa al abrir un juego). Incluye soporte dinámico para los 18 cores Libretro y los motores Vulkan (Xbox, Xbox 360 y Switch) con BIOS y drivers configurados.
- **Modo TV inteligente automático:** la misma app detecta Android TV y oculta automáticamente las consolas 3D/pesadas, mostrando solo los 7 sistemas 2D ligeros descargables bajo demanda.

## 3.3.131

- Edición **TV Light** (`flavor tv`, `TV_LIGHT=true`) con actualización OTA dedicada por flavor (`armeabi_v7a_tv` / `arm64_v8a_tv`) y respaldo automático a las claves ABI estándar para mantener compatibilidad total con teléfonos (`flavor phone`) y versiones anteriores.
- Correcciones de **Arcade** y compatibilidad con el **Modo Juego** nativo de Android (rendimiento/batería, protección térmica, mejoras de catálogo, emuladores y controles), compilado con numeración unificada para actualización directa sobre instalaciones 7400.
- Reparada la vinculación de Smart TV por **código QR** y manejo de sesión 401 entre TV sin sesión y celular con sesión activa (`api.inutix.com` con respaldo automático para clientes previos).

## 3.3.130

- Rediseño visual completo del **Modo Consola** en vertical y horizontal: corregido el fondo hero en vertical para cubrir el banner de borde a borde (`SizedBox.expand`), y sustituidas las miniaturas aplastadas en la Rueda de Sistemas horizontal por tarjetas compactas legibles estilo portátil.
- Proporción real de carátulas por sistema en Destacados, Coverflow y Hero (sin recortar logos en cajas cuadradas de GBA, PS1, GB, GBC, NDS y Dreamcast, y sin barras negras arriba/abajo), con títulos de hasta 2 líneas y margen holgado para el brillo activo.
- Contraste AA/AAA automático en textos, etiquetas y botones de acento sobre fondo OLED oscuro, fabricantes corregidos para Xbox / Xbox 360 (`MICROSOFT`) y Wii U / Switch (`NINTENDO`), barra inferior con desvanecimiento suave y glifo vectorial limpio, y panel de Mods GTA SA limpio dentro del Modo Consola.

## 3.3.129

- Panel **Mods GTA San Andreas (PS2)** rediseñado para pantalla horizontal y vertical: encabezado compacto fijo y desplazamiento único fluido sin textos cortados ni listas aplastadas.
- Tienda de mods limpia y enfocada a contenido jugable: ocultados enlaces técnicos de código fuente y repositorios, eliminadas por completo etiquetas `PENDIENTE`, rutas internas (`pcsx2/textures/...`, `core_audio_stable`) y textos técnicos en descripciones.
- Activación directa en un toque (`Usar`) en ediciones descargadas como GTA V Legacy y Anime Legend (Dragon Ball / Naruto / One Piece), con progreso de descarga en barra superior derecha sin tapar `SELECT`/`START`.

## 3.3.128

- Eliminado el doble letterbox en los motores nativos C++ OpenGL ES y Vulkan (`inutix_gl_renderer` y `inutix_vk_renderer`): pantalla completa 100% real sin franjas negras internas en PS2 widescreen, Wii U, Xbox, Xbox 360, PSP, Wii, GameCube y retro; PS2 balanceado sube a buffer panorámico 854×480.
- Corregido el bug que forzaba D-Pad en lugar de stick analógico al abrir Wii U, PSP, Wii, GameCube, Xbox, Xbox 360, 3DS y Dreamcast (preferencia ahora independiente por consola).
- Catálogos y carátulas pulidos: portadas HD verificadas en Xbox 360 (GTA IV, Halo 3: ODST, Gears of War 2, Dead Rising 2) y Nintendo Switch (Cuphead, Dark Souls, Switch Sports, WarioWare, Grandia, Castlevania, Zelda BOTW, Mario Kart 8 Deluxe, etc.), títulos descargables al frente de Switch, `.iso` directos en Halo 2, Burnout 3 y Bayonetta, y filtro de demos/apps promocionales en Wii U.
- UI limpia en Detalles, Mods GTA SA y Modo Consola: eliminados textos técnicos internos (`Solo teléfono · Core ...`), chips duplicados de RAM, etiquetas `PENDIENTE ARCHIVO`, progreso de descarga en MB reales, píldora de fabricante legible con fondo oscuro y carátulas en Destacados sin recorte lateral.

## 3.3.127

- Pantalla completa real en juegos y emuladores (borde a borde con soporte de notch `shortEdges`), con selector rápido `Aspecto: Completa / 16:9 / Original` en el menú del emulador y restauración limpia de orientación al salir.
- Sistema universal de **Trucos** disponible en todos los juegos y consolas: motor nativo Libretro (`retro_cheat_set`), catálogo completo de 56 trucos para GTA San Andreas (PS2) por categorías, packs listos para clásicos de PS2, PSP, PS1, N64, SNES, NES, GBA, NDS, Genesis y GB/GBC, buscador instantáneo y códigos personalizados guardados por juego.
- Modo Consola y Arcade pulidos: corregidas portadas y fondos de PlayStation 2 y Xbox 360, proporción de carátulas en destacados sin recortes, botón Atrás regresa a la rueda de sistemas, fallback limpio sin texto encimado en Hero y Seguir jugando, y los 8 clásicos destacados de Wii U ahora usan formato `.wua` directo para Cemu Vulkan.

## 3.3.126

- Wii U negro corregido: constantes Vulkan `RETRO_ENVIRONMENT_EXPERIMENTAL` y Mario Kart 8 ahora apunta a `.wua` directo.

## 3.3.125

- Catálogo ampliado: Xbox 1.458 títulos, Xbox 360 403 y Nintendo Switch 33 juegos verificados.

## 3.3.124

- Catálogo ampliado: Xbox 1.458 títulos, Xbox 360 403 y Nintendo Switch 33 juegos verificados.

## 3.3.123

- Eliminada la sección Homebrew Legal (servicio, pantalla, entradas en Arcade y Modo Consola y su test): solo se usa el catálogo real Archive.org multi-colección.

## 3.3.122

- Catálogo real multi-colección Archive.org: PS2 pasa de 1 parte (~90 CHD) a 16 partes públicas verificadas (697 CHD) y Wii U de 8 clásicos a 3 colecciones eShop (2.919 WUA), cargadas en paralelo con caché v4 y fallback a clásicos. Xbox/360 quedan en clásicos (0 colecciones públicas sin login).

## 3.3.121

- Nueva sección aparte **Homebrew Legal** (100% legal, sin login, sin Archive.org): 16 ítems verificados HTTP 200/206 de Open Shop Channel (Wii), ForTheUsers (Switch/Wii U) y GitHub Releases (Xbox/Xbox 360), más RetroArch 1.22.2 directo de Libretro Buildbot para PS2/Wii/Wii U/Switch.
- Entradas desde Arcade y Modo Consola (pantalla `ArcadeHomebrewScreen` con buscador, filtros por consola y descarga/juego).

## 3.3.120

- Presentador nativo Vulkan (`RETRO_HW_CONTEXT_VULKAN`) en C++ para habilitar **Xbox Clásico** (`xemu` + BIOS/HDD incluidos), **Xbox 360** (`xenia_edge`) y **Nintendo Wii U** (`Cemu`) en teléfonos Android compatibles con Vulkan, más puente directo a emulador externo para **Nintendo Switch** (Eden/Citron/Sudachi/Yuzu/Kenji-NX). TV Box se mantiene estricto en retro/GLES.
- Controles y trucos de PlayStation 2 / GTA San Andreas corregidos: soporte real de `RETRO_DEVICE_INDEX_ANALOG_BUTTON`, conmutador 1-toque **Stick ↔ Cruceta** (corregido bloqueo que impedía mostrar D-Pad en PS2) y menú integrado **Trucos GTA SA** con 12 trucos oficiales inyectados cuadro a cuadro.
- Guardado de partidas PS2/3D reparado: límite de save states elevado de 32 MB a 256 MB, espera de snapshot de 80 ms a 3000 ms, SRAM a 16 MB, Memory Card Slot 1 (`pcsx2_memcard_slot1_enable`) y directorios `memcards/` preparados automáticamente.
- Lógica de mods PS2 corregida: `pcsx2_cheats=enabled`, parches `.pnach` replicados en los 4 CRCs USA de GTA SA y selector de **Edición activa (ISO/CHD)** para arrancar directamente ediciones descargadas (*GTA V Legacy PS2*, *Anime Legend CHD*, etc.).

## 3.3.119

- 17 consolas 100% reales y jugables con core nativo GLES, catalogo y caratulas verificadas (nuevas: GameCube, Nintendo 3DS, Sega Dreamcast y Sega Saturn + 7 clasicos extra de PS2; eliminadas consolas fantasma sin core).
- Modo Consola redisenado estilo Batocera Art Book Next / R36S ArkOS con Wheel de Sistemas, biblioteca horizontal/vertical sin recortes, buscador en vivo, filtros y vista Lista/Caratulas.

## 3.3.118

- Modo consola estilo Batocera/R36S Art Book Next en vertical y horizontal.
- Descargas de mods en paralelo 4x Range con reanudacion y cache; sin pendientes.

## 3.3.117

- Xbox, Xbox 360 y Wii U preparadas: cores arm64 descargados, perfiles optimizados por gama, catalogo y caratulas verificadas. Switch y Xbox One quedan como placeholder sin core real.

## 3.3.116

- Descargas de mods en segundo plano con progreso global, reanudacion y sincronizacion (fin del pendiente archivo).
- Modo consola estilo Batocera/R36S: full-screen, carrusel de caratulas y navegacion por consola.

## 3.3.115

- Separacion automatica TV vs Android: TV solo retro arcade 1-2 GB (Wii solo >=4 GB RAM); telefono muestra todas las consolas con badge honesto y cores pesados bajo demanda.

## 3.3.114

- Caratulas Wii (6.349) en el indice de boxarts y boxart exacto para Wii Sports Resort y Mario Kart Wii.
- 5 mods GTA SA con URL verificada HTTP 200 (ISO PS2 remaster y CHD Anime Legend); Itachi y superdeportivos quedan pendiente sin inventar URLs.
- Xbox, Xbox 360, Wii U, Xbox One y Switch documentadas como no compatibles (API/Vulkan sin presentacion).

## 3.3.113

- Wii (Dolphin) agregada en arm64; Xbox/Wii U/360/One/Switch marcadas como no compatibles en TV.
- Tienda/buscador de mods GTA SA: buscas, descargas y aplicas en tiempo real (34 mods, 7 categorias).

## 3.3.112

- TV retro 100% automatico: perfiles de rendimiento por consola y gama (sin configuracion), BIOS PS1 y NDS empaquetadas y auto-extraidas, solo juegos retro.

## 3.3.111

- GTA SA PS2: 28 mods hyperrealistas (HD mundo/personajes/armas/vehiculos, SilentPatch, CLEO4, OPL Widescreen) con logica base vs mod y presets Base/Balanceado/Hyperrealista por gama de dispositivo.

## 3.3.110

- Fix OTA: `AppInfo.appVersion` sincronizada con pubspec (3.3.110). Antes la app instalada seguia creyendo ser 3.3.108 y pedía actualización en bucle.

## 3.3.109

- PS2 GTA San Andreas: modo quality sin upscale 2x (audio 100 ms, FBO acotado a pantalla) para no perder FPS ni ralentizar el audio.
- 22 mods profesionales sincronizados (core/hybrid/file) con estado real y 9 descargas verificadas.
- Camara R por arrastre tactil en pantalla; al conectar un mando fisico se usa el stick R fisico.

# Changelog — Inutix TV

## 3.3.108 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.107 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.106 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.105 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.104 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.103 — 2027-01-01

- Mejoras generales: optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.102 — 2026-12-31
- **Mejoras generales:** optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.101 — 2026-12-31
- **Mejoras generales:** optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.100 — 2026-12-30
- **Mejoras generales:** optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.99 — 2026-12-30
- **Mejoras generales:** optimizaciones de rendimiento, estabilidad y experiencia de uso.

## 3.3.98 — 2026-12-30
- **Animaciones de temporada y cuenta regresiva de Año Nuevo en tu zona horaria real:** ventana exacta de 24 horas (31 dic 12:00 a 1 ene 12:00 en tu zona IANA local), saludo «¡Feliz Año Nuevo!» con fuegos artificiales tras la medianoche y montajes ligeros acotados a la cabecera, el tercio superior del reproductor y días exactos de celebración.
- **TV en Vivo sin recargas al expandir a pantalla completa:** transición instantánea al rotar o ampliar el canal y respaldo automático de espejos en vivo.
- **Catálogo verificado y búsqueda más rápida:** prioriza películas, series y anime validados, oculta enlaces caídos al instante sin requerir nueva versión y recupera la conexión limpiamente al cambiar entre Wi-Fi y 4G/5G.
- **Contraste pulido en Modo Claro y mensajes claros con Reintentar:** legibilidad cuidada con Blanco Puro y navegación D-Pad limpia en Smart TV.

## 3.3.97 — 2026-12-27
- **Registro de dispositivos TV y estabilidad general:** mejora la sincronización de dispositivos vinculados en tu cuenta.

## 3.3.96 — 2026-12-24
- **Control remoto de secciones por cuenta:** soporte para ajustes de contenido desde configuración de cuenta.

## 3.3.95 — 2026-12-23
- **Sincronización definitiva en Multijugador Arcade (todas las consolas):** corrige los desfases donde cada jugador veía estados distintos de la partida (como vidas o posiciones diferentes), con detección y recuperación automática instantánea ante picos o cortes de red.
- **PlayStation 1 (PS1) fluido en multijugador en línea:** arranque sincronizado desde el primer segundo, cargas mucho más rápidas y estables en datos móviles y Wi-Fi, y compatibilidad total sin tirones ni reinicios inesperados.
- **Joystick táctil y mandos Bluetooth/USB en línea:** control preciso y sincronizado al usar stick analógico o cruceta en juegos de PS1, Nintendo 64 y consolas clásicas.

## 3.3.94 — 2026-12-23
- **Multijugador Arcade real para 3 y 4 jugadores:** el 3.º y 4.º jugador ahora responden al instante y se mantienen sincronizados en partidas En Línea y Wi-Fi Local junto a J1 y J2.
- **Soporte automático de Multitap en PlayStation 1 y Super Nintendo:** compatibilidad directa en clásicos de 3 y 4 jugadores como Crash Team Racing, Crash Bash, Bomberman y NBA Jam sin configuraciones extra.
- **Mandos Bluetooth y USB para cada jugador:** los controles físicos conectados en dispositivos invitados ahora se asignan automáticamente al jugador correspondiente (J2, J3 o J4).

## 3.3.93 — 2026-12-23
- **Inutix Arcade con nuevo diseño nativo y catálogo profesional:** tarjetas con arte real por consola y por saga integradas al tema de la app, filtros combinables por consola (Multijugador, Español, Favoritos y Género), Hub dedicado por sistema, gráficos 2× HD en PlayStation 1 y PSP, y 5 ranuras de guardado con miniatura real de tu partida.
- **Editor libre de controles táctiles botón por botón:** acomoda cada botón individualmente en pantalla sin cajas rígidas, con cruceta continua, posiciones independientes en vertical y horizontal, y compatibilidad total en Maquinitas (Neo Geo y Capcom) sin cierres inesperados.
- **Multijugador Arcade en línea más rápido:** nueva conexión directa de baja latencia para partidas fluidas a 60 FPS en Wi-Fi y datos móviles.
- **Reproducción optimizada en datos móviles y Audio Espacial:** pre-selección de servidores válidos antes de reproducir, arranque directo sin cambios innecesarios de servidor al usar Audio Espacial o Modo Noche, saltos estables al adelantar minutos largos y mayor disponibilidad en estrenos de Películas, Series y Anime.
- **TV en Vivo más confiable:** apertura directa sin pantalla negra en señales como Multimedios y Canal 6, con recuperación automática de transmisión.

## 3.3.92 — 2026-12-21
- **Inutix Arcade renovado con 11 consolas y +22,000 juegos:** ahora incluye PSP, Maquinitas (Neo Geo y Capcom) y Nintendo DS junto a PS1, N64, SNES, GBA, NES, Sega Genesis y Game Boy, con carátulas HD y juego 100% sin internet.
- **Más de 1,300 juegos en Español con filtro dedicado:** nueva pestaña Español y etiqueta ESP en el catálogo de Arcade; ahora los juegos multi-idioma y clásicos destacados inician automáticamente en español.
- **Personalización total de controles y pantalla:** mueve los botones libremente donde quieras en pantalla, elige diseños rápidos (Estándar, Compacto, Dedos grandes o Modo Zurdo), ajusta tamaño independiente del D-Pad y botones, transparencia, zona muerta, vibración graduada, botón TURBO de disparo rápido, botón combo A+B, relación de pantalla y 3 ranuras de guardado por juego.
- **Multijugador en línea mucho más fluido y sin congelamientos:** partidas a 60 FPS constantes incluso combinando Wi-Fi y datos móviles, reconexión automática si cambias de red o sales momentáneamente de la app, y vista horizontal optimizada.
- **Fluidez superior en todos los equipos y Android TV:** arranque instantáneo a 60 FPS en celulares Snapdragon y MediaTek (gama baja, media y alta), TV Box y Android TV, con soporte nativo para hasta 4 mandos Bluetooth o USB simultáneos y control remoto de TV.

## 3.3.91 — 2026-12-21
- **Multijugador Arcade unificado (1–4 jugadores, En Línea + Wi-Fi Local):** botón único `👥` en el header de Arcade; al crear sala genera código de 6 letras en línea (o pasa solo a Wi-Fi Local si no hay internet); al unirse ofrece escáner QR nativo, código de sala y salas locales detectadas al instante.
- **+38,161 carátulas HD oficiales Libretro en Arcade:** índice local de 8 consolas (SNES, PS1, GBA, N64, NES, Genesis, GBC, GB) con resolución inteligente de región/acentos y respaldo automático a Title Screen / miniatura oficial.
- **Descargas en segundo plano reales:** servicio nativo Android con notificación de progreso en vivo que no se cancela al apagar la pantalla o cambiar de app; reanudación automática con HTTP `Range` en ROMs grandes (PS1) y hasta 3 reintentos ante cortes de red.
- **Rendimiento MediaTek/Mali y catálogo:** motor de rendimiento adaptativo por consola, filtro `Multijugador`, carrusel destacado y clasificación `2J`/`4J` en las tarjetas.
- **Fixes:** scrubbing de video sin reiniciar en 0, miniaturas al mover la barra de reproducción, audio original con subtítulos, continuidad de sagas (películas entre temporadas) y control parental blindado por cuenta.

## 3.3.90 — 2026-12-21
- **Nuevo Inutix Arcade con PlayStation 1 (PS1) y +20,000 juegos 100% offline:** explora y juega clásicos de **PlayStation 1, Super Nintendo, Nintendo 64, Game Boy Advance, NES, Sega Genesis, Game Boy Color y Game Boy** con carátulas HD, descarga en un toque para jugar completamente sin internet, **controles táctiles Pro multi-touch** (DualShock con L1/L2/R1/R2 y △○×□, cruceta de 8 direcciones deslizante, joystick analógico opcional, modo portátil vertical, turbo 2× y vibración háptica), mando Bluetooth/USB automático y guardado de partidas al instante.
- **Control Parental Pro para toda la familia:** configura por perfil la clasificación de edad, bloquea secciones específicas (como TV en Vivo, Búsqueda, Descargas o Arcade), establece límite de tiempo diario y horario de descanso, bloquea el perfil infantil al abrir la app y protege todo con PIN reforzado.
- **Buscador Inteligente, Reparto y filmografía completa:** busca películas, series, anime, canales o directamente a tus **actores y directores favoritos** desde la nueva pestaña **Reparto**; ahora al tocar cualquier actor o director verás toda su filmografía completa (películas y series) con carga infinita y filtro por género, además de búsqueda inteligente entre títulos en español e inglés.
- **Organiza «Títulos Similares» por género:** filtra al instante las recomendaciones de cualquier película, serie o anime por género (Acción, Comedia, Drama, Ciencia Ficción y más) en móvil y Smart TV.
- **Mayor fluidez, estabilidad y TV en Vivo más confiable:** desplazamientos y reproductor más suaves, recuperación automática ante servidores lentos y priorización inteligente de señales activas en TV en Vivo.

## 3.3.89 — 2026-12-20
- **Películas y continuidad de la saga:** en la ficha de series y anime ves las películas y especiales en orden recomendado (como «Antes de T1» o «Después de T1»), con aviso al final de cada temporada, marca automática ✓ Vista y acceso directo a la serie principal desde cualquier película.
- **Vista previa en miniatura al adelantar:** al deslizar la barra de reproducción el video se pausa y te muestra el fotograma exacto del momento que buscas, avanzando al segundo preciso sin reinicios al soltar.
- **Idioma original con subtítulos en español y nuevo panel de Audio:** cambia al instante entre Español Latino e idioma original sin perder tu minuto, ahora con nombres claros de idioma, calidad de audio y búsqueda directa de subtítulos.
- **Tráilers integrados, Calendario de Anime y más formas de descubrir:** reproduce tráilers oficiales en HD sin salir de la app, consulta qué animes estrenan capítulo cada día, explora el Top 10, toca cualquier actor o estudio para ver sus obras y filtra búsquedas por idioma o emisión.
- **Perfil Niños más seguro y privado:** aislamiento reforzado en perfiles, navegación rápida sin tirones y mejoras generales de estabilidad en el reproductor.

## 3.3.88 — 2026-12-20
- **Películas y continuidad de la saga:** en la ficha de series y anime ahora ves las películas y especiales en orden recomendado (como «Antes de T1» o «Después de T1»), con aviso al final de cada temporada, marca automática `✓ Vista` y acceso directo a la serie principal desde cualquier película.
- **Vista previa en miniatura al adelantar:** al deslizar la barra de reproducción el video se pausa y te muestra el fotograma exacto del momento que buscas, avanzando al segundo preciso sin reinicios al soltar.
- **Idioma original con subtítulos en español y nuevo panel de Audio:** cambia al instante entre Español Latino e idioma original sin perder tu minuto, ahora con nombres claros de idioma, calidad de audio y búsqueda directa de subtítulos.
- **Tráilers integrados, Calendario de Anime y más formas de descubrir:** reproduce tráilers oficiales en HD sin salir de la app, consulta qué animes estrenan capítulo cada día, explora el Top 10, toca cualquier actor o estudio para ver sus obras y filtra búsquedas por idioma o emisión.
- **Perfil Niños más seguro y fluido:** bloquea contenido para adultos y terror sin vaciar el catálogo infantil, con navegación rápida y sin tirones.
- **Temporadas, episodios y búsqueda siempre en orden:** capítulos organizados de principio a fin sin títulos duplicados, mayor estabilidad al reproducir episodios recientes y lectura más limpia en fichas de series y anime.

## 3.3.87 — 2026-12-20
- **Películas y continuidad de la saga en la ficha (móvil y Smart TV):** ahora al abrir una serie o anime aparece la nueva sección **«Películas y continuidad de la saga»** justo arriba de *Títulos Similares*, ordenada cronológicamente con etiquetas claras de dónde encaja cada película (como *Precuela · Ver antes de T1*, *Canon · Después de T1*, *Canon · Después de T4* o *Secuela · Después de T5*), marca `✓ Vista` automática al completarla y cero duplicados con *Títulos Similares*.
- **Tarjeta puente al final de la temporada:** al explorar una temporada cuya historia continúa en una película canon (por ejemplo T1 y T4 de *Kimetsu no Yaiba*, T2 de *Jujutsu Kaisen* o T5 de *Breaking Bad*), aparece al final de los episodios un acceso directo con el contexto exacto para no perder el hilo de la historia.
- **Enlace inverso desde películas hacia la serie principal:** al abrir una película perteneciente a una saga se muestra la sección **«Serie y saga completa»** con acceso inmediato a la serie principal y sus temporadas.

## 3.3.86 — 2026-12-19
- **Idioma original con subtítulos en español reparado en películas, series y anime:** ahora al elegir «Idioma original (Subtitulado)» el reproductor reconoce pistas en japonés, inglés o coreano, cambia al instante cuando el video ya incluye varias pistas embebidas y activa automáticamente subtítulos en español cuando el video no los trae integrados, conservando exactamente el segundo en el que ibas.
- **Sección de Audio y Subtítulos rediseñada y clara:** se eliminaron nombres confusos como «Pista 1 / Pista 2 / Pista 3» y pistas fantasma; ahora cada pista muestra su idioma real en español, canales (`Estéreo`, `5.1`, `7.1`) y formato (`AAC`, `Dolby Digital+`), el panel aprovecha mejor la pantalla horizontal y el botón de subtítulos en línea aparece directo en la sección de Subtítulos.
- **Reproducción más confiable en capítulos de series y anime:** se amplió el respaldo automático entre fuentes por temporada exacta (evitando caídas en episodios recientes como T3 Ep. 12 o saltos accidentales a la Temporada 1) y se corrigieron condiciones de carrera al cambiar rápido de capítulo o servidor.
- **Búsqueda y catálogo sin resultados duplicados:** ahora las películas con título bilingüe o japonés/español (como *Kaigyoku/Gyokusetsu* y *El tesoro escondido / El tesoro perdido*) o que comparten exactamente la misma portada se fusionan en una sola tarjeta limpia con sus idiomas disponibles.

## 3.3.85 — 2026-12-19
- **Corrección universal al adelantar y soltar en Cine, Series y Anime:** se eliminaron los reinicios a `0:00` al soltar la barra de progreso en películas y series. Ahora el salto y la reanudación se ejecutan de forma serializada y segura, el proxy local ya no trunca archivos grandes de video al leer el inicio, se libera la conexión de vista previa al soltar para no saturar servidores lentos y un guardián post-salto corrige automáticamente cualquier rebote al segundo `0:00` (conservando tu minuto exacto incluso si cambia de servidor).

## 3.3.84 — 2026-12-19
- **Reproductor y vista previa de miniaturas optimizados:** el video queda en pausa y congelado mientras arrastras la barra de reproducción; las miniaturas de vista previa se extraen en un decodificador independiente ligero sin saturar ni recargar el reproductor principal, y al soltar se ejecuta un único salto preciso al segundo elegido.
- **Reanudación y cambio de servidor sin pérdida de progreso:** al cambiar a un servidor de respaldo tras un corte o al pasar de capítulo, el reproductor conserva exactamente el minuto en el que ibas y muestra los episodios ordenados por temporada con selector rápido.
- **Perfil Niños blindado y fluido:** se indexa el catálogo completo de géneros adultos y terror (por título y enlace) junto con las clasificaciones oficiales por edad (`TV-MA`, `R`, `NC-17`, `18+`, `C`, `D`), se eliminan tirones al desplazarse, se corrigen bucles al abrir fichas sin clasificación y se ocultan categorías restringidas en Búsqueda, Cine, Series y Anime.
- **Temporadas y capítulos siempre organizados:** las temporadas y arcos se ordenan cronológicamente sin números fantasma (como T22 o T99), los capítulos se deduplican y ordenan de forma estricta de principio a fin y se evitan episodios repetidos al combinar audio Latino con versión original.
- **Estabilidad de streaming e historial:** mejor control de memoria en caché local de video, cierre limpio de precargas y preservación de capítulos vistos al unificar fichas de la misma serie.

## 3.3.83 — 2026-12-17
- **Vista previa de miniaturas al arrastrar (scrubbing preview):** la burbuja sobre la barra ahora muestra el **fotograma real** del punto que se está arrastrando, igual que Netflix/YouTube. El video queda **en pausa mientras arrastras** y se reanuda al soltar en el punto elegido; los fotogramas se pre-generan mientras reproducís y se capturan con reintentos en zonas sin buffer, para que la miniatura aparezca sin depender de que la película cargue esa sección.

## 3.3.82 — 2026-12-16
- **Modo Niños sin tirones (perf):** la regex de filtrado adulto (~200 alternancias) ya no se re-evalúa por título en cada rebuild del scroll; se memoiza por instancia, eliminando los tirones de la interfaz al navegar el catálogo infantil.
- **Modo Niños filtra también terror/crimen/suspenso:** además del contenido sexual explícito, ahora se ocultan por su género del catálogo las películas/series de terror, crimen y suspenso (cumpliendo «filtra terror y +18») sin esconder acción familiar ni shounen.
- **Arrastre del reproductor más estable:** durante el scrub no se dispara el failover/rebuffer automático ni el cambio de servidor (los seeks rápidos a keyframe de la vista previa ya no cuentan como stall), por lo que la vista previa del fotograma se mantiene visible sin cortes.
- **Filtro adulto por BD robusto:** la clasificación de slugs de JKAnime (hentai/ecchi/yaoi/yuri) se consulta sin cachear, reflejándose en cuanto la base termina de descargarse (aunque un título se haya evaluado antes).

## 3.3.80 — 2026-12-16
- **Modo Niños con base de datos real de anime adulto:** se descarga y cachea la clasificación de JKAnime (`hentai`/`ecchi`/`yaoi`/`yuri`) para ocultar esos títulos sin vaciar el catálogo ni tocar el shounen. Caché persistente: la próxima apertura es instantánea.
- **Vista previa de fotograma al adelantar:** se oculta el spinner de re-buffering durante el arrastre para que se vea el fotograma en el punto exacto.

## 3.3.79 — 2026-12-16
- **Modo Niños corregido de raíz:** filtra SOLO contenido para adultos (hentai/ecchi/erótico/+18/NC-17/TV-MA y lo que TMDB marca `adult`), sin vaciar el catálogo ni ocultar shounen de acción (Jujutsu Kaisen, Chainsaw Man, Kimetsu no Yaiba…).
- **Modo Niños sin latencia:** se eliminó la recarga/red en cada render; el filtro ahora es síncrono y local (0 ms), corrigiendo la interfaz lenta.
- **Vista previa del fotograma al adelantar:** seek rápido a keyframe mientras arrastras + seek exacto al soltar.

## 3.3.78 — 2026-12-16
- **Modo Niños por base de datos (TMDB):** el catálogo infantil ya no se vacía; solo se oculta lo que TMDB marca explícitamente para adultos. Inicio, Cine, Series, Anime y Búsqueda muestran todo lo demás.
- **Vista previa del fotograma al adelantar:** al arrastrar la barra se muestra el fotograma real (seek rápido a keyframe) y al soltar el seek exacto; el globo muestra tiempo y delta sin pósters engañosos.
- **Servidor más rápido antes de reproducir:** carrera de medición previa que arranca siempre en el servidor más rápido del idioma preferido; la hoja de Servidores marca «⚡ Más rápido» con latencia/velocidad.
- **Tráilers sin cambio de servidor:** los tráilers ya no muestran «Cambiando a un servidor más rápido...».
- **Controles en vertical:** la barra superior se reacomoda (título arriba, acciones deslizables) y el pill de ajuste se compacta.

## 3.3.76 — 2026-12-15
- **Tráilers integrados 1080p sin anuncios:** reproduce tráilers oficiales directamente dentro del reproductor de Inutix TV (móvil y Smart TV) sin salir a YouTube ni ver anuncios.
- **Calendario Simulcast de Anime, Top 10, Hubs y Reparto clickable:** consulta qué animes estrenan capítulo cada día (Lunes–Domingo) desde la pestaña Anime, explora **Top 10 hoy en Inutix** y **Colecciones y Estudios** (MAPPA, Ghibli, Marvel, DC, Shōnen) en Inicio, toca cualquier actor, director, estudio o saga en la ficha para descubrir más obras, y entrena tus recomendaciones con **Me gusta / No es para mí**.
- **Filtros combinables en Búsqueda:** filtra resultados al instante por idioma de audio (`Latino` / `Sub`), `En emisión` y orden (`Relevancia` / `Recientes` / `Rating`).
- **Idiomas unificados (Español Latino / Idioma original Sub):** 1 sola tarjeta por película o serie (sin duplicados tipo *Jujutsu Kaisen 0* / *0 Movie*), selector de audio directo en la ficha y dentro de «Audio y Subtítulos» del reproductor manteniendo tu segundo exacto y la temporada correcta (T1/T2/T3).
- **Navegación y continuidad nivel plataforma:** botón Atrás en móvil regresa a Inicio sin cerrar la app, «Títulos Similares» reales por género (también en Búsqueda y respetando Modo Niños en TV), «Omitir créditos» marca el episodio como visto, e historial/Mi Lista unificados entre pestañas y aislados por perfil.
- **Auditoría general de reproducción y catálogo:** estabilidad reforzada en TV Box (decodificador hardware, watchdog de arranque y segmentos HLS) y franquicias organizadas con temporadas y estado de emisión veraz.

## 3.3.75 — 2026-12-09
- **Selección de servidor optimizada:** al adelantar, retroceder o reanudar la reproducción, la app se mantiene en el servidor más rápido y estable que ya estabas usando, en lugar de cambiar a otro; la conexión sigue siendo más ágil y sin cortes.

## 3.3.74 — 2026-12-07
- **Decoraciones de temporada siempre visibles:** Incorpora el motor vectorial de 17 temas estacionales de Inutix (nieve en diciembre, Año Nuevo, Día de Muertos, Fiestas Patrias y más) en la pantalla de Inicio y acceso, ahora funcionando también en teléfonos Xiaomi/HyperOS, Samsung o Motorola con animaciones del sistema desactivadas (`0x`), con interruptor dedicado en Ajustes → Apariencia.
- **Seguridad reforzada (actualización obligatoria):** Integra verificación de integridad oficial de la aplicación, fijación TLS/SPKI para proteger la comunicación con el servidor, renovación automática de sesiones y controles reforzados de licencia con compatibilidad total en Smart TV y TV Boxes.
- **Portadas HD 1200 px e Inutix Media Vault:** Mejora la nitidez y velocidad de carga de pósters en películas y series mediante caché colaborativa compartida en segundo plano.

## 3.3.73 — 2026-12-06
- **Guardado colaborativo Inutix Media Vault:** Inutix TV ahora consume y contribuye al catálogo compartido de portadas HD y videos. Al abrir una película o serie, si el catálogo compartido tiene una portada en alta resolución (hasta 1200 px) se usa como imagen principal; y cuando el catálogo aún no la tiene, la app aporta en segundo plano la fuente oficial que ya resolvió (tráiler y póster) para enriquecerla para toda la familia, sin gastar datos ni bloquear la reproducción.
- **Portadas HD más nítidas:** las imágenes se descargan directo del servidor compartido con caché optimizada, abriendo los detalles más rápido y con menor consumo.

## 3.3.72 — 2026-12-06
- **Barra flotante Liquid Glass idéntica a Inutix Music en móvil:** Ahora utiliza exactamente el mismo cristal óptico con refracción en vivo, brillo curvo sin borde gris plano, gota de selección con proporciones exactas, iconos de 25 dp y colapso suave al desplazarte.
- **Audio en Español Latino y catálogo siempre al día:** Mantiene todas las mejoras de audio en Español Latino limpio sin subtítulos empalmados, Perfiles y Modo Niños con PIN, Subtítulos externos, Tráilers, Guía de TV en vivo y botón «Recargar catálogo y servidores» en Ajustes.

## 3.3.71 — 2026-12-05
- **Nueva barra de navegación flotante Liquid Glass en móvil:** Ahora comparte exactamente el mismo diseño, tamaño, transparencia y animaciones fluidas de Inutix Music, contrayéndose suavemente al desplazarte para dejar más espacio a tu contenido.
- **Audio en Español Latino garantizado en películas, series y anime:** Prioriza automáticamente el audio limpio en Español Latino y evita subtítulos encimados o duplicados sobre el video.
- **Perfiles, Modo Niños y Control Parental:** Crea perfiles familiares, activa el Modo Niños para filtrar contenido infantil y protégelo con un PIN de 4 dígitos respaldado en tu cuenta.
- **Subtítulos externos, Tráilers y Guía de TV en vivo:** Busca subtítulos adicionales con ajuste de tamaño, color y desfase en tiempo real, reproduce tráilers antes de ver y consulta el programa actual y el siguiente en TV en Vivo con botón de «Último canal».
- **Picture-in-Picture y Smart TV más nítida:** Sigue viendo en ventana flotante en tu celular, controla la reproducción desde los controles del sistema y disfruta portadas en alta definición en Smart TV.
- **Catálogo siempre al día desde Ajustes:** Nuevo botón «Recargar catálogo y servidores» para recibir nuevos canales y mejoras de reproducción al instante sin tener que reinstalar la app.

## 3.3.70 — 2026-12-03
- **Salas de Cine con amigos:** Crea una sala desde cualquier película o serie con un código corto y disfrútenla sincronizada entre celular y Smart TV, con reacciones en pantalla y chat rápido.
- **Modo VPN Inutix para redes restringidas:** Actívalo con un solo toque en Ajustes cuando el Wi-Fi del trabajo, escuela u hotel bloquee el catálogo o el video, sin instalar apps externas ni afectar el resto de tu teléfono.
- **Botón "Omitir intro" inteligente y Modo Noche:** Detecta mejor las intros y créditos para saltar al siguiente capítulo, y nivela el volumen de diálogos y explosiones para ver de noche sin molestar.
- **Smart TV y TV Box mucho más fluidas:** Arranque más rápido, navegación más suave con el control remoto, búsqueda mejorada en Ajustes y control inalámbrico renovado para escribir y seleccionar desde tu celular en cualquier pantalla.
- **Diseño renovado y más formas de compartir:** Nueva apariencia estilo Inutix Music con barra flotante, botón de reproducción siempre a la mano al ver episodios, tarjetas listas para compartir en Stories y tutorial interactivo actualizado.

## 3.3.69 — 2026-12-01
- **VPN real multinodo 24/7 con respaldo automático:** Incorpora un segundo nodo de salida en la nube con failover transparente y dominio alternativo para mantener la conexión incluso ante reinicios, saturación o bloqueos estrictos de red.

## 3.3.68 — 2026-12-01
- **VPN real multi-usuario simultáneo:** Múltiples dispositivos pueden usar el túnel cifrado al mismo tiempo con direcciones privadas independientes y aislamiento entre sesiones, eliminando la espera de sesión ocupada.

## 3.3.67 — 2026-12-01
- **VPN real multiprotocolo y multipuerto automático:** Ahora combina 9 rutas de salida (HTTP/3, HTTP/2 y modo clásico en puertos 443, 8443, 2053, 2083 y 2096) para adaptarse a cualquier tipo de bloqueo de empresa, escuela u hotel.
- **Memoria por red y estado visible:** Recuerda qué ruta funcionó en cada Wi-Fi para reconectar en milisegundos y muestra en Ajustes el transporte activo (HTTP/3, HTTP/2 o WS).

## 3.3.66 — 2026-12-01
- **VPN real con transporte alternativo HTTP/3:** Si una red de empresa, escuela u hotel bloquea la conexión web tradicional, el túnel dedicado solo a Inutix TV cambia automáticamente a HTTP/3 en menos de un segundo para navegar y reproducir sin interrupciones.

## 3.3.65 — 2026-12-01
- **VPN real para redes de empresa, escuela u hotel:** El túnel dedicado solo a Inutix TV ahora funciona también en redes que revisan el tráfico o exigen proxy de salida, manteniendo el resto de tu dispositivo en tu red normal.
- **Reconexión fluida entre Wi-Fi y datos móviles:** Al cambiar de red el túnel renueva tu conexión automáticamente sin quedar atascado esperando sesiones anteriores.
- **Permiso de VPN más confiable en Android recientes:** Corrige el cierre inmediato del diálogo de confirmación en equipos Honor y Xiaomi y mejora los avisos en Ajustes.

## 3.3.60 — 2026-11-29
- **Validación y auto-reparación de canales, películas, series y anime:** Detecta enlaces caídos o congelamientos en reproducción, recuerda señales muertas para evitar reintentos inútiles, salta automáticamente a respaldos activos y oculta o relega títulos temporalmente rotos.
- **Catálogo de TV en Vivo y clásicos verificado:** Limpieza de canales caídos en el catálogo base (`1,134` canales activos verificados, señales muertas removidas o reparadas con respaldos en vivo) y validación directa de clásicos y enlaces disponibles.
- **Aislamiento total por cuenta y estabilidad de licencia:** Separa estadísticas de uso y resumen anual por cuenta dentro del mismo dispositivo, registra progreso diario de forma incremental y renueva automáticamente tu pase de acceso tras reclamar una ranura de dispositivo.

## 3.3.59 — 2026-11-27
- **Vinculación por código QR en Smart TV reparada:** Corrige el error al enlazar tu televisor desde el celular cuando iniciaste sesión con Google, manteniendo tu cuenta y tu acceso sincronizados al instante.
- **Botón para recargar código QR en pantalla:** Ahora la Smart TV muestra cuánto tiempo le queda al código (5 minutos) e incluye un botón directo navegable con el control remoto para generar un nuevo QR si expira o ocurre cualquier error.

## 3.3.58 — 2026-11-27
- **Audio en Español Latino siempre prioritario en series:** Los episodios ahora respetan Latino como preferencia principal y mantienen el mismo idioma al pasar de un capítulo al siguiente (incluyendo la precarga automática), evitando saltos inesperados a inglés.
- **Control remoto desde el celular sin movimientos fantasma:** Corrige el desplazamiento accidental a la derecha al usar el control móvil y mejora la precisión del panel táctil.
- **Conexión rápida en el Wi‑Fi de cualquier casa:** El control remoto móvil descubre y enlaza tu Smart TV automáticamente en tu red local para responder al instante en todos los hogares.

## 3.3.57 — 2026-11-27
- **Reproducción 100 % fluida sin congelamientos:** Elimina las pausas periódicas de imagen que ocurrían durante películas y series mientras el audio seguía sonando, manteniendo tu progreso guardado sin interrumpir el video.
- **Verificación de cuenta más confiable:** Corrige bloqueos falsos de «Sesión bloqueada» al iniciar la app en equipos Android recientes (incluyendo Samsung) y permite destrabar tu sesión de inmediato al pulsar «Comprobar Estado».
- **Inicio y catálogo más ágiles:** Menor trabajo en segundo plano al navegar por tus recomendaciones y secciones principales.

## 3.3.56 — 2026-11-27
- **Video sin congelamientos en Smart TV y Google TV:** Corrige pausas momentáneas de la imagen durante películas y series mientras el audio continuaba reproduciéndose normalmente.
- **Reproducción más ligera en TV Box:** Menor uso de memoria y mayor fluidez sostenida en sesiones largas de reproducción.

## 3.3.55 — 2026-11-27
- **Reproducción más rápida y fluida:** Inicio más ágil de películas, series y anime, y cambio automático sin perder el minuto exacto si algún servidor se pausa.
- **Mejor rendimiento en Smart TV y Google TV:** Búsqueda más ligera con teclado nativo del sistema (y opción QWERTY integrada), menor consumo de memoria y navegación más suave.
- **Interfaz más pulida en TV:** Aro de selección limpio en pósters y episodios, con el botón Play perfectamente centrado.

## 3.3.54 — 2026-11-27
- **Mejoras de estabilidad y cuenta:** Sincronización de sesión más confiable al cambiar de red o reanudar la app en móvil y Smart TV.
- **Mejor continuidad de reproducción:** Ajustes internos para una experiencia más fluida en películas, series, anime y canales en vivo.

## 3.3.53 — 2026-11-26
- **Inicio, Novedades y Series más dinámicos:** Las secciones principales ahora se adaptan mejor a tus gustos y rotan para mostrarte siempre contenido fresco.
- **Tu progreso siempre a salvo:** Si cambias de equipo o reinstalas la app, al iniciar sesión recuperas dónde te quedaste, tu lista, tus canales favoritos y tus preferencias.
- **Mejor escritura con control remoto:** Nuevo teclado integrado para buscar y escribir más fácil en Smart TV y TV Box.

## 3.3.52 — 2026-11-25
- **App más limpia y ligera:** Se retiraron módulos heredados, librerías sin uso y rutas de rodeo obsoletas que ya quedaron sustituidas por el Modo VPN Inutix.
- **Arranque y navegación más directos:** Sin el Modo VPN encendido, las listas y la reproducción salen directo sin viajes extra innecesarios; con el Modo VPN encendido, toda la app sale cifrada.
- **Menor peso de instalación:** Se eliminaron fuentes y paquetes que la app ya no utilizaba.

## 3.3.51 — 2026-11-25
- **Nuevo Modo VPN Inutix integrado:** Ahora puedes encender el túnel cifrado propio directamente desde Ajustes (o con un toque si tu red bloquea el catálogo). Todo el catálogo, las portadas y la reproducción salen cifrados sin instalar apps externas ni pedir permisos especiales.
- **Un toque cuando tu red bloquea:** Si una pestaña no logra cargar por restricciones de oficina, escuela u hotel, aparece el botón «Activar Modo VPN» para conectar y recargar en el acto.
- **En casa sigue igual de rápido:** Con el Modo VPN apagado todo va directo como siempre; Cine, Series, Anime y TV en vivo conservan la misma velocidad.

## 3.3.50 — 2026-11-25
- **El anime de la oficina ya no necesita VPN:** Con el aviso «Redes que revisan el tráfico» prendido, la app usa el camino alterno desde el primer intento, así la búsqueda, la ficha, los episodios y el video no quedan en cero. Si tu red no revisa nada, apaga el aviso y se vuelve al camino de siempre.
- **En casa:** el anime ahora da el salto por el relevo cuando el aviso está prendido; con el aviso apagado es un solo viaje, como antes.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian.

## 3.3.49 — 2026-11-25
- **El aviso del interruptor ahora manda desde el primer intento:** Si tu red rechaza el certificado de un servidor, la app ya lo toma como la señal de que inspecciona lo que navegas y usa el camino alterno en lo que resta, así la búsqueda, la ficha, los episodios y el video no quedan en cero.
- **En tu red de casa nada cambia:** se sigue usando el camino de siempre una sola vez, sin vueltas extra.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian.

## 3.3.48 — 2026-11-25
- **La búsqueda y las listas de anime ya no se quedan en cero:** Si tu red contesta con su página de aviso en vez del catálogo, la app lo reconoce y prueba por el camino alterno antes de rendirse, así la lista, la búsqueda, la ficha y el video se completan.
- **En tu red de casa nada cambia:** se sigue usando el camino de siempre una sola vez, sin vueltas extra.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian.

## 3.3.47 — 2026-11-25
- **El aviso de «Redes que revisan el tráfico» ahora sí decide:** Si tu empresa u hotel cifra lo que navegas, la app ya lo toma en cuenta para elegir el camino del anime desde el primer intento, sin esperar a que algo se caiga.
- **La página de bloqueo de tu red no se confunde con el catálogo:** Si el filtro de la empresa responde con su aviso, la app lo reconoce y usa el camino alterno, así la lista, la ficha, los episodios y el video no quedan en cero.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian, y en tu red de casa todo va por el camino de siempre.

## 3.3.46 — 2026-11-25
- **Anime en la red de la empresa, sin trabas:** Si el filtro de tu empresa corta el camino por el que la app buscaba el anime, ahora usa el camino alterno desde el primer intento, así la lista, la ficha, los episodios y el video no quedan en cero.
- **Se quitó un panel interno que solo usaba el administrador:** La gestión de cuentas se hace desde la página oficial de inutix.com, así Ajustes queda más limpio.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian, y en tu red de casa todo va por el camino de siempre.

## 3.3.45 — 2026-11-25
- **Anime en redes de empresa, hoteles y aeropuertos, ahora completo:** La app deja de dar vueltas innecesarias: usa el camino que sí le responde para la lista, la ficha, la búsqueda y el reproductor, sin perder un intento que la dejaba en cero.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian, y en tu red de casa todo va por el camino de siempre.

## 3.3.44 — 2026-11-25
- **Anime en redes de empresa, hoteles y aeropuertos:** La app prueba primero el camino que le responde y deja el respaldo para después, así la lista, la ficha y los episodios no se cortan por un intento perdido.
- **La conexión con tu servidor de datos se recupera sola:** Si el servicio se reinicia con la app abierta, la app lo detecta y vuelve a él sin que hagas nada, y tu cuenta sigue confirmando su actividad por ese camino.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian, y en tu red de casa todo va por el camino de siempre.

## 3.3.43 — 2026-11-25
- **Anime completo en redes de empresa, hoteles y aeropuertos:** La app ya no se detiene antes de tiempo al reproducir un episodio: usa primero la dirección que sí le responde y deja para después la que no, así el video arranca sin que configures nada.
- **La lista y la ficha siguen funcionando igual:** Lo que ya venía bien no cambia, y en tu red de casa todo va por el camino de siempre.

## 3.3.42 — 2026-11-25
- **Anime también funciona en redes de empresa:** Si tu red no deja entrar a la lista de anime, la app lo reconoce y cambia sola al camino alterno para cargar la lista, la ficha, los episodios y el video. No tienes que configurar nada.
- **Deja de insistir en lo que no responde:** Cuando una dirección no contesta, la app ya no la vuelve a consultar en cada pantalla durante la sesión, así la interfaz responde rápido.
- **Lo que ya venía funcionando sigue igual:** Cine, Series y TV en vivo no cambian, y en tu red de casa todo va por el camino de siempre.

## 3.3.41 — 2026-11-25
- **Tu actividad se registra al cerrar la sesión:** La app envía un resumen diario de tu uso (aperturas, sesiones y minutos) una sola vez al día, en segundo plano y sin ventanas nuevas. Con eso el sistema confirma que tu cuenta sigue activa según la política de 15 días.
- **Sin cambios en tu forma de reproducir:** El registro acompaña los guardados que la app ya hacía al terminar, no consume datos extra ni aparece en pantalla.

## 3.3.40 — 2026-11-24
- **Acceso más estable para cuentas activas:** Se corrigieron avisos erróneos de sesión bloqueada que podían aparecer tras cambios de red o intermitencias de conexión.
- **Recuperación automática de tu sesión:** Si ocurre una interrupción momentánea, la app revalida tu acceso automáticamente y responde de inmediato al pulsar *Comprobar Estado*.
- **Activación y renovación al instante:** Al extender o reactivar una cuenta activa, el acceso queda listo de inmediato sin pasos adicionales.

## 3.3.39 — 2026-11-24
- **Mayor disponibilidad en películas y series:** Mejoras en la búsqueda y carga automática de enlaces de video para encontrar más opciones reproducibles.
- **Reproducción más estable sin configurar nada:** Se afinó el arranque de video para reducir errores y pantallas sin respuesta cuando una fuente cambia.
- **Identidad Inutix TV consistente:** Ajustes finales de estabilidad general, íconos y notas de versión pensadas para el usuario.

## 3.3.38 — 2026-11-24
- **Mayor disponibilidad en películas y series:** Mejoras en la búsqueda y carga automática de enlaces de video para encontrar más opciones reproducibles.
- **Reproducción más estable sin configurar nada:** Se afinó el arranque de video para reducir errores y pantallas sin respuesta cuando una fuente cambia.

## 3.3.37 — 2026-11-24
- **Ahora funciona en redes de empresa, hoteles y aeropuertos:** Inutix TV se adapta solo cuando tu red filtra el video: usa el punto de salida que la red ya exige, busca los servidores por un camino cifrado y acepta el certificado de la propia red cuando es ella quien revisa el tráfico. Todo automático, sin VPN.
- **Lo que reproduce tu teléfono no sale de él:** La app sigue usando su propio servicio interno en modo directo, incluso cuando la red obliga a pasar por un punto de salida.
- **Diagnóstico ampliado:** La prueba de conexión en *Ajustes > Red y conexión* ahora también verifica el camino cifrado de búsqueda de servidores.

## 3.3.36 — 2026-11-24
- **Mejor compatibilidad con redes Wi-Fi con proxy:** Inutix TV ahora detecta y respeta automáticamente el proxy HTTP configurado en los ajustes Wi-Fi de tu dispositivo Android, mejorando la conexión y reproducción de video en redes con proxy sin afectar la reproducción local.
- **Diagnóstico de red más preciso:** La prueba de conexión en *Ajustes > Red y conexión* ahora verifica los servidores actuales de catálogo y actualizaciones.
- **Notas de versión pensadas para ti:** Resúmenes de novedades más claros y directos enfocados en tu experiencia de uso.

## 3.3.35 — 2026-11-24
- **Nuevo logo oficial `iX TV`:** Identidad visual renovada y unificada con Inutix Music en el ícono de la app, pantalla de acceso, barra de inicio y banner de Android TV.
- **Marca unificada en toda la app:** Todos los menús, pantallas y avisos ahora muestran de forma consistente **Inutix TV**, **Inutix Music** y **Familia Inutix**.

## 3.3.34 — 2026-11-24
- **Bienvenida a Inutix TV:** Cambio de nombre oficial a **Inutix TV** manteniendo tu sesión, historial, Mi Lista y descargas intactas al actualizar.
- **Mayor privacidad y seguridad:** Refuerzo interno para proteger las comunicaciones de la app al consultar carátulas, logotipos y actualizaciones.

## 3.3.33 — 2026-11-24
- **Carga más rápida de logotipos y actualizaciones más confiables:** Mejor velocidad al mostrar los logos oficiales de tus películas y series, y respaldo automático para descargar nuevas versiones sin interrupciones.
- **Mayor disponibilidad del catálogo:** Los servidores de video ahora se mantienen actualizados de forma más ágil sin necesidad de esperar una nueva versión de la app.

## 3.3.32 — 2026-11-24
- **Reproducción más rápida en películas, series y anime:** Se redujeron de forma notable los tiempos de arranque antes de empezar a ver cualquier título.
- **Optimizada para internet lento:** Ajuste automático de carga de video y reintentos inteligentes para evitar cortes, pantallas negras y errores de reproducción en conexiones inestables o de baja velocidad.

## 3.3.31 — 2026-11-24
- **Conexión más estable con respaldo automático:** Si el servidor principal presenta intermitencias, la app cambia automáticamente a un servidor de respaldo para que sigas viendo tu contenido sin interrupciones.

## 3.3.30 — 2026-11-24
- **Control remoto Wi-Fi exclusivo para tu cuenta:** Mayor privacidad al controlar tu Smart TV desde el celular; solo los dispositivos con tu misma cuenta pueden conectarse entre sí.
- **Logo sobre la portada en móvil:** El logotipo oficial de cada película o serie ahora luce sobre la imagen de portada y se desplaza de forma fluida al deslizar la pantalla.

## 3.3.29 — 2026-11-23
- **Fidelidad Total Crunchyroll Mobile & Smart TV (Anclaje de Logo y Layout Compacto):**
  - **Móvil — Logo PNG Anclado a la Hoja de Contenido:** El logotipo PNG transparente oficial ahora está anclado directamente en la cabecera de la hoja negra de contenido (`SliverList`). Al hacer scroll, se desplaza solidariamente hacia arriba junto con la sinopsis, tags y episodios (en lugar de ser tapado como cortina), escalándose suavemente y ejecutando el crossfade hacia el título compacto fijado en la barra superior.
  - **Smart TV — Layout Compacto 10-Foot ("Menos Amplio"):** Se redujeron márgenes, alturas y espaciados de la cabecera en TV (botón Volver, logo PNG max 65 px, sinopsis a 2 líneas compactas, botones de reproducción y carrusel de episodios), permitiendo que todos los elementos clave quepan simultáneamente en pantalla sin forzar el scroll ni desbordar hacia abajo.
  - **Smart TV — Eliminación del Desplazamiento Involuntario al Abrir:** Configurado `ensureVisible: false` en los botones primarios ("Reproducir", "Mi Lista", "Volver") para que al abrir la ficha o seleccionar títulos/capítulos con el D-pad no se desplace la pantalla hacia abajo, manteniendo el logo visible al 100% en la posición inicial (offset 0.0) sin requerir pulsar "Arriba".
  - **Restauración Suave al Volver al Botón Primario:** Al enfocar nuevamente el botón primario de reproducción desde la sección inferior de episodios, la pantalla restaura de manera fluida el desplazamiento a offset 0.0.

## 3.3.28 — 2026-11-23
- **Logos Tipográficos Oficiales PNG y Animación de Desplazamiento estilo Crunchyroll:**
  - **Resolución Automática de Logos Oficiales en PNG Transparente:** Nuevo `TitleLogoService` de alto rendimiento con arquitectura multi-proveedor (TMDB como primario gratuito e ilimitado + Fanart.tv como respaldo enriquecido), filtrando exclusivamente logotipos transparentes `.png` horizontales de alta definición para series, animes y películas.
  - **Caché Multinivel de Cero Latencia (0 ms):** Sistema de caché L1 en memoria RAM + L2 en disco persistente (`SharedPreferences`) + deduplicación de peticiones en vuelo (in-flight) y caché negativa para no repetir consultas en títulos sin logo disponible, garantizando que miles de usuarios carguen de forma instantánea sin sobrecargar APIs.
  - **Animación Cinemática de Desplazamiento y Escalado (Scroll Parallax):** En `VodDetailModal` (móvil), el logotipo o título tipográfico ahora se traslada verticalmente hacia arriba y se escala suavemente al hacer scroll hacia abajo/arriba, realizando un crossfade fluido y natural hacia el título compacto en texto anclado en la barra superior cuando colapsa la cabecera.
  - **Visualización en Smart TV y Carruseles Hero:** Adaptación de logotipos transparentes en la ficha panorámica de Smart TV (10-foot UI) y en las diapositivas de `HeroCarousel` cuando están en caché.
  - **Modelo `VodItem` Extendido:** Incorporado el campo inmutable `titleLogo` en `VodItem` con soporte completo en constructores, `mergedWith`, `groupedWithSeasonSiblings`, `groupedWithSiblingItem`, serialización JSON (`toJson`/`fromJson`) y método `copyWith`.

## 3.3.27 — 2026-11-23
- **Unificación de Botones de Reproducción y Acciones al Estilo Destacados:**
  - **Botón Primario de Reproducción en Ficha de Contenido (Smart TV y Móvil):** Se unificó el estilo visual del botón principal ("Reproducir ahora", "Comenzar a ver E1", "Continuar viendo") adoptando la píldora blanca de alto contraste de Destacados (`AppColors.playbackPrimaryBackground` blanco puro, tipografía e icono en carbón profundo `AppColors.playbackPrimaryForeground`, `FontWeight.w800`, radio de curvatura píldora de 24 px).
  - **Botones Secundarios Translúcidos ("Mi Lista", "Detalles", "Volver", "Descargar Temporada"):** Se homogeneizaron los botones secundarios con el acabado frosted glass de Destacados (`Colors.white.withValues(alpha: 0.12)`, borde blanco sutil de 0.8 px con opacidad de 0.20 a 0.35, texto e iconos en blanco puro `FontWeight.w700`, radio de 24 px).
  - **Píldoras de Reproducción en Reproductor y Descargas:** Se estandarizó el radio de esquina a 24 px en los botones "Reintentar", "Reproducir ahora" del temporizador de siguiente episodio y botón "Ver" de descargas sin conexión.

## 3.3.26 — 2026-11-23
- **Encuadre Completo y Retención de Scroll en Destacados de Smart TV:**
  - **Eliminación del desplazamiento involuntario hacia abajo ("se baja la pantalla"):** Se configuró `ensureVisible: false` en los botones ("Reproducir", "Detalles", flechas) del `HeroCarousel` para evitar que `Scrollable.ensureVisible(alignment: 0.35)` desplace automáticamente el `ListView` 240 píxeles hacia abajo y corte la parte superior del banner.
  - **Auto-scroll al tope con `onHeroFocused`:** Al recibir foco cualquier control de la sección de destacados o al regresar desde "Seguir viendo", el `ScrollController` principal anima suavemente al offset 0.0, garantizando que el Hero permanezca completamente encuadrado y visible de principio a fin.
  - **Conexión D-Pad Directa desde Filtros:** Presionar Flecha Abajo desde cualquier píldora de filtro rápido ("Todo", "En Vivo", "Cine", "Anime", "Mi Lista", "Descargas") enruta el foco directamente al botón "Reproducir" mediante `_heroPlayFocusNode`, eliminando saltos o evasión de la sección de destacados.

## 3.3.25 — 2026-11-23
- **Resolución Definitiva de Foco D-Pad en Destacados de Smart TV:**
  - **Botones CTA Anclados Permanentes:** Se eliminó el desmontaje y la pérdida de foco causada por las transiciones de `PageView`. En Smart TV los botones de acción ("Reproducir" y "Detalles") y las flechas de navegación permanecen montados en el overlay con claves estáticas (`hero-tv-play-btn`, `hero-tv-details-btn`).
  - **Cross-fade Cinemático con `AnimatedSwitcher`:** Al pulsar Flecha Derecha en "Detalles", Flecha Izquierda en "Reproducir", o seleccionar las flechas laterales, el arte y los metadatos cambian suavemente mediante `AnimatedSwitcher` sin que el cursor de foco salte jamás a "Seguir viendo".
  - **Descenso Intencional con Flecha Abajo:** El foco desciende a "Seguir viendo" única y exclusivamente cuando el usuario pulsa deliberadamente la flecha abajo del control remoto.
- **Perfeccionamiento de Diseño de Títulos estilo Crunchyroll 2026:**
  - **Ficha de Detalle Cinemática:** Jerarquía visual adaptada fielmente a la inspección en vivo de la aplicación oficial de Crunchyroll (Black Clover): línea de metadatos centrada (`14+ • Dob Español | Sub Español • Shonen, Acción`), estrellas con calificación media (`Media: 4.8/10`), fila de acciones secundarias centradas, y título anclado con fade-in y fondo translúcido dinámico que se vuelve sólido al colapsar.


## 3.3.24 — 2026-11-23
- **Navegación D-Pad fluida y selección de Destacados en Smart TV (Inicio):**
  - **Focusable Top-Level en Carrusel:** Se resolvió la imposibilidad de navegar y seleccionar en el carrusel de destacados (`HeroCarousel`) en Android TV. El slide activo ahora es un elemento `TvFocusable` con auto-foco y atajo directo a la ficha de detalles.
  - **Navegación Direccional D-Pad (Flechas Izquierda / Derecha):** Se agregaron botones de flechas visibles en Smart TV (`chevron_left_rounded` / `chevron_right_rounded`) y manejadores de teclado D-Pad: presionar Izquierda en "Reproducir" cambia a la diapositiva anterior; presionar Derecha en "Detalles" avanza a la siguiente diapositiva.
  - **Altura ampliada a 370 px en TV:** Proporción panorámica óptima para visualización a 3 metros sin superposiciones.
- **Calidad HD / 4K Ultra en Portadas y Fondos:**
  - **Optimización de tamaños TMDB:** En `ArtworkCacheService`, los pósters se actualizaron de `w342` a `w500` (alta fidelidad en pantallas de alta densidad), fondos / backdrops de `w780` a `w1280` (resolución panorámica HD/4K), y miniaturas de `w185` a `w300`.
  - **Resampling y caché en `FastArtwork` y `PosterCard`:** El decodificador en memoria subió a `500` px para pósters, `1280` px para backdrops y `300` px para thumbnails, elevando el filtrado a `FilterQuality.medium` con mipmapping suave para eliminar artefactos pixelados.
- **Restauración de Identidad y Paleta Oficial InútilTV:**
  - **Eliminación de colores externos:** Se eliminaron las referencias al naranja duro ajeno (`#FF640A`) en la ficha de detalles y componentes principales.
  - **Acento Dinámico de Marca:** Toda la interfaz ahora respeta la paleta oficial de InútilTV gobernada por `AppColors.accentFor(context)` y `AppColors.onAccentFor(context)` (esmeralda menta, oro sutil, o el acento configurado por el usuario sobre fondo Carbono puro).


## 3.3.23 — 2026-11-23
- **Experiencia Smart TV / Android TV estilo Crunchyroll 2026 (10-foot UI cinemática):**
  - **Apertura Full Screen Inmersiva en TV:** Eliminado el cuadro de diálogo flotante acotado a 880 px con bordes negros. En Android TV la ficha de detalle se abre en pantalla completa panorámica (16:9 / 1080p y 4K) mediante `PageRouteBuilder` con transición cinematográfica de fade suave.
  - **Lienzo Panorámico con Degradados de Alto Contraste:** Arte de fondo de alta resolución a pantalla completa a la derecha (`cacheWidth: 1280`) fundido mediante doble viñeta: un gradiente horizontal de izquierda a derecha (negro sólido en el primer 35% para máxima legibilidad de texto, fundiéndose al 80% hacia la ilustración) y un gradiente inferior que enlaza con los carruseles.
  - **Tipografía y Metadatos 10-foot:** Título a 42 px en negrita con sombra doble, badge naranja característico Crunchyroll (`SUB | DUB` / `SERIE`), calificación con estrellas, año, duración/episodios y sinopsis legible desde el sofá a 3 metros.
  - **Botones de Acción con Foco D-Pad Prioritario:** Botón principal de reproducción en color naranja Crunchyroll (`#FF640A`) con `autofocus: true`, micro-escala de foco (1.05) y brillo exterior, conmutando automáticamente entre `Reproducir ahora`, `Continuar T1 · E...` y `Comenzar a ver E1`. Botón secundario para `Mi Lista` con detección de estado.
  - **Carrusel Horizontal de Episodios 16:9 en TV:** En lugar de listas verticales interminables, los episodios en TV se presentan en un carrusel horizontal fluido con tarjetas 16:9 (`AspectRatio: 16/9`), carátula del episodio, badge de duración, indicador de "Visto" o barra de progreso inferior y foco D-pad con halo naranja.
  - **Carrusel de Títulos Similares en TV:** Fila horizontal de pósters recomendados navegable por control remoto con selección directa.
  - **100% de Compatibilidad Móvil Preservada:** El comportamiento móvil mantiene intacto el Collapsing Toolbar con SliverAppBar pinned, parallax, docking title a la izquierda y barra inferior flotante persistente.

## 3.3.22 — 2026-11-23
- **Experiencia Completa Ficha Detalle estilo Crunchyroll 2026 (diseño exacto pedido por Cesar):**
  - **Apertura Full Screen sin marcos:** reemplazado el `DraggableScrollableSheet` de 88% por `PageRouteBuilder` de pantalla completa con animación slide-up desde abajo. La imagen de portada entra hasta la parte superior bajo la barra de estado con cero recortes ni tirador gris.
  - **Collapsing Toolbar con título anclado a la izquierda:** al hacer scroll, el póster hace parallax y se funde hacia negro; el título ("Black Clover") sube y se ancla automáticamente a la izquierda junto a la "X" (left-aligned, `titleSpacing: 0`), idéntico al comportamiento de Crunchyroll en Android.
  - **Iconos fijos en cabecera:** botón de cierre ("X") a la izquierda y botones de Transmisión (Cast / Smart TV) y menú de 3 puntos (`more_vert`) fijos en la barra superior anclada.
  - **Barra de acción flotante persistente al pie (CTA):** botón principal grande en tono naranja característico Crunchyroll (`#FF640A`) o acento activo (`Comenzar a ver E1` / `Continuar` / `Reproducir`) junto al botón de Mi Lista, anclados al fondo de pantalla con degradado protector, accesibles en todo momento mientras se explora el listado de episodios.
  - **Fila de acciones secundarias bajo la cabecera:** selector horizontal estilizado con iconos sobre etiquetas (`+ Mi Lista`, `Transmitir`, `Descargar`, `Compartir`).
  - **Soporte TV intacto:** en Android TV se conserva el cuadro de diálogo optimizado para navegación D-pad con botón de reproducción inline.

## 3.3.21 — 2026-11-23
- **Canvas dinámico eliminado del modal de detalle:** se quita `LiveCanvasPreview` por completo de la cabecera; ahora siempre se usa `FastArtwork` (tier backdrop, `cacheWidth: 900`) para garantizar portada de alta calidad fija con el efecto de fade-in/deriva.
- **Crossfade completo del Collapsing Toolbar:** el título grande sobre el arte ahora se desvanece al hacer scroll (`Opacity` ligada a `_collapseFraction`), creando un crossfade limpio con el título pinned de la barra anclada.
- **Botones de acción con fade-out:** los botones Reproducir / Mi Lista / Descarga en la parte inferior del héroe se desvanecen al colapsar la cabecera con `IgnorePointer` para no interceptar taps cuando están ocultos.

## 3.3.20 — 2026-11-22
- **Canvas con calidad fija (petición directa de Cesar):** la rotación en vivo del `LiveCanvasPreview` se apaga en los tres sitios donde se usaba —carrusel héroe, tarjetas del catálogo y cabecera del detalle (`active: false`)—. Motivo medido: los stills que publica el proveedor llegan a `w300` de TMDB, y en un lienzo grande (46% de pantalla) se ven borrosos; el arte fijo sí va por la ruta de alta calidad (`FastArtwork` tier backdrop, `cacheWidth: 900`). El motor de rotación queda intacto y sigue animando cuando se le alimentan stills de calidad (test de v3.3.18 en verde), y se conserva el efecto que sí se ve bien: el velo de vidrio, la entrada con fade/deriva y el parallax.
- **Collapsing Toolbar en el modal de detalle** (lo que pedía la referencia de Black Clover: `CollapsingToolbarLayout` / `SliverAppBar` con `pinned`):
  - El detalle pasa de `ListView` a `CustomScrollView` con un `SliverAppBar(pinned: true)` de `expandedHeight: heroH` y `collapsedHeight: kToolbarHeight`.
  - **El lienzo hace parallax y se desvanece** al subir (`CollapseMode.parallax` + velo dinámico que sube hasta 0.92 del color de la hoja siguiendo la fracción de colapso que publica `FlexibleSpaceBarSettings`).
  - **El rótulo se ancla arriba:** el rótulo grande del lienzo hace crossfade hacia abajo y el de la barra superior (18 px móvil / 26 px TV) sube anclado junto a los iconos, con el crossfade inverso. La píldora del sheet se apaga para no chocar con él.
  - **Iconos fijos:** el remoto Smart TV y la X viven ahora en `actions:` de la barra anclada, que es lo que los deja en su sitio cuando la cabecera se encoge.
- Suite nueva `test/v3_3_20_collapsing_header_test.dart` (colapso real con drag: rótulo anclado opaco, lienzo desvanecido, píldora apagada) y ajustada `test/v3_3_19_cinematic_header_test.dart` (con la barra anclada hay dos rótulos del título, antes uno).


## 3.3.19 — 2026-11-22
- **Cabecera del modal de detalle en formato lienzo cinematográfico** (diseño pedido por Cesar con 4 capturas de referencia):
  - **El arte manda:** la cabecera pasa de 248 px fijos a **46% del alto de pantalla** (recortado a 640 px), que es la proporción medida en la referencia (banda de arte ~55% contando el rótulo dentro). Antes el arte era apenas ~10% de la pantalla.
  - **Entrada desde negro:** el lienzo aparece con un fade de 760 ms y deriva de escala 1.055→1.0, respetando "reducir animaciones" del sistema (ahí se queda estático). Medido sobre las 4 capturas: brillo de la banda superior 14 → 34 → 63 → 88, o sea fade-in progresivo y no un salto.
  - **El rótulo vive sobre el arte**, centrado y con bloom, como el logo de la referencia. Los proveedores no publican logo real (verificado contra el `__NEXT_DATA__` de PoseidonHD2: cero campos de logo), así que lo sostiene la tipografía display de la app.
  - **Viñeta más honesta:** el velo superior baja de 0.25 a 0.10 para que el arte se lea (la referencia lo deja casi sin vigneteado arriba).
  - **Fila de estrellas** al estilo de la referencia: 5 estrellas con medios rellenos sobre la escala del proveedor + `Media: X.X/10`. Sin recuento de votos: los proveedores no lo publican y no se inventa el `(393K)`. Composición de géneros y sinopsis centrada.
- Se conserva intacto el `LiveCanvasPreview` de v3.3.18 (rotación de stills reales + Ken Burns) como base del lienzo, y todo el cableado funcional del modal (píldora de reproducción, foco de mando, barra inferior, descargas).
- **Solo InútilTV.** `inutil_music` sigue en `835ad61`, sin tocar por esta versión (su árbol conserva un fichero de test modificado de una sesión anterior, `remote_collection_detail_page_test.dart`; no lo movimos nosotros).

## 3.3.18 — 2026-11-22

- **Canvas en vivo estilo Spotify (`LiveCanvasPreview`).** Al enfocar una tarjeta con el mando —o manteniendo pulsado en el teléfono— la carátula deja de estar quieta y rota por los stills reales de la obra con crossfade lento y deriva Ken Burns, rematada por el velo de vidrio. El carrusel héroe y la cabecera del modal de detalle lo hacen en autoplay.
- **Datos:** campo nuevo `highlightStills` en `VodItem`, rellenado con los stills TMDB por episodio que el relleno cruzado de v3.3.17 ya resuelve. El selector `selectHighlightStills` es puro y determinista (dedupe de URLs, orden por temporada/episodio y reparto 1º / ~⅓ / ~⅔ / último, máx 4), así la rotación es estable entre sesiones; viaja en `toJson`/`fromJson` y se preserva en los merges.
- **Costo acotado:** un solo `AnimationController` por instancia, creado perezosamente y sólo mientras hay algo que animar (en grillas eso es ~1 tarjeta, porque el foco del mando es exclusivo); las imágenes pasan por `FastArtwork` (RAM LRU → disco LRU), así que los stills ya vistos no se descargan dos veces; sin stills cae en el arte generado, nunca un recuadro negro.

---

> Versiones anteriores (`3.3.17` y previas) archivadas en [CHANGELOG_ARCHIVE.md](CHANGELOG_ARCHIVE.md).
