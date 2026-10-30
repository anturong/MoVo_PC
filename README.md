# MoVo PC

手机当电脑的输入工具 —— Flutter 手机端 + Python PC 端，同一 WiFi 下即连即用。

## 截图

| 主页（液晶点阵屏） | 设置页 | 麦克风模式 |
|---|---|---|
| ![主页](screenshots/01-home.png) | ![设置](screenshots/02-settings.png) | ![麦克风](screenshots/03-mic.png) |

## 功能

- **文字转发**（默认模式）：手机上打字（含语音转文字），停顿自动发送，文字直接粘贴进电脑光标处
- **电脑剪贴板同步**（设置页开关）：电脑上复制的内容自动推送到手机并写入手机剪贴板，液晶屏确认显示；点历史记录一键复制
- **麦克风模式**（设置页开关）：手机变身为电脑的无线麦克风，说话实时从电脑扬声器播出（44.1kHz PCM 流，延迟约 0.2~0.4s）
- **液晶点阵屏**：黑底绿字圆点阵显示，点大小/间距/整体缩放可调，历史记录点击复制
- **连接方式**：扫码（WSS 自签证书）或手动添加机器，多机器管理

## 组成

| 目录 | 说明 |
|---|---|
| `lib/` | Flutter 手机端（Android） |
| `pc/` | Python PC 端（托盘程序，PyInstaller 打包） |
| `screenshots/` | 手机端截图 |

## PC 端运行

```bash
cd pc
pip install -r requirements.txt
python app.py            # 托盘启动
python run_headless.py   # 无界面调试
```

PyInstaller 打包：

```bash
pyinstaller --name "MoVo PC" --icon app_new.ico --windowed \
  --add-data "app_new.ico;." \
  --hidden-import server --hidden-import input_ops --hidden-import cert \
  --hidden-import numpy --hidden-import sounddevice \
  app.py
```

## 手机端构建

```bash
flutter build apk --release
```

字体（江城圆体）已随 `assets/fonts/` 附带，克隆即编。

## 通信协议（WSS，默认端口 8888）

| 消息类型 | 方向 | 内容 |
|---|---|---|
| `text` | 手机→PC | 文字，PC 端粘贴到光标处 |
| `key` | 手机→PC | 按键/组合键注入 |
| `clipmon` | 手机→PC | 剪贴板同步开/关 |
| `from_pc` | PC→手机 | PC 剪贴板推来的文字 |
| `mic` | 手机→PC | 麦克风模式开/关 + 采样率 |
| 二进制帧 | 手机→PC | PCM 16bit 单声道音频流 |
| `connected` / `partial` / `final` / `error` | 双向 | 状态与识别结果 |

## 版本

当前 v1.0.8。
