import { bundleManager, common } from '@kit.AbilityKit';
import { DETAIL, LIVE, TEXT } from './Controls';

const ORIGINAL_PROJECT = 'https://github.com/Auburn/fpvDROID';
const AUTHOR = 'LicardoFPV';
const HOMEPAGE = 'https://space.bilibili.com/7403418';

@Component
export struct About {
  @Consume spacious: boolean;
  @State version: string = '';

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

  build() {
    Column() {
      Row({ space: 14 }) {
        Image($r('app.media.fpv_icon')).width(this.spacious ? 76 : 52).aspectRatio(1).borderRadius(14)
        Column({ space: 4 }) {
          Text($r('app.string.module_desc')).fontSize(this.spacious ? 26 : 20)
            .fontWeight(FontWeight.Medium).fontColor(TEXT)
          if (this.version) {
            Text(this.version).fontSize(this.spacious ? 16 : 13).fontColor(DETAIL)
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
      Text($r('app.string.port_summary')).fontSize(this.spacious ? 18 : 15).fontColor(TEXT)
        .margin({ top: this.spacious ? 24 : 16 })
      Text($r('app.string.port_author', AUTHOR)).fontSize(this.spacious ? 18 : 15).fontColor(TEXT)
        .margin({ top: 8, bottom: this.spacious ? 26 : 18 })
      this.ProjectLink($r('app.string.original_project'), ORIGINAL_PROJECT)
      this.ProjectLink($r('app.string.author_homepage'), HOMEPAGE)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
