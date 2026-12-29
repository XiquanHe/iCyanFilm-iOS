# 青遇光影 · iCyan Film for iOS

iCyan Film 是一款在 iPhone 上本地完成 RAW 显影、调色、人像精修和排版的照片编辑器。当前版本为 7.2，构建号 73，最低支持 iOS 16。

## 功能

- 用 Core Image 解码系统支持的 RAW 照片，通过曲线、HSL、分区调色和局部蒙版调整影像。
- 使用 Vision 在本机识别人像，分别调节面部和身体磨皮。项目会自动保存，调色与人像预设可以单独导出和识别。
- 连接相机的局域网进行取景和选片，也可直接导入照片、拼图或拆图。成片支持添加相框、水印和系统分享。

## 开始使用

在装有完整 Xcode 的 Mac 上克隆仓库。

```sh
git clone https://github.com/XiquanHe/iCyanFilm-iOS.git
cd iCyanFilm-iOS
```

1. 打开 [iCyanFilm.xcodeproj](ios/iCyanFilm.xcodeproj)。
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
| [app/src/main](app/src/main/) | iOS 工程依赖的 C++ 图像引擎、相机协议、字体、胶片预设和图片资源。Kotlin 文件供参数目录同步时参考，iOS 构建无需 Android SDK |
| [third_party/camera](third_party/camera/) | 相机连接所需的第三方头文件及许可 |
| [tests](tests/) | 相机协议测试及本地模拟服务 |

请保留以上目录的相对位置。功能说明、测试方法、第三方资源来源和兼容性说明见 [iOS 使用与开发指南](ios/README.md)。

## 测试

在仓库根目录运行以下命令。相机实机测试需要对应设备，普通构建和下列本地测试无需连接相机。

```sh
bash ios/EngineTests/run.sh
bash ios/Tests/run.sh
```

## Fork 与反馈

欢迎 Fork 到个人账号，在自己的仓库中修改、测试和发布。原仓库的推送及 Pull Request 仅对维护者和受邀协作者开放。此设置只管理原仓库的写入和协作权限。

可以在 [Issues](https://github.com/XiquanHe/iCyanFilm-iOS/issues) 反馈问题。请附 iOS 版本、设备型号、照片格式和复现步骤。上传示例前请移除个人照片、定位和相机序列号等隐私信息。

## 许可

Copyright © 2026 iCyan Film

本项目自有源代码采用 [GNU 通用公共许可证第 3 版](LICENSE.txt)（仅限第 3 版，`GPL-3.0-only`）。分发受该协议约束的修改版时，请遵守同一许可并按其要求提供相应源码。项目不提供担保。

第三方库、胶片查找表、字体、相框模板和样片分别遵循[第三方许可与署名说明](THIRD_PARTY_NOTICES.md)。
