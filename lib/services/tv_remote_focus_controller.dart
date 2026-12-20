import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Controlador universal de foco, selección y escritura remota en Smart TV.
///
/// Resuelve los fallos del control inalámbrico móvil en diálogos, formularios,
/// botones Material y ventanas secundarias (Salas de Cine, Ajustes, Login,
/// Buscador, Ficha VOD, Reproductor):
/// 1. Nunca roba el foco hacia el menú de fondo cuando hay un diálogo/modal abierto.
/// 2. Activa cualquier control enfocado (`TvFocusable`, `ElevatedButton`,
///    `FilledButton`, `OutlinedButton`, `TextButton`, `IconButton`, `Switch`,
///    `ListTile`, `InkWell`, `TextField` y widgets con `onKeyEvent`).
/// 3. Escribe, envía y limpia texto en **cualquier** `TextField` visible en la
///    pantalla o diálogo activo (no solo en `SearchScreen`).
class TvRemoteFocusController {
  TvRemoteFocusController._();

  /// Encuentra el `FocusScopeNode` más profundo que está activo en el árbol
  /// (por ejemplo, el scope de un `Dialog`, `ModalBottomSheet` o ruta actual).
  static FocusScopeNode activeScope() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary is FocusScopeNode) return primary;
    if (primary?.enclosingScope != null) return primary!.enclosingScope!;
    final root = FocusManager.instance.rootScope;
    var current = root;
    while (current.focusedChild is FocusScopeNode) {
      current = current.focusedChild as FocusScopeNode;
    }
    return current;
  }

  /// Enfoca el primer control enfocable dentro de [scope].
  static bool focusFirstLeafInScope(FocusScopeNode scope) {
    for (final node in scope.traversalDescendants) {
      if (node is! FocusScopeNode &&
          node.canRequestFocus &&
          !node.skipTraversal) {
        node.requestFocus();
        return true;
      }
    }
    for (final node in scope.descendants) {
      if (node is! FocusScopeNode && node.canRequestFocus) {
        node.requestFocus();
        return true;
      }
    }
    return scope.nextFocus();
  }

  /// Mueve el foco D-pad respetando diálogos/modales y con fallback secuencial
  /// cuando el layout vertical/diálogo no alinea estrictamente en 2D.
  static bool moveFocus(
    TraversalDirection dir, {
    required bool isModalOpen,
    required bool isInTvRail,
    VoidCallback? onFocusRail,
    VoidCallback? onFocusContent,
  }) {
    final focus = FocusManager.instance.primaryFocus;
    final hasLeafFocus = focus != null &&
        focus != FocusManager.instance.rootScope &&
        focus is! FocusScopeNode;

    if (!hasLeafFocus) {
      final scope = activeScope();
      if (isModalOpen || scope != FocusManager.instance.rootScope) {
        return focusFirstLeafInScope(scope);
      }
      if (dir == TraversalDirection.left) {
        onFocusRail?.call();
      } else {
        onFocusContent?.call();
      }
      return true;
    }

    // En la pantalla raíz, salir de la barra lateral hacia el contenido con ▶
    if (dir == TraversalDirection.right && isInTvRail && !isModalOpen) {
      onFocusContent?.call();
      return true;
    }

    // Intento geométrico 2D principal
    final moved = focus.focusInDirection(dir);
    if (moved) return true;

    // En la pantalla raíz, entrar a la barra lateral al topar a la izquierda
    if (dir == TraversalDirection.left && !isInTvRail && !isModalOpen) {
      onFocusRail?.call();
      return true;
    }

    // Fallback dentro de diálogos, formularios o pantallas secundarias
    // (evita quedarse atorado entre un TextField y un botón en un Dialog)
    final scope = focus.enclosingScope ?? activeScope();
    if (isModalOpen || scope != FocusManager.instance.rootScope) {
      if (dir == TraversalDirection.down || dir == TraversalDirection.right) {
        return focus.nextFocus();
      }
      if (dir == TraversalDirection.up || dir == TraversalDirection.left) {
        return focus.previousFocus();
      }
    }
    return false;
  }

  /// Activa (pulsa OK / Select) el control actualmente enfocado en la TV,
  /// cubriendo `TvFocusable`, botones Material, `TextField` y listeners `onKeyEvent`.
  static bool activatePrimaryFocus({
    required bool isModalOpen,
    VoidCallback? onFallbackFocusContent,
    void Function(LogicalKeyboardKey key)? onSimulateKey,
  }) {
    final focus = FocusManager.instance.primaryFocus;
    final hasLeafFocus = focus != null &&
        focus != FocusManager.instance.rootScope &&
        focus is! FocusScopeNode &&
        focus.context != null;

    if (!hasLeafFocus) {
      final scope = activeScope();
      if (isModalOpen || scope != FocusManager.instance.rootScope) {
        focusFirstLeafInScope(scope);
      } else {
        onFallbackFocusContent?.call();
      }
      return false;
    }

    final ctx = focus.context!;

    // 1. Si el foco está en un TextField / EditableText: mostrar teclado y notificar select
    final editable = _editableFromContext(ctx);
    if (editable != null) {
      try {
        SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      } catch (_) {}
      if (onSimulateKey != null) {
        onSimulateKey(LogicalKeyboardKey.select);
      }
      return true;
    }

    // 2. Intent estándar de Flutter / TvFocusable (ActivateIntent)
    final activateAction = Actions.maybeFind<ActivateIntent>(
      ctx,
      intent: const ActivateIntent(),
    );
    if (activateAction != null &&
        activateAction.isEnabled(const ActivateIntent())) {
      Actions.invoke(ctx, const ActivateIntent());
      return true;
    }

    // 3. Intent de botones Material (ElevatedButton, FilledButton, OutlinedButton,
    //    TextButton, IconButton, Switch, ListTile, InkWell...)
    final buttonAction = Actions.maybeFind<ButtonActivateIntent>(
      ctx,
      intent: const ButtonActivateIntent(),
    );
    if (buttonAction != null &&
        buttonAction.isEnabled(const ButtonActivateIntent())) {
      Actions.invoke(ctx, const ButtonActivateIntent());
      return true;
    }

    // 4. Fallback a evento de teclado sintético (Select / Enter) para widgets custom
    if (onSimulateKey != null) {
      onSimulateKey(LogicalKeyboardKey.select);
      return true;
    }
    return false;
  }

  /// Localiza el `EditableTextState` enfocado actualmente o el primero visible
  /// dentro del `FocusScope` activo (diálogo, hoja modal o pantalla actual).
  static EditableTextState? findActiveEditableText() {
    final primary = FocusManager.instance.primaryFocus;
    final primaryCtx = primary?.context;
    if (primaryCtx != null) {
      final direct = _editableFromContext(primaryCtx);
      if (direct != null && direct.mounted) return direct;
    }

    // Buscar dentro del scope activo (ej. TextField de Sala de Cine, Ajustes o Login)
    final scope = activeScope();
    for (final node in scope.traversalDescendants) {
      final ctx = node.context;
      if (ctx == null) continue;
      final found = _editableFromContext(ctx);
      if (found != null && found.mounted) return found;
    }
    for (final node in scope.descendants) {
      final ctx = node.context;
      if (ctx == null) continue;
      final found = _editableFromContext(ctx);
      if (found != null && found.mounted) return found;
    }
    return null;
  }

  /// Escribe [text] en el `TextField` activo de cualquier ventana abierta en la TV.
  /// Devuelve `true` si se inyectó en un campo activo; si devuelve `false`,
  /// el llamante puede caer al buscador principal (`SearchScreen`).
  static bool injectText(String text) {
    final editable = findActiveEditableText();
    if (editable == null) return false;

    if (!editable.widget.focusNode.hasFocus) {
      editable.widget.focusNode.requestFocus();
    }
    final ctl = editable.widget.controller;
    ctl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    editable.widget.onChanged?.call(text);
    return true;
  }

  /// Envía/confirma el `TextField` activo en cualquier ventana (Enter / Done / Send).
  static bool submitText() {
    final editable = findActiveEditableText();
    if (editable == null) return false;

    final text = editable.widget.controller.text;
    editable.widget.onEditingComplete?.call();
    editable.widget.onSubmitted?.call(text);
    try {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    } catch (_) {}
    return true;
  }

  /// Borra el contenido del `TextField` activo en cualquier ventana.
  static bool clearText() {
    final editable = findActiveEditableText();
    if (editable == null) return false;

    editable.widget.controller.clear();
    editable.widget.onChanged?.call('');
    return true;
  }

  static EditableTextState? _editableFromContext(BuildContext ctx) {
    if (ctx is StatefulElement && ctx.state is EditableTextState) {
      return ctx.state as EditableTextState;
    }
    final ancestor = ctx.findAncestorStateOfType<EditableTextState>();
    if (ancestor != null) return ancestor;

    EditableTextState? found;
    void visit(Element el) {
      if (found != null) return;
      if (el is StatefulElement && el.state is EditableTextState) {
        found = el.state as EditableTextState;
        return;
      }
      el.visitChildren(visit);
    }

    if (ctx is Element) {
      ctx.visitChildren(visit);
    }
    return found;
  }
}
