import { bundleManager, common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { DETAIL, FILL, LIVE, PANEL, TEXT } from './Controls';
import { BuildInfo } from '../generated/BuildInfo';

const PROJECT_URL = 'https://github.com/L1cardo/fpvMONITOR';
const AUTHOR = 'Licardo';
const HOMEPAGE = 'https://space.bilibili.com/7403418';
const PRIVACY_POLICY_URL = 'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2111091675139989952';

@Component
export struct About {
  @Consume spacious: boolean;
  @Prop cutoutInsetLeft: number = 0;
  @Prop cutoutInsetRight: number = 0;
  @State version: string = '';
  @State privacySheetOpen: boolean = false;
  private privacyController: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.version = info.versionName;
    } catch {
      this.version = '';
    }
  }

  private async openPage(url: string): Promise<void> {
    const ui = this.getUIContext();
    const context = ui.getHostContext() as common.UIAbilityContext;
    try {
      await context.openLink(url);
    } catch {
      try {
        ui.getPromptAction().showToast({ message: $r('app.string.link_failed') });
      } catch {
      }
    }
  }

  private openPrivacyPolicy(): void {
    this.privacySheetOpen = true;
  }

  private sheetCutoutPadding(horizontalExtra: number = 0, verticalExtra: number = 0): Padding {
    const side = this.getUIContext().px2vp(Math.max(this.cutoutInsetLeft, this.cutoutInsetRight)) +
      horizontalExtra;
    return {
      left: side,
      right: side,
      top: verticalExtra,
      bottom: verticalExtra
    };
  }

  @Builder
  PrivacySheetTitle() {
    Row({ space: 12 }) {
      Text($r('app.string.privacy_policy_title'))
        .fontSize(24).fontWeight(FontWeight.Bold).fontColor(TEXT).maxLines(1)
      Blank()
      Button({ type: ButtonType.Circle }) {
        Text('×').fontSize(28).fontColor(TEXT)
      }
      .width(44).height(44).padding(0).backgroundColor(FILL)
      .accessibilityText($r('app.string.file_close'))
      .onClick(() => {
        this.privacySheetOpen = false;
      })
    }
    .width('100%').height(56)
    .padding(this.sheetCutoutPadding(0, 6))
  }

  @Builder
  PrivacySheet() {
    Column() {
      Web({ src: PRIVACY_POLICY_URL, controller: this.privacyController })
        .width('100%')
        .height('100%')
        .backgroundColor(Color.White)
    }
    .width('100%').height('100%')
    .padding(this.sheetCutoutPadding())
    .backgroundColor(Color.White)
  }

  @Builder
  ProjectLink(label: Resource, url: string) {
    Divider().color('#1EFFFFFF')
    Column({ space: 6 }) {
      Text(label).fontSize(this.spacious ? 17 : 14).fontColor(DETAIL)
      Text(url).fontSize(this.spacious ? 18 : 15).fontColor(LIVE).wordBreak(WordBreak.BREAK_ALL)
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding({ top: this.spacious ? 22 : 14, bottom: this.spacious ? 22 : 14 })
      .accessibilityGroup(true).focusable(true).onClick(() => this.openPage(url))
  }

  @Builder
  PrivacyLink() {
    Divider().color('#1EFFFFFF')
    Column({ space: 6 }) {
      Text($r('app.string.privacy_policy_title'))
        .fontSize(this.spacious ? 17 : 14).fontColor(DETAIL)
      Text($r('app.string.privacy_policy_about_detail'))
        .fontSize(this.spacious ? 18 : 15).fontColor(LIVE)
    }
    .width('100%').alignItems(HorizontalAlign.Start)
    .padding({ top: this.spacious ? 22 : 14, bottom: this.spacious ? 22 : 14 })
    .accessibilityGroup(true).focusable(true).onClick(() => this.openPrivacyPolicy())
  }

  build() {
    Column() {
      Row({ space: 14 }) {
        Image($r('app.media.fpv_icon')).width(this.spacious ? 76 : 52).aspectRatio(1).borderRadius(14)
        Column({ space: 4 }) {
          Text($r('app.string.module_desc')).fontSize(this.spacious ? 26 : 20)
            .fontWeight(FontWeight.Medium).fontColor(TEXT)
          if (this.version) {
            Text(this.version + ' · ' + BuildInfo.COMMIT).fontSize(this.spacious ? 16 : 13).fontColor(DETAIL)
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
      Text($r('app.string.app_summary')).fontSize(this.spacious ? 18 : 15).fontColor(TEXT)
        .margin({ top: this.spacious ? 24 : 16 })
      Text($r('app.string.author', AUTHOR)).fontSize(this.spacious ? 18 : 15).fontColor(TEXT)
        .margin({ top: 8, bottom: this.spacious ? 26 : 18 })
      this.ProjectLink($r('app.string.project_url'), PROJECT_URL)
      this.ProjectLink($r('app.string.author_homepage'), HOMEPAGE)
      this.PrivacyLink()
    }.width('100%').alignItems(HorizontalAlign.Start)
      .bindSheet(this.privacySheetOpen, this.PrivacySheet(), {
        height: SheetSize.LARGE,
        preferType: SheetType.BOTTOM,
        showClose: false,
        title: this.PrivacySheetTitle(),
        backgroundColor: PANEL,
        mode: SheetMode.OVERLAY,
        onDisappear: () => {
          this.privacySheetOpen = false;
        }
      })
  }
}
