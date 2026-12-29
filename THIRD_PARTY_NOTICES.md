# 第三方组件与资源

本仓库中各项第三方材料沿用原许可。分发时请保留相应的版权声明、许可文本和署名。应用内可在「偏好设置 → 开源许可与致谢」查阅随附文本。

| 材料 | 来源与使用方式 | 许可和说明 |
| --- | --- | --- |
| 相机网络客户端 | [cpp-httplib](third_party/camera/httplib.h)、[nlohmann/json](third_party/camera/json.hpp) | MIT，见 [httplib 许可](third_party/camera/LICENSE-httplib.txt) 和 [json 许可](third_party/camera/LICENSE-json.txt) |
| 胶片查找表 1–48 | Pat David、Pavlov Dmitry、Michael Ezra 等人的 RawTherapee Film Simulation Collection，经重采样转换成 48³ 的 LUT | 原始查找表及其改编数据沿用 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)，见[署名及版本](app/src/main/assets/film-credits.txt)和[条目](app/src/main/assets/rt.json) |
| 胶片查找表 51–74 | 从 peva3 的 [Emulsion Presets](https://github.com/peva3/EmulsionPresets) 部分 XMP 参数生成 sRGB 近似效果 | [MIT 许可及预设来源](app/src/main/assets/emulsion-license.txt) · [条目](app/src/main/assets/ep.json) |
| 部分相框模板 | 依据 Yi Wang 的 [AfterFrame](https://github.com/YIWANG3/AfterFrame) 模板调整边距和文字布局 | [MIT](app/src/main/assets/afterframe.txt) |
| 字体 | [11 款随附字体](app/src/main/assets/fonts/)，包括 Caveat、DSEG7 Classic、马善政和站酷系列 | SIL Open Font License 1.1。各自的版权和许可文本位于[资源目录](app/src/main/assets/)下同名字体的 `-license.txt` 文件 |
| 内置体验样片 | Eva Navarro 的 [Pexels 摄影作品](https://www.pexels.com/photo/33500881/)，裁切后作为编辑示例 | [Pexels 许可](https://www.pexels.com/license/)，不在代码的 GPL 授权范围内 |

[完整来源与致谢](app/src/main/assets/credits.txt)中也列出了字体来源和改编情况。相机及胶片名称用于说明兼容性或模拟风格。项目与相关品牌、摄影师没有代言关系。
