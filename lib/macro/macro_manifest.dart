import 'dart:convert';

/// MacroDeck 便携包的纯数据解析器（软件 C 的 UI 描述层）。
///
/// 设计约束（与「两个软件只是一个 APK」的定位一致）：
///  * 这里只做「UI 描述 + 事件标记 + 图标路径」的翻译，**不执行任何 MacroDeck 插件逻辑**。
///  * 解析结果是一组不可变数据类，UI 层照着渲染、触摸层照着把动作翻译成 PC 的 `key` 消息。
///  * 完全宽松：未知字段忽略、未知 blockType 降级为 [MacroAction.unknown]，绝不抛异常中断渲染。
///
/// 真实 schema（取自桌面「MacroDeck-欧卡面板-便携包-20261117-1115.zip」，
/// macroDeckVersion 3.0.2，逐字段核对，非猜测）：
///   profile JSON 顶层：layoutType='Grid' / defaultRows=3 / defaultColumns=5 / folders[]
///   folder.widgets[]：id/type='ActionButton'/positionX/positionY/width/height/data(String)/isPinned
///   widget.data 是**二次 JSON 字符串**，解包后：
///     label/flows(String)/fontSize/textAlign/labelPosition/labelColor/backgroundColor
///     可选 stateMode/activeStateId/cycleStatesOnPress/states[]/stateMapping/icon/iconDisplay
///   data.flows 是**三次 JSON 字符串**，解包后：
///     [{triggerId:'onShortPress', triggerType, triggerLabel, children:[action...]}]
///   action：type='action'/blockType='app.macro-deck.keyboard.press-key'/parameters[]
///   parameters 里 name='combo' 的 value = {modifiers:[String], key:'E'}
///   图标：{type:'icon-pack', reference:'GUID'}，GUID 经 pack.json 的 icons[].id
///         映射到 `icons/GUID/256.webp`（真实文件名就是 GUID，不是 name）。

/// 一个按钮的语义动作。目前支持两类：
///  * `press-key` —— 发一组按键到 PC（欧卡面板那套）；
///  * `launch-application` —— 让 PC 启动一个程序（桌面快捷启动那套）。
/// 其它 blockType 仍降级为 [MacroAction.unknown]，只弹提示不执行。
class MacroAction {
  final String blockType;
  final String key;
  final List<String> modifiers;
  final int repeat;
  /// launch-application 的目标路径（可执行文件绝对路径，或 `steam://` 之类的 URI）。
  final String launchPath;
  /// launch-application 的附加参数（原样交给 PC 端）。
  final String launchArgs;
  /// 是否要求 PC 端提权启动（会弹 UAC）。
  final bool launchAdmin;
  /// change-folder 的目标文件夹 id（= 目标页的 folder id）。
  final String folderId;

  const MacroAction._({
    required this.blockType,
    required this.key,
    required this.modifiers,
    required this.repeat,
    this.launchPath = '',
    this.launchArgs = '',
    this.launchAdmin = false,
    this.folderId = '',
  });

  /// 跳页：MacroDeck 的「切换文件夹」块。**不发给 PC**，只在面板内换页 ——
  /// iTab 这类分组包的第 1 页就是一整页跳页键。
  factory MacroAction.folderJump(String folderId) => MacroAction._(
    blockType: kChangeFolderBlock,
    key: '',
    modifiers: const <String>[],
    repeat: 1,
    folderId: folderId,
  );

  factory MacroAction.pressKey({
    required String key,
    List<String> modifiers = const <String>[],
    int repeat = 1,
  }) {
    return MacroAction._(
      blockType: kPressKeyBlock,
      key: key,
      modifiers: List<String>.unmodifiable(modifiers),
      repeat: repeat < 1 ? 1 : repeat,
    );
  }

  factory MacroAction.launch({
    required String path,
    String args = '',
    bool admin = false,
  }) {
    return MacroAction._(
      blockType: kLaunchBlock,
      key: '',
      modifiers: const <String>[],
      repeat: 1,
      launchPath: path,
      launchArgs: args,
      launchAdmin: admin,
    );
  }

  factory MacroAction.unknown(String blockType) => MacroAction._(
    blockType: blockType,
    key: '',
    modifiers: const <String>[],
    repeat: 1,
  );

  bool get isPressKey => blockType == kPressKeyBlock;
  /// 路径为空时不算可执行动作（会退化成 unknown，避免给 PC 发空路径）。
  bool get isLaunch =>
      blockType == kLaunchBlock && launchPath.trim().isNotEmpty;
  /// 面板内跳页（folder id 非空才算数）。
  bool get isFolderJump =>
      blockType == kChangeFolderBlock && folderId.trim().isNotEmpty;
  bool get isUnknown => !isPressKey && !isLaunch && !isFolderJump;

  static const String kPressKeyBlock = 'app.macro-deck.keyboard.press-key';
  static const String kLaunchBlock =
      'app.macro-deck.keyboard.launch-application';
  static const String kChangeFolderBlock =
      'app.macro-deck.deck.change-folder';

  /// 翻译成 PC 端 `key` 消息可接受的键名（对应 pc/input_ops.py 的 combo_for）。
  ///
  /// MacroDeck 的键名来自 WPF/WinForms 命名（'E'/'Comma'/'Period'/'Space'），
  /// PC 端 keyboard 库要的是小写字母 / 'space' / 符号本身。大写单字母必须转小写：
  /// 否则 combo_for 会误加 shift（它把单个大写字母解释成「按住 shift 的字母」）。
  static final Map<String, String> keyAliases = <String, String>{
    'space': 'space',
    'enter': 'enter',
    'return': 'enter',
    'escape': 'esc',
    'esc': 'esc',
    'tab': 'tab',
    'backspace': 'backspace',
    'delete': 'delete',
    'insert': 'insert',
    'home': 'home',
    'end': 'end',
    'pageup': 'pgup',
    'pagedown': 'pgdn',
    'up': 'up',
    'down': 'down',
    'left': 'left',
    'right': 'right',
    'comma': ',',
    'period': '.',
    'slash': '/',
    'semicolon': ';',
    'colon': ':',
    'quote': "'",
    'apostrophe': "'",
    'bracketleft': '[',
    'bracketright': ']',
    'backslash': r'\',
    'minus': '-',
    'equal': '=',
    'plus': '+',
    'backquote': '`',
    'grave': '`',
    'shift': 'shift',
    'ctrl': 'ctrl',
    'control': 'ctrl',
    'alt': 'alt',
    'win': 'win',
    'meta': 'win',
    'capslock': 'caps lock',
  };

  /// 常规小写键名（按组合键规则，'shift' 等由 modifiers 承担）。
  String get pcKey {
    final String lower = key.toLowerCase();
    if (keyAliases.containsKey(lower)) return keyAliases[lower]!;
    // F1..F24 / 数字 / 单个小写字母原样透传。
    if (RegExp(r'^(f\d{1,2}|\d|[a-z])$').hasMatch(lower)) return lower;
    // 兜底小写，绝不给 combo_for 送大写单字母（会误加 shift）。
    return lower;
  }

  /// 修饰键也要从 MacroDeck 命名映射到 keyboard 库命名。
  List<String> get pcMods => List<String>.unmodifiable(
    modifiers.map((String m) => keyAliases[m.toLowerCase()] ?? m.toLowerCase()),
  );
}

/// 一个触发器（真实包全为 onShortPress）及其动作列表。
class MacroFlow {
  final String triggerId;
  final List<MacroAction> actions;

  const MacroFlow({required this.triggerId, required this.actions});

  bool get isShortPress => triggerId == 'onShortPress';
  bool get isLongPress => triggerId == 'onLongPress';
}

/// 多态按钮的一个状态（如 关/慢/中/快）。
class MacroState {
  final String id;
  final String label;
  final String? iconRef;

  const MacroState({
    required this.id,
    required this.label,
    required this.iconRef,
  });
}

/// 一个按钮（widget）。
class MacroWidget {
  final String id;
  final String type;
  final int positionX;
  final int positionY;
  final int width;
  final int height;
  final String label;
  final String backgroundColor;
  final String labelColor;
  final int fontSize;
  final String? iconRef;
  final List<MacroFlow> flows;
  final bool stateMode;
  final bool cycleStatesOnPress;
  final String? activeStateId;
  final List<MacroState> states;

  const MacroWidget({
    required this.id,
    required this.type,
    required this.positionX,
    required this.positionY,
    required this.width,
    required this.height,
    required this.label,
    required this.backgroundColor,
    required this.labelColor,
    required this.fontSize,
    required this.iconRef,
    required this.flows,
    required this.stateMode,
    required this.cycleStatesOnPress,
    required this.activeStateId,
    required this.states,
  });

  bool get isActionButton => type == 'ActionButton';

  /// 短按动作（UI 层点击时取第一条）。没有则 null。
  MacroAction? get shortPressAction {
    for (final MacroFlow f in flows) {
      if (f.isShortPress && f.actions.isNotEmpty) return f.actions.first;
    }
    return null;
  }
}

/// 一张面板（profile 的当前默认文件夹）。
class MacroPanel {
  final String id;
  final String name;
  final int rows;
  final int columns;
  final List<MacroWidget> widgets;
  final Map<String, String> iconPaths; // icon guid -> zip 内相对路径

  /// 该页对应的 MacroDeck 文件夹 id —— `change-folder` 跳页键靠它找到目标页。
  final String folderId;

  /// 动画图标 guid（pack.json 里 isAnimated=true）。这些取的是 `master.webp`，
  /// 内含 ANIM/ANMF 多帧，UI 需要逐帧播放而不是当作静态图。
  final Set<String> animatedIcons;

  const MacroPanel({
    required this.id,
    required this.name,
    required this.rows,
    required this.columns,
    required this.widgets,
    required this.iconPaths,
    this.folderId = '',
    this.animatedIcons = const <String>{},
  });

  /// 取某图标 guid 的 webp 路径；找不到返回 null（UI 降级为文字）。
  String? iconPath(String? guid) => guid == null ? null : iconPaths[guid];

  /// 该图标是否为多帧动画。
  bool isAnimated(String? guid) =>
      guid != null && animatedIcons.contains(guid);
}

/// 图标索引：guid → 相对路径 + 其中的动画 guid 集合。
class _IconIndex {
  final Map<String, String> paths;
  final Set<String> animated;

  const _IconIndex({required this.paths, required this.animated});
}

/// 解析异常：仅在结构性损坏（不是合法 JSON / 不是 Grid 面板）时抛出，
/// 由 zip 加载层捕获并显示友好提示。字段级缺失一律走默认值。
class MacroManifestException implements Exception {
  final String message;

  const MacroManifestException(this.message);

  @override
  String toString() => 'MacroManifestException: $message';
}

/// 纯函数解析器：输入 profile.json 文本 + pack.json 文本，输出 [MacroPanel]。
class MacroManifestParser {
  const MacroManifestParser();

  /// [profileRaw] 是 `data/profiles/<id>.json` 的原文。
  /// [packRaws] 是所有 `data/icons/packs/*/pack.json` 的原文（用于建 guid→路径映射）。
  ///
  /// 只返回默认页，等价于 `parsePages(...).first`（保留旧调用方语义）。
  MacroPanel parse(String profileRaw, Iterable<String> packRaws) =>
      parsePages(profileRaw, packRaws).first;

  /// 解析 profile 里的**全部文件夹**，每个文件夹一页。
  ///
  /// MacroDeck 的 profile 可以有多页（folders[]），此前只取默认页会丢掉其余页
  /// （例如「桌面启动」包第 2 页的 9 个启动键）。默认页排在最前，其余保持原顺序。
  List<MacroPanel> parsePages(String profileRaw, Iterable<String> packRaws) {
    final Object? decoded = _tryJson(profileRaw);
    if (decoded is! Map<String, dynamic>) {
      throw const MacroManifestException('profile 不是合法 JSON 对象');
    }
    final Map<String, dynamic> profile = decoded;
    final String layout = (profile['layoutType'] ?? 'Grid').toString();
    if (layout != 'Grid') {
      throw MacroManifestException('不支持的 layoutType: $layout（只支持 Grid）');
    }
    final int rows = _asInt(profile['defaultRows'], fallback: 3);
    final int cols = _asInt(profile['defaultColumns'], fallback: 5);
    final String profileName = (profile['name'] ?? '面板').toString();

    final List<dynamic> folders =
        profile['folders'] is List
            ? profile['folders'] as List<dynamic>
            : const <dynamic>[];
    final List<Map<String, dynamic>> maps =
        folders.whereType<Map<String, dynamic>>().toList();
    // 默认页提到最前，其余保持原顺序（稳定：只调整一次）。
    final int defIdx = maps.indexWhere(
      (Map<String, dynamic> m) => m['isDefault'] == true,
    );
    final List<Map<String, dynamic>> ordered =
        defIdx > 0
            ? <Map<String, dynamic>>[
              maps[defIdx],
              ...maps.where((Map<String, dynamic> m) => !identical(m, maps[defIdx])),
            ]
            : maps;

    final _IconIndex icons = _buildIconIndex(packRaws);
    final List<MacroPanel> pages = <MacroPanel>[];
    for (final Map<String, dynamic> folder in ordered) {
      final List<dynamic> widgetsRaw =
          folder['widgets'] is List
              ? folder['widgets'] as List<dynamic>
              : const <dynamic>[];
      final List<MacroWidget> widgets = <MacroWidget>[];
      for (final dynamic w in widgetsRaw) {
        if (w is! Map<String, dynamic>) continue;
        final MacroWidget? parsed = _parseWidget(w);
        if (parsed != null) widgets.add(parsed);
      }
      final String folderName = (folder['name'] ?? '').toString().trim();

      // 每页的行列按按键实际坐标推断：MacroDeck 的 profile 只有全局 defaultColumns，
      // 但不同页可以排成不同形状（例如「启动面板」是 3×3，而首页是 5×3）。
      // 位置异常（全挤在 x=0 或越界）时回退全局值，避免排成 1 列或溢出。
      int pageRows = rows;
      int pageCols = cols;
      if (widgets.isNotEmpty) {
        int maxX = 0;
        int maxY = 0;
        for (final MacroWidget w in widgets) {
          if (w.positionX > maxX) maxX = w.positionX;
          if (w.positionY > maxY) maxY = w.positionY;
        }
        if (maxX >= 1 && maxX + 1 <= 12) pageCols = maxX + 1;
        if (maxY >= 1 && maxY + 1 <= 12) pageRows = maxY + 1;
      }

      pages.add(
        MacroPanel(
          id: (profile['id'] ?? '').toString(),
          name: folderName.isEmpty ? profileName : folderName,
          rows: pageRows < 1 ? 3 : pageRows,
          columns: pageCols < 1 ? 5 : pageCols,
          widgets: List<MacroWidget>.unmodifiable(widgets),
          iconPaths: icons.paths,
          folderId: (folder['id'] ?? '').toString(),
          animatedIcons: icons.animated,
        ),
      );
    }

    // 没有任何文件夹时给一个空页，保持旧行为（不抛，UI 显示空面板）。
    if (pages.isEmpty) {
      pages.add(
        MacroPanel(
          id: (profile['id'] ?? '').toString(),
          name: profileName,
          rows: rows < 1 ? 3 : rows,
          columns: cols < 1 ? 5 : cols,
          widgets: const <MacroWidget>[],
          iconPaths: icons.paths,
          animatedIcons: icons.animated,
        ),
      );
    }
    return List<MacroPanel>.unmodifiable(pages);
  }

  MacroWidget? _parseWidget(Map<String, dynamic> w) {
    final String type = (w['type'] ?? '').toString();
    if (type.isEmpty) return null;
    final Object? dataDecoded = _tryJson(w['data']);
    if (dataDecoded is! Map<String, dynamic>) return null;
    final Map<String, dynamic> data = dataDecoded;

    final List<MacroFlow> flows = _parseFlows(data['flows']);
    final List<MacroState> states = _parseStates(data['states']);
    final String? iconRef = _parseIconRef(data['icon']);

    return MacroWidget(
      id: (w['id'] ?? '').toString(),
      type: type,
      positionX: _asInt(w['positionX'], fallback: 0),
      positionY: _asInt(w['positionY'], fallback: 0),
      width: _asInt(w['width'], fallback: 1),
      height: _asInt(w['height'], fallback: 1),
      label: (data['label'] ?? '').toString(),
      backgroundColor: (data['backgroundColor'] ?? '').toString(),
      labelColor: (data['labelColor'] ?? '').toString(),
      fontSize: _asInt(data['fontSize'], fallback: 13),
      iconRef: iconRef,
      flows: flows,
      stateMode: data['stateMode'] == true,
      cycleStatesOnPress: data['cycleStatesOnPress'] == true,
      activeStateId: data['activeStateId']?.toString(),
      states: states,
    );
  }

  List<MacroFlow> _parseFlows(Object? raw) {
    final Object? decoded = raw is String ? _tryJson(raw) : raw;
    if (decoded is! List) return const <MacroFlow>[];
    final List<MacroFlow> result = <MacroFlow>[];
    for (final dynamic f in decoded) {
      if (f is! Map<String, dynamic>) continue;
      final String trigger = (f['triggerId'] ?? '').toString();
      final List<MacroAction> actions = _parseActions(f['children']);
      result.add(MacroFlow(triggerId: trigger, actions: actions));
    }
    return List<MacroFlow>.unmodifiable(result);
  }

  List<MacroAction> _parseActions(Object? raw) {
    if (raw is! List) return const <MacroAction>[];
    final List<MacroAction> result = <MacroAction>[];
    for (final dynamic a in raw) {
      if (a is! Map<String, dynamic>) continue;
      final String blockType = (a['blockType'] ?? '').toString();
      if (blockType.isEmpty) continue;
      final List<dynamic> params =
          a['parameters'] is List
              ? a['parameters'] as List<dynamic>
              : const <dynamic>[];
      if (blockType == MacroAction.kLaunchBlock) {
        // MacroDeck 的 launch-application 参数：path / arguments / StartMethod /
        // RunAsAdmin / SyncButtonState。手机只透传 path/args/admin，其余交给 PC。
        String path = '';
        String args = '';
        bool admin = false;
        for (final dynamic p in params) {
          if (p is! Map<String, dynamic>) continue;
          final String name = (p['name'] ?? '').toString();
          final Object? value = p['value'];
          if (name == 'path') path = (value ?? '').toString();
          if (name == 'arguments' || name == 'args') {
            args = (value ?? '').toString();
          }
          if (name == 'RunAsAdmin') {
            admin = value == true || value.toString() == 'true';
          }
        }
        if (path.trim().isEmpty) {
          result.add(MacroAction.unknown(blockType));
        } else {
          result.add(MacroAction.launch(path: path, args: args, admin: admin));
        }
        continue;
      }
      if (blockType == MacroAction.kChangeFolderBlock) {
        // 分组包（iTab 那类）：第 1 页是菜单，键里存目标 folder 的 id。
        String folderId = '';
        for (final dynamic p in params) {
          if (p is! Map<String, dynamic>) continue;
          final String name = (p['name'] ?? '').toString();
          if (name == 'folderId') {
            folderId = (p['value'] ?? '').toString().trim();
          }
        }
        result.add(
          folderId.isEmpty
              ? MacroAction.unknown(blockType)
              : MacroAction.folderJump(folderId),
        );
        continue;
      }
      if (blockType != MacroAction.kPressKeyBlock) {
        result.add(MacroAction.unknown(blockType));
        continue;
      }
      Object? comboValue;
      Object? repeatValue;
      for (final dynamic p in params) {
        if (p is! Map<String, dynamic>) continue;
        final String name = (p['name'] ?? '').toString();
        if (name == 'combo') comboValue = p['value'];
        if (name == 'repeat') repeatValue = p['value'];
      }
      String key = '';
      List<String> mods = <String>[];
      if (comboValue is Map<String, dynamic>) {
        key = (comboValue['key'] ?? '').toString();
        final List<dynamic> rawMods =
            comboValue['modifiers'] is List
                ? comboValue['modifiers'] as List<dynamic>
                : const <dynamic>[];
        mods = rawMods.map((dynamic m) => m.toString()).toList();
      }
      result.add(
        MacroAction.pressKey(
          key: key,
          modifiers: mods,
          repeat: _asInt(repeatValue, fallback: 1),
        ),
      );
    }
    return List<MacroAction>.unmodifiable(result);
  }

  List<MacroState> _parseStates(Object? raw) {
    if (raw is! List) return const <MacroState>[];
    final List<MacroState> result = <MacroState>[];
    for (final dynamic s in raw) {
      if (s is! Map<String, dynamic>) continue;
      final Object? appearance = s['appearance'];
      String? iconRef;
      if (appearance is Map<String, dynamic>) {
        iconRef = _parseIconRef(appearance['icon']);
      }
      result.add(
        MacroState(
          id: (s['id'] ?? '').toString(),
          label: (s['label'] ?? '').toString(),
          iconRef: iconRef,
        ),
      );
    }
    return List<MacroState>.unmodifiable(result);
  }

  /// icon 字段形如 {type:'icon-pack', reference:'GUID'}。
  String? _parseIconRef(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final String ref = (raw['reference'] ?? '').toString();
    return ref.isEmpty ? null : ref;
  }

  /// pack.json 的 icons[].id 就是 webp 目录名。
  ///
  ///  * 静态图标取 256.webp（清晰度/体积平衡）。
  ///  * 动画图标（isAnimated=true）取 `master.webp`——只有它含 ANIM/ANMF 多帧，
  ///    256/512/128 都是单帧封面，拿它播不出动效（用户实测雨刷不动即此因）。
  _IconIndex _buildIconIndex(Iterable<String> packRaws) {
    const String packPrefix = 'data/icons/packs/';
    final Map<String, String> paths = <String, String>{};
    final Set<String> animated = <String>{};
    for (final String raw in packRaws) {
      final Object? decoded = _tryJson(raw);
      if (decoded is! Map<String, dynamic>) continue;
      final String packId = (decoded['id'] ?? '').toString();
      if (packId.isEmpty) continue;
      final List<dynamic> icons =
          decoded['icons'] is List
              ? decoded['icons'] as List<dynamic>
              : const <dynamic>[];
      for (final dynamic icon in icons) {
        if (icon is! Map<String, dynamic>) continue;
        final String id = (icon['id'] ?? '').toString();
        if (id.isEmpty) continue;
        final String dir = '$packPrefix$packId/icons/$id';
        if (icon['isAnimated'] == true) {
          animated.add(id);
          paths[id] = '$dir/master.webp';
          continue;
        }
        final List<dynamic> sizes =
            icon['availableSizes'] is List
                ? icon['availableSizes'] as List<dynamic>
                : const <dynamic>[];
        int pick = 256;
        if (sizes.isNotEmpty && !sizes.contains(256)) {
          final List<int> ints =
              sizes
                  .map((dynamic n) => int.tryParse(n.toString()) ?? 0)
                  .where((int n) => n > 0)
                  .toList()
                ..sort();
          pick = ints.isNotEmpty ? ints[(ints.length / 2).floor()] : 256;
        }
        paths[id] = '$dir/$pick.webp';
      }
    }
    return _IconIndex(
      paths: Map<String, String>.unmodifiable(paths),
      animated: Set<String>.unmodifiable(animated),
    );
  }

  Object? _tryJson(Object? raw) {
    if (raw == null) return null;
    if (raw is String) {
      if (raw.trim().isEmpty) return null;
      try {
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }
    return raw;
  }

  int _asInt(Object? value, {required int fallback}) {
    if (value == null) return fallback;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString()) ?? fallback;
  }
}
