# GIF Studio

Windows 便携版动图剪辑器：预览 / 逐帧选点 / 框选裁剪 / 两遍调色板导出 GIF，双击就能用。

## 功能

- 逐帧定位与播放，长片按 5 秒一段预解码，拖动不卡
- 预览上拖框裁剪，八个控制点可拉边、中间可整体挪
- 两遍调色板导出，超过目标体积自动缩宽度重来
- 速度 0.25×～3×，直接改写每帧延时，总时长精确
- 参数记忆写在程序目录 `GIFStudio.ini`，不写注册表
- 随包携带 ffmpeg 与界面字体

## 安装

- 从 [Releases](https://github.com/BTTLimit/GIFStudio/releases) 下载 `GIFStudio-portable-v*.zip`（约 92 MB，自带 ffmpeg 和字体），解压到任意位置。
- 自己跑源码也一样：把 `ffmpeg.exe` 放进 `ffmpeg\` 子目录即可（没有就走 PATH 里的 ffmpeg）。

## 使用

- 双击 `GIF Studio.vbs`（无控制台）或 `启动.bat`（有控制台，出错好排查）。
- 打开视频 → 时间轴找画面 → 预览上拖框裁剪 → `I` / `O` 设入出点 → 点「导出 GIF」。
- 快捷键：`Alt+Z` / `Alt+C` 逐帧前后，`Alt+Q` / `Alt+E` 设入点/出点，`空格` 播放。

<details>
<summary>详细说明（原有内容）</summary>

便携版动图剪辑器：预览 / 逐帧选点 / 框选裁剪 / 两遍调色板导出 GIF，Windows 上双击就能用。

![界面预览](预览.png)

## 下载

[Releases](https://github.com/BTTLimit/GIFStudio/releases) 里的 `GIFStudio-portable-v1.5.zip` 是完整便携包（自带 ffmpeg 和界面字体，约 92 MB），解压即用。

> 仓库里只放源码：`ffmpeg\` 和 `fonts\` 两个目录超过 200 MB，没有进 git。
> 自己跑源码的话，把 `ffmpeg.exe` 放进 `ffmpeg\` 子目录即可（没有就走 PATH 里的 ffmpeg）。

## 快速开始

1. 解压到任意位置。
2. 双击 `GIF Studio.vbs`（无控制台窗口）或 `启动.bat`（有控制台，出错时好排查）。
3. 打开视频 → 在时间轴上找画面 → 在预览上拖框裁剪 → 按 `I` / `O` 设入出点 → 点「导出 GIF」。

不写注册表，删掉文件夹就卸载干净。

## 功能

- **逐帧定位与播放**：时间轴拖动 + 方向键逐帧；长片按 5 秒一段预解码，拖动不卡。
- **框选裁剪**：预览上拖框，八个控制点可拉边、中间可整体挪，X/Y/宽/高 与数字框同步。
- **两遍调色板导出**：先统计调色板再编码；超过目标体积会自动缩宽度重来。
- **速度调节**（v1.3+）：0.25×～3×，直接改写每帧延时，总时长精确。
- **参数记忆**：勾选和参数写在程序目录的 `GIFStudio.ini`，不碰注册表。
- **高 DPI 自适应**：按桌面真实 DPI 缩放，窗口不会超出屏幕。
- 随包携带 ffmpeg 与界面字体。

## 快捷键

| 按键 | 作用 |
| --- | --- |
| `Alt+Z` / `Alt+C` | 逐帧前后 |
| `Alt+Q` / `Alt+E` | 设入点 / 出点 |
| `Alt+A` / `Alt+D` | 跳到入点 / 出点 |
| `空格` | 播放 / 暂停 |
| `I` / `O` | 设入点 / 出点 |

v1.5 起全部改成 Alt 组合，避免和输入框抢方向键。

## 运行要求

- Windows 10 / 11
- Windows PowerShell 5.1（系统自带）
- ffmpeg（便携包里已带）

源码就一个 `GIFStudio.ps1`（约 61 KB，PowerShell + WinForms），改完直接运行，不需要编译。

## 版本记录

完整变更见 [说明.txt](说明.txt)，仓库的 6 个 tag（`v1.0` → `v1.5`）对应六个实际发布版本。

## 许可

[MIT](LICENSE)

</details>
