import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_manifest.dart';

/// 按真实便携包 schema 造的最小夹具：
/// profile → folders[0].widgets[0].data(字符串) → flows(字符串) → children[].parameters.combo.value
String profileFixture({
  String layoutType = 'Grid',
  int rows = 3,
  int cols = 5,
  List<Map<String, dynamic>>? widgets,
}) {
  final List<Map<String, dynamic>> ws = widgets ?? <Map<String, dynamic>>[
    _widget(
      id: 'w-e',
      x: 0,
      y: 0,
      data: _data(label: 'E', comboKey: 'E'),
    ),
  ];
  return jsonEncode(<String, dynamic>{
    'id': '268b8ec7',
    'name': '默认配置文件',
    'layoutType': layoutType,
    'defaultRows': rows,
    'defaultColumns': cols,
    'folders': <dynamic>[
      <String, dynamic>{
        'id': 'folder-1',
        'isDefault': true,
        'widgets': ws,
      },
    ],
  });
}

Map<String, dynamic> _widget({
  required String id,
  required int x,
  required int y,
  required String data,
  String type = 'ActionButton',
  int width = 1,
  int height = 1,
}) {
  return <String, dynamic>{
    'id': id,
    'type': type,
    'positionX': x,
    'positionY': y,
    'width': width,
    'height': height,
    'data': data,
    'isPinned': false,
  };
}

/// data 是二次 JSON 字符串；flows 又是三次 JSON 字符串。
String _data({
  required String label,
  required String comboKey,
  List<String> modifiers = const <String>[],
  String trigger = 'onShortPress',
  String blockType = MacroAction.kPressKeyBlock,
  Map<String, dynamic>? extra,
}) {
  final Map<String, dynamic> flow = <String, dynamic>{
    'triggerId': trigger,
    'children': <dynamic>[
      <String, dynamic>{
        'type': 'action',
        'blockType': blockType,
        'parameters': <dynamic>[
          <String, dynamic>{
            'name': 'combo',
            'value': <String, dynamic>{'modifiers': modifiers, 'key': comboKey},
          },
          <String, dynamic>{'name': 'repeat', 'value': 1},
        ],
      },
    ],
  };
  final Map<String, dynamic> data = <String, dynamic>{
    'label': label,
    'flows': jsonEncode(<dynamic>[flow]),
    'fontSize': 13,
    'textAlign': 'center',
    'labelPosition': 'bottom',
    'backgroundColor': '#0D1526',
    'labelColor': '#DCE8F7',
  };
  if (extra != null) data.addAll(extra);
  return jsonEncode(data);
}

String packFixture() => jsonEncode(<String, dynamic>{
      'id': '01a1e680',
      'icons': <dynamic>[
        <String, dynamic>{
          'id': '01a1e724-458b',
          'name': 'ets2-cruise-off',
          'availableSizes': <dynamic>[128, 256, 512],
        },
      ],
    });

void main() {
  const MacroManifestParser parser = MacroManifestParser();

  group('MacroDeck 便携包解析（真实 schema）', () {
    test('3×5 网格与按钮基本字段', () {
      final MacroPanel p = parser.parse(profileFixture(), <String>[packFixture()]);
      expect(p.rows, 3);
      expect(p.columns, 5);
      expect(p.widgets.length, 1);
      final MacroWidget w = p.widgets.first;
      expect(w.isActionButton, isTrue);
      expect(w.positionX, 0);
      expect(w.positionY, 0);
      expect(w.width, 1);
      expect(w.label, 'E');
    });

    test('三层 JSON 解包：press-key 的 combo 取到 E', () {
      final MacroPanel p = parser.parse(profileFixture(), const <String>[]);
      final MacroAction? a = p.widgets.first.shortPressAction;
      expect(a, isNotNull);
      expect(a!.isPressKey, isTrue);
      expect(a.key, 'E');
      expect(a.repeat, 1);
    });

    test('大写字母键翻译成 PC 小写（避免 combo_for 误加 shift）', () {
      final MacroPanel p = parser.parse(profileFixture(), const <String>[]);
      expect(p.widgets.first.shortPressAction!.pcKey, 'e');
    });

    test('MacroDeck 键名映射到 keyboard 库命名', () {
      const Map<String, String> cases = <String, String>{
        'Comma': ',',
        'Period': '.',
        'Space': 'space',
        'Escape': 'esc',
        'Enter': 'enter',
        'PageUp': 'pgup',
        'F1': 'f1',
        'A': 'a',
      };
      cases.forEach((String macro, String pc) {
        final String data = _data(label: macro, comboKey: macro);
        final MacroPanel p = parser.parse(
          profileFixture(widgets: <Map<String, dynamic>>[
            _widget(id: 'w', x: 0, y: 0, data: data),
          ]),
          const <String>[],
        );
        expect(p.widgets.first.shortPressAction!.pcKey, pc, reason: macro);
      });
    });

    test('修饰键映射（Ctrl/Shift）', () {
      final String data = _data(
        label: 'Ctrl+Shift+E',
        comboKey: 'E',
        modifiers: <String>['Ctrl', 'Shift'],
      );
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 0, y: 0, data: data),
        ]),
        const <String>[],
      );
      expect(p.widgets.first.shortPressAction!.pcMods, <String>['ctrl', 'shift']);
    });

    test('多态按钮：4 个状态与图标引用解析', () {
      final Map<String, dynamic> extra = <String, dynamic>{
        'stateMode': true,
        'activeStateId': 'off',
        'cycleStatesOnPress': true,
        'states': <dynamic>[
          <String, dynamic>{
            'id': 'off',
            'label': '关',
            'appearance': <String, dynamic>{
              'icon': <String, dynamic>{
                'type': 'icon-pack',
                'reference': 'icon-off',
              },
            },
          },
          <String, dynamic>{
            'id': 'slow',
            'label': '慢',
            'appearance': <String, dynamic>{
              'icon': <String, dynamic>{
                'type': 'icon-pack',
                'reference': 'icon-slow',
              },
            },
          },
        ],
      };
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 2, y: 1, data: _data(label: '', comboKey: 'P', extra: extra)),
        ]),
        const <String>[],
      );
      final MacroWidget w = p.widgets.first;
      expect(w.stateMode, isTrue);
      expect(w.cycleStatesOnPress, isTrue);
      expect(w.activeStateId, 'off');
      expect(w.states.length, 2);
      expect(w.states.first.label, '关');
      expect(w.states.first.iconRef, 'icon-off');
    });

    test('图标 guid 经 pack.json 映射到 256.webp', () {
      final String data = jsonEncode(<String, dynamic>{
        'label': 'H',
        'flows': '[]',
        'icon': <String, dynamic>{'type': 'icon-pack', 'reference': '01a1e724-458b'},
      });
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 4, y: 0, data: data),
        ]),
        <String>[packFixture()],
      );
      expect(
        p.iconPath(p.widgets.first.iconRef),
        'data/icons/packs/01a1e680/icons/01a1e724-458b/256.webp',
      );
    });

    test('未知 blockType 降级为 unknown，不抛异常', () {
      final String data = _data(
        label: '未知',
        comboKey: '',
        blockType: 'app.macro-deck.some.other-action',
      );
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 0, y: 0, data: data),
        ]),
        const <String>[],
      );
      expect(p.widgets.first.shortPressAction!.isUnknown, isTrue);
    });

    test('launch-application 解析出路径/参数/提权，不再算 unknown', () {
      final Map<String, dynamic> flow = <String, dynamic>{
        'triggerId': 'onShortPress',
        'children': <dynamic>[
          <String, dynamic>{
            'type': 'action',
            'blockType': MacroAction.kLaunchBlock,
            'parameters': <dynamic>[
              <String, dynamic>{
                'name': 'path',
                'value':
                    r'C:\Program Files\Google\Chrome\Application\chrome.exe',
              },
              <String, dynamic>{
                'name': 'arguments',
                'value': '--start-maximized',
              },
              <String, dynamic>{'name': 'StartMethod', 'value': 'start'},
              <String, dynamic>{'name': 'RunAsAdmin', 'value': true},
            ],
          },
        ],
      };
      final String data = jsonEncode(<String, dynamic>{
        'label': 'Chrome',
        'flows': jsonEncode(<dynamic>[flow]),
        'backgroundColor': '#0D1526',
      });
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 0, y: 0, data: data),
        ]),
        const <String>[],
      );
      final MacroAction a = p.widgets.first.shortPressAction!;
      expect(a.isLaunch, isTrue);
      expect(a.isUnknown, isFalse);
      expect(
        a.launchPath,
        r'C:\Program Files\Google\Chrome\Application\chrome.exe',
      );
      expect(a.launchArgs, '--start-maximized');
      expect(a.launchAdmin, isTrue);
    });

    test('launch-application 缺 path 时降级为 unknown（不误发空路径）', () {
      final Map<String, dynamic> flow = <String, dynamic>{
        'triggerId': 'onShortPress',
        'children': <dynamic>[
          <String, dynamic>{
            'type': 'action',
            'blockType': MacroAction.kLaunchBlock,
            'parameters': <dynamic>[
              <String, dynamic>{'name': 'path', 'value': '  '},
            ],
          },
        ],
      };
      final String data = jsonEncode(<String, dynamic>{
        'label': '',
        'flows': jsonEncode(<dynamic>[flow]),
      });
      final MacroPanel p = parser.parse(
        profileFixture(widgets: <Map<String, dynamic>>[
          _widget(id: 'w', x: 0, y: 0, data: data),
        ]),
        const <String>[],
      );
      expect(p.widgets.first.shortPressAction!.isUnknown, isTrue);
    });

    test('非 Grid 布局抛友好异常', () {
      expect(
        () => parser.parse(profileFixture(layoutType: 'List'), const <String>[]),
        throwsA(isA<MacroManifestException>()),
      );
    });

    test('损坏 JSON 抛异常，字段缺失走默认值不崩', () {
      expect(
        () => parser.parse('not json', const <String>[]),
        throwsA(isA<MacroManifestException>()),
      );
      final MacroPanel p = parser.parse(
        jsonEncode(<String, dynamic>{
          'layoutType': 'Grid',
          'folders': <dynamic>[
            <String, dynamic>{
              'widgets': <dynamic>[
                <String, dynamic>{'type': 'ActionButton', 'data': '{}'},
              ],
            },
          ],
        }),
        const <String>[],
      );
      expect(p.rows, 3); // defaultRows 缺失 → 3
      expect(p.columns, 5);
      expect(p.widgets.first.positionX, 0);
      expect(p.widgets.first.shortPressAction, isNull);
    });

    test('多页 profile：parsePages 返回全部文件夹，默认页排第一，parse 仍只取默认页', () {
      final Map<String, dynamic> home = <String, dynamic>{
        'id': 'folder-home',
        'isDefault': true,
        'widgets': <dynamic>[
          _widget(id: 'w-e', x: 0, y: 0, data: _data(label: 'E', comboKey: 'E')),
        ],
      };
      final Map<String, dynamic> launcher = <String, dynamic>{
        'id': 'folder-launch',
        'name': '启动面板',
        'isDefault': false,
        'widgets': <dynamic>[
          for (int i = 0; i < 9; i++)
            _widget(
              id: 'w$i',
              x: i % 3,
              y: i ~/ 3,
              data: _data(label: 'K$i', comboKey: 'A'),
            ),
        ],
      };
      // 故意把非默认页放在前面，验证默认页会被提到第 0 页。
      final String raw = jsonEncode(<String, dynamic>{
        'id': 'p1',
        'name': '默认配置文件',
        'layoutType': 'Grid',
        'defaultRows': 3,
        'defaultColumns': 3,
        'folders': <dynamic>[launcher, home],
      });

      const MacroManifestParser parser = MacroManifestParser();
      final List<MacroPanel> pages = parser.parsePages(raw, const <String>[]);
      expect(pages.length, 2);
      expect(pages.first.widgets.length, 1); // 默认页在前
      expect(pages[1].name, '启动面板');
      expect(pages[1].widgets.length, 9);
      expect(pages[1].columns, 3); // 按坐标推断成 3×3，而不是全局 defaultColumns
      expect(pages[1].rows, 3);

      // 旧接口语义不变：只返回默认页。
      expect(parser.parse(raw, const <String>[]).widgets.length, 1);
    });

    test('change-folder 解析成跳页动作，页上带 folderId', () {
      // iTab 这类分组包：第 1 页是菜单，8 个键各指向一个 folder id。
      Map<String, dynamic> jumpWidget(String id, int x, String target) {
        final String flows = jsonEncode(<dynamic>[
          <String, dynamic>{
            'triggerId': 'onShortPress',
            'children': <dynamic>[
              <String, dynamic>{
                'blockType': 'app.macro-deck.deck.change-folder',
                'parameters': <dynamic>[
                  <String, dynamic>{'name': 'folderId', 'value': target},
                ],
              },
            ],
          },
        ]);
        return _widget(
          id: id,
          x: x,
          y: 0,
          data: jsonEncode(<String, dynamic>{'label': '去$target', 'flows': flows}),
        );
      }

      final String raw = jsonEncode(<String, dynamic>{
        'id': 'profile-itab',
        'name': 'iTab 分组',
        'layoutType': 'Grid',
        'defaultRows': 2,
        'defaultColumns': 2,
        'folders': <dynamic>[
          <String, dynamic>{
            'id': 'menu',
            'name': '分组菜单',
            'isDefault': true,
            'widgets': <dynamic>[
              jumpWidget('w1', 0, 'ai'),
              jumpWidget('w2', 1, 'tools'),
            ],
          },
          <String, dynamic>{
            'id': 'ai',
            'name': 'AI',
            'widgets': <dynamic>[
              _widget(id: 'w3', x: 0, y: 0, data: _data(label: 'DeepSeek', comboKey: 'D')),
            ],
          },
          <String, dynamic>{
            'id': 'tools',
            'name': '工具',
            'widgets': <dynamic>[
              _widget(id: 'w4', x: 0, y: 0, data: _data(label: 'Ventoy', comboKey: 'V')),
            ],
          },
        ],
      });

      const MacroManifestParser parser = MacroManifestParser();
      final List<MacroPanel> pages = parser.parsePages(raw, const <String>[]);
      expect(pages.length, 3);
      expect(pages[0].name, '分组菜单'); // 默认页在前
      expect(pages[0].folderId, 'menu');
      expect(pages[1].folderId, 'ai');
      expect(pages[2].folderId, 'tools');

      final MacroAction a = pages[0].widgets.first.shortPressAction!;
      expect(a.isFolderJump, isTrue);
      expect(a.isUnknown, isFalse); // 不能再报「暂不支持」
      expect(a.folderId, 'ai');
      // 跳页是面板内行为，绝不能当成键盘按键发给 PC。
      expect(a.isPressKey, isFalse);
      expect(a.isLaunch, isFalse);
      expect(pages[0].widgets[1].shortPressAction!.folderId, 'tools');
    });
  });
}
