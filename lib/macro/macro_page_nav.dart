/// 多页面板的导航方式：存 library index 的 `pageNav` 字段，跨面板共用。
///
/// 三个可选值：
/// - [rail]：左侧常驻窄侧栏（列出所有页，点一条直接跳页）
/// - [swipe]：只靠左右划动翻页
/// - [both]：侧栏常驻 + 也能划动（默认）
///
/// [legacyEdge] 是旧版本「点屏幕边缘弹底部菜单」的遗留值，读到时统一按 [rail]
/// 处理——用户明确不要弹层，只要一条常驻的窄栏。
class MacroPageNav {
  static const String rail = 'rail';
  static const String swipe = 'swipe';
  static const String both = 'both';
  static const String legacyEdge = 'edge';

  static String mode = both;

  /// 左侧侧栏是否显示（rail / both / 旧 edge 值）。
  static bool get showRail => mode != swipe;

  /// 是否允许左右划动翻页。
  static bool get canSwipe => mode == swipe || mode == both;

  /// 旧值归一：edge → rail。
  static String normalize(String m) => m == legacyEdge ? rail : m;

  static const List<String> options = <String>[rail, swipe, both];

  static String labelOf(String m) {
    switch (normalize(m)) {
      case swipe:
        return '划动翻页';
      case rail:
        return '常驻侧栏';
      default:
        return '侧栏 + 划动';
    }
  }

  static String hintOf(String m) {
    switch (normalize(m)) {
      case swipe:
        return '左右划动换页，左侧不占宽度、键位更大';
      case rail:
        return '左侧常驻一列页面名，点哪页跳哪页';
      default:
        return '左侧常驻页面列，同时也能划动换页';
    }
  }
}
