# fpvMONITOR 鸿蒙版上游更新与协作指南

这份文档同时服务于项目维护者和协作 AI。它描述 fpvMONITOR 鸿蒙移植工程的目录边界、同步方法、冲突处理、构建验证和设备验证要求。`harmonyos/README.md` 与 `harmonyos/README_AI.md` 内容保持一致。

当前仓库的协作基线是 `origin/main`。`build.sh --update` 只会快进到 `origin/main`；如果上游位于其他 remote（例如 Auburn/fpvDROID），脚本不会自动 fetch 或合并它。

## 项目边界

以下命令除非特别说明，都从 fpvMONITOR 仓库根目录执行；可以用 `git rev-parse --show-toplevel` 确认。鸿蒙工程位于 `harmonyos/`。

适配代码只维护在 `harmonyos/` 目录中。`android/`、`native/`、`third_party/` 是上游输入和依赖来源；同步时可以更新这些目录，手工修复鸿蒙适配问题时不要直接编辑它们。

当前鸿蒙工程采用混合方案。

- ArkTS/ArkUI 负责页面、窗口、文件、录像控制、USB 生命周期和鸿蒙 API 桥接
- C++ 通过 HarmonyOS CMake 和 N-API 复用上游 DSP、无线电和渲染代码；录像由 `harmonyos/entry/src/main/cpp/recorder/` 使用 HarmonyOS 媒体接口实现
- `harmonyos/sync.py` 从 Android 资源和 Kotlin 数据定义生成鸿蒙使用的数据
- CMake 将需要打补丁的上游源文件复制到 `harmonyos/entry/.cxx/.../upstream/` 并应用补丁；不需要改动的渲染器源码直接引用仓库中的上游文件

`harmonyos/entry/build/`、`harmonyos/entry/.cxx/`、`harmonyos/oh_modules/`、`harmonyos/.hvigor/` 以及生成的 `BuildInfo.ets` 属于构建或生成内容，不要直接修改。需要改变生成结果时修改 `harmonyos/sync.py`、`harmonyos/entry/src/main/ets/`、`harmonyos/entry/src/main/cpp/` 或鸿蒙资源目录。

## 更新前的检查

先查看工作区状态。

~~~sh
git status --short
git status --short -- harmonyos
git diff -- harmonyos
~~~

`harmonyos/` 已由 Git 跟踪；`git diff` 只能看到已跟踪文件的改动，看不到未跟踪或被忽略文件。更新前先提交或备份需要保留的本地改动。下面命令会备份 `harmonyos/` 并排除大型构建产物。

~~~sh
backup_dir="/tmp/fpvmonitor-harmonyos-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$backup_dir"
rsync -a \
  --exclude 'entry/build' \
  --exclude 'entry/.cxx' \
  --exclude 'oh_modules' \
  --exclude '.hvigor' \
  --exclude '.idea' \
  --exclude 'entry/src/main/ets/generated/BuildInfo.ets' \
  harmonyos/ "$backup_dir/"
echo "$backup_dir"
~~~

备份完成后再同步。不要用 `git reset --hard`、`git clean -fd` 或其他会删除本地改动的命令清理工作区。

## 自动更新流程

工程提供 `./harmonyos/build.sh --update`，脚本会执行以下动作。

1. 确认当前分支是 `main`
2. 执行 `git fetch --no-recurse-submodules origin main`，取得 `origin/main` 的提交
3. 确认当前 `main` 可以快进到该提交；存在本地独立提交时停止
4. 检查 `origin/main` 是否同时修改了已跟踪的 `harmonyos/`；有则停止
5. 如果 `origin/main` 移动了 `third_party/libusb` 或 `third_party/wifi-sdr` 的子模块提交，检查对应子模块工作区是否有本地改动；有则停止
6. 快进主仓库
7. 初始化并切换 `third_party/libusb`、`third_party/wifi-sdr` 以及 `third_party/wifi-sdr/external/devourer` 子模块
8. 运行 `sync.py` 并执行 `devecocli build`

执行命令如下。

~~~sh
./harmonyos/build.sh --update
~~~

这个命令只适合本地 `main` 没有独立提交、`origin/main` 没有修改 `harmonyos/`、子模块工作区干净的情况。脚本不会检查 `third_party/wifi-sdr/external/devourer` 的本地改动，也不会替代前面的备份。

如果需要直接合并 Auburn/fpvDROID 上游，应单独配置上游远端并在独立分支审查、合并，再按本指南更新子模块和验证；不要让自动脚本直接覆盖本地 `harmonyos/`。

## 手动更新流程

当自动更新停止，或者需要先审查变化时，使用手动流程。先获取 `origin/main` 的提交，但暂时不合并。

~~~sh
git fetch --no-recurse-submodules origin main
revision=$(git rev-parse FETCH_HEAD)
~~~

查看本次变化涉及的文件。

~~~sh
git diff --name-status HEAD "$revision" -- harmonyos android native third_party
git diff HEAD "$revision" -- harmonyos
~~~

审查重点如下。

- `origin/main` 是否修改了 `harmonyos/`
- Android 菜单、设置、频道计划、录像参数或字符串资源是否发生变化
- `native/`、`third_party/wifi-sdr` 或 `third_party/libusb` 是否改变了接口、结构体大小、线程模型或 USB 行为
- `sync.py` 使用的 Kotlin、XML 和目录路径是否仍然存在
- `ohos.patch` 和 `scan.patch` 的上下文是否仍然匹配上游副本

确认可以更新后再快进主仓库并更新子模块。

~~~sh
git merge --ff-only "$revision"
git submodule update --init --checkout -- third_party/libusb third_party/wifi-sdr
git -C third_party/wifi-sdr submodule update --init --checkout -- external/devourer
~~~

如果 `origin/main` 修改了已跟踪的 `harmonyos/`，先保存本地版本，再逐项比较远端版本和本地版本。不要直接覆盖本地 `harmonyos/`。合并上游新增的鸿蒙修复时，优先保留当前混合方案、设备类型、官方资源本地化和已验证的窗口与视频行为。

如果本地 `main` 有独立提交，先停止自动更新。将本地提交和鸿蒙目录备份保留好后，在单独分支上合并 `origin/main` 并解决冲突。解决后必须重新执行完整构建和设备验证。

## 同步生成文件

`harmonyos/sync.py` 读取 `android/app/src/main` 下的资源与 Kotlin 数据定义，生成或校验以下内容。

- `harmonyos/entry/src/main/ets/generated/Upstream.ets`：网卡 VID/PID（`device_filter.xml`）、设置默认值、频段和频道计划、DJI/HDZero 标记、录像栅格与码率表、视频标准到源尺寸的映射
- `harmonyos/entry/src/main/resources/base/element/upstream.json`：ArkUI 实际引用的上游 `fpv_*` 字符串（来自 `strings.xml`）
- 校验每个 base 文案都有 `zh_CN` 翻译且占位符一致，并检查资源名不重复
- `harmonyos/AppScope/resources/base/media/fpv_icon.svg`：从 Android 启动器图标（launcher）资源生成
- `harmonyos/entry/src/main/resources/rawfile/osd/BTFL_000.bmp`：从 Android assets 复制

执行 `--sync` 或普通构建时，`sync.py` 还会生成 `harmonyos/entry/src/main/ets/generated/BuildInfo.ets`，写入 `versionName` 和当前 Git 提交（工作区有未提交改动时带 `-dirty`）。该文件已被 `harmonyos/.gitignore` 忽略，`--check` 不检查也不生成它。

只同步生成文件时运行。

~~~sh
./harmonyos/build.sh --sync
~~~

只检查生成文件是否过期时运行。

~~~sh
./harmonyos/build.sh --check
~~~

如果 `--check` 报告文件过期，先运行 `--sync`，再运行 `--check`。如果同步失败并提示上游格式发生变化，检查报错指出的 Android 或 Kotlin 文件，再修改 `harmonyos/sync.py` 适配新的上游格式。不要通过手工编辑生成文件来绕过同步检查。

## C++ 适配和补丁

鸿蒙 CMake 文件位于 `harmonyos/entry/src/main/cpp/CMakeLists.txt`。配置时，它会把需要打补丁的上游源码复制到 `harmonyos/entry/.cxx/.../upstream/`，然后应用以下鸿蒙补丁。

- `harmonyos/entry/src/main/cpp/ohos.patch`：HarmonyOS 平台、USB、DSP 和驱动适配
- `harmonyos/entry/src/main/cpp/scan.patch`：扫描流程、扫描数据不连续处理和 20 MS/s 复核

不需要改动的上游文件（例如 `native/render/` 下的渲染器源码）直接从仓库中的上游目录参与编译。

补丁应用失败时，先查看报错中的目标文件和上下文，再比较上游对应文件。修补内容写入 `harmonyos/entry/src/main/cpp/`，不要直接改 `native/` 或 `third_party/`。修改后删除或重新生成构建缓存，再重新执行构建，确认补丁确实应用到了新的构建副本。

## 完整构建流程

普通构建使用下面的命令。

~~~sh
./harmonyos/build.sh
~~~

脚本会先运行 `sync.py`，再执行 `devecocli build`。普通构建需要 Python 3、Git、DevEco Studio/devecocli（提供 HarmonyOS 工具链）、`mipsel-linux-gnu-as`、`mipsel-linux-gnu-ld`、`mipsel-linux-gnu-objcopy` 和 `xxd`。首次初始化子模块时运行。

~~~sh
git submodule update --init third_party/libusb third_party/wifi-sdr
git -C third_party/wifi-sdr submodule update --init external/devourer
~~~

构建成功后，HAP 通常位于下面的目录。

~~~text
harmonyos/entry/build/default/outputs/default/
~~~

未配置签名时，当前输出为 `entry-default-unsigned.hap`；配置签名后文件可能带签名后缀。签名配置由 DevEco Studio 管理。不要把签名文件、密钥或密码写入 README、补丁或提交记录。

## 版本号管理

应用版本配置在 `harmonyos/AppScope/app.json5`。

- `versionName` 是用户看到的版本号，例如 `1.1.0`
- `versionCode` 是用于升级比较的递增整数
- `harmonyos/entry/oh-package.json5` 中的 `version` 是 OHPM 包版本，不是应用版本
- `BuildInfo.ets` 中的版本号来自 `versionName`，提交标识来自 Git；它不参与 `--check`

重新构建同一个用户可见版本时可以只递增 `versionCode`。发布新的用户可见版本时同时更新 `versionName` 和 `versionCode`。应用商店上传时不要降低已经使用过的 `versionCode`。

## 资源和本地化

默认英文资源位于 `harmonyos/entry/src/main/resources/base/element/`，简体中文资源位于 `harmonyos/entry/src/main/resources/zh_CN/element/`。`upstream.json` 由同步脚本根据 ArkUI 实际引用的上游资源生成，鸿蒙专有文案维护在 `string.json`。`harmonyos/AppScope/resources/base/element/string.json` 保存应用级名称等资源。

应用桌面图标使用 `harmonyos/AppScope/resources/base/media/app_layered_image.json` 及对应的 `app_icon_background.png`、`app_icon_foreground.png`。启动窗口图标使用 `harmonyos/AppScope/resources/base/media/startIcon.png`，不要在 `entry` 模块重复放置同名图标资源。`harmonyos/AppScope/resources/base/media/fpv_icon.svg` 由 `sync.py` 生成，用于关于页面等普通图片场景。

新增或修改文案时使用 HarmonyOS 资源目录和资源 ID。保持各语言文件中的资源名、格式参数和占位符一致。不要在 ArkTS 代码里批量把英文字符串直接替换成中文，也不要把翻译写进生成文件。

## 设备类型和验证

当前入口模块（`harmonyos/entry/src/main/module.json5`）声明支持 `phone`、`tablet` 和 `2in1`。窗口 API 在不同设备类型上可能具有不同能力，调用设备相关 API 前使用官方能力判断或适当的运行时保护，确保手机、平板和鸿蒙电脑都能启动。

当前窗口方向配置为 `auto_rotation_landscape`，应用支持横屏和反向横屏，不提供竖屏布局。

同步或上游更新后至少完成以下验证。

1. 运行 `./harmonyos/build.sh --check`
2. 运行 `./harmonyos/build.sh`
3. 确认生成 HAP 文件存在
4. 在手机上启动应用并检查主画面、菜单、全屏切换、横屏旋转、录像和文件打开
5. 在平板上检查放大缩小动画、黑屏问题、圆角裁切和横屏布局
6. 在鸿蒙电脑模拟器的非全屏窗口中检查启动、窗口布局和视频画面
7. 使用 USB 网卡测试手动频道、扫描、图传、录像和停止录像
8. 检查关于页版本号、提交标识和项目信息

真机调试优先使用设备工具或 DevEco Studio 的设备连接功能。无线调试地址可能变化，不要把某次调试的 IP 地址写死到应用代码或文档流程中。

## 常见问题处理

### `build.sh --update` 提示本地 `main` 有分叉提交

保留当前提交和鸿蒙备份，在单独分支上合并 `origin/main`。解决完成后重新生成资源、构建 HAP，并执行手机、平板和 2in1 验证。

### 提示 `origin/main` 修改了 `harmonyos/`

先比较远端鸿蒙目录和本地版本或备份。逐文件合并 UI、资源、窗口、USB、录像和 C++ 适配。保留已有功能修复，再运行完整构建。

### `sync.py` 提示上游格式发生变化

检查报错定位的 Android 或 Kotlin 文件。更新 `harmonyos/sync.py` 中的解析规则或路径，再运行 `--sync` 和 `--check`。不要编辑生成文件作为长期修复。

### CMake 补丁应用失败

检查上游目标文件是否移动、重命名或改变了上下文。更新 `ohos.patch` 或 `scan.patch`，然后清理鸿蒙构建缓存并重新构建。补丁修复只能放在 `harmonyos/entry/src/main/cpp/`。

### 构建成功但真机没有图传

先确认 USB 权限、网卡型号、接口打开状态和日志。再区分手动频道、扫描、无线电启动、libusb、数据流和渲染问题。不要因为构建通过就修改上游 DSP 或驱动文件。

### 录像文件找不到

应用通过文件选择器保存到用户选定的 Download 目录（界面显示为 `Download/fpvMONITOR`）；如果未选择或目录不可用，会回退到应用私有目录 `filesDir/Movies/fpvMONITOR`（界面显示为 `App storage/Movies/fpvMONITOR`）。先用应用内的录像列表、打开或导出入口确认文件状态，再检查对应目录和文件管理器权限。

## 给后续协作 AI 的执行顺序

1. 先阅读本文件，并从 fpvMONITOR 仓库根目录执行后续命令（用 `git rev-parse --show-toplevel` 确认）
2. 运行 `git status --short`，保存并保护已有鸿蒙改动
3. 读取 `harmonyos/build.sh`、`harmonyos/sync.py`、相关 ArkTS 文件和 CMake 补丁
4. 需要同步前备份 `harmonyos/`，确认工作区没有会被覆盖的改动
5. 优先使用 `./harmonyos/build.sh --update`，脚本停止时改用手动审查流程
6. 只在 `harmonyos/` 内实现适配修复；不要手工编辑生成文件或上游目录
7. 先运行 `--sync` 或普通构建，再运行 `--check`
8. 完成 HAP 构建和必要的手机、平板、2in1 验证
9. 最终报告构建结果、HAP 路径、设备验证范围、未解决问题和所有未明确指定的实现决定

任何步骤遇到冲突时，保留用户的鸿蒙目录和备份，停止覆盖操作，先审查 `origin/main` 差异再继续。
