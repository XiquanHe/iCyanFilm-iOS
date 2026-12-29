# 青遇光影 · iCyan Film for iOS

iCyan Film 是一款在 iPhone 上本地完成 RAW 显影、调色、人像精修和排版的照片编辑器。当前版本为 7.2，构建号 73，最低支持 iOS 16。

## 开始使用

1. 在装有完整 Xcode 的 Mac 上打开 [iCyanFilm.xcodeproj](ios/iCyanFilm.xcodeproj)。
2. 选择 `iCyanFilm` scheme。运行到自己的 iPhone 时，在 **Signing & Capabilities** 选择自己的 Team，并按需更换 Bundle Identifier。
3. 选择目标设备，按 ⌘R 运行。可以从首页的应用菜单打开内置样片。

在仓库根目录运行下面的命令，可以在不连接手机、不配置签名的情况下检查 iPhoneOS 编译。

```sh
bash ios/device.sh --compile
```

## 目录

| 路径 | 内容 |
| --- | --- |
| [ios](ios/) | SwiftUI 编辑器、Vision 人像识别、项目管理、相机导入、导出及分享 |
| [app/src/main](app/src/main/) | iOS 工程依赖的 C++ 图像引擎、相机协议、字体、胶片预设和图片资源 |
| [third_party/camera](third_party/camera/) | 相机连接所需的第三方头文件及许可 |
| [tests](tests/) | 相机协议测试及本地模拟服务 |

请保留以上目录的相对位置。功能说明、测试方法、第三方资源来源和兼容性说明见 [iOS 使用与开发指南](ios/README.md)。
