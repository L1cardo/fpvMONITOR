# fpvMONITOR 鸿蒙版上游更新与协作指南

这份文档同时服务于项目维护者和协作 AI。它描述 fpvMONITOR 鸿蒙移植工程的目录边界、上游同步方法、冲突处理方式、构建验证流程和设备验证要求。两份 README 的内容保持一致，分别保存为 harmonyos/README.md 和 harmonyos/README_AI.md。

## 项目边界

当前工作工程位于 /Users/licardo/Downloads/fpvMONITOR-back。

鸿蒙工程位于 /Users/licardo/Downloads/fpvMONITOR-back/harmonyos。

/Users/licardo/Downloads/fpvMONITOR 是另一份工程目录。执行上游同步、构建、补丁调整和验证时都使用 fpvMONITOR-back，不要在 /Users/licardo/Downloads/fpvMONITOR 中执行写入操作。

适配代码只维护在 harmonyos/ 目录中。Android、native/、third_party/ 是上游输入和依赖来源。上游同步可以通过 Git 快进更新这些输入文件，手工修复适配问题时不要直接编辑它们。

当前鸿蒙工程采用混合方案。

- ArkTS 负责页面、窗口、文件、录像、USB 生命周期和鸿蒙 API 桥接
- C++ 通过鸿蒙 CMake 和 N-API 桥接复用上游 DSP、无线电、渲染和录像能力
- sync.py 从 Android 资源和 Kotlin 数据定义生成鸿蒙使用的数据文件
- CMake 将需要适配的上游源文件复制到 entry/.cxx/ 构建目录，再在构建副本上应用鸿蒙补丁

entry/build/、entry/.cxx/、entry/oh_modules/ 和其他构建输出属于生成内容。不要直接修改这些目录中的文件。需要改变生成结果时修改 harmonyos/sync.py、harmonyos/entry/src/main/ets/、harmonyos/entry/src/main/cpp/ 或鸿蒙资源目录。

## 上游更新前的检查

先进入工作工程根目录。

~~~sh
cd /Users/licardo/Downloads/fpvMONITOR-back
~~~

查看工作区状态。

~~~sh
git status --short
git status --short -- harmonyos
~~~

当前移植工程可能以未跟踪目录形式存在于 Git 工作区中。git diff 不会列出未跟踪目录里的全部改动，因此更新前要单独备份 harmonyos/。可以使用下面的命令排除大型构建产物。

~~~sh
backup_dir="/tmp/fpvmonitor-harmonyos-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$backup_dir"
rsync -a \
  --exclude 'entry/build' \
  --exclude 'entry/.cxx' \
  --exclude 'entry/oh_modules' \
  harmonyos/ "$backup_dir/"
echo "$backup_dir"
~~~

备份目录保存好以后再进行上游同步。不要用 git reset --hard、git clean -fd 或其他会删除未跟踪鸿蒙文件的命令清理工作区。

## 推荐的自动更新流程

工程提供了 build.sh --update。它会执行以下动作。

1. 确认当前分支是 main
2. 从 origin/main 获取上游提交
3. 确认本地 main 可以快进到上游提交
4. 检查 Git 中已跟踪的 harmonyos/ 是否被上游同时修改
5. 检查 third_party/libusb 和 third_party/wifi-sdr 是否有本地改动
6. 快进主仓库
7. 初始化并切换 third_party/libusb、third_party/wifi-sdr 和 external/devourer 子模块
8. 运行鸿蒙资源同步和 HAP 构建

执行命令如下。

~~~sh
./harmonyos/build.sh --update
~~~

这个命令只适合本地 main 没有独立提交、上游没有改动已跟踪鸿蒙文件、子模块没有本地改动的情况。当前 harmonyos/ 可能是未跟踪目录，因此自动检查不能替代前面的鸿蒙目录备份。

## 手动更新流程

当自动更新停止，或者需要先审查上游变化时，使用手动流程。先获取上游提交，但暂时不合并。

~~~sh
git fetch --no-recurse-submodules origin main
revision=$(git rev-parse FETCH_HEAD)
~~~

查看上游涉及的文件。

~~~sh
git diff --name-status HEAD "$revision" -- harmonyos android native third_party
git diff HEAD "$revision" -- harmonyos
~~~

审查重点如下。

- 上游是否修改了 harmonyos/
- Android 菜单、设置、频道计划、录像参数或字符串资源是否发生变化
- native/、third_party/wifi-sdr 或 third_party/libusb 是否改变了接口、结构体大小、线程模型或 USB 行为
- sync.py 中使用的 Kotlin、XML 和目录路径是否仍然存在
- ohos.patch 和 scan.patch 的上下文是否仍然匹配上游副本

确认可以更新后再快进主仓库。

~~~sh
git merge --ff-only "$revision"
git submodule update --init --checkout -- third_party/libusb third_party/wifi-sdr
git -C third_party/wifi-sdr submodule update --init --checkout -- external/devourer
~~~

如果上游同时修改了已跟踪的 harmonyos/，先保存鸿蒙本地版本，再逐项比较上游版本和本地版本。不要直接覆盖本地 harmonyos/。将上游新增的鸿蒙修复合并进来时，优先保留当前混合方案、设备类型、官方资源本地化和已验证的窗口与视频行为。

如果本地 main 有独立提交，先停止自动更新。将本地提交和鸿蒙目录备份保留好后，在单独分支上合并上游并解决冲突。解决后必须重新执行完整构建和设备验证。

## 同步生成文件

harmonyos/sync.py 会读取上游 Android 工程中的资源和 Kotlin 数据定义，并生成鸿蒙工程使用的内容。它主要处理以下数据。

- ArkUI 引用到的 fpv_ 字符串
- USB 设备名称和能力信息
- 设置默认值
- 模拟、DJI 和 HDZero 频道计划
- 录像质量和录像参数
- 图标与 OSD 字体相关资源

构建时 sync.py 还会生成 entry/src/main/ets/generated/BuildInfo.ets，写入应用版本号和当前 Git 提交（带 -dirty 标记）。该文件属于构建产物，已加入 .gitignore，不参与 --check 检查。

只同步生成文件时运行。

~~~sh
./harmonyos/build.sh --sync
~~~

只检查生成文件是否过期时运行。

~~~sh
./harmonyos/build.sh --check
~~~

如果 --check 报告文件过期，先运行 --sync，再运行 --check。如果同步失败并提示上游格式发生变化，检查报错中指出的 Android 或 Kotlin 文件，再修改鸿蒙目录中的 sync.py 适配新的上游格式。不要通过手工编辑生成文件来绕过同步检查。

## C++ 适配和补丁

鸿蒙 CMake 文件位于 entry/src/main/cpp/CMakeLists.txt。构建时它会把需要的上游源码复制到 entry/.cxx/.../upstream/，然后应用以下鸿蒙补丁。

- entry/src/main/cpp/ohos.patch 处理鸿蒙 USB、驱动和平台适配
- entry/src/main/cpp/scan.patch 处理扫描流程和扫描复核

补丁应用失败时，先查看报错中的目标文件和上下文，再比较上游对应文件。修补内容写入 harmonyos/entry/src/main/cpp/，不要直接改 native/ 或 third_party/ 中的文件。修改后删除或重新生成构建目录，再重新执行构建，确认补丁确实应用到了新的构建副本。

## 完整构建流程

普通构建使用下面的命令。

~~~sh
./harmonyos/build.sh
~~~

构建需要 Python 3、Git、DevEco Studio、devecocli 和 wifi-sdr 所需的 MIPS binutils。首次初始化依赖时运行。

~~~sh
git submodule update --init third_party/libusb third_party/wifi-sdr
git -C third_party/wifi-sdr submodule update --init external/devourer
~~~

构建成功后，HAP 通常位于下面的目录。

~~~text
harmonyos/entry/build/default/outputs/default/
~~~

签名配置由 DevEco Studio 管理。不要把签名文件、密钥或密码写入 README、补丁或提交记录。

## 版本号管理

应用版本配置在 harmonyos/AppScope/app.json5。

- versionName 是用户看到的版本号，例如 1.0.2
- versionCode 是用于升级比较的递增整数
- entry/oh-package.json5 中的 version 是 OHPM 包版本，不是应用商店版本

重新构建同一个用户可见版本时可以只递增 versionCode。发布新用户可见版本时同时更新 versionName 和 versionCode。应用商店上传时不要降低已经使用过的 versionCode。

## 资源和本地化

默认英文资源位于 entry/src/main/resources/base/element/。简体中文资源位于 entry/src/main/resources/zh_CN/element/。upstream.json 由同步脚本根据 ArkUI 中实际引用的上游资源生成，鸿蒙专有文案维护在 string.json。

应用桌面图标使用 AppScope/resources/base/media/app_layered_image.json 及对应的 app_icon_background.png 和 app_icon_foreground.png。启动窗口使用 entry/src/main/resources/base/media/startIcon.png。不要在 entry/src/main/resources/base/media/ 中重新添加同名的分层图标资源，否则会产生重复资源提示。fpv_icon.svg 由 sync.py 生成，继续用于关于页面等普通图片场景。

新增或修改文案时使用 HarmonyOS 资源目录和资源 ID。保持各语言文件中的资源名、格式参数和占位符一致。不要在 ArkTS 代码里批量把英文字符串直接替换成中文，也不要把翻译写进生成文件。

## 设备类型和验证

当前入口模块支持 phone、tablet 和 2in1。窗口 API 可能在不同设备类型上具有不同能力。调用设备相关 API 前使用官方能力判断或适当的运行时保护，确保手机、平板和鸿蒙电脑都能启动。

上游更新后至少完成以下验证。

1. 运行 ./harmonyos/build.sh --check
2. 运行 ./harmonyos/build.sh
3. 确认生成 HAP 文件存在
4. 在手机上启动应用并检查主画面、菜单、全屏切换、录像和文件打开
5. 在平板上检查放大缩小动画、黑屏问题、圆角裁切和横竖屏布局
6. 在鸿蒙电脑模拟器的非全屏窗口中检查启动、窗口布局和视频画面
7. 使用 USB 网卡测试手动频道、扫描、图传、录像和停止录像
8. 检查关于页版本号和项目信息

真机调试优先使用设备工具或 DevEco Studio 的设备连接功能。无线调试地址可能变化，不要把某次调试的 IP 地址写死到应用代码或文档流程中。

## 常见问题处理

### build.sh --update 提示本地 main 有分叉提交

保留当前提交和鸿蒙备份，在单独分支上合并 origin/main。解决完成后重新生成资源、构建 HAP，并执行手机、平板和 2in1 验证。

### 提示上游修改了 harmonyos/

先比较上游鸿蒙目录和本地备份。逐文件合并 UI、资源、窗口、USB、录像和 C++ 适配。保留已有功能修复，再运行完整构建。

### sync.py 提示上游格式发生变化

检查报错定位的 Android 或 Kotlin 文件。更新 harmonyos/sync.py 中的解析规则或路径，再运行 --sync 和 --check。不要编辑生成文件作为长期修复。

### CMake 补丁应用失败

检查上游目标文件是否移动、重命名或改变了上下文。更新 ohos.patch 或 scan.patch，然后清理鸿蒙构建缓存并重新构建。补丁修复只能放在 harmonyos/entry/src/main/cpp/。

### 构建成功但真机没有图传

先确认 USB 权限、网卡型号、接口打开状态和日志。再区分手动频道、扫描、无线电启动、libusb、数据流和渲染问题。不要因为构建通过就修改上游 DSP 或驱动文件。

### 录像文件找不到

检查应用使用的公共 Download 目录和 fpvMONITOR 子目录，再检查系统文件管理器是否已经刷新。应用内录像仍可能位于应用 Movies 目录，使用应用内的打开或导出入口确认文件状态。

## 给后续协作 AI 的执行顺序

1. 先阅读本文件，再确认当前工作目录是 /Users/licardo/Downloads/fpvMONITOR-back
2. 运行 git status --short，保存并保护已有鸿蒙改动
3. 确认没有操作 /Users/licardo/Downloads/fpvMONITOR
4. 读取 harmonyos/build.sh、harmonyos/sync.py、相关 ArkTS 文件和 CMake 补丁
5. 上游同步前备份 harmonyos/
6. 优先使用 ./harmonyos/build.sh --update，脚本停止时改用手动审查流程
7. 只在 harmonyos/ 内实现适配修复
8. 先运行 --sync 或普通构建，再运行 --check
9. 完成 HAP 构建和必要的手机、平板、2in1 验证
10. 最终报告构建结果、HAP 路径、设备验证范围、未解决问题和所有未明确指定的实现决定

任何步骤遇到冲突时，保留用户的鸿蒙目录和备份，停止覆盖操作，先审查上游差异再继续。

