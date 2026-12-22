/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { deviceInfo, SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';

const DOMAIN = 0x0000;
const CUTOUT_INSET_LEFT = 'cutoutInsetLeft';
const CUTOUT_INSET_RIGHT = 'cutoutInsetRight';

@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP] })
export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | null = null;
  private readonly cutoutChanged = (event: window.AvoidAreaOptions): void => {
    if (event.type === window.AvoidAreaType.TYPE_CUTOUT) this.updateCutoutInsets(event.area);
  };

  private updateCutoutInsets(area: window.AvoidArea, initial: boolean = false): void {
    let windowWidth = 0;
    try {
      windowWidth = this.mainWindow?.getWindowProperties().windowRect.width ?? 0;
    } catch {
      return;
    }
    if (windowWidth <= 0) return;
    const left = area.leftRect.width > 0 ? area.leftRect.left + area.leftRect.width : 0;
    const right = area.rightRect.width > 0 ? windowWidth - area.rightRect.left : 0;
    const prevLeft = AppStorage.get<number>(CUTOUT_INSET_LEFT) ?? 0;
    const prevRight = AppStorage.get<number>(CUTOUT_INSET_RIGHT) ?? 0;
    if (!initial && left === 0 && right === 0 && (prevLeft > 0 || prevRight > 0)) return;
    AppStorage.setOrCreate(CUTOUT_INSET_LEFT, left);
    AppStorage.setOrCreate(CUTOUT_INSET_RIGHT, right);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('testcard', want.parameters?.['testcard'] === true);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onConfigurationUpdate(config: Configuration): void {
    if (config.language) AppStorage.setOrCreate('uiLanguage', config.language);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    try {
      const mainWindow = windowStage.getMainWindowSync();
      this.mainWindow = mainWindow;
      if (canIUse('SystemCapability.WindowManager.WindowManager.Core')) {
        mainWindow.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE).catch(() => {
        });
        mainWindow.setWindowSystemBarEnable([]).catch(() => {
        });
        mainWindow.on('avoidAreaChange', this.cutoutChanged);
        this.updateCutoutInsets(mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT), true);
      }
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to configure main window. Cause: %{public}s', JSON.stringify(err));
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      if (deviceInfo.deviceType === '2in1') {
        try {
          const mainWindow = windowStage.getMainWindowSync();
          mainWindow.setWindowDecorVisible(false);
          mainWindow.setDecorButtonStyle({
            colorMode: ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          });
        } catch (error) {
          hilog.error(DOMAIN, 'testTag', 'Failed to configure the window title bar. Cause: %{public}s',
            JSON.stringify(error));
        }
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    try {
      this.mainWindow?.off('avoidAreaChange', this.cutoutChanged);
    } catch {
    }
    this.mainWindow = null;
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}
